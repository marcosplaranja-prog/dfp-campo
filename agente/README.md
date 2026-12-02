# dfp-agente — agente de integração do DFP Campo (e-Cidade e SEI)

O `dfp-agente` é um programa pequeno instalado **na rede da prefeitura**. Ele busca no DFP Campo o que precisa ser feito no
e-Cidade (lançar a multa de um auto definitivo, ler a situação do débito, cancelar, conferir o contribuinte) e no SEI
(incluir o ato no processo, lançar andamento, consultar processo) e devolve o resultado ao DFP.

- **Só conexões de saída.** HTTPS para o DFP; PostgreSQL do e-Cidade na rede local; SeiWS.php do SEI (modo PULL). Nenhuma
  porta de entrada, nenhum acesso do DFP à rede da prefeitura.
- **O e-Cidade é tocado só por funções** do esquema `dfp_integracao` (pacote `agente/sql/dfp_integracao_ecidade.sql`, instalado
  pelo DBA). O papel `dfp_agente` não lê nem grava tabela nenhuma; o agente nunca monta SQL com texto vindo do DFP.
- **O SEI é tocado pelo mesmo executor** da Edge Function `sei-direto` (`supabase/functions/_shared/sei`).
- **Contrato v2** (`contratos/integracao/v2`): o agente usa os mesmos esquemas e a mesma assinatura HMAC do DFP
  (`supabase/functions/_shared/integracao`).

```
 DFP Campo (nuvem / servidor próprio)                     Rede da prefeitura
 ┌───────────────────────────────┐   HTTPS (saída)   ┌──────────────────────────────┐
 │ integracao-fila  (pull / ack) │ ◄──────────────── │ dfp-agente                   │──► PostgreSQL do e-Cidade
 │ integracao-retorno            │ ◄──────────────── │  diário local cifrado        │     (só dfp_integracao.*)
 │ integracao-pdf (URL 5 min)    │ ◄──────────────── │                              │──► SEI (SeiWS.php, modo PULL)
 └───────────────────────────────┘                   └──────────────────────────────┘
```

## 1. Como funciona

A cada 15 s (sem trabalho, o intervalo dobra até 60 s; DFP fora do ar, recua até 5 min):

1. **Retornos pendentes** do diário são enviados ao DFP (o DFP só libera o próximo evento de um documento depois do retorno do
   anterior). Repetidos até o DFP responder 2xx; o mesmo retorno sai sempre com o mesmo `evento_uuid` (o DFP descarta repetido).
2. **Busca** (`/integracao-fila/pull`). A resposta precisa vir **assinada** pelo DFP; sem assinatura válida é descartada (proxy
   TLS ou qualquer intermediário não consegue injetar nem alterar eventos).
3. Cada envelope é **conferido** contra o contrato v2 (lista fechada, versão, conector). O que não serve recebe `ack REJEITADO`.
4. O envelope é **gravado no diário** (cifrado, fsync) e só então **confirmado** (`ack ENTREGUE`).
5. **Execução**, um evento por vez, cada um numa transação própria no e-Cidade; o resultado e os retornos vão ao diário e
   depois ao DFP (`/integracao-retorno`). Concluído, o envelope é **apagado** do diário (LGPD).
6. A cada 60 min, **varredura de situação** (`fc_varrer_situacoes`): pago, parcelado, cobrança administrativa, dívida ativa,
   CDA, execução fiscal, cancelado — só o que mudou.
7. A cada 24 h (e ao iniciar), **diagnóstico** ao DFP: pacote, funções oficiais (impressões digitais), configuração, desvio de
   relógio e contadores (processados, rejeitados, tempo médio).

