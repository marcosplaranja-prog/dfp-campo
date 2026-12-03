# Minuta de ofício — SETD/PRODERJ (instância SEI LESTE / SEI-Niterói)

> **Minuta.** A Prefeitura envia pelo seu ponto focal junto ao programa estadual. Ajuste o cabeçalho, o número e os nomes. A chave de acesso pedida no item 3 **não** deve ser enviada por e-mail nem anexada ao ofício de resposta: combine a entrega segura com a TI do município.

---

**Ofício nº ___/____ — [Prefeitura Municipal de Niterói / órgão da fiscalização]**

[Cidade], __ de ________ de ____.

**À** Secretaria de Estado de Transformação Digital (SETD) / PRODERJ — gestão do programa RJ Digital Municípios / SEI Municípios RJ
**Com cópia à** [Subsecretaria municipal responsável pela transformação digital]

**Assunto:** integração do sistema de fiscalização de posturas (DFP Campo) com o SEI da instância do Leste Fluminense (SEI-Niterói, órgão NIT).

Senhor(a) Gestor(a),

1. A fiscalização de posturas do município usa o **DFP Campo** para lavrar autos de infração, intimações e notificações, registrar a ciência e acompanhar o processo administrativo. Desde a adoção do SEI-Niterói (Decreto municipal 589/2025), os processos novos são abertos no SEI, com numeração `NIT-000000/000000/AAAA`.

2. Queremos que o DFP **inclua os atos assinados no processo SEI** e **lance os andamentos** (ciência, defesa, decisão, cobrança), evitando o protocolo manual de cada documento. A integração usa o **serviço web SOAP** do SEI (`SeiWS.php`), com:
   - um **sistema** e um **serviço por município**, com chave de acesso própria;
   - **só** as operações listadas no item 3, restritas às unidades do órgão do município;
   - documento externo **nato-digital** (o PDF já assinado com gov.br ou ICP-Brasil no DFP), com nível de acesso **restrito** e hipótese legal "Informação Pessoal" quando houver pessoa física;
   - Especificação e Observação **sem CPF nem nome** de pessoa física;
   - nenhuma escrita automática sem o **teste de contrato** do WSDL da instância e sem **homologação** conjunta.

   Até a liberação, a Prefeitura usa o modo **manual** (o DFP prepara o pacote e o servidor protocola no SEI).

## Pedidos

