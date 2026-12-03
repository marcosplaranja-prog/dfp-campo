# Integração com o SEI (SEI LESTE) — guia para a administração, a TI e a chefia

Versão do DFP Campo: **2.14.0**.

**SEI LESTE** é o SEI do programa estadual RJ Digital Municípios / SEI Municípios RJ para os municípios do Leste Fluminense e Niterói. É uma **instância regional compartilhada**, mantida pelo Estado (SETD/PRODERJ). Cada prefeitura é um **órgão** com sigla própria. Niterói é o órgão `NIT`, com processos no formato `NIT-050133/000334/2026`.

**O que já se sabe e o que falta:** a numeração e a sigla do órgão estão confirmadas. O endereço, a versão do SEI, o WSDL da instância e a política de rede **ainda não** (pedido em `docs/integracao/OFICIO-PRODERJ.md`). Por isso:
- o **modo MANUAL funciona no dia 1**: o DFP prepara o pacote, a pessoa protocola no SEI e informa o número de volta;
- os modos **PULL** (agente) e **DIRETO** (função na nuvem) só gravam no SEI depois do teste de contrato com o WSDL **da instância**, das decisões de acesso e da homologação (`docs/integracao/HOMOLOGACAO-SEI-NITEROI.md`).

Nada da instância fica no código: endereço, versão, sigla e IDs de unidades, séries e hipóteses vêm da configuração do conector e do botão **Testar e descobrir** (no cartão do conector SEI; o resultado aparece na aba **SEI: descoberta e feriados**).

> Telas do app 2.14.0: **Administração → Integrações** (só o administrador; abas **Painel**, **Conectores**, **SEI: descoberta e feriados**), **Pós-Campo → Integrações (e-Cidade e SEI)** (painel da chefia, com a aba **SEI a fazer**), o quadro do SEI no detalhe de cada documento (aba **Documentos** → **Consultar** → **Detalhes**) e, na **Nova Demanda**, o importador (**Colar e preencher**, **Mais formas** → **Buscar no SEI**).

---

## 1. Numeração e presets

O DFP valida o número do processo pelo **preset** da instância (`dfp_sei_presets`, migração 0300):

| Preset | Formato | Exemplo | Observação |
|---|---|---|---|
| `SEI_LESTE` | `<SIGLA>-000000/000000/AAAA` com a sigla do órgão do município | `NIT-050133/000334/2026` | Padrão de Niterói. Exige `orgao.sigla` |
| `SEI_MUNICIPIOS_RJ` | igual ao SEI LESTE | `RSD-020115/001134/2026` | Outras regiões do programa |
| `SEI_RJ_ESTADUAL` | `SEI-000000/000000/AAAA` | `SEI-150018/000096/2026` | Órgãos do Estado |
| `NUP` | `00000.000000/0000-00` | — | Federal |
| `SAO_GONCALO`, `ITABORAI` | formatos próprios | — | Deduzidos de um exemplo publicado: confirme na homologação |
| `E_CIGA_NITEROI` (legado) | `0000000000/AAAA` ou `/AA` | `9900007873/2026` | Processos antigos de Niterói: aceitos como **referência**, nunca recebem documentos |

- O arquivo do município de Niterói (`supabase/municipios/niteroi-rj.sql`) já grava o preset `SEI_LESTE` com a sigla `NIT` e o e-CIGA como legado, mesmo sem conector. O conector, quando existir, prevalece.
- O banco valida o número quando alguém informa o processo de um documento (`dfp_sei_informar_processo`), na busca no SEI e nas respostas do SEI. O app usa a mesma regra (`dfp_sei_validar_numero`) em **Buscar no SEI** (Nova Demanda) e ao informar o processo no detalhe do documento, com a mensagem embaixo do campo; o importador 1 clique reconhece o número pelo preset do município e recusa número de outro órgão. A referência da demanda e o campo "processo" da cobrança continuam texto livre no banco: um número fora do preset ali só não é usado para anexar documentos.

---

## 2. Modos de conexão