| Evento do DFP | O agente chama | Responde |
|---|---|---|
| `auto.definitivo`, `auto.simular` | `fc_implantar_documento` | `ecidade.debito_lancado` / `lancamento_simulado` / `lancamento_rejeitado` |
| `auto.cancelamento_solicitado` | `fc_cancelar_documento` | `ecidade.debito_cancelado` / `cancelamento_rejeitado` |
| `contribuinte.verificar` | `fc_verificar_contribuinte` | `ecidade.contribuinte_verificado` / `contribuinte_rejeitado` |
| `ecidade.situacao_solicitada` | `fc_situacao_debito` (somente leitura) | `ecidade.situacao_atualizada` / `situacao_rejeitada` |
| `ecidade.reconciliacao_solicitada` | `fc_reconciliar` | `ecidade.reconciliacao_resultado` |
| `ecidade.vinculo_manual_solicitado` | `fc_vincular_lancamento_manual` | `ecidade.situacao_atualizada` / `vinculo_manual_rejeitado` |
| `ecidade.diagnostico_solicitado` | `fc_diagnostico` | `ecidade.diagnostico` |
| `sei.*` (registrar documento, andamento, enviar, concluir, verificar, consultar, descoberta) | executor do SEI (lote G) | `sei.*` |

### Idempotência em cinco camadas (nada é lançado duas vezes)
1. **DFP:** uma chave de idempotência por intenção de negócio (`{município}:{documento}:auto.definitivo:v{versão}`).
2. **Diário do agente:** o `evento_uuid` é a chave; reentrega do mesmo evento não reprocessa o que já foi feito.
3. **e-Cidade:** o pacote guarda o vínculo pela chave, com *advisory lock* na mesma transação: repetir devolve `ja_existia=true`
   com o **mesmo numpre** (testado: queda depois do COMMIT, diário perdido, 100 eventos seguidos).
4. **Marcador** `[DFP:<documento>]` no débito: lançamento manual em duplicidade vira `DUPLICIDADE_SUSPEITA`.
5. **Reconciliação diária** pedida pelo DFP.

**Escrita no SEI nunca é repetida pelo agente**: o `ack ENTREGUE` sai antes de chamar o SEI; se o agente cair no meio, ao
voltar ele informa `sei.operacao_incerta` (o DFP abre a pendência `SEI_INCERTO` e pede a reconciliação).

### Simulação (três travas — CRITICA E3)
| Onde | Trava | Quem desliga |
|---|---|---|
| DFP | conector em `dry_run` / sem homologação → só sai `auto.simular` (chave própria, não consome a do lançamento) | administrador do DFP, com a ata |
| Agente | `[ecidade] dry_run = true` → lançamento real recusado com `LANCAMENTO_REAL_DESABILITADO` (não definitivo, reenviável); o diagnóstico avisa `AGENTE_EM_SIMULACAO` | TI do município |
| e-Cidade | `lancamento_real_habilitado` (fc_configurar) | DBA |

O agente usa sempre o **mais restritivo** entre o `dry_run` do envelope (vigente no pull), o do payload e o local. A simulação
local nunca transforma um lançamento real em "simulação silenciosa" (isso consumiria a chave do lançamento).

### Falhas e novas tentativas
| Falha | O que o agente faz |
|---|---|
| DFP fora do ar / 5xx / rede | recuo exponencial até 5 min; o diário guarda os retornos pendentes |
| e-Cidade fora (conexão, `lock_timeout`, classes 08/40/53/57/58, 55P03) | não busca eventos novos; tenta de novo os confirmados com recuo (30 s … 15 min) por até 24 h e então devolve `ecidade.lancamento_rejeitado {definitivo:false}`; fora há mais de 15 min → diagnóstico com `ECIDADE_INACESSIVEL` (o DFP bloqueia o lançamento até voltar) |
| Rejeição de negócio do pacote | devolvida na hora com o código (`CGM_AMBIGUO`, `CONFIG_DIVERGENTE`, …) |
| `LIMITE_CONSULTAS` (não definitivo) | tenta de novo em 15 min, sem devolver ao DFP |
| Texto fora do Latin-1 | `CARACTERE_INVALIDO` (definitivo) apontando o campo |
| Versão de contrato/esquema desconhecida | `ack REJEITADO` (`CONTRATO_VERSAO_NAO_SUPORTADA`) |
| Funções oficiais do e-Cidade mudaram | lançamentos e cancelamentos `ADIAR` (1 h) e diagnóstico ao DFP; o DFP bloqueia até o administrador aprovar as novas impressões digitais depois da bateria de homologação |
| Relógio fora da janela (±300 s) | `401 FORA_DA_JANELA`: o agente registra o desvio (log `RELOGIO_DESSINCRONIZADO`), o DFP abre pendência; acerte o NTP |
| SEI recusou o acesso | para o lote (`ADIAR` o resto); o DFP pausa o conector até "Retomar" |
| SEI sem resposta numa escrita | `sei.operacao_incerta` (nunca repete) |
| SEI: WSDL mudou desde a homologação | escrita `ADIAR` + descoberta não solicitada (o DFP revoga a homologação). A impressão do WSDL homologado vem do DFP em cada envelope (`contrato_wsdl_sha256`, vigente no pull) e fica no diário: o agente reinstalado não precisa refazer a descoberta para conferir. Sem impressão conhecida, nenhuma escrita sai (`ADIAR`, `SEI_CONTRATO_DIVERGENTE`) |
| DFP "recusou" o retorno (400/403/413) **sem** a assinatura do DFP | resposta de proxy, WAF ou gateway no caminho: o retorno **não** é descartado — continua no diário e é reenviado com recuo (log `RESPOSTA_NAO_ASSINADA`). Só a recusa **assinada** pelo DFP encerra o reenvio |

