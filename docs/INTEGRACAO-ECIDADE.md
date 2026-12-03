# Integração com o e-Cidade (DBSeller) — guia para a TI e o DBA do município

Versão do DFP Campo: **2.14.0** · pacote do e-Cidade: **`dfp_integracao` 1.0.0** · agente: **`dfp-agente` 1.0.0**.

Este guia explica como o auto de infração definitivo vira débito no e-Cidade e como a situação da cobrança volta ao DFP. Ele é para a **TI** (rede, servidor do agente, cadastro do conector) e para o **DBA** do e-Cidade (pacote SQL, papéis, configuração). As decisões jurídicas ficam com a Fazenda e a Procuradoria (ver `docs/integracao/PARECER-PROCURADORIA-QUESITOS.md`).

| Documento relacionado | Para quê |
|---|---|
| `docs/integracao/HOMOLOGACAO-ECIDADE.md` | Roteiro de homologação numa cópia de produção, com critérios de aceite e modelo de ata |
| `docs/integracao/OFICIO-TI-DBSELLER.md` | O que pedir à TI do município e ao fornecedor do e-Cidade, e por quê |
| `agente/README.md` | Manual do agente (instalação, comandos, logs, testes) |
| `contratos/integracao/v2/README.md` | Contrato técnico (envelopes, assinatura, códigos de erro) |
| `docs/IMPLANTACAO.md`, seção v2.14.0 | Ordem de implantação no DFP (migrações, funções, agendamentos) |

> Telas e botões do app 2.14.0 citados aqui: **Administração → Integrações** (só o administrador; abas **Painel**, **Conectores**, **De-para e-Cidade**, **Guia (manual)**, **Parâmetros da cobrança** e, com o SEI, **SEI: descoberta e feriados**), **Pós-Campo → Integrações (e-Cidade e SEI)** (painel da chefia) e, no detalhe de cada documento (aba **Documentos** → **Consultar** → **Detalhes**), os quadros **Situação do auto**, **Contencioso e lançamento**, **Processo de cobrança** e **Integrações**.

---

## 1. Arquitetura em uma página

```
 DFP Campo (nuvem ou servidor próprio)                    Rede da prefeitura
 ┌──────────────────────────────────────┐  HTTPS (saída)  ┌──────────────────────────┐
 │ fila de saída (dfp_eventos_saida)    │                 │ dfp-agente               │
 │ Edge integracao-fila  (/pull, /ack)  │◄────────────────│  diário local cifrado    │──► PostgreSQL do e-Cidade
 │ Edge integracao-retorno (retornos)   │◄────────────────│  1 evento por transação  │    (só funções do esquema
 │ rotina a cada 15 min (pg_cron/cron)  │                 │                          │     dfp_integracao)
 └──────────────────────────────────────┘                 └──────────────────────────┘
```

- **Agente pull na rede do município.** O `dfp-agente` busca o trabalho no DFP por HTTPS de **saída**. A prefeitura **não abre porta de entrada**, e o DFP nunca alcança a rede interna.
- **O e-Cidade é tocado só por funções.** O DBA instala o esquema próprio `dfp_integracao` (arquivo único `agente/sql/dfp_integracao_ecidade.sql`). O papel do agente (`dfp_agente`) só tem `EXECUTE` em 9 funções; não lê nem grava tabela nenhuma.
- **Modo DIVERSOS (padrão).** O pacote repete, numa transação, a sequência da tela oficial **Diversos › Inclusão** (`dvr3_diversos005.php`): número do débito → `diversos` → `arreinscr`/`arrematric` (se for o caso) → `fc_geraarrecad(7, numpre, true, 2)`. Só há sucesso se o retorno da função oficial começar com `9`. Depois, confere o que foi gravado (valor, receita, tipo, histórico, vencimento, instituição, titular). Qualquer divergência desfaz tudo.
- **Modo AUTO_FISCAL_LEGADO** (opcional): auto no módulo Fiscal + `fc_autodeinfracao`. Use só se a Fazenda exigir. Tem limitações: valor em `real` (o pacote recusa acima de R$ 99.999,99), inflator do ano obrigatório e o auto não aparece na tela nova de Fiscalização (2024). O **módulo Fiscalização novo** fica para uma fase posterior.
- **Gatilho do lançamento = auto definitivo.** O DFP só lança depois da constituição definitiva (revelia, sem recurso ou decisão final, sempre com ciência). Nunca marca LANÇADO, DÍVIDA ATIVA ou PAGO sem retorno do e-Cidade.

### 1.1 Modos do conector e-Cidade

| Modo | Quando usar | Como funciona |
|---|---|---|
| **PULL** (recomendado) | e-Cidade na rede da prefeitura | O agente puxa os eventos, executa no e-Cidade e devolve os retornos |
| **PUSH** | O município já tem um middleware próprio que recebe webhooks | O DFP envia por HTTPS (`despachar-webhooks`); o middleware devolve os retornos em `integracao-retorno` |
| **MANUAL** | Sem agente, contingência ou dia 1 | O DFP gera a **guia de implantação** (`dfp_ecidade_guia_implantacao`); a Fazenda lança na tela do e-Cidade; a guia fica em Administração → Integrações → aba **Guia (manual)** (botões **Copiar os dados** e **Abrir o auto (informar o numpre)**), e o numpre é informado no detalhe do auto: **Processo de cobrança** → **Registrar cobrança**, situação "lançado no tributário", campo **Numpre no e-Cidade**, **Salvar cobrança** |

Um município tem **um** conector e-Cidade ativo de cada vez (índice único no banco).

### 1.2 O que vai e o que volta

| O DFP pede (evento) | O pacote executa | O e-Cidade responde |
|---|---|---|
| `contribuinte.verificar` (na emissão do auto, se ligado) | `fc_verificar_contribuinte` (não grava) | `ecidade.contribuinte_verificado` |
| `auto.simular` (enquanto em simulação) | `fc_implantar_documento`, executa e desfaz | `ecidade.lancamento_simulado` |
| `auto.definitivo` (lançamento real) | `fc_implantar_documento` | `ecidade.debito_lancado` ou `ecidade.lancamento_rejeitado` |
| `auto.cancelamento_solicitado` | `fc_cancelar_documento` | `ecidade.debito_cancelado` ou `ecidade.cancelamento_rejeitado` |
| `ecidade.situacao_solicitada` (botão **Atualizar a situação no e-Cidade**, no quadro Situação do auto) | `fc_situacao_debito` (só leitura) | `ecidade.situacao_atualizada` |
| `ecidade.vinculo_manual_solicitado` (numpre informado à mão) | `fc_vincular_lancamento_manual` | `ecidade.situacao_atualizada` ou `ecidade.vinculo_manual_rejeitado` |
| `ecidade.reconciliacao_solicitada` (diária) | `fc_reconciliar` | `ecidade.reconciliacao_resultado` |
| `ecidade.diagnostico_solicitado` (botão **Testar**, no cartão do conector) | `fc_diagnostico` | `ecidade.diagnostico` |
| — (o agente varre a cada 60 min) | `fc_varrer_situacoes` | `ecidade.situacao_atualizada` (só o que mudou) |