| Modo | Quando usar | O que acontece | Quem grava no SEI |
|---|---|---|---|
| **MANUAL** | Dia 1; sem chave ou sem rede liberada | O DFP monta o **pacote SEI** de cada documento. A pessoa protocola no SEI e informa o número de volta. O DFP lista os andamentos a lançar (checklist) | A pessoa, na tela do SEI |
| **PULL** | SEI alcançável só pela rede da prefeitura (ou por IP liberado) | O `dfp-agente` puxa os comandos e chama o `SeiWS.php` | O agente, com a chave do serviço |
| **DIRETO** | Instância que aceita chamadas da Internet só com chave, e com autorização expressa | A função `sei-direto` (agendada a cada 5 min) chama o `SeiWS.php` | A função do DFP, com a chave no Vault |
| **PUSH** (legado) | Middleware próprio do município, da 2.13 | O DFP envia o pedido de assinatura; o middleware devolve em `sei-retorno` | O middleware |

Um conector SEI ativo por município. Dois municípios na mesma instância usam **conector, serviço (`IdentificacaoServico`) e chave próprios**, e cada um só usa as unidades do seu órgão.

---

## 3. Modo MANUAL, passo a passo

1. Administração → Integrações → aba **Conectores** → **+ Conector SEI (processo eletrônico)**, modo **Manual (guia / pacote)**. Configure ao menos "Numeração dos processos" (`SEI_LESTE`) e "Sigla do órgão do município na instância (ex.: NIT)". Sem numeração, o conector não ativa.
2. Quando o documento fica com assinatura **gov.br ou ICP-Brasil válida** e PDF assinado, ele entra na lista do que falta fazer no SEI (`dfp_sei_pendentes`) como **Protocolar no SEI (modo manual)**: a chefia vê o município na aba **SEI a fazer** de Pós-Campo → Integrações (e-Cidade e SEI); o fiscal vê os próprios documentos no quadro do SEI do detalhe do documento.
3. No quadro do SEI do detalhe do documento, **Pacote para protocolar no SEI** (`dfp_sei_pacote`; botões **Copiar os passos** e **Já protocolei: informar**): processo a abrir (tipo, especificação **sem CPF nem nome de pessoa física**, nível de acesso) ou processo existente; documentos a incluir (série, número, data, arquivo, nível de acesso e hipótese); andamentos e envios a lançar; passos numerados.
4. A pessoa abre o processo (ou localiza o existente) e inclui o PDF como **documento externo nato-digital** (sem tipo de conferência).
5. **Já protocolei: informar** (ou **Informar o processo** no quadro do SEI; **Corrigir o processo** quando já há um) (`dfp_sei_informar_processo`): número do processo e, se houver, número do documento no SEI. O DFP valida o formato.
6. Cada andamento do checklist (ciência, defesa, decisão, cobrança, conclusão) aparece como item manual. Quem lança no SEI toca em **Marcar como feito** (`dfp_sei_manual_concluir`).

**Quem pode o quê:**

| Ação | Chefia | Fiscal autor |
|---|---|---|
| Indicar o processo de um documento que ainda não saiu | sim | sim |
| No modo MANUAL, informar processo e documento que ele mesmo protocolou | sim | sim |
| No envio automático (PULL/DIRETO), confirmar inclusão de documento | sim | **não** (o app explica: "confirmar a inclusão do documento é da chefia") |
| Mexer em documento com operação incerta | sim | **não** ("Há uma operação deste documento no SEI sem confirmação": a chefia resolve em Pós-Campo › Integrações › Pendências) |

---

## 4. Liberação de escrita (PULL e DIRETO)

O DFP só grava no SEI quando **todas** as condições abaixo estão atendidas (`app.integracao_bloqueios_operacao` + `app.sei_conferir_config`, migrações 0100 e 0300). O cartão do conector mostra "Para operar de verdade (gravar no SEI) falta:" e a aba **SEI: descoberta e feriados** mostra "Para gravar no SEI falta:" (`bloqueios_escrita`).