## 2. Requisitos

- Linux x86-64 (o binário é gerado com `deno compile`; Windows: `deno task compilar-windows`), 512 MB de RAM, 200 MB de disco.
- Saída HTTPS para o DFP (e para o SEI, se o modo do SEI for PULL); TCP 5432 até o PostgreSQL do e-Cidade.
- Relógio sincronizado (NTP): a assinatura aceita ±300 s.
- No e-Cidade: o pacote `dfp_integracao` instalado e configurado pelo DBA (seção 4) e o papel `dfp_agente`.

## 3. Instalação

### 3.1 Binário + systemd (recomendado)
```bash
cd agente && deno task compilar          # gera dist/dfp-agente (uma vez, em qualquer máquina com Deno 2)
sudo bash instalar.sh                    # usuário dfp-agente, /etc/dfp-agente, /var/lib/dfp-agente, unidade systemd
sudo nano /etc/dfp-agente/config.toml    # URL do DFP, conector, banco do e-Cidade (SEM segredos)
sudo bash instalar.sh --segredo dfp_segredo_ecidade   # cola o segredo do conector (não aparece na tela)
sudo bash instalar.sh --segredo ecidade_senha         # senha do papel dfp_agente
sudo dfp-agente verificar --config /etc/dfp-agente/config.toml
sudo systemctl start dfp-agente && journalctl -u dfp-agente -f
```
O `instalar.sh` é idempotente: atualizar é `sudo bash instalar.sh --atualizar --binario dist/dfp-agente`.

### 3.2 Docker
```bash
docker build -f agente/Dockerfile -t dfp-agente:1.0.0 .     # na RAIZ do repositório
docker run -d --name dfp-agente --restart=always --read-only --cap-drop=ALL --security-opt no-new-privileges \
  -v /etc/dfp-agente/config.toml:/etc/dfp-agente/config.toml:ro \
  -v /etc/dfp-agente/segredos:/run/secrets:ro -e CREDENTIALS_DIRECTORY=/run/secrets \
  -v dfp-agente-diario:/var/lib/dfp-agente dfp-agente:1.0.0
```

## 4. Instalação no e-Cidade (DBA)
```bash
psql -d <banco> -v ON_ERROR_STOP=1 -f /opt/dfp-agente/sql/dfp_integracao_ecidade.sql      # ou: PGPASSWORD=… dfp-agente instalar-sql --usuario <dba>
psql -d <banco> -v ON_ERROR_STOP=1 -v senha_agente="…" -f /opt/dfp-agente/sql/papeis.sql  # a senha só pela variável
psql -d <banco> -c "select dfp_integracao.fc_configurar('{\"tenant_id\": \"<município no DFP>\", \"instit\": 1, \"id_usuario\": …, \"coddepto\": …, \"procdiver_permitidas\": [...]}')"
psql -d <banco> -c "select dfp_integracao.fc_diagnostico('{}')"     # até ok = true
```
`pg_hba.conf`: `hostssl <banco> dfp_agente <IP do agente>/32 scram-sha-256`. Reinstale o pacote depois de cada atualização do
e-Cidade. `desinstalar.sql` remove o esquema sem tocar nos débitos lançados.