**Lista fechada de dados (LGPD).** O lançamento leva só o necessário para a CDA: nome, CPF/CNPJ, domicílio estruturado com código IBGE, fundamento, valor e memória de cálculo, processo SEI, datas da ciência e da constituição, vencimento. **Nunca** vão telefone, e-mail, WhatsApp, dados de quem recebeu a ciência, IP, localização, fotos ou o relato (`contratos/integracao/v2/auto.definitivo.schema.json`). O DFP retém o evento que sair do contrato (pendência `ESQUEMA_INVALIDO`).

---

## 2. Pré-requisitos no e-Cidade (configuração da Fazenda)

O pacote recusa lançar se a configuração não estiver certa. Confira antes da instalação (o diagnóstico da seção 4 mostra o que falta).

| Item | Exigência | Por quê |
|---|---|---|
| Procedência de diversos (`procdiver`) **dedicada** | Tipo de débito do grupo DIVERSOS (`arretipo.k03_tipo = 7`), não é de cobrança administrativa (`dv09_cobranca = false`), dentro da validade, da mesma instituição | Mesma validação da tela oficial |
| **Receita exclusiva** da integração | A receita da `procdiver` não pode ser usada por outra `procdiver` | A inscrição em lote do e-Cidade pega a 1ª `procdiver` da receita (CRITICA E5) |
| Procedência da dívida **não tributária** | `proced.v03_tributaria = 2`. Em versão com `caixa.vinculoreceitaprocedencia` (nov/2024+), a receita deve ter **um** vínculo, não tributário | A multa de posturas é crédito não tributário; procedência errada gera CDA nula (LEF, art. 2º, §5º, III) |
| Versão sem `vinculoreceitaprocedencia` | A Fazenda assina um procedimento manual para escolher a procedência na inscrição, e o DBA registra `procedencia_divida_manual_aceita = true` | Na tela de inscrição a procedência é escolhida à mão, por receita |
| Encargos | Receita com `tabrec.k02_codjm` e regra vigente em `tabrecregrasjm`; `procedparag.v80_docmetcalculo` preenchido | A CDA precisa da forma de calcular juros e encargos (LEF, art. 2º, §5º, II e IV). O diagnóstico lista a regra para a Fazenda confirmar |
| Impressão da origem na CDA | `pardiv.v04_imphistcda = 't'` (aviso se não for) | Sem isso a CDA não imprime "AI nº … · Proc. SEI …" |
| Usuário técnico | Usuário ativo em `db_usuarios` (ex.: login `dfp.integracao`) e departamento da instituição em `db_depart` | Vão para a sessão do e-Cidade e para a auditoria dos gatilhos |
| Endereço estruturado | `configuracoes.cadenderparam` preenchido (aviso se vazio) | Sem ele o gatilho não cria o endereço do CGM |
| Banco | `standard_conforming_strings = off` no banco; PostgreSQL 9.5 ou mais novo; codificação LATIN1 (aviso se outra) | Exigência das funções oficiais do e-Cidade |

---

## 3. Papéis e privilégios

| Papel | Criado por | O que pode |
|---|---|---|
| `dfp_integracao_dono` | `dfp_integracao_ecidade.sql` | Dono das funções do pacote. **Não é superusuário**, não faz login, não herda papéis. Recebe só os privilégios que as funções oficiais exigem (lista gerada por análise e confirmada pela bateria de testes) |
| `dfp_agente` | `papeis.sql` | Faz login e só executa as 9 funções da API: `fc_versao`, `fc_diagnostico`, `fc_verificar_contribuinte`, `fc_implantar_documento`, `fc_cancelar_documento`, `fc_situacao_debito`, `fc_varrer_situacoes`, `fc_reconciliar`, `fc_vincular_lancamento_manual`. Sem acesso a tabela. No máximo 3 conexões; `statement_timeout` 60 s; `lock_timeout` 10 s; senha válida por 1 ano |
| DBA | — | Único que roda `fc_configurar` (fronteira de confiança). O agente nunca recebe esse direito |

**Fronteira de confiança (CRITICA E2).** Instituição, usuário, departamento, procedências autorizadas, origens, teto de valor e a trava de lançamento real ficam em `dfp_integracao.parametro`, gravados **só pelo DBA**. O DFP manda os mesmos valores apenas para conferência. Se divergirem, o lançamento é recusado (`CONFIG_DIVERGENTE`, `PROCDIVER_NAO_AUTORIZADA`, `VALOR_ACIMA_DO_LIMITE`). Um DFP comprometido ou um segredo vazado não consegue lançar em outra instituição, com outro usuário ou em outra receita.

**Outras proteções do pacote:**
- toda função tem `search_path` fixo (esquemas do banco, `pg_temp` por último), contra sequestro por tabela temporária (E1);
- nenhuma função executável por `PUBLIC`;
- nenhum SQL dinâmico com texto vindo do DFP; textos livres são saneados por lista fechada antes de gravar, porque o e-Cidade interpola `dv05_obs` em SQL montado no PHP (E7);
- cada chamada fica na trilha `dfp_integracao.consulta_log` (quem, quando, documento consultado), com limite de consultas de contribuinte por hora (padrão 500);
- a sessão do e-Cidade (`fc_putsession`) é limpa ao fim de cada chamada.

---

## 4. Instalação do pacote pelo DBA (passo a passo)

Faça primeiro numa **cópia do banco de produção** (homologação). Repita em produção só depois da ata.

### 4.1 Antes de começar
1. Faça backup do banco do e-Cidade.
2. Confira a versão e a configuração do banco:
   ```sql
   select version();                                                     -- PostgreSQL 9.5 ou mais novo
   select pg_encoding_to_char(encoding) from pg_database where datname = current_database();   -- LATIN1
   select s.setconfig from pg_db_role_setting s join pg_database d on d.oid = s.setdatabase
    where d.datname = current_database() and s.setrole = 0;              -- deve conter standard_conforming_strings=off
   select max(migration) from public.migrations;                         -- última migração do e-Cidade (anote na ata)
   select libcliente from configuracoes.db_itensmenu where id_item = 229038;   -- módulo Fiscalização novo em uso?
   ```
3. Copie a pasta `agente/sql/` do pacote do DFP (ou `/opt/dfp-agente/sql/`, que o instalador do agente cria) para a máquina de onde você roda o `psql`.