| # | Pedido | Para quê |
|---|---|---|
| 1 | **Confirmar a instância**: o "SEI LESTE" do programa (Leste Fluminense) é a instância em que Niterói opera como órgão **NIT**? É uma instância regional compartilhada com outros municípios, ou exclusiva? | Isolamento entre municípios: cada um com o seu serviço, a sua chave e as suas unidades |
| 2 | **Endereços**: acesso ao SEI; serviço web (`…/sei/ws/SeiWS.php`); WSDL (`…/sei/controlador_ws.php?servico=sei`); Pesquisa Pública; ambiente de **homologação ou treinamento**, se houver. **Versão do SEI** (4.x, 5.x ou 6.0) e se há o módulo REST (mod-wssei) | O DFP confere o WSDL da instância antes de qualquer escrita; a versão muda a autenticação |
| 3 | **Cadastro do sistema** `DFP` e do **serviço** `DFP_NIT`, com autenticação por **chave de acesso**, liberando **só** estas operações, restritas às unidades do órgão NIT e aos tipos de processo e séries de posturas:<br>• leitura e configuração: `listarUnidades`, `listarTiposProcedimento`, `listarSeries`, `listarHipotesesLegais`, `listarFeriados`, `listarExtensoesPermitidas`, `listarUsuarios`, `consultarProcedimento`, `consultarDocumento`, `consultarBloco`, `listarAndamentos`;<br>• escrita: `gerarProcedimento`, `incluirDocumento`, `adicionarArquivo`, `adicionarConteudoArquivo`, `lancarAndamento`, `enviarProcesso`, `concluirProcesso`;<br>• só se for adotada a assinatura no SEI: `gerarBloco`, `incluirDocumentoBloco`, `disponibilizarBloco`, `concluirBloco`;<br>• fases futuras (não liberar agora): `reabrirProcesso`, `relacionarProcesso`.<br>De preferência, **um serviço de leitura e outro de escrita**, cada um com a sua chave. Informar se o serviço tem "Gerar links de acesso externos" | Menor privilégio. A chave é entregue de forma segura à TI do município (não por e-mail) |
| 4 | **Política de rede**: a instância aceita chamadas da Internet só com a chave, ou exige origem em rede autorizada (IP fixo da Prefeitura ou do PRODERJ)? Há firewall por IP? | Define o modo: **DIRETO** (função na nuvem, sem IP fixo) ou **PULL** (agente na rede da Prefeitura) |
| 5 | **Tipos de processo** (ex.: "Fiscalização de Posturas: Auto de Infração", "Defesa", "Recurso") e **séries** (Auto de Infração, Intimação, Notificação, Termo de Orientação, Comprovante de Ciência, Defesa, Recurso, Decisão), a criar ou a indicar | Configuração do conector (IDs obtidos pelo "Testar e descobrir") |
| 6 | **Unidades** do órgão NIT, com sigla: geradora (Fiscalização de Posturas), julgamento de 1ª instância, recurso, dívida ativa/Procuradoria | O DFP só usa unidades do órgão do município |
| 7 | **Hipóteses legais** da instância para documento restrito: "Informação Pessoal (art. 31 da Lei 12.527/2011)" e as demais disponíveis | Pessoa física: restrito + Informação Pessoal. Pessoa jurídica: decisão da Procuradoria/Controladoria do município |
| 8 | Se a instância tem os módulos de **Peticionamento Eletrônico** e **Intimação Eletrônica**, e para quais órgãos estão habilitados | Defesas protocoladas pelo autuado no SEI precisam ser conferidas antes de o auto ficar definitivo |
| 9 | **Regulamento de assinatura do SEI-Niterói** (Decreto 589/2025 e atos do grupo de trabalho): nível de assinatura exigido dos agentes no SEI; modalidades aceitas (login e senha, gov.br, certificado ICP-Brasil); se o serviço web informa a modalidade usada | O município exige nível mínimo de assinatura (Lei 14.063/2020, art. 5º). O serviço web do SEI 5.x não informa a modalidade |
| 10 | Confirmar a **regra de numeração** da instância (`<sigla do órgão>-<unidade 6 dígitos>/<sequencial 6 dígitos>/<ano>`) | Validação dos números informados à mão e importados |
| 11 | **Feriados** do órgão NIT cadastrados na instância (`listarFeriados`) | Contagem de prazos de defesa e recurso coerente com o SEI |
| 12 | Cláusulas de proteção de dados aplicáveis (acordo de cooperação técnica com o Estado): papel do Estado (operador ou cocontrolador), incidentes, suboperadores, retenção e devolução dos dados e dos registros | LGPD, arts. 26 e 39 |
| 13 | **Contato técnico** na SETD/PRODERJ (canal de atendimento do SEI-RJ) para a homologação conjunta | Roteiro: `docs/integracao/HOMOLOGACAO-SEI-NITEROI.md` |

## Compromissos do município

- Usar a chave só no serviço indicado, guardada em cofre (nunca em arquivo de configuração, e-mail ou log), com troca quando solicitada.
- Não gravar no SEI antes do teste de contrato do WSDL e da homologação conjunta.
- Suspender a escrita automaticamente se o WSDL da instância mudar, até nova conferência.
- Não incluir CPF nem nome de pessoa física em campos públicos do processo.

Colocamo-nos à disposição para a reunião técnica.

Atenciosamente,

______________________________
[Nome] — [Cargo]
[Prefeitura / órgão da fiscalização]
