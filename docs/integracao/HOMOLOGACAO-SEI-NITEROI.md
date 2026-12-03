# Roteiro de homologação — integração DFP Campo × SEI LESTE (Niterói, órgão NIT)

Versão 2.14.0. Base: síntese de arquitetura §7 e §6.12, revisão cética S1-S4 (testes H2 e H3) e `docs/INTEGRACAO-SEI.md`.

**Objetivo.** Liberar a escrita automática no SEI (modo PULL ou DIRETO) com segurança: o WSDL da instância confere com o contrato do DFP, os documentos entram com o nível de acesso certo, nada vai para unidade de outro órgão e o que aparece ao público não expõe dados pessoais. **O modo MANUAL não depende desta homologação** e pode começar no dia 1 (Fase 1).

**Participantes.** Administração do DFP, TI do município, chefia da fiscalização, um fiscal piloto, ponto focal da Prefeitura junto à SETD/PRODERJ e, para a Fase 4, Controladoria/Procuradoria.

**Pré-requisito externo.** Resposta ao ofício `docs/integracao/OFICIO-PRODERJ.md`: endereços (inclusive de homologação ou treinamento, se houver), versão do SEI, serviço e chave do município, política de rede, tipos de processo, séries, unidades e hipóteses legais.

**Regras.** Testes de escrita só em **processos de teste** combinados com a SETD/PRODERJ (de preferência no ambiente de homologação da instância). Nada de dado real de contribuinte em processo de teste. Anote data, responsável, resultado e evidência (print do SEI, número do processo, evento do DFP). Os nomes de telas e botões citados são os da versão 2.14.0 do app (`app/integracoes.js` e `app/index.html`).

---

## Fase 1 — Modo MANUAL (pode começar já)

| # | Passo | Critério de aceite |
|---|---|---|
| HS-1.1 | Conector SEI no modo MANUAL com `numeracao.preset = "SEI_LESTE"` e `orgao.sigla = "NIT"` | Conector ativo |
| HS-1.2 | Validar números: `NIT-050133/000334/2026` (válido), `SEI-150018/000096/2026` (recusado para Niterói), `9900007873/2026` (aceito como legado e-CIGA, sem receber documentos) | Os três resultados conforme o esperado |
| HS-1.3 | Fiscal piloto assina um documento de teste com gov.br ou ICP-Brasil | O documento aparece em Pós-Campo → **Integrações (e-Cidade e SEI)**, aba **SEI a fazer**, como **Protocolar no SEI (modo manual)** |
| HS-1.4 | No detalhe do documento, quadro do SEI, tocar em **Pacote para protocolar no SEI** | Especificação sem CPF nem nome de pessoa física; nível de acesso indicado; passos numerados |
| HS-1.5 | Protocolar no SEI (processo de teste) e tocar em **Já protocolei: informar** (ou **Informar o processo** no quadro do SEI) | Número validado; documento sai da lista |
| HS-1.6 | Registrar ciência e uma defesa no DFP | Itens de andamento manual no checklist; "marcar como feito" registra quem e quando |

## Fase 2 — Contrato do WSDL (H3) e descoberta

| # | Passo | Critério de aceite |
|---|---|---|
| HS-2.1 | Na rede que alcança o SEI (ou com o arquivo do WSDL entregue pela PRODERJ): `deno run --allow-read --allow-net ferramentas/sei-simulador/conferir_wsdl.ts "<URL do WSDL da instância>"` | Código de saída 0, `contrato_ok: true`; anote `wsdl_sha256` e `versao_sei`. Saída 1 = divergência: **pare** e envie o relatório ao suporte do DFP |
| HS-2.2 | Conector no modo de destino: **PULL** (agente na rede da prefeitura) ou **DIRETO** (só se a instância aceitar chamadas da Internet com chave e houver autorização expressa). Gravar a chave (DIRETO) ou `sei_chave_acesso` no agente (PULL) | `dfp-agente verificar` (PULL) sem erro na seção SEI |
| HS-2.3 | Administração → **Integrações** → aba **Conectores** → cartão do conector SEI → **Testar e descobrir** | `contrato_wsdl_sha256` gravado e igual ao de HS-2.1; `contrato_verificado_em` preenchido |
| HS-2.4 | Conferir a lista de **unidades** | Só unidades do órgão **NIT** podem ser escolhidas; nenhuma de outro município |
| HS-2.5 | Conferir tipos de processo, séries, hipóteses legais, extensões permitidas e usuários | Listas coerentes com o ofício da PRODERJ |