### 4.2 Instalar o esquema
```bash
psql -d <banco_ecidade> -v ON_ERROR_STOP=1 -f dfp_integracao_ecidade.sql
# resultado esperado: dfp_integracao 1.0.0 instalado
```
Rode como superusuário ou dono do banco. O script é **idempotente**: pode rodar de novo. Ele:
- confere se o banco é mesmo do e-Cidade e se o PostgreSQL é 9.5 ou mais novo;
- cria o papel `dfp_integracao_dono` e concede só os privilégios necessários (objetos que não existem na sua versão são ignorados);
- cria o esquema `dfp_integracao` com as tabelas `parametro`, `vinculo`, `evento_processado` e `consulta_log`;
- cria as funções, fixa o `search_path` a partir do `search_path` do banco e tira o acesso de `PUBLIC`.

Alternativa pelo agente: `PGPASSWORD=… dfp-agente instalar-sql --usuario <dba>`.

### 4.3 Criar o papel do agente
```bash
psql -d <banco_ecidade> -v ON_ERROR_STOP=1 -v senha_agente="<senha forte, 16+ caracteres>" -f papeis.sql
```
- A senha vem **só** pela variável do `psql` (nunca grave em arquivo). O script desliga o log do comando.
- Guarde a senha no cofre da TI. Ela vai para o agente como segredo `ecidade_senha` (seção 6).
- No `pg_hba.conf`, libere só o IP do agente, com TLS:
  ```
  hostssl  <banco_ecidade>  dfp_agente  <IP do agente>/32  scram-sha-256
  ```
- **PostgreSQL 14 ou anterior:** o esquema `public` dá `CREATE` a todos. O diagnóstico acusa `AGENTE_COM_CREATE` (risco de sequestro de nomes). A correção é do DBA: `revoke create on schema public from public;` — avalie antes o impacto nos demais usuários do e-Cidade.
- Troque a senha todo ano (`valid until` de 1 ano): rode `papeis.sql` de novo com a senha nova e atualize o segredo do agente.

### 4.4 Configurar (`fc_configurar`)
Exemplo com valores **fictícios**:
```sql
select dfp_integracao.fc_configurar('{
  "tenant_id": "municipio-exemplo",
  "instit": 1,
  "id_usuario": 9001,
  "coddepto": 55,
  "procdiver_permitidas": [9901],
  "valor_maximo": 50000,
  "origens_permitidas": ["CGM"],
  "cgm_criar_permitido": false,
  "lancamento_real_habilitado": false
}');
```

| Chave | Padrão | Significado |
|---|---|---|
| `tenant_id` | — (obrigatória) | Identificador do município **no DFP**. Evento de outro município é recusado |
| `instit` | — (obrigatória) | `db_config.codigo` da prefeitura |
| `id_usuario` | — (obrigatória) | Usuário técnico ativo (`db_usuarios`). O `login` é preenchido sozinho |
| `coddepto` | — | Departamento da instituição (`db_depart`) |
| `procdiver_permitidas` | `[]` | Procedências que o DFP pode usar. Vazia no modo DIVERSOS = diagnóstico com falha |
| `fiscalproc_permitidas` | `[]` | Só no modo AUTO_FISCAL_LEGADO |
| `valor_maximo` | 50.000,00 | Teto por lançamento. Acima dele: `VALOR_ACIMA_DO_LIMITE` (conferência humana) |
| `modos_permitidos` | `["DIVERSOS"]` | `DIVERSOS` e/ou `AUTO_FISCAL_LEGADO` |
| `origens_permitidas` | `["CGM"]` | `CGM`, `INSCRICAO`, `MATRICULA`. **Mantenha só `CGM`** até o parecer sobre a origem por inscrição (quesito Q-05 de `docs/integracao/PARECER-PROCURADORIA-QUESITOS.md`) |
| `cgm_criar_permitido` | `false` | Permite ao pacote criar CGM de contribuinte que não existe. Só com domicílio confirmado (nunca o local da infração) |
| `tipos_empresa_permitidos` | `[31, 32, 34, 36, 52]` | Tipos de empresa aceitos na criação de CGM |
| `limite_consultas_hora` | 500 | Limite de verificações de contribuinte por hora (evita uso do pacote como "oráculo de CPF") |
| `fuso` | `America/Sao_Paulo` | Fuso do município (datas de lançamento) |
| `lancamento_real_habilitado` | `false` | **Trava do DBA.** Enquanto `false`, só simulação — lançamento **e cancelamento** reais são recusados |
| `procedencia_divida_manual_aceita` | `false` | Ver seção 2 (versão sem `vinculoreceitaprocedencia`) |
| `historico_arrehist` | o da `procdiver` | Histórico gravado em `arrehist` |
| `gravar_db_acount` | `true` | Grava `db_acount` como o DAO da tela, para a auditoria do e-Cidade mostrar quem lançou |
| `log_retencao_dias` | 730 | Retenção da trilha `consulta_log` |
| `relogio_de_teste_permitido` | `false` | Só para a bateria de testes. **Nunca** em produção |
| `fiscal` | — | Modo AUTO_FISCAL_LEGADO: `tipofiscaliza`, rua e bairro "não informado", histórico, tipo de andamento |

Chave desconhecida é recusada. Cada chamada substitui só as chaves informadas e fica na trilha.

### 4.5 Diagnóstico até `ok = true`
```sql
select dfp_integracao.fc_diagnostico('{}') -> 'dados' -> 'ok';
select jsonb_pretty(dfp_integracao.fc_diagnostico('{}') -> 'dados' -> 'falhas');
select jsonb_pretty(dfp_integracao.fc_diagnostico('{}') -> 'dados' -> 'avisos');
```
Repita até `ok = true`. Falhas mais comuns:

| Código | Causa | O que fazer |
|---|---|---|
| `CONFIG_AUSENTE` | `fc_configurar` ainda não rodou | Seção 4.4 |
| `CONFIG_PROCDIVER` | Procedência inexistente, de outra instituição, vencida, de cobrança, fora do grupo DIVERSOS, com receita compartilhada, ou lista vazia | Ajuste a `procdiver` com a Fazenda |
| `CONFIG_PROCED_TRIBUTARIA` | Procedência da dívida tributária, ou receita sem (ou com mais de um) vínculo em `vinculoreceitaprocedencia` | Corrija a procedência ou o vínculo da receita |
| `PROCEDENCIA_DIVIDA_MANUAL` | Versão do e-Cidade sem `vinculoreceitaprocedencia` | Procedimento assinado pela Fazenda + `procedencia_divida_manual_aceita = true` |
| `USUARIO_INVALIDO`, `DEPARTAMENTO_INVALIDO` | Usuário inativo ou departamento de outra instituição | Corrija no e-Cidade e rode `fc_configurar` |
| `STANDARD_CONFORMING_STRINGS` | O banco não está com `standard_conforming_strings = off` | Ajuste no banco (é o padrão do e-Cidade) |
| `FUNCAO_AUSENTE`, `SEQUENCIA_AUSENTE`, `GATILHO_AUSENTE_OU_DESABILITADO` | Versão ou instalação do e-Cidade diferente do esperado | Reabilite os gatilhos de `caixa.arrecad`; se faltar função oficial, fale com o fornecedor |
| `PRIVILEGIO_FALTANDO` | O dono do pacote não tem um privilégio que a sua versão exige | Rode os `grant` prontos listados em `itens[].grant` |
| `DONO_SUPERUSUARIO`, `SEARCH_PATH_NAO_FIXO`, `EXECUTE_PUBLIC` | Pacote alterado à mão ou instalação interrompida | Reinstale o pacote (4.2) |
| `AGENTE_SUPERUSUARIO`, `AGENTE_COM_CREATE`, `AGENTE_COM_ACESSO_A_TABELAS`, `AGENTE_MEMBRO_DE_PAPEL` | Papel do agente com privilégio demais | Corrija o papel; rode `papeis.sql` de novo |
| `CONFIG_FISCALPROC`, `CONFIG_INFLATOR` | Só no modo AUTO_FISCAL_LEGADO | Cadastre `parfiscal` e o inflator do ano |
| `FINGERPRINT_DIVERGENTE` | Funções oficiais diferentes das aprovadas no DFP | Seção 11 |