| # | Condição | Como se atende |
|---|---|---|
| 1 | Módulo **Integração SEI** no plano do município | Plano ou personalização |
| 2 | Conector ativo e não pausado | **Ativar**; **Retomar** depois de acesso negado |
| 3 | Segredo do conector (PULL) ou chave de acesso do SEI (DIRETO) | **Gerar o segredo** / **Trocar o segredo** (PULL) ou **Chave do SEI** → **Gravar a chave** (DIRETO) |
| 4 | **WSDL da instância verificado** pelo teste de contrato (`contrato_wsdl_sha256` + `contrato_verificado_em`) | **Testar e descobrir**; conferência prévia com `ferramentas/sei-simulador/conferir_wsdl.ts` |
| 5 | **Sigla do órgão** (`orgao.sigla`, ex.: `NIT`) | Configuração |
| 6 | **Hipótese legal "Informação Pessoal"** para pessoa física (`hipoteses.PF`) | Escolher na lista da descoberta |
| 7 | **Decisão de acesso para pessoa jurídica**: `hipoteses.PJ` (hipótese própria) **ou** `nivel_acesso: "0"` (público para PJ) | Decisão da Controladoria/Procuradoria (quesito Q-08, S3). **Sem ela, nenhuma escrita automática sai — nem de documento de pessoa física** |
| 8 | Unidade geradora (`unidade_geradora.id`) e unidades de destino **do órgão do município** | Conferidas contra o `listarUnidades` da última descoberta (sigla do órgão na unidade) |
| 9 | **Homologação** registrada (`homologado_em`, com a ata) | `dfp_admin_homologar_conector`; exige o contrato do WSDL verificado |

Também precisam estar configurados, por tipo de documento, a **série** (`series`) e, para abrir processo, o **tipo de processo** (`tipos_procedimento`). Sem eles, o documento fica aguardando com o motivo.

A **leitura** (consulta de processo, verificação de número, conferência de petição) só exige o contrato do WSDL verificado — não exige homologação, porque não grava nada.

**A partir de quando o DFP manda documentos:** só os assinados desde `enviar_desde` (data), senão desde a homologação, senão desde a criação do conector. Documentos anteriores não são enviados sozinhos.

---

## 5. Configuração do conector SEI

| Chave | Padrão | O que é |
|---|---|---|
| `instancia_nome` | — | Nome exibido (ex.: "SEI LESTE (SEI-Niterói)") |
| `url_ws`, `url_wsdl` | — | Endereços da instância. DIRETO exige HTTPS e não aceita máquina local nem link-local |
| `numeracao.preset` / `numeracao.regex`, `numeracao.legados` | — | Seção 1 |
| `orgao.sigla`, `orgao.id_orgao`, `orgao.unidades_permitidas` | — | Órgão do município na instância |
| `sigla_sistema` | `DFP` | `SiglaSistema` cadastrada no SEI (sensível a maiúsculas) |
| `servico` | — | Nome do serviço do município no SEI (ex.: `DFP_NIT`) |
| `estrategia_assinatura` | `externo_assinado_dfp` | Seção 8 |
| `granularidade_processo` | `processo_da_demanda_ou_novo` | Seção 6 (texto ou objeto por tipo de documento) |
| `unidade_geradora` | — | Unidade que abre o processo e inclui documentos |
| `unidades_destino` | — | `julgamento_1a`, `recurso_2a`, `divida_ativa_pgm` |
| `tipos_procedimento`, `series`, `assuntos` | — | IDs da instância, escolhidos da descoberta |
| `hipoteses` | — | `{"PF": <id Informação Pessoal>, "PJ": <id> ou null}` |
| `nivel_acesso` | `"1"` (restrito) | `"0"` (público) só para PJ, por decisão; sigiloso nunca |
| `interessado_com_documento` | `false` | CNPJ da PJ em Interessados |
| `interessado_pf_nome` | `false` | Nome da pessoa física em Interessados (padrão: nada) |
| `enviar_comprovante_ciencia` | `true` | Inclui o Comprovante de Ciência e Entrega no processo |
| `concluir_ao_encerrar` | `true` | Conclui o processo quando a cobrança fica PAGA ou EXTINTA, ou o auto é anulado |
| `andamentos` | ciência, contencioso, cancelamento e cobrança (LANÇADO, DÍVIDA ATIVA, EXECUÇÃO, PARCELADO, PAGO, EXTINTO) | Quais fatos viram andamento |
| `vincular_auto_a_intimacao` | `false` | Auto da hipótese A no processo da intimação descumprida |
| `limite_inline_bytes` | 4 MB | Acima disso, o PDF vai em partes (`adicionarArquivo`) |
| `conteudo_charset` | `UTF-8` | Só na estratégia de documento gerado no SEI |
| `polling_min` | 15 | Consulta de blocos de assinatura (estratégia gerado no SEI) |
| `polling_processo_min` | 1440 | Consulta de processos com defesa/recurso em análise |
| `lembrete_bloco_dias` | 3 | Pendência `SEI_BLOCO_SEM_ASSINATURA` |
| `comandos_validade_dias` | 30 | Andamento sem processo conhecido expira |
| `consulta_limite_hora_usuario` | 30 | Buscas no SEI por pessoa por hora (o município: 10×) |
| `enviar_desde` | — | Data a partir da qual os documentos vão ao SEI |
| `homologado_em`, `contrato_wsdl_sha256`, `contrato_verificado_em` | — | Gravados pela homologação e pela descoberta |