## 5. Configuração e segredos

`/etc/dfp-agente/config.toml` (modelo comentado: `config.exemplo.toml`) **não tem segredos** — o agente recusa qualquer chave
com cara de segredo nele. Cada segredo é procurado, nesta ordem:

1. **credencial do systemd** (`$CREDENTIALS_DIRECTORY/<nome>`): o `instalar.sh` gera um `LoadCredential=` por arquivo de
   `/etc/dfp-agente/segredos` (root, 0600) — o serviço recebe o valor em memória, sem ler o arquivo;
2. **variável de ambiente** `DFP_AGENTE_<NOME>` (contêineres);
3. **arquivo** `<[segredos] diretorio>/<nome>`, recusado se outro usuário puder ler.

| Segredo | O que é | De onde vem |
|---|---|---|
| `dfp_segredo_ecidade` / `dfp_segredo_sei` | HMAC do conector no DFP | Integrações › conector › Rotacionar segredo (mostrado UMA vez) |
| `ecidade_senha` | senha do papel `dfp_agente` | DBA (`papeis.sql`) |
| `sei_chave_acesso` | `IdentificacaoServico` do serviço no SEI (PULL) | administrador do SEI da instância |
| `diario_chave` | AES-256 do diário local | gerada pelo `instalar.sh` (`dfp-agente gerar-chave`); guarde uma cópia no cofre |

**Rotação do segredo do conector:** gere o novo no DFP (o anterior vale 24 h), grave com `instalar.sh --segredo …` e
`systemctl reload dfp-agente` (SIGHUP relê configuração e segredos sem parar o serviço).

**TLS:** PostgreSQL com `sslmode = "verify-full"` (padrão); CA própria em `[ecidade] ca`. Proxy da prefeitura: `HTTPS_PROXY`
na unidade; CA do proxy: `DENO_TLS_CA_STORE=system` (padrão da unidade) ou `DENO_CERT=/caminho/ca.pem`. Mesmo com um proxy que
abre o TLS, as respostas do DFP são conferidas pela assinatura HMAC.

## 6. Comandos
| Comando | Para quê |
|---|---|
| `dfp-agente executar [--uma-vez]` | serviço; `--uma-vez` faz um ciclo e sai |
| `dfp-agente verificar` | confere configuração, segredos (só a origem), DFP (assinatura e relógio — sem reservar evento), e-Cidade (pacote, diagnóstico) e SEI (WSDL e contrato) |
| `dfp-agente simular --arquivo evento.json` | executa um envelope no e-Cidade em **simulação** (nada gravado) — para o DBA |
| `dfp-agente instalar-sql --usuario <dba>` | instala/atualiza o pacote (senha em `PGPASSWORD`) |
| `dfp-agente diario` | contagens do diário (sem dados) |
| `dfp-agente gerar-chave` / `versao` | chave do diário / versões |

## 7. Logs e privacidade
Uma linha JSON por evento no stdout (journald): `ts, nivel, msg, conector, sistema, evento_uuid, evento, entidade, duracao_ms,
resultado, codigo…`. **Nunca** saem payloads, nomes, CPF/CNPJ, endereços, segredos, a chave do SEI ou arquivos: lista fechada
de campos, máscara de CPF/CNPJ/e-mail/telefone em todo texto livre e mensagens de erro de terceiros saneadas. O diário guarda
os envelopes **cifrados** (AES-256-GCM) só até a conclusão; metadados por 7 dias (`reter_concluidos_dias`).

## 8. Roteiro de homologação no município (síntese §6.12)
1. Restaurar uma cópia do banco de produção do e-Cidade em homologação; instalar pacote, papéis e `fc_configurar`.
2. `dfp-agente verificar` até tudo `ok`; no DFP, "Testar" (diagnóstico) e aprovar as impressões digitais.
3. Conector e-Cidade no DFP de homologação em simulação; agente com `dry_run = true`; mapa de infrações pelos seletores do diagnóstico.
4. Simular 10 autos variados (PF, PJ com e sem inscrição, CGM ausente, CGM duplicado, nome com acento, valor alto): conferir o
   resultado de cada `ecidade.lancamento_simulado` no painel.