Avisos (não impedem `ok`): `FINGERPRINTS_NAO_APROVADOS` (normal antes da homologação), `ENCODING`, `CADENDERPARAM_VAZIO`, `PARDIV_IMPHISTCDA`, `AGENTE_AUSENTE`, `CONFIG_INFLATOR_PROXIMO_ANO` (dezembro, modo AUTO), `MODULO_FISCALIZACAO_NOVO_EM_USO`.

O diagnóstico também devolve, para os seletores do DFP: as `procdiver` da instituição, os departamentos, a regra de **encargos** de cada receita autorizada (para a Fazenda confirmar), a última migração do e-Cidade e as impressões digitais (SHA-256) das funções oficiais.

### 4.6 Simulação avulsa (DBA)
Para conferir um caso sem gravar nada: `dfp-agente simular --arquivo evento.json` (o arquivo é um envelope `auto.simular` ou `auto.definitivo`; exemplos fictícios em `contratos/integracao/v2/exemplos/`).

### 4.7 Atualização do e-Cidade e desinstalação
- **Depois de cada atualização do e-Cidade:** reinstale o pacote (4.2, mesmo comando), rode o diagnóstico e siga a seção 11 (impressões digitais). Até a aprovação, o DFP **não lança**.
- **Desinstalar:** `psql -d <banco> -v ON_ERROR_STOP=1 -f desinstalar.sql`. Remove o esquema e os dois papéis. **Não toca** em nenhum débito lançado (o marcador `[DFP:<id>]` continua na observação). Antes, guarde os vínculos: `\copy dfp_integracao.vinculo to 'vinculos_dfp.csv' csv header`.

---

## 5. Cadastro do conector no DFP (administrador)

Administração → **Integrações** → aba **Conectores** → **+ Conector e-Cidade (tributário)**. Modos na tela: "Agente na rede da prefeitura" (PULL), "Manual (guia / pacote)" e "Middleware do município" (PUSH). Exige o módulo **Integração e-Cidade** no plano do município.

1. **Sistema** e-Cidade, **modo** PULL.
2. **Configuração** (sem segredo nenhum; o banco recusa chave com cara de segredo). O formulário tem os campos principais ("Simulação: nada é gravado no e-Cidade (fica ligada até a homologação)", "Lançar sozinho o auto definitivo (só depois da homologação)", instituição, departamento, procedência padrão, usuário, valor máximo, codificação, hora da reconciliação); os demais vão em **Configuração avançada (JSON) — demais parâmetros**, conferida antes de salvar (**Salvar conector**):

| Chave | Padrão | O que é |
|---|---|---|
| `dry_run` | `true` | Simulação no DFP (trava 1). Só vira `false` depois da ata |
| `homologado_em` | — | Gravado por **Registrar homologação** no cartão do conector (`dfp_admin_homologar_conector`), com a referência da ata; **Revogar homologação** volta à simulação |
| `modo_lancamento` | `DIVERSOS` | `DIVERSOS` ou `AUTO_FISCAL_LEGADO` (exige o bloco `fiscal`) |
| `instit`, `usuario_integracao.id_usuario`, `usuario_integracao.login`, `coddepto` | — | Os **mesmos** valores do `fc_configurar` (só conferência) |
| `procdiver_padrao`, `esperado` (`receita`, `tipo_debito`, `historico`, `proced_divida`) | — | Procedência padrão e o que o pacote deve encontrar nela |
| `origem_preferida` | `CGM` | `INSCRICAO_SE_TITULAR` ou `MATRICULA_SE_PROPRIETARIO` exigem `parecer_origem` (E4) |
| `cgm` | `criar_se_ausente: false`, `desempate: MANUAL`, `enviar_contatos: false` | Regras do CGM. `enviar_contatos` nunca pode ser `true` (a CDA imprime telefone) |
| `verificar_contribuinte_na_emissao` | `true` | Confere o contribuinte no e-Cidade quando o auto é emitido (não grava nada) |
| `lancamento_automatico` | `false` | Depois da homologação, a rotina lança sozinha. Desligado: a chefia aciona **Lançar no tributário** (quadro Contencioso e lançamento) |
| `janela_lancamento` | sempre | Ex.: `{"dias": [1,2,3,4,5], "inicio": "07:00", "fim": "19:00"}` (1 = segunda) |
| `reconciliacao_hora` | `02:30` | Hora local da reconciliação diária |
| `aceita_cnpj_alfanumerico` | `false` | Só `true` depois de testar na homologação |
| `fingerprints_aprovados` | — | Gravado por **Aprovar impressões digitais** |
| `entregue_max_horas` | 26 | Evento entregue ao agente sem retorno volta à fila depois desse prazo |
| `max_entregas` | 10 | Entregas sem conclusão antes de `DEAD_LETTER` |
| `sem_contato_horas` | 2 | Sem contato do agente por mais tempo → pendência `CONECTOR_SEM_CONTATO` |
| `janela_assinatura_s` | 300 | Tolerância do relógio na assinatura (60 a 600 s) |

3. **Gerar o segredo** (depois, **Trocar o segredo**): o DFP gera o segredo HMAC do conector e mostra **uma vez**, na janela "Segredo do conector — copie agora" (**Copiar**, depois **Já guardei**). O app nunca guarda o segredo. Copie direto para o agente (seção 6).
4. **Ativar** o conector (em simulação). Sem segredo, o banco não ativa. O cartão do conector mostra o que ainda falta para operar de verdade e o último teste.
5. **Testar**: pede o diagnóstico ao agente (`ecidade.diagnostico_solicitado`). Precisa do agente funcionando.
6. Aba **De-para e-Cidade** (`dfp_ecidade_mapa_infracao`; **Salvar linha**; **Desativar** pede motivo): para cada infração do catálogo (ou `*` = padrão), a `procdiver` e o que se espera dela, com vigência. Sem linha vigente, o auto fica na pendência `MAPA_AUSENTE` e nada é enviado.
7. **Parâmetros jurídicos da cobrança** (Administração → Integrações → aba **Parâmetros da cobrança**, **Salvar parâmetros**; `dfp_admin_salvar_cobranca`): ver `docs/PARAMETROS-JURIDICOS.md`, seção 9. **Sem a lei dos encargos, o lançamento real não liga.**