A **chave de acesso** (`IdentificacaoServico`) **nunca** fica na configuração: no modo DIRETO vai para o Vault do Supabase (`dfp_admin_salvar_chave_sei`; nunca devolvida ao app); no PULL, só no agente (`sei_chave_acesso`).

---

## 6. Granularidade do processo

| Valor | Comportamento |
|---|---|
| `processo_da_demanda_ou_novo` (padrão) | Se o documento ou a demanda de origem têm número SEI válido (ex.: demanda importada do SEI), o documento é **anexado** a esse processo. Senão, o DFP **abre um processo por documento** |
| `por_auto` | Sempre abre um processo novo |
| `por_fiscalizacao` | Um processo por demanda: o primeiro documento abre, os seguintes anexam |
| `somente_anexar` | Nunca abre: o documento espera o número (pendência `SEI_PROCESSO_A_INFORMAR`) |

Pode ser um valor só ou um por tipo (`{"AUTO DE INFRAÇÃO": "por_auto", "*": "processo_da_demanda_ou_novo"}`). Números do e-CIGA nunca recebem documentos.

---

## 7. O que o DFP manda ao SEI

| Fato no DFP | No SEI |
|---|---|
| Documento com assinatura gov.br/ICP válida e PDF assinado | Abre o processo (`gerarProcedimento`) ou inclui no existente (`incluirDocumento`) como **documento externo** (`Tipo="R"`, nato-digital, `SinBloqueado="S"`) |
| Ciência registrada | Andamento ("Ciência do autuado em …; prazo até …") e o Comprovante de Ciência e Entrega (sempre restrito) |
| Defesa ou recurso protocolado | Andamento e envio à unidade de julgamento ou de recurso |
| Decisão, ciência da decisão | Andamento |
| Cobrança: lançado, dívida ativa, execução, parcelado, pago, extinto | Andamento |
| Cancelamento do auto | Andamento |
| Cobrança PAGA ou EXTINTA, auto anulado | Conclusão do processo (`concluir_ao_encerrar`) |
| Número informado à mão (PULL/DIRETO) | Conferência do processo (`consultarProcedimento`) |

**Minimização (LAI/LGPD, S3):**
- Especificação e Observação **sem CPF nem nome**: só tipo, número e área (ex.: "Auto de Infração AI 000123/2026 — Fiscalização").
- Interessados: razão social da PJ; para PF, nada (salvo `interessado_pf_nome`).
- Pessoa física e comprovante de ciência: **restrito** + "Informação Pessoal" (LAI, art. 31). Pessoa jurídica: hipótese própria ou público, conforme a decisão do quesito S3. **Nunca** "Informação Pessoal" para PJ; **nunca** sigiloso.
- A Observação leva o marcador `[DFP tenant=… doc=…]` para localizar o processo em caso de dúvida.

---

## 8. Estratégia de assinatura

| Estratégia | Como funciona | Quando usar |
|---|---|---|
| **`externo_assinado_dfp`** (padrão) | O fiscal assina o PDF no DFP com **gov.br ou ICP-Brasil**; o DFP confere a assinatura; o SEI recebe o PDF assinado como documento externo | Sempre que possível. A validade vem da assinatura no PDF (PAdES), conferível no validar.iti.gov.br |
| `gerado_bloco_sei` (opcional) | O ato vira documento **gerado** no editor do SEI (`Tipo="G"`), vai a um bloco de assinatura e o fiscal assina **no SEI** | Só se o regulamento do município exigir assinatura no SEI. Exige PULL ou DIRETO, a sigla SEI de cada fiscal e o decreto do nível mínimo |