5. Ata de homologação (Fazenda + Procuradoria + TI) no DFP; DBA liga `lancamento_real_habilitado`; TI põe `dry_run = false` no
   agente (`systemctl reload dfp-agente`).
6. Lançar de verdade e comparar com um lançamento feito pela tela `dvr3_diversos004/005` (diversos, arrecad, arreinstit,
   arrenumcgm, arrehist, Consulta Geral Financeira).
7. Emitir recibo e dar baixa bancária de teste → `PAGO` no DFP. Inscrever em dívida ativa e emitir a CDA → `DIVIDA_ATIVA`
   (a Procuradoria confere a CDA). Parcelar → `PARCELADO`. Cancelar um auto lançado → `EXTINTO` com a trilha `cancdebitos`.
8. Testes de queda: parar o agente no meio (`systemctl kill -s KILL dfp-agente`) e conferir que nada duplica.
9. Produção com `lancamento_automatico = false` por duas semanas (a chefia aciona); depois, ligar o automático.
10. A cada atualização do e-Cidade: reinstalar o pacote, rodar a bateria (`agente/testes/ecidade/rodar.sh`) e aprovar as novas
    impressões digitais no DFP — até lá o lançamento fica bloqueado.

## 9. Problemas comuns
| Sintoma (código no log / no DFP) | Causa | O que fazer |
|---|---|---|
| `ASSINATURA_INVALIDA` | segredo do conector errado ou rotação vencida | grave o segredo atual (`instalar.sh --segredo`) e `systemctl reload` |
| `FORA_DA_JANELA` / `RELOGIO_DESSINCRONIZADO` | relógio do servidor do agente | NTP (`timedatectl set-ntp true`) |
| `RESPOSTA_NAO_ASSINADA` | algo entre o agente e o DFP alterou a resposta (ou respondeu no lugar do DFP: página de erro do proxy) | verifique o proxy; o agente não processa nada até resolver e os retornos pendentes ficam guardados |
| `ECIDADE_INACESSIVEL`, `53300` | rede, pg_hba, senha, limite de 3 conexões do papel | `dfp-agente verificar`; feche conexões penduradas do `dfp_agente` |
| `PACOTE_AUSENTE` / `PACOTE_INCOMPATIVEL` | pacote não instalado ou de outra versão maior | reinstale `dfp_integracao_ecidade.sql` |
| `LANCAMENTO_REAL_DESABILITADO` | simulação ligada no agente ou no e-Cidade | depois da ata: `dry_run = false` / `lancamento_real_habilitado` |
| `FINGERPRINT_DIVERGENTE` | o e-Cidade foi atualizado | bateria de homologação e aprovação no DFP |
| `CONECTOR_SEM_CONTATO` (DFP) | agente parado há mais de 2 h | `systemctl status dfp-agente` |

## 10. Testes
```bash
cd agente
deno task testar     # unidade: não precisa de banco (dublês do DFP e do e-Cidade com a assinatura real)
# integração (DFP local com as migrações da 2.14 + e-Cidade real + simulador do SEI):
DFP_TEST_DB=dfp_int_f bash ../supabase/tests/rodar_testes.sh        # banco-modelo do DFP
PGHOST=/tmp PGPORT=5433 PGUSER=postgres DFP_AGENTE_TESTE_DFP_MODELO=dfp_int_f DFP_AGENTE_TESTE_EC=1 deno task testar
```
O teste de integração cria e apaga uma cópia do e-Cidade (`DFP_AGENTE_TESTE_EC_ORIGEM`, padrão `ecidade`, nunca alterado;
`DFP_AGENTE_TESTE_EC_MODELO` acelera com uma cópia já preparada) e sobe as Edge Functions reais em 127.0.0.1:8811-8814.
Casos: F1-F13 da síntese/CRITICA do ponto de vista do agente (simulação → real, pagamento, dívida/CDA/execução, cancelamento,
queda depois do COMMIT e no meio da transação, diário perdido, agente desligado, 100 eventos na mesma conexão, relógio,
rotação, replay e resposta adulterada, outro município, vínculo manual), SEI PULL e logs sem dados pessoais.