---

## 6. Instalação do agente (TI)

Requisitos: Linux x86-64, 512 MB de RAM, 200 MB de disco, relógio por NTP (a assinatura aceita ±300 s), saída HTTPS para o DFP e TCP 5432 até o PostgreSQL do e-Cidade.

```bash
cd agente && deno task compilar                        # gera dist/dfp-agente (em qualquer máquina com Deno 2)
sudo bash instalar.sh                                  # usuário dfp-agente, /etc/dfp-agente, /var/lib/dfp-agente, systemd
sudo nano /etc/dfp-agente/config.toml                  # URL do DFP, conector, banco do e-Cidade — SEM segredos
sudo bash instalar.sh --segredo dfp_segredo_ecidade    # cola o segredo do conector (não aparece na tela)
sudo bash instalar.sh --segredo ecidade_senha          # senha do papel dfp_agente
sudo dfp-agente verificar --config /etc/dfp-agente/config.toml
sudo systemctl start dfp-agente && journalctl -u dfp-agente -f
```
Docker, Windows e detalhes: `agente/README.md`. Modelo comentado do arquivo: `agente/config.exemplo.toml`.

- **Segredos fora do arquivo de configuração.** O agente recusa qualquer chave com cara de segredo no `config.toml`. Ordem de busca: credencial do systemd (`LoadCredential=`), variável `DFP_AGENTE_<NOME>`, arquivo 0600. Nomes: `dfp_segredo_ecidade`, `dfp_segredo_sei`, `ecidade_senha`, `sei_chave_acesso`, `diario_chave` (gerada pelo instalador; guarde uma cópia no cofre).
- **Diário local cifrado** (AES-256-GCM) em `/var/lib/dfp-agente`. Guarda o envelope só até a conclusão; metadados por 7 dias.
- **Ciclo:** a cada 15 s (sem trabalho, até 60 s; DFP fora, recuo até 5 min). Varredura de situação a cada 60 min. Diagnóstico a cada 24 h e ao iniciar.
- **Logs** em JSON por linha no journald, sem dados pessoais nem segredos.

---

## 7. As três travas de simulação

O lançamento real só acontece com as **três** travas abertas. O agente usa sempre a mais restritiva (CRITICA E3).

| # | Onde | Trava | Quem abre | Efeito enquanto fechada |
|---|---|---|---|---|
| 1 | DFP | `config.dry_run = true` **ou** sem `homologado_em` | Administrador do DFP, com a ata | Só sai `auto.simular` (chave própria). A chave do lançamento real **não é consumida** |
| 2 | Agente | `[ecidade] dry_run = true` no `config.toml` | TI do município (`systemctl reload dfp-agente`) | Lançamento real recusado com `LANCAMENTO_REAL_DESABILITADO` (não definitivo, reenviável); diagnóstico avisa `AGENTE_EM_SIMULACAO` |
| 3 | e-Cidade | `lancamento_real_habilitado = false` | DBA (`fc_configurar`) | Lançamento **e cancelamento** reais recusados com `LANCAMENTO_REAL_DESABILITADO` |

Além delas, o DFP **bloqueia o lançamento real** (`app.integracao_bloqueios_operacao`, migração 0100) enquanto houver:
- conector inativo ou pausado;
- falta da lei dos encargos em Parâmetros jurídicos (`fundamento.lei_encargos`, J2);
- nenhum diagnóstico do agente, ou o último com falhas;
- pendência `FINGERPRINT_DIVERGENTE` aberta.

**Em simulação**, a rotina simula sozinha os autos constituídos (dentro da janela), e a chefia pode simular pelo **Lançar no tributário** (quadro Contencioso e lançamento). O resultado aparece no painel como `ecidade.lancamento_simulado`, com o numpre **previsto** (não reservado). A cobrança do auto **não muda**.

**Ordem para sair da simulação** (depois da ata): DBA liga `lancamento_real_habilitado` → TI põe `dry_run = false` no agente e recarrega → administrador registra a homologação e põe `dry_run = false` no conector do DFP.

---

## 8. Homologação

Roteiro completo, critérios de aceite e modelo de ata: **`docs/integracao/HOMOLOGACAO-ECIDADE.md`**. Em resumo: cópia de produção → pacote, papéis e diagnóstico → conector em simulação → 10 autos simulados com perfis variados → lançamento real e comparação com a tela oficial → pagamento, dívida ativa com CDA conferida pela Procuradoria, parcelamento e cancelamento → testes de queda → ata (Fazenda + Procuradoria + TI) → produção com lançamento acionado pela chefia por duas semanas.

O aceite do pacote é a homologação numa **cópia de produção do município** (CRITICA E10): a bateria automatizada usou o dump oficial de 2022 e uma variante com 15 das cerca de 730 migrações posteriores.

---

## 9. Operação diária

### 9.1 O que roda sozinho

| Quando | Quem | O que faz |
|---|---|---|
| A cada 15 min | Rotina do DFP (`dfp_srv_integracao_rotina`, pg_cron ou crontab) | Constitui os autos definitivos; envia o lançamento (com `lancamento_automatico`) ou a simulação, dentro da janela; devolve à fila reservas presas; trata `ENTREGUE` vencido; abre pendências (`DEAD_LETTER`, agente sem contato); expurga payloads antigos (LGPD) |
| Diariamente, depois de `reconciliacao_hora` | Rotina do DFP | Pede a reconciliação (lotes de 500 vínculos) |
| A cada 15 s | Agente | Busca eventos, executa, devolve retornos |
| A cada 60 min | Agente | Varredura de situação (pago, parcelado, dívida ativa, CDA, execução, cancelado) — só o que mudou |
| A cada 24 h | Agente | Diagnóstico (funções oficiais, configuração, relógio, contadores) |

### 9.2 Quando o auto é lançado
1. O auto fica **definitivo** (revelia, sem recurso ou decisão final, sempre com ciência) e passa da **carência de protocolo** (10 dias úteis por padrão, J1).
2. A rotina grava a **constituição definitiva** uma vez (data, fundamento, valor definitivo, vencimento). Se faltar algo, abre pendência (`VALOR_A_CONFIRMAR`, `DADOS_INCOMPLETOS`, `AUTO_NAO_CONSTITUIVEL`).
3. Com `lancamento_automatico = true` e dentro da janela, o evento `auto.definitivo` entra na fila e a cobrança vai a **ENVIADO**. Sem o automático, a chefia aciona **Lançar no tributário** (quadro Contencioso e lançamento).
4. O agente lança e devolve o numpre: a cobrança vai a **LANÇADO**. Se o SEI estiver integrado, o processo recebe o andamento.