Pontos de atenção:
- No SEI, documento **externo** é **autenticado**, não assinado. Autenticação **não** confere autoria ao ato.
- Com conector SEI da 2.14 (MANUAL, PULL ou DIRETO) na estratégia padrão, "Enviar para assinatura no SEI" (passo 2 da emissão) ou "Pedir assinatura no SEI" (quadro do SEI no detalhe) é recusado com a orientação "assine com gov.br ou ICP-Brasil" (`dfp_sei_solicitar_assinatura`). No modo MANUAL, a assinatura no SEI também é recusada (não volta conferida ao DFP). Só o middleware legado (PUSH) mantém o fluxo antigo, agora com um pedido por documento.
- O serviço web do SEI 5.x **não informa a modalidade** da assinatura (login e senha, gov.br ou certificado). O DFP não tem como provar o nível de uma assinatura feita no SEI. A equivalência depende do regulamento local e da Procuradoria (quesito Q-10 de `docs/integracao/PARECER-PROCURADORIA-QUESITOS.md`).
- Assinatura pelo SEI só vale com o **decreto do nível mínimo** cadastrado (ou durante a transição): Lei 14.063/2020, art. 5º.

---

## 9. Retorno de assinatura (estratégia gerado no SEI)

O DFP marca o documento como assinado pelo SEI **só** quando (`app.sei_assinatura_aplicar`, migração 0300; L-05):
1. o documento foi **gerado no SEI pelo próprio DFP** (`Tipo="G"`);
2. há `id_documento`, `documento_formatado` e processo;
3. a ação é **ASSINATURA** (AUTENTICACAO fica registrada como "autenticado", sem autoria);
4. alguma assinatura tem a **sigla SEI do fiscal emitente** (e o id de usuário, se cadastrado). Senão: pendência `SEI_ASSINATURA_DIVERGENTE`;
5. data e hora válidas, convertidas no fuso do município;
6. o decreto do nível mínimo está cadastrado (ou a transição está aberta).

**Sigla SEI dos servidores:** Administração → Equipe, coluna **Sigla SEI** (`dfp_admin_servidor_sei`; formato conferido antes de salvar). A descoberta traz a lista de usuários da unidade para conferir.

O agente (PULL) ou a `sei-direto` consulta os blocos a cada `polling_min` (padrão 15 min). Documento no bloco há mais de `lembrete_bloco_dias` abre `SEI_BLOCO_SEM_ASSINATURA`.

---

## 10. Operação incerta e duplicidade

Escritas no SEI não são idempotentes. Se a resposta não chega depois do envio:
- o evento vira **INCERTO** e abre `SEI_INCERTO`, com o marcador `[DFP tenant=… doc=…]` na mensagem;
- o DFP **nunca repete sozinho**;
- inclusão em processo conhecido é **reconciliada** pelo executor: andamentos de geração e recebimento + `consultarDocumento`, casando série, número e data (S2). Se achar, o documento fica registrado (`reconciliado`); se achar mais de uma cópia, abre `SEI_DOCUMENTO_DUPLICADO` (o DFP fica com a primeira);
- abertura de processo incerta não tem busca: o operador procura no SEI pelo marcador e informa o protocolo (**Informar o processo no SEI**, na pendência). Reenviar só depois de 1 hora, sabendo do risco de duplicar.

Falha de **conexão** (antes do envio) pode ser repetida; queda do TLS **depois** do envio é tratada como incerta (achado 6 da revisão).

---

## 11. Transição do `sei-retorno` legado (2.13 → 2.14)

Na 2.13, o middleware do município chamava `sei-retorno` com HMAC do corpo e um segredo **global** (`DFP_SEI_SEGREDO`). Na 2.14:

- **Modo v2 (padrão):** cabeçalhos `X-DFP-Conector`, `X-DFP-Nonce` e `X-DFP-Assinatura` com o segredo **do conector** (`"<t>.<nonce>.POST /sei-retorno.<corpo>"`), janela de ±300 s e nonce único. O município vem do conector. O corpo antigo (`documento_id, protocolo, assinante, assinante_sigla, assinado_em`) ainda é aceito com os cabeçalhos v2 e convertido em `sei.documento_assinado` — com as mesmas regras da seção 9.
- **Modo legado (desligado por padrão):** só enquanto `DFP_SEI_LEGADO_ATE=AAAA-MM-DD` estiver no futuro **e a no máximo 30 dias de hoje**, com `DFP_SEI_SEGREDO`. Data mais longe é recusada. O banco recusa o legado no município que já tem conector SEI v2 ativo.

Passos para quem tem middleware da 2.13:
1. Cadastre o conector SEI no modo **PUSH** e gere o segredo.
2. Se o middleware não puder ser atualizado no mesmo dia, configure nas funções `DFP_SEI_LEGADO_ATE` (no máximo hoje + 30 dias) e mantenha `DFP_SEI_SEGREDO`.
3. Atualize o middleware para os cabeçalhos v2 (`contratos/integracao/v2/README.md`).
4. **Apague** `DFP_SEI_LEGADO_ATE` e `DFP_SEI_SEGREDO` assim que o middleware estiver no v2.

