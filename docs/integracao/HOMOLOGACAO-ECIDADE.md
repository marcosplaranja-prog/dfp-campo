# Roteiro de homologação — integração DFP Campo × e-Cidade

Versão 2.14.0. Base: `agente/README.md` §8 e a síntese de arquitetura §6.12, com os testes H1 e E10 da revisão cética.

**Objetivo.** Provar, numa **cópia do banco de produção do e-Cidade do município**, que o lançamento feito pelo DFP é igual ao feito pela tela oficial, que a situação da cobrança volta certa e que a CDA sai com todos os requisitos da LEF. **Este roteiro é o critério de aceite do pacote do e-Cidade** (a bateria automatizada usou o dump oficial de 2022 e não substitui a base real do município).

**Participantes.** Fazenda (setor de arrecadação e dívida ativa), Procuradoria, TI/DBA do e-Cidade, administração do DFP e chefia da fiscalização. O fornecedor do e-Cidade, se houver contrato de suporte.

**Regras.**
- Nada em produção antes da ata.
- Use contribuintes de teste cadastrados na cópia. Evite dados reais de contribuintes que não sejam necessários ao teste.
- Anote em cada passo: data, quem executou, resultado (aprovado/reprovado) e a evidência (consulta SQL, print da tela, número do evento).
- Telas do DFP 2.14.0: Administração → **Integrações** (abas **Painel**, **Conectores**, **De-para e-Cidade**, **Guia (manual)**, **Parâmetros da cobrança**), Pós-Campo → **Integrações (e-Cidade e SEI)** e, no detalhe do auto (aba **Documentos** → **Consultar** → **Detalhes**), os quadros **Situação do auto**, **Contencioso e lançamento**, **Processo de cobrança** e **Integrações**.

---

## Fase 0 — Preparação

| # | Passo | Responsável | Critério de aceite |
|---|---|---|---|
| H-00.1 | Restaurar uma cópia recente do banco de **produção** do e-Cidade em servidor de homologação | DBA | Cópia acessível; registrar a última migração (`select max(migration) from public.migrations`) |
| H-00.2 | DFP de **homologação** (projeto separado de produção) na versão 2.14.0, com as migrações 0100, 0200 e 0300 | TI | `docs/IMPLANTACAO.md`, seção v2.14.0, concluída |
| H-00.3 | Servidor do agente na rede que alcança a cópia; NTP ativo | TI | `timedatectl` mostra sincronizado |
| H-00.4 | Configuração da Fazenda conforme `docs/INTEGRACAO-ECIDADE.md` §2: procedência dedicada, receita exclusiva, procedência da dívida não tributária, encargos, `pardiv.v04_imphistcda`, usuário técnico e departamento | Fazenda + DBA | Lista conferida e assinada pela Fazenda |
| H-00.5 | Parâmetros jurídicos mínimos no DFP: lei dos encargos (Q-02), modo de vencimento (Q-03), prazos e autoridades (Q-16) | Administração do DFP | `dfp_cobranca_parametros()` sem `pendencias_configuracao` bloqueantes |

## Fase 1 — Pacote no e-Cidade (DBA)

| # | Passo | Critério de aceite |
|---|---|---|
| H-01.1 | `psql -v ON_ERROR_STOP=1 -f dfp_integracao_ecidade.sql` | Saída "dfp_integracao 1.0.0 instalado"; rodar 2 vezes sem erro (idempotente) |
| H-01.2 | `papeis.sql` com senha de 16+ caracteres | `dfp_agente` com limite de 3 conexões e validade de 1 ano |
| H-01.3 | `pg_hba.conf`: `hostssl … dfp_agente <IP do agente>/32 scram-sha-256` | Conexão sem TLS ou de outro IP é recusada |
| H-01.4 | `fc_configurar` com os valores da Fase 0, `lancamento_real_habilitado = false`, `origens_permitidas = ["CGM"]`, `cgm_criar_permitido = false` | Retorno sem erro |
| H-01.5 | `fc_diagnostico('{}')` | `ok = true`; avisos só os esperados (ex.: `FINGERPRINTS_NAO_APROVADOS`) |
| H-01.6 | Segurança do pacote no diagnóstico | `seguranca.dono_superusuario = false`; `funcoes_sem_search_path` vazio; `execute_public` vazio; `agente_create` vazio; `agente_tabelas` vazio |
| H-01.7 | A Fazenda confere a regra de encargos de cada receita (`configuracao.encargos`) | Regra vigente para a receita da integração; conforme a lei informada em Q-02 |