### 9.3 Rotina sugerida
- **Todo dia (chefia):** Pós-Campo → **Integrações (e-Cidade e SEI)** — pendências abertas, eventos `DEAD_LETTER`/`REJEITADO`, último contato do agente.
- **Toda semana (TI):** `journalctl -u dfp-agente --since "7 days ago" | grep '"nivel":"erro"'`; espaço em disco do diário; validade da senha do `dfp_agente`.
- **Todo mês (Fazenda + TI):** conferir uma amostra de débitos lançados na Consulta Geral Financeira; revisar divergências da reconciliação.
- **Dezembro (modo AUTO):** inflator do ano seguinte.

### 9.4 Situações da cobrança

```
AGUARDANDO → ENVIADO → LANÇADO → { PAGO | PARCELADO | COBRANÇA ADMINISTRATIVA | DÍVIDA ATIVA | EXTINTO }
COBRANÇA ADMINISTRATIVA → { DÍVIDA ATIVA | PARCELADO | PAGO | EXTINTO }
DÍVIDA ATIVA → { PROTESTADO | EXECUÇÃO FISCAL | PARCELADO | PAGO | EXTINTO }
PARCELADO → { PAGO | volta à situação anterior se o parcelamento for anulado | EXTINTO }
qualquer situação ativa ↔ SUSPENSO JUDICIAL;  PAGO e EXTINTO são finais
```
- Com o e-Cidade integrado (PULL ou PUSH), **a situação vem do e-Cidade**. À mão, a chefia só registra PROTESTADO e SUSPENSO JUDICIAL (atos da Procuradoria). Informar "LANÇADO com numpre" à mão vira um **pedido de vínculo**: o agente confere o débito (marcador do auto e procedência) antes de aceitar.
- DÍVIDA ATIVA exige número e data da inscrição (B-09). EXECUÇÃO FISCAL e PROTESTO exigem a CDA (B-11).
- O valor atualizado vem do e-Cidade (`fc_calcula`). Se o cálculo devolver erro, o DFP não mostra valor (`CALCULO_INDISPONIVEL`), em vez de mostrar R$ 0,00.
- Retenção LGPD: os dados pessoais do auto ficam guardados enquanto houver cobrança; depois de PAGO ou EXTINTO, mais 5 anos (L-09).

---

## 10. Pendências e o que fazer

As pendências aparecem no painel — Pós-Campo → **Integrações (e-Cidade e SEI)** para a chefia, Administração → Integrações → aba **Painel** para o administrador — e no quadro **Integrações** do detalhe do documento. No painel, as abas são **Pendências**, **Envios com problema** (botões **Reenviar**, **Regerar e reenviar**, **Descartar**; só o administrador), **Retornos** (**Reaplicar o retorno**) e **SEI a fazer**. Chefia e administração resolvem (`dfp_admin_resolver_pendencia`). **Descartar** pede motivo (10+ caracteres); **Marcar como resolvida** pede descrição (15+). **Reenviar** remonta os dados atuais quando preciso; se ainda não der, a pendência continua aberta com o motivo.

| Pendência | O que significa | O que fazer |
|---|---|---|
| `MAPA_AUSENTE` | A infração não tem de-para vigente | Cadastre o de-para e use Reenviar |
| `DADOS_INCOMPLETOS` | Falta CPF/CNPJ válido, nome, domicílio com código IBGE, valor ou vencimento | Confirme o sujeito passivo (**Confirmar autuado e domicílio**) e reenvie |
| `VALOR_A_CONFIRMAR` | O valor foi extraído do texto do auto | Confira valor e memória de cálculo (**Confirmar o valor**) |
| `AUTO_NAO_CONSTITUIVEL` | Auto definitivo, mas impedido: assinatura não validada, óbito, suspensão judicial, decisão parcial sem valor | Resolva a causa; a rotina reavalia |
| `DOMICILIO_NAO_CONFIRMADO` | O endereço do auto é o local da infração; não serve para criar CGM (J3) | A chefia confirma o domicílio (cadastro mobiliário, BrasilAPI, declarado) |
| `CGM_NAO_ENCONTRADO` | Contribuinte sem CGM e criação automática desligada | Peça o cadastro à Fazenda ou informe o número do CGM |
| `CGM_AMBIGUO` | Mais de um CGM para o mesmo CPF/CNPJ | Confirme com a Fazenda e informe o CGM (**Informar o CGM**) |
| `CGM_DIVERGENTE`, `CGM_INCOMPLETO` | CGM informado não é do autuado / está incompleto | Corrija no e-Cidade ou informe outro CGM |
| `CNPJ_ALFANUMERICO` | O e-Cidade não aceita CNPJ com letras | Lance pela tela do e-Cidade e registre a cobrança, ou aguarde suporte do fornecedor |
| `CONFIG_DIVERGENTE` | Instituição, usuário, departamento ou município diferente do que o DBA gravou | Alinhe o conector com o `fc_configurar` e reenvie |
| `PROCDIVER_NAO_AUTORIZADA`, `MAPA_INCOMPATIVEL` | Procedência fora da lista do DBA, tributária, de cobrança, vencida ou com receita compartilhada | Corrija o de-para com a Fazenda (ou peça inclusão ao DBA) |
| `VALOR_ACIMA_DO_LIMITE` | Valor acima do teto do DBA | Confirme com a Fazenda; lance à mão se for o caso |
| `LANCAMENTO_REJEITADO` | O e-Cidade recusou (código e mensagem no detalhe, ex.: `GERAARRECAD_<n>`, `POS_VERIFICACAO_FALHOU`, `CARACTERE_INVALIDO`) | Corrija a causa e reenvie |
| `DUPLICIDADE_SUSPEITA` | Já existe débito com o marcador do auto, sem vínculo (lançado à mão?) | Confira com a Fazenda. **Não lance de novo sem certeza**; use o vínculo manual se for o mesmo débito |
| `CONFIG_INVALIDA` | Diagnóstico com falha, `LANCAMENTO_REAL_DESABILITADO`, `CONFIG_AUSENTE`, privilégio faltando | Veja as falhas do diagnóstico e use Testar de novo |
| `FINGERPRINT_DIVERGENTE` | O e-Cidade foi atualizado; lançamentos suspensos | Seção 11 |
| `CANCELAMENTO_BLOQUEADO` | Auto anulado depois do pagamento | Restituição é rito próprio da Fazenda |
| `REQUER_ATO_PROCURADORIA` | Débito parcelado, inscrito, protestado ou ajuizado | Encaminhe o ofício (texto pronto na pendência) à Procuradoria |
| `CANCELAMENTO_REQUER_BAIXA_BOLETO` | Há recibo, boleto registrado ou PIX do débito | A Fazenda baixa no banco; depois reenvie o cancelamento |
| `CANCELAR_NO_TRIBUTARIO` | Auto enviado pelo conector da 2.13.1 (sem retorno) foi anulado | Cancele no tributário e registre a situação no auto |
| `TITULAR_ALTERADO` | O débito passou a outro titular no e-Cidade (troca de titular da inscrição) | Não inscreva contra o novo titular; trate com a Procuradoria |
| `PROCEDENCIA_DIVIDA_INCOMPATIVEL` | A multa foi inscrita em procedência tributária | Avise a Procuradoria (a CDA sairia errada) |
| `PROCEDENCIA_DIVIDA_MANUAL` | Versão sem vínculo receita × procedência | Siga o procedimento da Fazenda na inscrição |
| `CALCULO_INDISPONIVEL` | O cálculo do valor atualizado deu erro no e-Cidade | Informativo; some no próximo cálculo válido |
| `DIVERGENCIA_RECONCILIACAO` | DFP e e-Cidade discordam (seção 12) | Confira e registre a correção |
| `DEAD_LETTER` | Evento entregue muitas vezes sem conclusão | Verifique o agente; Reenviar ou Descartar |
| `CONECTOR_SEM_CONTATO` | Agente sem contato há mais de 2 h | `systemctl status dfp-agente`; fecha sozinha no próximo contato |
| `RELOGIO_DESSINCRONIZADO` | Relógio do servidor do agente com desvio acima de 120 s | Acerte o NTP |
| `CONECTOR_PAUSADO` | Acesso negado no destino (401/403) | Corrija a credencial e use Retomar |
| `RETORNO_REJEITADO` | O DFP recebeu o retorno mas não aplicou | Corrija a causa e use Reenviar (reaplica o retorno guardado) |