Enquanto o legado estiver aceito, cada resposta traz o aviso "modo legado: migre o middleware para o contrato v2".

---

## 12. Buscar processo no SEI (importação 1 clique)

Com o conector em PULL ou DIRETO e o contrato verificado, a Nova Demanda oferece, em **Mais formas**, o campo **Buscar no SEI pelo número do processo** e o botão **Buscar no SEI** (barra de progresso e **Parar**) (`dfp_sei_consultar_processo` + `dfp_sei_consulta_resultado`):
- o número é validado pelo preset; número legado (e-CIGA) não é buscado;
- a resposta chega em até 60 s (o app consulta a cada 2–3 s); resposta igual nos últimos 10 min vem do cache;
- o resultado é **minimizado**: sem CPF, sem interessado pessoa física, textos com CPF mascarado;
- limite: `consulta_limite_hora_usuario` (padrão 30) por pessoa por hora; consultas sem resposta expiram em 10 min e são apagadas em 7 dias.

No modo MANUAL, o importador lê o texto colado da tela do SEI (sem consultar a instância).

---

## 13. Feriados

A descoberta traz os feriados do órgão (`listarFeriados`). Na aba **SEI: descoberta e feriados**, marque as datas e toque em **Importar os feriados marcados** (`dfp_admin_sei_importar_feriados`): isso acrescenta as datas futuras ao calendário de prazos do município (Parâmetros › Prazos), com auditoria. O calendário aceita até 80 datas: retire as antigas antes. Os feriados nacionais já entram sozinhos.

---

## 14. Petição no SEI e constituição definitiva (J1)

Perto do fim do prazo de defesa de um auto com processo conhecido e sem defesa registrada, a rotina pede ao SEI os documentos incluídos por usuário externo depois da ciência (uma vez por dia). Enquanto essa conferência estiver pendente, ou se houver petição, a **constituição por revelia espera** (pendência `VERIFICAR_PETICAO`). A chefia confere e registra a defesa, se for o caso.

Isso é o desenho seguro, mas tem um efeito: **com o agente do SEI parado, a revelia espera.** Acompanhe o contato do agente no painel. No modo MANUAL não há conferência automática: vale só a carência de protocolo (10 dias úteis por padrão).

---

## 15. Pendências do SEI

| Pendência | O que significa | O que fazer |
|---|---|---|
| `SEI_INCERTO` | Escrita sem confirmação | Confira no SEI pelo marcador; informe o protocolo, ou reenvie depois de 1 hora |
| `SEI_DOCUMENTO_DUPLICADO` | Mais de uma cópia do documento no processo | Cancele as cópias excedentes no SEI e marque como resolvida |
| `SEI_REJEITADO` | O SEI recusou (unidade, tipo, série, permissão) | Corrija a configuração e reenvie |
| `SEI_PROCESSO_A_INFORMAR` | Documento esperando o número do processo | Informe o protocolo |
| `SEI_PROCESSO_INEXISTENTE` | Número informado não existe na instância | Confira e informe de novo |
| `SEI_HASH_DIVERGENTE` | O arquivo incluído não é o PDF assinado do DFP | Confira no SEI; cancele e inclua de novo se for o caso |
| `SEI_BLOCO_SEM_ASSINATURA` | Documento no bloco há dias | Lembre o fiscal (ou assine com gov.br/ICP no DFP) |
| `SEI_ASSINATURA_DIVERGENTE` | Assinado no SEI por outra pessoa | A autoria não é reconhecida; trate com a chefia |
| `VERIFICAR_PETICAO` | Petição no SEI depois da ciência | Registre a defesa ou o recurso, se for o caso |
| `CONFIG_INVALIDA` | Contrato do WSDL divergente, unidade fora do órgão, configuração incompleta, acesso negado | Veja o motivo; **Testar e descobrir** de novo |
| `CONECTOR_PAUSADO` | O SEI recusou o acesso, ou a URL do modo DIRETO foi recusada | Corrija chave, serviço, IP ou URL e use **Retomar** |
| `CONECTOR_SEM_CONTATO`, `RELOGIO_DESSINCRONIZADO`, `DEAD_LETTER` | Como no e-Cidade | `docs/INTEGRACAO-ECIDADE.md`, seção 10 |