## Fase 3 — Configuração

| # | Passo | Critério de aceite |
|---|---|---|
| HS-3.1 | `unidade_geradora` (Fiscalização de Posturas) e `unidades_destino` (julgamento 1ª instância, recurso, dívida ativa/PGM) | Todas do órgão NIT; nenhum bloqueio "não pertence ao órgão" |
| HS-3.2 | `tipos_procedimento` e `series` para Auto, Intimação, Notificação, Termo de Orientação, Comprovante de ciência, Defesa, Recurso, Decisão | Nenhum documento "aguardando" por falta de série ou tipo |
| HS-3.3 | `hipoteses.PF` = "Informação Pessoal (art. 31 da Lei 12.527/2011)" da instância | Configurado |
| HS-3.4 | Decisão de acesso de **pessoa jurídica** (quesito Q-08): `hipoteses.PJ` **ou** `nivel_acesso: "0"` | Configurado conforme o parecer. Sem isso, nenhuma escrita sai |
| HS-3.5 | `granularidade_processo` (padrão `processo_da_demanda_ou_novo`) e `estrategia_assinatura` (padrão `externo_assinado_dfp`) | Definidos com a chefia |
| HS-3.6 | Sigla SEI de cada fiscal e da chefia (Administração → **Equipe**, coluna **Sigla SEI**) | Siglas conferidas com a lista de usuários da descoberta |
| HS-3.7 | `enviar_desde` = data de início da produção | Documentos antigos não serão enviados sozinhos |

## Fase 4 — Pesquisa Pública e minimização (H2)

| # | Passo | Critério de aceite |
|---|---|---|
| HS-4.1 | Com a escrita liberada **só em homologação**, enviar um auto de teste de **pessoa física** | Processo e documento **restritos** com "Informação Pessoal" |
| HS-4.2 | Enviar um auto de teste de **pessoa jurídica** | Acesso conforme Q-08 (público ou hipótese própria); nunca "Informação Pessoal" |
| HS-4.3 | Consultar os dois processos na **Pesquisa Pública** da instância, sem login | Não aparecem CPF nem nome de pessoa física em Especificação, Interessados ou Observação. Anote exatamente o que aparece (a Controladoria confere) |
| HS-4.4 | Conferir o documento externo | Nato-digital (sem tipo de conferência), bloqueado, arquivo igual ao PDF assinado do DFP (mesmo SHA-256) |

## Fase 5 — Fluxos de escrita

| # | Passo no DFP | Resultado esperado no SEI |
|---|---|---|
| HS-5.1 | Auto assinado (gov.br/ICP) sem processo conhecido | Processo aberto na unidade geradora com o documento; número `NIT-…` devolvido ao DFP |
| HS-5.2 | Intimação de uma demanda com número SEI válido | Documento **anexado** ao processo da demanda (granularidade padrão) |
| HS-5.3 | Ciência registrada | Andamento com a data e o prazo; Comprovante de Ciência incluído (restrito) |
| HS-5.4 | Defesa protocolada | Andamento e envio à unidade de julgamento (processo mantido aberto na geradora) |
| HS-5.5 | Decisão e ciência da decisão | Andamentos |
| HS-5.6 | Cobrança LANÇADO / PAGO (com o e-Cidade integrado, se houver) | Andamentos; conclusão do processo em PAGO ou EXTINTO |
| HS-5.7 | PDF acima de 4 MB | Incluído em partes, sem erro |
| HS-5.8 | Número informado à mão (PULL/DIRETO) | Processo conferido no SEI; inexistente → `SEI_PROCESSO_INEXISTENTE` |
| HS-5.9 | Fiscal tenta confirmar inclusão no envio automático | Recusado: "é da chefia" |

## Fase 6 — Leitura, petição e feriados