Dois códigos não têm pendência própria. `ECIDADE_INDISPONIVEL` (o agente não falou com o banco do e-Cidade durante 24 h de novas tentativas) volta como rejeição **não definitiva** e aparece na pendência genérica `LANCAMENTO_REJEITADO`: corrija rede, senha, `pg_hba` ou o limite de 3 conexões e use Reenviar. `LIMITE_CONSULTAS` nem chega ao DFP: o agente tenta de novo em 15 min.

---

## 11. Atualização do e-Cidade: impressões digitais

O diagnóstico calcula o SHA-256 do código de cada função oficial usada (`fc_geraarrecad`, `fc_statusdebitos`, `fc_calcula` e outras). Se o código mudar:
1. o agente para de lançar e cancelar (adia 1 h) e manda o diagnóstico;
2. o DFP abre `FINGERPRINT_DIVERGENTE` e bloqueia o lançamento real;
3. o DBA reinstala o pacote e roda a bateria de homologação na versão nova (`agente/testes/ecidade/rodar.sh`, numa cópia) ou o roteiro de homologação reduzido (lançar, cancelar, ler situação em simulação e um real de teste);
4. o administrador do DFP aprova as novas impressões digitais (**Aprovar impressões digitais**, com a descrição da bateria executada, 15+ caracteres). A pendência fecha.

---

## 12. Reconciliação

Todo dia, depois de `reconciliacao_hora`, o DFP manda ao agente a lista dos vínculos ativos (lotes de 500). O pacote compara com o e-Cidade e devolve:

| Divergência | Significado | O que fazer |
|---|---|---|
| `SO_NO_DFP` | O DFP tem vínculo, mas o débito não existe no e-Cidade | Confira se foi excluído na tela do e-Cidade; registre o ocorrido |
| `SO_NO_ECIDADE` | Há débito com o marcador `[DFP:<id>]` sem vínculo (lançado à mão em duplicidade?) | Confira com a Fazenda; cancele o duplicado no e-Cidade ou use o vínculo manual |
| `SITUACAO_DIFERENTE` | As situações não batem | Use **Atualizar a situação no e-Cidade**; se persistir, abra chamado |
| `VALOR_DIFERENTE` | O valor lançado difere do vínculo | Confira na Consulta Geral Financeira |

Cada divergência vira a pendência `DIVERGENCIA_RECONCILIACAO`; o resumo fica em `dfp_integracao_reconciliacoes`. A varredura horária do agente já traz as mudanças de situação; a reconciliação é a rede de segurança.

---

## 13. Cancelamento, redução e retificação

O DFP decide o que pedir ao e-Cidade conforme a situação da cobrança (`app.cobranca_cancelar`, migração 0200):

| Situação quando o auto é anulado ou reduzido | O que acontece |
|---|---|
| Antes da constituição, ou constituído sem envio | Nada vai ao e-Cidade; o que estava na fila é descartado; a cobrança fica EXTINTA (anulação administrativa) |
| Lançamento já entregue ao agente | O DFP espera o retorno e pede o cancelamento em seguida |
| LANÇADO, sem pagamento | `auto.cancelamento_solicitado`: o pacote cancela com a trilha oficial (`cancdebitos`, `cancdebitosreg`, `cancdebitosproc`, `arrecant`, `arrehist`), **tipo 1 (Normal)**, descrição curta (até 50 caracteres) e **não apaga** o registro de diversos |
| LANÇADO com recibo, boleto registrado ou PIX | Recusa `CANCELAMENTO_REQUER_BAIXA_BOLETO` |
| PAGO | Recusa (`CANCELAMENTO_BLOQUEADO`): restituição é rito próprio |
| Parcelado, cobrança administrativa, dívida ativa, protesto, execução, suspensão | Pendência `REQUER_ATO_PROCURADORIA` com o texto do ofício: anular inscrição ou CDA é ato do órgão competente |
| Redução de valor depois do lançamento | Cancelamento + **novo lançamento** com a nova versão da constituição (novo numpre) |
| Auto da 2.13.1 enviado por conector `TRIBUTARIO` | Pendência `CANCELAR_NO_TRIBUTARIO` (cancelamento manual lá) |

O cancelamento real também depende da trava do DBA (`lancamento_real_habilitado`). Repetir um cancelamento já feito devolve `ja_existia`.

---

## 14. Segurança