---

## 16. Segurança

- **Chave de acesso** por município, no Vault (DIRETO) ou só no agente (PULL). Nunca em configuração, payload ou log.
- **Isolamento na instância compartilhada:** unidades conferidas contra o `listarUnidades` e a sigla do órgão; IDs de uma instância nunca copiados para outra.
- **WSDL fixado:** o envelope de cada comando leva a impressão digital do WSDL homologado (`contrato_wsdl_sha256`). Se o WSDL da instância mudar, o executor adia a escrita (`SEI_CONTRATO_DIVERGENTE`), o DFP revoga a homologação e abre pendência. Mudança de endereço ou operação que o DFP não usa não muda a impressão.
- **Rede (SSRF):** no modo DIRETO, a função confere o endereço pelo texto e pelo DNS; endereço local, privado ou link-local é recusado e o conector fica pausado com o motivo. Em servidor próprio dentro da rede da prefeitura, `DFP_WEBHOOK_REDE_INTERNA=sim` libera destinos privados (padrão `nao`). Risco residual: troca de DNS entre a conferência e a conexão (rebinding) — a rede das funções não deve ter rota para endereços internos.
- **PDF** entregue ao executor só por URL assinada de 5 min, só para o conector do SEI e só para o documento cuja inclusão está em andamento.
- **Serviço no SEI:** peça à SETD/PRODERJ só as operações usadas, restritas às unidades do órgão, de preferência um serviço de leitura e outro de escrita.

---

## 17. Riscos abertos

1. **Instância real desconhecida** (URL, versão, WSDL, rede). Tudo foi validado contra o WSDL de referência do SEI 5.x e o simulador. Só o MANUAL é utilizável no dia 1.
2. **Decisão de acesso de PJ (S3)** bloqueia toda a escrita automática até sair.
3. **Modalidade da assinatura no SEI** não é informada pelo serviço web.
4. **Petição no SEI segura a revelia** se o agente parar (seção 14).
5. **Agente e DFP publicados juntos:** o envelope do SEI ganhou um campo (`contrato_wsdl_sha256`); agente de versão anterior recusaria o envelope.
6. **Charset** do documento gerado no SEI (estratégia opcional) precisa ser conferido na homologação.

---

## 18. Solução de problemas

| Sintoma | Causa provável | O que fazer |
|---|---|---|
| Documento parado em "Aguardando" | Escrita não liberada (seção 4), série ou tipo de processo faltando, ou processo ainda sendo criado por outro documento | Veja `motivo_espera` no detalhe e os bloqueios do conector |
| "Assine com gov.br ou ICP-Brasil: o SEI recebe o PDF já assinado" | Estratégia padrão | Assine no DFP |
| "A busca no SEI exige o conector no agente (PULL) ou direto" | Modo MANUAL | Copie os dados da tela do SEI |
| "O SEI ainda não está liberado para consulta" | WSDL sem teste de contrato | **Testar e descobrir** |
| "Número de processo SEI inválido" | Formato fora do preset, ou número do e-CIGA | Confira o número |
| "Limite de buscas no SEI por hora atingido" | 30 por pessoa por hora | Tente mais tarde |
| Fiscal recebe "confirmar a inclusão do documento é da chefia" ou "Há uma operação deste documento no SEI sem confirmação" | Regra da seção 3 | A chefia resolve |
| Conector pausado logo depois de ativar (DIRETO) | URL local/privada recusada, ou acesso negado pelo SEI | Corrija e use **Retomar** |
| `SEI_CONTRATO_DIVERGENTE` | WSDL da instância mudou | Nova descoberta, nova conferência e nova homologação |

---

## 19. Onde está cada coisa

| Caminho | Conteúdo |
|---|---|
| `supabase/migrations/20261213000300_integracao_sei.sql` | Presets, modelo, modos, regras de acesso, rotina, RPCs |
| `supabase/functions/_shared/sei/` | Cliente SOAP RPC/encoded, executor dos comandos, descoberta, teste de contrato |
| `supabase/functions/sei-direto`, `sei-retorno` | Modo DIRETO e retorno do middleware |
| `ferramentas/sei-simulador/` | Simulador fiel ao WSDL e `conferir_wsdl.ts` (homologação) |
| `agente/` | Agente (modo PULL), seção `[sei]` do `config.toml` |