## Fase 2 — Agente e conector (TI e administração)

| # | Passo | Critério de aceite |
|---|---|---|
| H-02.1 | Instalar o agente (`docs/INTEGRACAO-ECIDADE.md` §6) com `[ecidade] dry_run = true` | `dfp-agente verificar` sem erro |
| H-02.2 | Conector e-Cidade no DFP (**+ Conector e-Cidade (tributário)**): modo "Agente na rede da prefeitura" (PULL), simulação ligada, mesmos códigos do `fc_configurar`; **Gerar o segredo** (mostrado uma vez) e gravar no agente; **Ativar** | Conector ativo; `CONECTOR_SEM_CONTATO` não aparece |
| H-02.3 | **Testar** (cartão do conector) | Diagnóstico recebido no DFP com `ok = true` |
| H-02.4 | Aba **De-para e-Cidade**: infração padrão (`*`) e ao menos uma infração específica, com a procedência pelo seletor do diagnóstico | Diagnóstico sem `MAPA_INCOMPATIVEL` |
| H-02.5 | Aprovar as impressões digitais (**Aprovar impressões digitais** → **Aprovar**) citando a bateria executada | `fingerprints_aprovados` gravado; auditoria `CONECTOR_FINGERPRINTS_APROVADOS` |

## Fase 3 — Simulação (nada é gravado no e-Cidade)

Emita no DFP de homologação autos de teste que fiquem **definitivos** (ciência registrada e prazo vencido, ou decisão com ciência). Use **Lançar no tributário** (quadro **Contencioso e lançamento** do auto, ou Pós-Campo) ou aguarde a rotina. Confira cada `ecidade.lancamento_simulado` no painel e, no e-Cidade, que **nada** foi gravado.