| # | Passo | Critério de aceite |
|---|---|---|
| HS-6.1 | Distribuição → **Nova Demanda** → **Mais formas** → **Buscar no SEI** com o número de um processo de teste | Resposta em até 60 s; sem CPF e sem interessado pessoa física |
| HS-6.2 | Se a instância tiver peticionamento: usuário externo de teste inclui documento no processo de um auto perto do fim do prazo | `VERIFICAR_PETICAO`; o auto não é constituído por revelia até a chefia conferir |
| HS-6.3 | Administração → **Integrações** → aba **SEI: descoberta e feriados** → marcar os feriados → **Importar os feriados marcados** | Feriados futuros do órgão no calendário de prazos; auditoria registrada |
| HS-6.4 | Parar o agente (PULL) por 2 h | `CONECTOR_SEM_CONTATO`; documentos esperam; nada duplica ao religar |

## Fase 7 — Só se a estratégia for `gerado_bloco_sei`

Use apenas se o regulamento exigir assinatura no SEI (quesito Q-10).

| # | Passo | Critério de aceite |
|---|---|---|
| HS-7.1 | Documento gerado no SEI pelo DFP | Acentos corretos no editor (`conteudo_charset` UTF-8 ou ISO-8859-1) |
| HS-7.2 | Fiscal assina no bloco com a própria sigla | Documento ASSINADO no DFP; validador mostra assinatura SEI |
| HS-7.3 | Outra pessoa assina | `SEI_ASSINATURA_DIVERGENTE`; autoria não reconhecida |
| HS-7.4 | Documento autenticado (não assinado) | Registrado como autenticado, sem autoria |

## Fase 8 — Ata e produção

1. Lavrar a ata (modelo abaixo).
2. Registrar a homologação no conector (botão **Registrar homologação** no cartão do conector; `dfp_admin_homologar_conector` com referência e data). A homologação exige o contrato do WSDL verificado.
3. Conferir `bloqueios_escrita` vazio e acompanhar as primeiras duas semanas pelo painel e pela lista do que falta fazer no SEI.
4. Se o WSDL da instância mudar (`SEI_CONTRATO_DIVERGENTE`), a homologação é revogada sozinha: repita as Fases 2 e 5 (resumidas) e lavre nova ata.

---

## Critérios gerais de aceite

- [ ] Contrato do WSDL da instância conferido (HS-2.1 e HS-2.3, mesma impressão digital).
- [ ] Nenhuma unidade de outro órgão configurável (HS-2.4).
- [ ] Decisão de acesso de PJ registrada (Q-08) e Pesquisa Pública sem dado pessoal de pessoa física (HS-4.3).
- [ ] Documento externo idêntico ao PDF assinado do DFP (HS-4.4).
- [ ] Fluxos HS-5.1 a HS-5.6 conferidos no SEI.
- [ ] Regulamento de assinatura do SEI-Niterói obtido (Decreto 589/2025 e atos do grupo de trabalho) e quesitos Q-09/Q-10 respondidos, se houver assinatura no SEI.

## Modelo de ata

```
ATA DE HOMOLOGAÇÃO Nº ___/____ — INTEGRAÇÃO DFP CAMPO × SEI LESTE (órgão NIT)

Data: __/__/____
Participantes (nome, cargo, órgão): ______________________

Instância: SEI LESTE — endereço do serviço: ______________________  versão do SEI: ______
Ambiente dos testes: ( ) homologação/treinamento da instância  ( ) produção, processos de teste nº ______
Modo do conector: ( ) PULL  ( ) DIRETO      Serviço no SEI: ______ (sigla do sistema: DFP)
Impressão digital do WSDL (wsdl_sha256): ________________________________
Acesso de pessoa jurídica (Q-08): ( ) público  ( ) hipótese: ______    Parecer nº ______
Estratégia de assinatura: ( ) PDF assinado no DFP  ( ) documento gerado e assinado no SEI
Granularidade do processo: ______________   Enviar documentos a partir de: __/__/____

Resultados: Fase 2 ____  Fase 3 ____  Fase 4 (Pesquisa Pública) ____  Fase 5 ____  Fase 6 ____  Fase 7 ____
O que aparece na Pesquisa Pública (descrever): ______________________

Pendências aceitas (prazo e responsável): ______________________

Decisão: ( ) Homologado  ( ) Não homologado — repetir: ______________________

Assinaturas: ______________  ______________  ______________  ______________
```