| Tema | Como é feito |
|---|---|
| Autenticação do agente | Cabeçalhos `X-DFP-Conector`, `X-DFP-Nonce`, `X-DFP-Assinatura: t=<unix>,v1=<HMAC-SHA256>` sobre `"<t>.<nonce>.<MÉTODO> <caminho>.<corpo>"`. A assinatura de uma rota não vale em outra |
| Segredo | Um por conector, gerado no DFP (32 bytes aleatórios), mostrado **uma vez**, guardado sem acesso pelo app |
| Rotação | **Trocar o segredo** (cartão do conector) gera o novo; o anterior vale **24 h**. Grave no agente (`instalar.sh --segredo …`) e `systemctl reload dfp-agente` |
| Janela | ±300 s (configurável de 60 a 600). Fora dela: `401 FORA_DA_JANELA` com a hora do servidor; o desvio fica registrado e, acima de 120 s, abre `RELOGIO_DESSINCRONIZADO` |
| Nonce | Único por conector, guardado por pelo menos 10 min, gravado **só depois** de conferir o HMAC. Repetição: `401 NONCE_REPETIDO` |
| Resposta assinada | Toda resposta do DFP vem assinada. O agente descarta resposta sem assinatura válida (proxy que abre o TLS não injeta nem altera eventos). Só uma recusa **assinada** encerra o reenvio de um retorno |
| Município | Vem sempre do conector autenticado; `tenant_id` no corpo é ignorado. Documento de outro município → 403 |
| TLS até o e-Cidade | `sslmode = "verify-full"` (padrão) e `hostssl … scram-sha-256` no `pg_hba.conf`, restrito ao IP do agente |
| Proxy da prefeitura | `HTTPS_PROXY` na unidade; CA própria por `DENO_TLS_CA_STORE=system` ou `DENO_CERT` |
| PDF | O conector do e-Cidade **nunca** recebe PDF (`integracao-pdf` só atende o SEI) |
| Logs e diário | Logs sem dados pessoais (lista fechada de campos, máscara de CPF/CNPJ). Diário cifrado, envelope apagado na conclusão |
| Fila (LGPD) | Payload de evento concluído é expurgado depois de `cobranca.lgpd.outbox_retencao_dias` (padrão 30); fica o SHA-256 |

**Middleware PUSH (se houver):** o DFP assina `HMAC(segredo, "<t>.<corpo>")` em `X-DFP-Assinatura`. Em PHP: `hash_equals(hash_hmac('sha256', "$t.$corpo", $segredo), $v1)` e `abs(time() - $t) <= 300`; recuse `X-DFP-Evento-Id` repetido.

---

## 15. Solução de problemas

| Sintoma (log do agente ou DFP) | Causa provável | O que fazer |
|---|---|---|
| `ASSINATURA_INVALIDA` | Segredo errado ou rotação vencida | Grave o segredo atual e `systemctl reload dfp-agente` |
| `FORA_DA_JANELA`, `RELOGIO_DESSINCRONIZADO` | Relógio do servidor do agente | `timedatectl set-ntp true` |
| `RESPOSTA_NAO_ASSINADA` | Proxy ou página de erro no caminho | Verifique o proxy. Os retornos ficam guardados no diário |
| `ECIDADE_INACESSIVEL`, SQLSTATE `53300` | Rede, `pg_hba`, senha, limite de 3 conexões | `dfp-agente verificar`; feche conexões penduradas do `dfp_agente` |
| `PACOTE_AUSENTE`, `PACOTE_INCOMPATIVEL` | Pacote não instalado ou de outra versão maior | Reinstale `dfp_integracao_ecidade.sql` |
| `LANCAMENTO_REAL_DESABILITADO` | Trava 2 ou 3 fechada | Depois da ata: `dry_run = false` no agente / `lancamento_real_habilitado` no e-Cidade |
| `FINGERPRINT_DIVERGENTE` | e-Cidade atualizado | Seção 11 |
| `CONECTOR_SEM_CONTATO` | Agente parado há mais de 2 h | `systemctl status dfp-agente` |
| `CONFIG_DIVERGENTE` | DFP e DBA com instituição/usuário/departamento/município diferentes | Alinhe o conector com o `fc_configurar` |
| "Só auto definitivo tem cobrança" | O auto ainda não é definitivo | Veja a situação processual no detalhe do auto |
| "O lançamento aguarda a carência de protocolo até dd/mm/aaaa" | J1: defesa postada no prazo ainda pode chegar | Aguarde a data |
| "Informe a lei dos encargos…" | J2 sem resposta | Cadastre `fundamento.lei_encargos` depois do parecer |
| "Com o e-Cidade integrado, a situação vem do e-Cidade" | Registro manual de situação com conector PULL/PUSH | Use **Atualizar a situação no e-Cidade**; à mão só protesto e suspensão judicial |
| Evento `DEAD_LETTER` | 10 entregas sem conclusão | Verifique o agente; Reenviar ou Descartar no painel |

Comandos úteis do agente: `dfp-agente verificar` (configuração, segredos, DFP, e-Cidade, SEI), `dfp-agente diario` (contagens, sem dados), `journalctl -u dfp-agente -f`.

---

## 16. Limites conhecidos e riscos abertos

1. **Aceite real só na cópia de produção do município.** A variante 2024 dos testes tem 15 das cerca de 730 migrações posteriores ao dump de 2022.
2. **PROTESTADO** não é detectado automaticamente (fase 2); o módulo Fiscalização novo também fica para depois.
3. **Binário, Docker e systemd do agente** não foram exercitados em ambiente real nesta versão; TLS `verify-full` até o PostgreSQL não foi testado (cluster de teste só por socket).
4. **Conectores da 2.13.1** (`TRIBUTARIO`, `CADASTRO_BIC_REGIN`) continuam reconhecidos, mas não são migrados para o e-Cidade: a cobrança fica em ENVIADO até o registro manual. Cadastre o conector e-Cidade.
5. **Petição no SEI segura a revelia** enquanto a verificação estiver pendente (J1). Com o agente do SEI parado, a constituição espera.
6. **Concorrência real** (dois agentes do mesmo conector) apoiada em travas do banco, sem teste com duas sessões reais. Rode **um** agente por conector.
7. **Pareceres pendentes:** encargos (J2), postagem × recebimento (J1), origem por inscrição (E4), prescrição intercorrente (A8). Ver `docs/integracao/PARECER-PROCURADORIA-QUESITOS.md`.

---

## 17. Onde está cada coisa

| Caminho | Conteúdo |
|---|---|
| `agente/sql/dfp_integracao_ecidade.sql`, `papeis.sql`, `desinstalar.sql` | Pacote do DBA |
| `agente/` | Agente (`src/`, `instalar.sh`, `dfp-agente.service`, `Dockerfile`, `config.exemplo.toml`) |
| `agente/testes/ecidade/rodar.sh` | Bateria do pacote em cópias descartáveis (nunca toca o banco original) |
| `supabase/migrations/20261213000100_integracao_base.sql` | Conectores v2, fila, pendências, catálogos |
| `supabase/migrations/20261213000200_integracao_cobranca.sql` | Situação processual, constituição, cobrança, de-para, parâmetros jurídicos |
| `supabase/functions/integracao-fila`, `integracao-retorno` | Rotas do agente |
| `contratos/integracao/v2/` | Esquemas JSON e exemplos fictícios |