| # | Perfil do auto | Resultado esperado |
|---|---|---|
| H-03.1 | PF com CGM único | Simulado; origem CGM; valor, receita, tipo e histórico corretos; vencimento conforme Q-03 |
| H-03.2 | PJ com inscrição em nome do autuado | Simulado; origem **CGM** (não inscrição) |
| H-03.3 | PJ sem inscrição | Simulado; origem CGM |
| H-03.4 | CPF/CNPJ sem CGM | `CGM_NAO_ENCONTRADO` (criação desligada) |
| H-03.5 | CPF/CNPJ com dois CGM | `CGM_AMBIGUO`; **Informar o CGM** (na pendência) resolve e reenvia |
| H-03.6 | Nome com acento e apóstrofo (ex.: D'ÁVILA) | Simulado; nome preservado |
| H-03.7 | Texto com barra invertida, aspas e emoji no fundamento ou na observação | Simulado; texto saneado (sem `\`, sem aspas, sem emoji) |
| H-03.8 | Valor acima do teto do DBA | `VALOR_ACIMA_DO_LIMITE` |
| H-03.9 | Infração sem de-para (com o padrão `*` desativado) | `MAPA_AUSENTE`; nada enviado |
| H-03.10 | CNPJ alfanumérico (fictício) | `CNPJ_ALFANUMERICO` (se a versão do e-Cidade não aceitar) |
| H-03.11 | Valor extraído do texto do auto | `VALOR_A_CONFIRMAR` até a chefia confirmar |
| H-03.12 | Auto com defesa registrada dentro do prazo | Não constitui; não simula |
| H-03.13 | Auto com prazo vencido há menos de 10 dias úteis | Situação "carência de protocolo"; não simula até a data |

**Aceite da fase:** 13 de 13 conforme o esperado; nenhuma linha nova em `diversos.diversos` nem em `caixa.arrecad` na cópia.

## Fase 4 — Lançamento real e comparação com a tela oficial

| # | Passo | Critério de aceite |
|---|---|---|
| H-04.1 | Abrir as travas **nesta ordem**: DBA `lancamento_real_habilitado = true`; TI `dry_run = false` no agente (`systemctl reload dfp-agente`); administração registra a homologação **provisória** de teste e põe `dry_run = false` no conector de homologação | `bloqueios_operacao` vazio no conector |
| H-04.2 | Lançar 3 autos (PF, PJ, valor com centavos) | Cobrança LANÇADO com numpre; vínculo no DFP |
| H-04.3 | Para o mesmo CGM e valor, lançar um débito pela tela **Diversos › Inclusão** (`dvr3_diversos004/005`) | Feito pela Fazenda |
| H-04.4 | Comparar o débito do DFP com o da tela: `diversos`, `arrecad`, `arreinstit`, `arrenumcgm`, `arrehist` e a **Consulta Geral Financeira** | Mesmos receita, tipo, histórico, instituição, titular, valor, vencimento e data de operação. Diferenças só no número, na observação (`[DFP:<id>]` no fim) e no `arrehist` acrescentado pelo DFP |
| H-04.5 | Pedir de novo o lançamento de um auto já lançado (o botão **Lançar no tributário** some depois do envio; chame `dfp_contencioso_lancar` como chefia) | Devolve `JA_ENVIADO` ou `JA_LANCADO` (no app: "Este auto já tinha sido enviado."); nenhuma linha nova no e-Cidade. A reexecução pelo agente (`ja_existia`, mesmo numpre) é provada em H-06.2 |
| H-04.6 | Lançar à mão, pela tela, um débito com o marcador `[DFP:<id>]` de um auto ainda não lançado; depois pedir o lançamento pelo DFP | `DUPLICIDADE_SUSPEITA`; nada gravado pelo DFP |

## Fase 5 — Ciclo da cobrança

| # | Passo no e-Cidade | Resultado esperado no DFP |
|---|---|---|
| H-05.1 | Emitir recibo pela tela (`cai3_emitecarne`) e dar baixa bancária de teste | PAGO (na próxima varredura ou com **Atualizar a situação no e-Cidade**, no quadro Situação do auto); andamento no SEI, se integrado |
| H-05.2 | Inscrever um débito vencido em dívida ativa pela tela da Procuradoria e emitir a CDA | DÍVIDA ATIVA com número e data da inscrição e a CDA |
| H-05.3 | **A Procuradoria confere a CDA** (H1): nome completo do devedor, domicílio, **procedência não tributária**, natureza, fundamento legal, origem (AI nº e processo SEI na observação, até 150 caracteres e o marcador no fim, sem corte), termo inicial e forma de cálculo dos encargos | Todos os itens do art. 2º, §5º, da LEF presentes e corretos. Reprovado se faltar qualquer um |
| H-05.4 | Conferir a procedência gravada na dívida | Não tributária; se tributária, o DFP abre `PROCEDENCIA_DIVIDA_INCOMPATIVEL` |
| H-05.5 | Parcelar um débito lançado | PARCELADO |
| H-05.6 | Anular o parcelamento | Volta à situação anterior |
| H-05.7 | No DFP, anular (recurso procedente) um auto LANÇADO sem pagamento | EXTINTO (cancelado); no e-Cidade: `cancdebitos` **tipo 1**, descrição de até 50 caracteres, `arrecant`, `arrehist`; o registro de `diversos` **continua** |
| H-05.8 | Emitir recibo de um débito e então anular o auto no DFP | `CANCELAMENTO_REQUER_BAIXA_BOLETO`; depois da baixa, Reenviar cancela |
| H-05.9 | Anular um auto PAGO | `CANCELAMENTO_BLOQUEADO` (restituição é rito próprio) |
| H-05.10 | Anular um auto em DÍVIDA ATIVA | `REQUER_ATO_PROCURADORIA` com o texto do ofício |
| H-05.11 | Reduzir o valor de um auto LANÇADO (decisão parcial ou revisão) | Cancelamento + novo lançamento com **novo numpre** e a nova versão |
| H-05.12 | Conferir o valor atualizado de um débito vencido | Igual ao da Consulta Geral Financeira; sem "R$ 0,00" em caso de erro de cálculo |

## Fase 6 — Robustez e operação

| # | Passo | Critério de aceite |
|---|---|---|
| H-06.1 | Reconciliação do dia seguinte (ou com `reconciliacao_hora` ajustada) | Resultado recebido; o débito de H-04.6 aparece como `SO_NO_ECIDADE` |
| H-06.2 | Parar o agente no meio de um lote (`systemctl kill -s KILL dfp-agente`) e religar | Nenhum débito em duplicidade (reexecução devolve `ja_existia` com o mesmo numpre); eventos concluídos |
| H-06.3 | Adiantar o relógio do servidor do agente em 10 min | `FORA_DA_JANELA` no log; pendência `RELOGIO_DESSINCRONIZADO`; volta ao normal com o NTP |
| H-06.4 | **Trocar o segredo** do conector e gravar o novo no agente | Sem erro de assinatura; o anterior deixa de valer em 24 h |
| H-06.5 | Bloquear o acesso do agente ao banco por alguns minutos | Agente não busca eventos novos; volta sozinho; nada duplicado |
| H-06.6 | Parar o agente por mais de 2 h | `CONECTOR_SEM_CONTATO`; fecha sozinha no próximo contato |
| H-06.7 | `journalctl -u dfp-agente` de todo o teste | Nenhum CPF, CNPJ, nome, endereço ou segredo nos logs |
| H-06.8 | Conferir a trilha `dfp_integracao.consulta_log` | Cada chamada registrada (função, documento, resultado) |

## Fase 7 — Ata e passagem para produção

1. Revogar a homologação provisória de teste no DFP de homologação (volta à simulação) e fechar as travas.
2. Lavrar a **ata** (modelo abaixo) com os resultados, as pendências aceitas e as assinaturas.
3. Em produção: repetir as Fases 1 e 2 no banco de produção; registrar a homologação no conector (`dfp_admin_homologar_conector`, com referência e data da ata); abrir as travas na ordem de H-04.1.
4. **Duas semanas** com `lancamento_automatico = false`: a chefia aciona **Lançar no tributário** e confere cada retorno. Depois, ligar o automático e a janela de lançamento.
5. A cada atualização do e-Cidade: reinstalar o pacote, rodar a bateria reduzida (H-03.1, H-04.2, H-04.5, H-05.7 numa cópia) e aprovar as novas impressões digitais.

---

## Critérios gerais de aceite

- [ ] Fase 1: diagnóstico `ok = true` e segurança conforme H-01.6.
- [ ] Fase 3: 13 de 13 simulações conforme o esperado e nada gravado.
- [ ] Fase 4: lançamento do DFP igual ao da tela (H-04.4) e idempotente (H-04.5).
- [ ] Fase 5: **CDA aprovada pela Procuradoria** (H-05.3) e cancelamento com a trilha oficial (H-05.7).
- [ ] Fase 6: nenhuma duplicidade e nenhum dado pessoal nos logs.
- [ ] Pareceres Q-02 (encargos) e Q-03 (vencimento) respondidos e cadastrados.

Qualquer item reprovado impede a produção até ser corrigido e testado de novo.

---

## Modelo de ata

```
ATA DE HOMOLOGAÇÃO Nº ___/____ — INTEGRAÇÃO DFP CAMPO × E-CIDADE

Data: __/__/____     Local: ______________________

Participantes (nome, cargo, órgão):
- Fazenda: ______________________
- Procuradoria: ______________________
- TI/DBA: ______________________
- Administração do DFP: ______________________
- Fiscalização (chefia): ______________________

Ambiente:
- Cópia do banco do e-Cidade de __/__/____; última migração: ______________
- Pacote dfp_integracao: 1.0.0     Agente: ______     DFP Campo: 2.14.0
- Procedência (procdiver): ____  Receita: ____  Procedência da dívida: ____ (não tributária)
- Lei dos encargos (Q-02): ______________________  Modo de vencimento (Q-03): __

Resultados:
- Fase 1 (pacote): ____   Fase 2 (agente/conector): ____   Fase 3 (simulação): __/13
- Fase 4 (lançamento × tela): ____   Fase 5 (cobrança e CDA): ____   Fase 6 (robustez): ____
- CDA conferida pela Procuradoria (H-05.3): ( ) aprovada  ( ) reprovada — observações: ________

Pendências aceitas (com prazo e responsável):
1. ______________________

Decisão:
( ) Homologado. Autoriza-se a produção com lançamento acionado pela chefia por 2 semanas.
( ) Não homologado. Repetir os itens: ______________________

Assinaturas:
________________  ________________  ________________  ________________
Fazenda           Procuradoria       TI/DBA             Administração do DFP
```

A referência da ata (número e data) é registrada no conector e-Cidade do DFP de produção (**Registrar homologação**, no cartão do conector).
