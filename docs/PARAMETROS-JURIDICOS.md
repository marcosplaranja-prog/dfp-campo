# Parâmetros jurídicos da emissão, assinatura e ciência (v2.11) e da cobrança e do SEI (v2.14)

Este documento resume as regras que o DFP Campo aplica **no servidor** (o app só repete as mesmas validações para avisar antes). O objetivo é não deixar brecha para contestar a regularidade formal dos atos. As referências federais valem como norma geral, de forma subsidiária ou por analogia. **A lei municipal prevalece.** Antes de operar em produção, a procuradoria do município deve conferir os itens marcados com ⚖️ e ajustar a configuração (Administração → Preferências → Ciência).

Onde este texto diz "Código de Posturas", leia **a lei e o artigo cadastrados pelo município** em Preferências (`fundamento.lei_posturas` e `fundamento.artigo_ciencia`). O sistema não traz número de lei municipal embutido.

## 1. Requisitos de validade da intimação (recusados na emissão)

| Requisito | Regra no sistema | Base |
|---|---|---|
| Sujeito passivo identificado | Razão social/nome + **CPF/CNPJ válido ou inscrição municipal** + endereço | Lei 9.784/1999, art. 26, §1º, I |
| Natureza do sujeito | **PJ** quando o ato traz CNPJ (14 caracteres, inclusive o alfanumérico); **PF** em todos os outros casos. Sem CNPJ vale a regra de PF, que é a mais rígida | Gravada na emissão, de gravação única |
| Motivação | **Fato constatado** com data e circunstâncias (mín. 20 caracteres) | Lei 9.784/1999, art. 50 |
| Objeto certo | **Exigência** determinada: o que fazer ou deixar de fazer (mín. 15 caracteres) | Lei 9.784/1999, art. 26, §1º, III a V |
| Fundamento | **Dispositivo infringido** com artigo e lei | Princípio da legalidade (CF, art. 37) |
| Consequência | **Penalidade do descumprimento** com artigo e lei | Lei 9.784/1999, art. 26, §1º, V |
| Prazo | 1 a 365 dias (mínimo configurável ⚖️), **contado da ciência**: começa no **1º dia útil seguinte** à ciência e é calculado pelo motor de prazos do município (corridos ou úteis, feriados, prorrogação) | Lei 9.784/1999, art. 66; Dec. 70.235/1972, art. 5º, parágrafo único, e Súmula 310 do STF, por analogia |
| Defesa | Prazo de impugnação contado da ciência e local de apresentação | CF, art. 5º, LV |
| Formas de ciência | O PDF imprime o **mínimo exigido** para aquele tipo e natureza e a regra de cada meio (item 3.13) | Lei 9.784/1999, art. 26, §1º |
| Agente | Nome e matrícula; o documento só vale com assinatura eletrônica válida | Lei 14.063/2020 |

O **vencimento não é fixado na emissão**. Ele é calculado quando a ciência é registrada, e só então a revistoria é agendada.

**Auto de Infração:** autuado identificado; relato circunstanciado (mín. 30 caracteres); infringência e sanção com artigo. Só cabe em duas hipóteses:
- **A:** intimação do mesmo contribuinte **com ciência vigente** e prazo vencido. Intimação com ciência **a renovar** (item 4) não serve.
- **B:** dispositivo que dispensa a intimação prévia.

O prazo de defesa do Auto também corre da ciência do Auto, a partir do 1º dia útil seguinte, com os dias cadastrados em Administração → Município (padrão 30).

**Notificação meramente informativa:** na emissão, o fiscal pode marcar a Notificação como *meramente informativa*. O PDF imprime: "Notificação meramente informativa: não comunica decisão, não impõe dever e não abre prazo (Lei 9.784, art. 28). Decisão recorrível será comunicada por nova notificação." **Sem a marca, vale a regra mais rígida** (mínimo N2).

## 2. Assinatura do agente

- **Assinatura desenhada na tela: abolida** (v2.10). O traço com o dedo não identifica o signatário nem garante a integridade.
- **Agente fiscal**, por um destes meios:
  - **certificado ICP-Brasil** (qualificada, MP 2.200-2/2001, art. 10, §1º): **sempre aceito**;
  - **gov.br** (avançada) e **SEI**: dependem do **decreto do nível mínimo** (item 3.3). Sem o decreto cadastrado, são aceitos só até o fim da **transição**; depois dela, o servidor recusa (`govbr_sem_decreto_nivel_minimo`) e o fiscal assina com ICP-Brasil.
- O servidor confere integridade, cobertura do arquivo, vínculo com o PDF emitido, validade do certificado na data, **cadeia até uma raiz confiável** (obrigatória em produção; a raiz identifica a família ICP-Brasil ou gov.br) e se o assinante é o fiscal. **Sem assinatura válida o documento não pode ser entregue.**
- **SEI (preparado):** configure `tenants.settings.sei = {"ativo": true, ...}` e um **conector do tipo SEI** (middleware do município). O app emite `documento.assinatura_sei_solicitada`; o middleware põe o PDF no bloco de assinatura e, quando o agente assina, chama a Edge Function **`sei-retorno`** (HMAC com `DFP_SEI_SEGREDO`).
  - **v2.14:** com o conector SEI da 2.14 (MANUAL, PULL ou DIRETO), o padrão é assinar o PDF com gov.br/ICP no DFP e incluí-lo no SEI como documento externo (no SEI, documento externo é **autenticado**, não assinado). A assinatura **no SEI** só existe na estratégia opcional de documento gerado no SEI, com a sigla SEI do fiscal conferida, e o serviço web do SEI não informa a modalidade (login e senha, gov.br ou certificado) ⚖️. O `sei-retorno` passou a exigir o segredo **do conector**; o segredo global `DFP_SEI_SEGREDO` só vale numa transição de até 30 dias. Ver a seção 9.5 e `docs/INTEGRACAO-SEI.md`.

## 3. Ciência (sempre depois da emissão e da assinatura)

### 3.1 Os meios do Código de Posturas

A ciência só existe por um destes meios:

1. **pessoal**, com o recebedor identificado e a manifestação dele no nível exigido;
2. **AR** (Correios), na data do recebimento comprovado;
3. **edital publicado no Diário Oficial**, subsidiário, registrado só pela chefia;
4. **meio eletrônico COM confirmação** identificada do recebedor.

Fora da escala, também valem o **comparecimento espontâneo** (Lei 9.784/1999, art. 26, §5º) e o **domicílio eletrônico**, este só se houver lei municipal que o institua.

**Não são ciência** (ficam só como evento na trilha e o sistema exige outro meio):
- o **envio** por e-mail ou WhatsApp, a abertura do link e o aviso de entrega do provedor;
- a **recusa** (de receber, de informar o CPF ou de assinar);
- o AR **sem data** e o AR de pessoa física com Mão Própria recebido por terceiro;
- a confirmação feita no **aparelho do fiscal**.

**Extintas na v2.11:** a ciência **tácita** ("autorizou o canal; vale N dias depois do envio") e o "WhatsApp enviado = ciência". A chave de configuração correspondente é recusada ao salvar.

Pessoal, AR e eletrônico não têm ordem de preferência entre si (Dec. 70.235/1972, art. 23, §3º, por analogia). Podem correr em paralelo, e vale a **primeira ciência válida** (gravação única).

### 3.2 Níveis da prova e piso legal

A manifestação do recebedor (meio pessoal e meio eletrônico) é medida numa escala de níveis da Lei 14.063/2020:

| Nível | O que é | Como se obtém no app |
|---|---|---|
| **S1** — simples identificada | Confirmação no celular **do recebedor**: abre o inteiro teor, digita o CPF (conferido no banco) e aceita a declaração versionada | QR na entrega pessoal (`CONFIRMACAO_CELULAR`) ou link de e-mail enviado pelo servidor |
| **N2** — atendido por **M2** ou **A2** | **M2:** recibo impresso assinado à mão, com foto e a via original guardada. **A2:** Termo de Ciência assinado com **gov.br** (avançada) | Via assinada (`VIA_ASSINADA`) ou QR/link com Termo de Ciência (`GOVBR_ICP`) |
| **Q3** — qualificada | Termo de Ciência assinado com certificado **ICP-Brasil** (e-CPF ou e-CNPJ) | QR na entrega pessoal ou link de e-mail/WhatsApp |

Q3 atende a qualquer mínimo; N2 é atendido por M2, A2 ou Q3; S1 é atendido por qualquer nível.

**Piso legal e padrão** (o município pode subir, nunca baixar ⚖️):

| Tipo do ato | PF | PJ | Por quê |
|---|---|---|---|
| Termo de Orientação | S1 | S1 | Não cria dever nem sanção: interação de menor impacto (Lei 14.063/2020, art. 5º, §1º, I) |
| Notificação **meramente informativa** | S1 | S1 | Não comunica decisão, não impõe dever, não abre prazo (Lei 9.784/1999, art. 28) |
| Notificação (sem a marca) | N2 | N2 | Pode comunicar decisão que abre prazo de recurso (Lei 9.784/1999, arts. 28 e 59) |
| Intimação | N2 | N2 | Impõe dever com prazo e sanção |
| Auto de Infração | N2 | N2 | Inaugura o contencioso; restrições extras de quem recebe (item 3.4) |

Se o município fixar **Q3**, a via assinada à mão deixa de atender: na prática, a entrega pessoal exigirá certificado ICP do recebedor, e os demais casos seguirão por AR.

### 3.3 Decreto do nível mínimo e transição de 30 dias

- O art. 5º da Lei 14.063/2020 manda que **ato do ente** fixe o nível mínimo de assinatura nas interações com o poder público. Modelo de minuta: `docs/MODELO-DECRETO-NIVEL-MINIMO.md`.
- O decreto é cadastrado em `fundamento.ato_nivel_minimo` (Preferências → Ciência → Fundamento legal).
- **Sem o decreto, em município de produção:**
  - **S1** (confirmação no celular) e **A2** (gov.br) do **recebedor** ficam indisponíveis desde já. Continuam disponíveis via assinada à mão (M2), ICP-Brasil (Q3), AR, edital e comparecimento;
  - o **gov.br e o SEI do agente** são aceitos só até o fim da transição; depois, só ICP-Brasil.
- A admissão de S1/A2 é aferida **na data da confirmação** (*tempus regit actum*): cadastrar o decreto libera as formas a partir daí; não convalida nada antes.
- **Transição:** a migração da v2.11 grava `transicao_ate` = data da migração **+ 30 dias** nos municípios de produção que ainda não têm a lei e o artigo do Código de Posturas cadastrados. O campo é **só de leitura** na tela.
  - Durante a transição, sem lei e artigo cadastrados, a entrega continua permitida e a chefia é avisada.
  - **Depois da transição**, sem lei e artigo, a entrega é **bloqueada** ("cadastre o fundamento legal da ciência ... antes de entregar documentos").
  - Um aviso diário (`CONFIG_CIENCIA_PENDENTE`) lembra a chefia enquanto faltar o fundamento ou o decreto.
  - Município de produção implantado **depois** da v2.11 não tem transição: cadastre lei, artigo e decreto antes de entregar o primeiro documento (sem o decreto, o fiscal assina com ICP-Brasil).
- Município de **demonstração** é isento: recebe fundamentos fictícios, e o comprovante traz a marca "demonstração".

### 3.4 Quem pode receber (qualidade do recebedor)

**Identificação, em todos os meios com manifestação do recebedor:** nome completo (pelo menos dois nomes), **CPF com dígito válido** e declaração de **maioridade** (Código Civil, art. 5º). No meio pessoal o fiscal confere o documento de identidade com foto e marca a conferência; nenhuma imagem do documento do titular é guardada. Recusar-se a informar o CPF é recusa (não há ciência).
- **Estrangeiro sem CPF:** RNM ou passaporte, com número e país; só pela **via assinada à mão** (M2), porque o gov.br exige CPF.

| Qualidade | Pessoa física (PF) | Pessoa jurídica (PJ) |
|---|---|---|
| **Titular** | Sim. Se o ato traz CPF, o CPF do recebedor tem de ser o do ato; se não traz, o nome tem de conferir com o do ato | — |
| **Representante legal** | De incapaz (pai, mãe, tutor, curador), com documento que comprove a representação | Sócio-administrador, administrador, diretor ou titular, **com prova** (item 3.5) |
| **Procurador** | Sim, com procuração e documento do outorgante | Sim, com as mesmas regras |
| **Gerente ou encarregado** (preposto) | **Não** | Sim, com a função, no estabelecimento do ato, declarando que responde pelo estabelecimento naquele momento |
| **Colaborador** (funcionário que atende) | **Não** | Sim, com a função e a declaração "recebo em nome da empresa e me comprometo a entregar ao responsável". **No Auto de PJ**, só se o gerente ou responsável foi procurado e estava ausente (informe quem); o município pode proibir de vez (`nao_aceita`) ⚖️ |

- **PF no meio pessoal:** colaborador, empregado, familiar, vizinho e porteiro **não** recebem (a teoria da aparência não se aplica à PF). O caminho é a entrega ao titular, o AR no domicílio ou o meio eletrônico.
- **Gerente e colaborador:** a localização do aparelho do fiscal é registrada como evidência (não é trava). Sem localização, é obrigatória uma justificativa de pelo menos 15 caracteres.
- **Procurador:** procuração **particular** basta, **sem firma reconhecida** e sem cópia autenticada; o fiscal confere a assinatura do outorgante com o documento dele e marca a conferência (Lei 13.726/2018, art. 3º, I e II). Poderes **gerais** bastam em Termo, Notificação e Intimação; no **Auto** (padrão) exige-se poder **específico** para receber a comunicação (CPC, art. 105, por analogia) ⚖️.
- **Remoto (e-mail ou WhatsApp):**
  - PF: só o **titular** (CPF do ato; se o ato não tem CPF, o nome tem de conferir);
  - PJ com mínimo N2: **representante legal**, por e-CNPJ do próprio CNPJ do ato (vale como Q3) ou por gov.br/e-CPF cujo titular confira no QSA na hora;
  - PJ com mínimo S1 (só Termo e Notificação informativa, por e-mail): representante legal conferido no QSA, ou gerente/colaborador com a função;
  - procurador remoto não é aceito nesta versão.
- **AR:** titular ou **terceiro no domicílio** (item 3.7). Na PJ, qualquer pessoa no endereço, inclusive a portaria.

### 3.5 Provas da representação

| Caso | Prova aceita |
|---|---|
| Representante legal de **PJ** | (a) conferência do **QSA** em dados abertos do CNPJ com resultado *confere*, feita nas últimas 24 h para o mesmo CPF e com **qualificação de administração** (administrador, diretor, presidente, titular, empresário, sócio-gerente) — sócio sem administração não basta; ou (b) **foto do ato constitutivo** (contrato social/estatuto e ata) que lhe dê poderes — o cartão CNPJ **não** prova poderes; ou (c) **e-CNPJ** do próprio sujeito passivo (Q3). A falha de rede no QSA devolve *não conferido*, e o app oferece as alternativas (ou registrar como gerente, se for o caso) |
| Representante legal de **PF** (incapaz) | Documento da representação (certidão, termo de tutela, curatela ou guarda) |
| **Procurador** | Procuração + documento de identidade do outorgante + conferência da assinatura pelo fiscal + poderes (gerais ou específicos) |

A conferência do QSA é uma **diligência, não uma certidão**. Todas as provas ficam em `dfp_recebedor_provas` (gravação única: tipo, arquivo, SHA-256, resultado, quem conferiu e quando) e saem no comprovante. Os arquivos sobem para `{município}/ciencia/` pelo próprio fiscal.

### 3.6 Entrega pessoal

| Forma | Nível | Quando aparece | Como funciona |
|---|---|---|---|
| **Confirmação no celular do recebedor** | S1 | Só se o mínimo do ato for S1 **e** houver decreto | QR de uso único (válido 30 min, configurável). O recebedor abre o inteiro teor **no celular dele**, digita o CPF (5 erros bloqueiam o QR) e aceita a declaração. É recusada se o navegador tiver sessão de servidor ou se o identificador do app for o do aparelho do fiscal |
| **gov.br ou ICP-Brasil** | A2/Q3 | Sempre; sem decreto, **somente ICP-Brasil** | O recebedor lê o QR, abre o ato, baixa o **Termo de Ciência** gerado no servidor, assina (gov.br ou ICP) e envia em até 24 h (configurável). O CPF do certificado tem de ser o do recebedor identificado pelo fiscal |
| **Via assinada à mão** | M2 | Sempre, salvo mínimo Q3 | Recibo do próprio PDF assinado à mão. O fiscal confere os 7 itens (nº e código, data e hora, nome legível, documento, qualidade, declaração, assinatura), informa como entregou o inteiro teor (via impressa ou download pelo QR do teor), a data e hora escritas no recibo (até 72 h antes; mais de 24 h exige justificativa) e envia a **foto da via**. A via original vai para o arquivo (lote e caixa) |

- **Data da ciência:** S1, A2 e Q3 = data e hora em que o servidor registrou a confirmação; M2 = data e hora escritas no recibo.
- **Via física:** enquanto o arquivamento (lote e caixa) não for registrado, a pendência **"via física a arquivar"** aparece em Pós-Campo. A via original é a prova (perícia grafotécnica); a foto é reprodução (CPC, arts. 422 e 424; Dec. 10.278/2020).
- **Recusa** (de receber, de informar o CPF ou de assinar): **não é ciência**. O fiscal descreve as circunstâncias (mín. 15 caracteres) e escolhe o próximo meio: **AR** (padrão), **eletrônico com confirmação** (se o meio estiver ativo) ou **edital**, este só se a lei local autorizar o edital logo após a recusa (`fundamento.edital_pos_recusa`) ⚖️.
- **Ninguém atendeu** (estabelecimento fechado, responsável ausente): **tentativa frustrada**, com foto obrigatória da fachada, descrição e localização (ou justificativa). Conta para os pressupostos do edital.
- **Sinais de risco:** IP e navegador iguais aos do fiscal não bloqueiam (CGNAT, Wi-Fi compartilhado), mas avisam a chefia (`CIENCIA_SINAL_RISCO`).

### 3.7 AR (Correios)

- **Postagem:** código no padrão `AB123456789BR`, data entre a emissão do ato e hoje, serviço **AR** ou **AR Mão Própria**, endereço e **origem do endereço** (ato, cadastro mobiliário, cadastro imobiliário, CNPJ/Receita, informado pelo sujeito ou diligência).
- **Mão Própria obrigatória no Auto de PF** (padrão; lista configurável que sempre contém o Auto), por analogia ao CPC, art. 248, §1º, porque o Auto inaugura o contencioso ⚖️.
- **Recebido:**
  - imagem do AR assinado (frente obrigatória; verso e print do rastreamento opcionais), nome de quem assinou e "é o próprio destinatário?";
  - data escrita no AR e/ou data do rastreamento: **vale a mais tardia**;
  - **sem data não se presume a entrega**: sem nenhuma das duas, o registro é recusado (o sistema afasta de propósito a presunção de 15 dias do Dec. 70.235/1972, art. 23, §2º, II);
  - **terceiro no domicílio** é aceito (Súmula 9 do CARF, por analogia), salvo quando a Mão Própria é exigida: AR de PF com Mão Própria recebido por terceiro **não gera ciência**, e o documento volta para "pronto para entrega".
- **Devolvido** (imagem obrigatória, com o motivo dos Correios):
  - *recusado, ausente, não procurado*: AR frustrado. Com tentativa pessoal frustrada ou recusa já registradas, vai para **aguardando edital**; sem elas, volta para entrega com o aviso "tente a entrega pessoal (com foto) antes do edital";
  - *mudou-se, desconhecido, endereço insuficiente, número inexistente*: **pesquisa de endereço** (diligências em cadastros). Achado endereço novo, nova entrega; não achado, a chefia segue a hipótese de endereço incerto;
  - *falecido*: **bloqueado para a chefia**, e o edital é proibido. A chefia decide, com fundamentação (mín. 30 caracteres): **arquivar** (o ato é cancelado com o motivo; Auto contra PF: a pena não passa da pessoa, CF, art. 5º, XLV) ou **nova entrega** (ex.: endereço errado). Em obrigação ligada ao imóvel, arquiva-se e emite-se novo ato contra sucessor, possuidor ou proprietário ⚖️.
- A assinatura no AR é colhida pelo agente postal: a Lei 14.063/2020 não se aplica ao AR.

### 3.8 Edital no Diário Oficial (subsidiário, só pela chefia)

- **Só a chefia** (coordenação, direção ou administração) autoriza e registra. Fiscal não registra edital.
- **Pressupostos** (conferidos pelo servidor), um destes:
  - (a) **AR frustrado** (recusado, ausente ou não procurado) **+ tentativa pessoal frustrada ou recusa**;
  - (b) **endereço incerto**: **AR devolvido por endereço** (mudou-se, desconhecido, insuficiente, número inexistente) e, **depois dele**, diligências que **não localizaram** o sujeito — ao menos uma em cadastro oficial (mobiliário, imobiliário, CNPJ ou concessionária) — somando o mínimo do município (padrão 2; uma tentativa pessoal com foto conta como diligência). "Ninguém atendeu" sem AR devolvido por endereço **não** é endereço incerto. Se uma diligência **localizar** endereço (ainda que o mesmo), é obrigatório tentar nele (pessoal ou AR) antes do edital;
  - (c) recusa, **se a lei local autorizar** o edital logo após a recusa.
  - Nunca depois de AR devolvido como *falecido*.
- **Passo 1 — autorizar:** o servidor confere os pressupostos e exige a fundamentação da chefia (mín. 30 caracteres: diligências feitas e por que os demais meios falharam). É **obrigatório** anexar o **despacho assinado** pela chefia (gov.br/ICP) ou informar o **protocolo SEI**; a autorização fica registrada em nome de quem autorizou ⚖️. Na publicação, o servidor reconfere os pressupostos: se houve qualquer fato novo na entrega depois da autorização (nova diligência, AR, tentativa, renovação), é preciso autorizar de novo.
- **Passo 2 — publicar:** edição, página, data (entre a autorização e hoje), URL e arquivo da página do Diário Oficial com SHA-256.
- **Ciência = data da publicação + N dias** (padrão **15**; de 15 a 60) — Dec. 70.235/1972, art. 23, §2º, IV, por analogia.
- **Extrato do edital** (Pós-Campo, chefia): conteúdo do art. 26, §1º, da Lei 9.784/1999 — órgão; nome ou razão social; **CNPJ completo** (PJ) ou CPF mascarado + inscrição + endereço (PF); tipo e nº do ato; finalidade; prazo; lei e artigo do Código de Posturas; dias do edital. **Não** publica o inteiro teor (LAI, art. 31).

### 3.9 Meio eletrônico com confirmação (e-mail ou WhatsApp)

- **O envio não é ciência.** Vale a **confirmação identificada** do recebedor na página pública, no prazo.
- **Origem do canal obrigatória**, com referência: informado pelo sujeito, cadastro mobiliário, CNPJ/Receita, termo de adesão ou petição. Recusados: e-mail do domínio da prefeitura, e-mail de qualquer servidor e "pesquisa na internet ou rede social".
- **Canal compartilhado:** e-mail ou telefone já usado para outro contribuinte sobe o exigido para **N2** e avisa a chefia.
- **E-mail** (enviado pelo servidor, com o link de uso único que o fiscal não vê em produção): **S1** só para Termo de Orientação e Notificação informativa, se o canal não for compartilhado; nos demais atos, **N2** (Termo de Ciência assinado com gov.br ou ICP).
- **WhatsApp** (manual, pelo celular do fiscal): **sempre N2** (gov.br ou ICP-Brasil), em qualquer tipo de ato, porque o link passa pelo aparelho do fiscal.
- Sem decreto: o eletrônico exige **ICP-Brasil (Q3)**.
- **Prazo de confirmação:** **5 dias úteis** (padrão; de 3 a 10). Vencido sem confirmação, o documento passa a **"eletrônico sem confirmação"**, o fiscal é avisado e o app exige entrega pessoal ou AR (modelo do CPC, art. 246, §1º-A). O link continua válido até expirar (padrão 30 dias; de 5 a 90): se o recebedor confirmar depois, a ciência vale da data da confirmação.
- **Página de confirmação:** (1) abrir o documento (o navegador fica vinculado por um código aleatório); (2) identificar-se (nome, CPF, qualidade, função, maioridade); (3) S1: declaração e "Confirmo o recebimento"; N2/Q3: gerar o Termo de Ciência, assinar no gov.br ou com ICP e enviar; (4) baixar o comprovante de ciência.
- Ficam fora: ciência tácita, "autorizou receber sem confirmação", WhatsApp-envio, clique sem identificação e assinatura sem cadeia conferida em produção.

### 3.10 Comparecimento espontâneo

Supre a falta ou a irregularidade da intimação (Lei 9.784/1999, art. 26, §5º; CPC, art. 239, §1º, por analogia), **só** com manifestação que **cite o ato** (defesa, recurso, petição) ou termo de vista com cópia entregue. Registro pela chefia (protocolo, data e descrição), ou automático quando a chefia protocola defesa ou recurso de Auto sem ciência vigente. Data da ciência = data do protocolo.

### 3.11 Domicílio eletrônico

Desligado por padrão. Só com lei municipal que o institua (`fundamento.lei_dte`). Só a chefia registra, com comprovante do sistema do domicílio (protocolo, data e hora da consulta, SHA-256). Vale apenas a ciência por **consulta identificada**; a tácita do domicílio está fora desta versão.

### 3.12 Data da ciência e início do prazo

| Meio | Data da ciência (fato) |
|---|---|
| Pessoal S1, A2, Q3 e eletrônico | Data e hora em que o servidor registrou a confirmação (fuso do município) |
| Pessoal M2 (via assinada) | Data e hora escritas no recibo, conferidas pelo fiscal |
| AR | A mais tardia entre a data no AR e a do rastreamento |
| Edital | Publicação + dias do edital |
| Comparecimento | Data do protocolo |

- Nada é deslocado na data da ciência. O **prazo começa no 1º dia útil seguinte** à ciência (`prazos.inicio_dia_util`, padrão ligado; Dec. 70.235/1972, art. 5º, parágrafo único, CTN, art. 210, parágrafo único, CPC, art. 224, §3º, e Súmula 310 do STF, por analogia). Desligado, o prazo começa no dia seguinte (Lei 9.784/1999, art. 66) ⚖️.
- O vencimento sai do motor de prazos do município (corridos ou úteis, feriados, prorrogação obrigatória para o dia útil), contando o dia do início como o 1º. Os **feriados nacionais** (fixos e os móveis pela Páscoa: Carnaval, Sexta-feira Santa e Corpus Christi) entram sozinhos; os municipais são cadastrados em Preferências. No **Auto de Infração**, o prazo de defesa fica congelado no ato (na emissão) e o vencimento é gravado na ciência. Exemplo: ciência no sábado 14/03, prazo de 10 dias corridos → começa na segunda 16/03 e vence em 25/03.
- Vale para a Intimação e para a **defesa do Auto**.

### 3.13 Regra congelada no ato (versão)

- Cada gravação da configuração de ciência gera uma **versão** (`dfp_ciencia_regras_versoes`, gravação única).
- Na emissão, o ato guarda a **regra** e a **versão** vigentes (`ciencia_regra`, `ciencia_regra_versao`, gravação única): mínimo, qualidades aceitas, meios, dias do edital, Mão Própria, poderes do procurador e colaborador no Auto. É a mesma regra impressa no PDF ("Formas de ciência").
- Mudar a preferência depois **não afeta** atos já emitidos (Lei 9.784/1999, art. 2º, parágrafo único, XIII). Se a regra mudar entre a geração do PDF e o registro, o servidor pede para gerar o PDF de novo.
- Exceção: a **admissão** de S1/A2 pelo decreto é aferida na data da confirmação (item 3.3).
- Cada ciência grava nível alcançado, mínimo exigido, natureza, qualidade, versão da regra e fundamento.

### 3.14 Gravação única, comprovante e validador

- A ciência, a trilha da entrega (`dfp_entregas`), as provas, as declarações e os comprovantes são de **gravação única**, com hash encadeado. Uma **âncora diária** por município (SHA-256 dos registros do dia) permite conferir depois que os registros daquele dia não mudaram; recomenda-se enviar as âncoras do mês à controladoria ou publicá-las.
- **Comprovante de Ciência e Entrega** (`<nº do ato>/CC`): PDF gerado no servidor uma única vez, com SHA-256, a partir dos dados do banco: fundamento, ato, sujeito passivo, meio, nível alcançado × mínimo ("atende"), data e regra da data, início e vencimento do prazo, recebedor (nome, CPF mascarado, qualidade), provas, evidências técnicas (IP truncado, navegador, geolocalização arredondada), cronologia completa e âncora do dia. Chama-se **comprovante**, e não certidão, porque não leva assinatura do órgão nesta versão.
- O **validador público** mostra a ciência (data, meio, nível × mínimo), a qualidade e as **iniciais** do recebedor, o início e o vencimento do prazo e o SHA-256 do comprovante. Em ciência a renovar: "os prazos dependem da nova ciência".

## 4. Transição e ciências a renovar

Ao aplicar a v2.11, o banco faz uma única vez:

1. **Configuração antiga:** retira as chaves `eletronica_tacita_dias`, `whatsapp_envio_gera_ciencia`, `nivel_minimo_recebedor` e `otp`. Quem tinha "nível mínimo do recebedor = avançada" passa a ter **N2** também no Termo de Orientação e na Notificação informativa.
2. **Regra congelada:** os atos que ainda não tinham regra recebem a versão vigente na migração.
3. **Links pendentes da v2.10:** expiram (evento "confirmação expirada" com o motivo da migração); documentos que estavam só "enviados" por e-mail/WhatsApp passam a **eletrônico sem confirmação**. Os links antigos de e-mail só mostram o documento ("substituído") e nunca registram ciência.
4. **Ciências a renovar:** em **Notificação** (não informativa), **Intimação** e **Auto** ainda não lançados, as ciências registradas por meio não vigente passam a **CIÊNCIA A RENOVAR**, e a chefia é avisada:
   - ciência tácita, WhatsApp-envio, recusa com testemunha, leitura digital e `LEGADO_*`;
   - e-mail ou WhatsApp "confirmados" da v2.10 (clique no link) e confirmação pessoal simples por CPF (sem via assinada, gov.br ou ICP).
5. **Agendamento:** a tarefa da ciência tácita é removida.
6. **Prazo de 30 dias** para cadastrar lei, artigo e decreto (item 3.3).

**Efeitos de "ciência a renovar"** (nada é apagado):
- a ciência antiga continua guardada, mas **não é vigente**: o prazo não serve para o Auto pela hipótese A;
- o Auto com ciência a renovar **não fica definitivo** e não é lançado;
- a revistoria continua;
- o fiscal faz **nova entrega por qualquer meio**; a nova ciência substitui a antiga no documento e fica ligada a ela (a anterior aparece no comprovante como "substituída por vício formal").

**Autos já lançados** com ciência por meio não vigente **não são alterados** pelo sistema: aparecem no relatório **Ciências a renovar** (chefia) como "lançados com ciência não vigente", para decisão da procuradoria no processo. O mesmo relatório lista os **autos derivados** (hipótese A) de intimações cuja ciência não é vigente.

**Renovação aberta pela chefia:** a chefia pode abrir a renovação de uma ciência vigente por vício formal (ex.: revogação do certificado do recebedor provada depois), com motivo de pelo menos 30 caracteres. Auto já lançado não pode ser renovado pelo app.

## 5. Configuração (Administração → Preferências → Ciência)

| Chave | Padrão | Limites | Observação |
|---|---|---|---|
| Fundamento: lei do Código de Posturas, artigo da ciência | vazio | texto (até 300) | **Obrigatórios** em produção ao fim da transição. Saem no ato, no edital e no comprovante |
| Fundamento: decreto do nível mínimo | vazio | texto | Sem ele: sem S1/gov.br do recebedor; gov.br/SEI do agente só na transição |
| Fundamento: lei de processo administrativo local | vazio | texto | Se houver, sai como base principal; a Lei 9.784/1999 fica subsidiária |
| Fundamento: lei do domicílio eletrônico | vazio | texto | Sem ela, não há domicílio eletrônico |
| Fundamento: edital logo após a recusa | não | sim/não | Só se a lei local autorizar |
| Meios | pessoal, AR, edital, eletrônico | — | Pessoal, AR e edital não podem ser retirados; domicílio eletrônico só com a lei; comparecimento sempre vale |
| Nível mínimo (5 tipos × PF/PJ) | item 3.2 | S1, N2, Q3 | Nunca abaixo do piso |
| Colaborador no Auto de PJ | exige gerente ausente | exige gerente ausente / não aceita | — |
| Procuração com poderes específicos | Auto | lista que contém o Auto | — |
| AR com Mão Própria (PF) | Auto | lista que contém o Auto | — |
| Dias do edital | 15 | 15 a 60 | — |
| Diligências mínimas (endereço incerto) | 2 | 2 a 5 | — |
| Prazo de confirmação eletrônica | 5 dias úteis | 3 a 10 | — |
| Validade do link eletrônico | 30 dias | 5 a 90 | Recomenda-se pelo menos o dobro do prazo de confirmação |
| Validade do QR presencial (S1) | 30 min | 5 a 240 | — |
| Prazo para enviar o termo gov.br/ICP | 24 h | 1 a 72 | — |
| Prazo para arquivar a via física | 5 dias | 1 a 30 | Referência da pendência "via física a arquivar" |
| Retenção dos dados pessoais | 8 anos | 5 a 30 | Ver `docs/CHECKLIST-JURIDICO-LGPD.md` |
| Prazo começa no 1º dia útil seguinte | sim | sim/não | Em Preferências → Prazos |
| Fim da transição | migração + 30 dias | só leitura | — |

Recusadas ao salvar: `eletronica_tacita_dias`, `whatsapp_envio_gera_ciencia`, `nivel_minimo_recebedor` e `otp` ("o Código de Posturas exige confirmação"). Cada alteração fica na auditoria com os valores antes e depois e gera nova versão da regra.

## 6. Bases legais

- **Código de Posturas do município:** artigo da ciência (pessoal, edital no Diário Oficial, AR ou meio eletrônico COM confirmação), cadastrado em `fundamento.lei_posturas` e `fundamento.artigo_ciencia`. A lei municipal de processo administrativo, se houver, prevalece.
- **Constituição Federal:** art. 5º, LIV e LV (devido processo legal, contraditório e ampla defesa) e XLV (a pena não passa da pessoa: Auto contra PF falecida); art. 37 (legalidade e publicidade).
- **Lei 9.784/1999** (subsidiária aos municípios — Súmula 633 do STJ): art. 2º, parágrafo único, VIII, X e XIII; art. 3º, II; art. 26, caput e §§1º, I a VI (conteúdo da intimação e do edital), 3º (meio que assegure a certeza da ciência), 4º (publicação oficial para domicílio indefinido) e 5º (comparecimento supre a falta ou irregularidade); art. 27 (o desatendimento não importa reconhecimento — base da declaração de que a ciência não implica concordância); art. 28 (atos que impõem deveres ou sanções devem ser intimados); art. 59 (recurso em 10 dias da ciência); art. 66 (contagem com exclusão do dia do começo; prorrogação).
- **Lei 14.063/2020:** art. 4º, I a III (assinatura simples, avançada e qualificada); art. 5º, caput (ato do ente fixa o nível mínimo), §1º, I (simples só em interação de menor impacto), II (avançada) e III (qualificada em qualquer interação). **Decreto federal 10.543/2020** como modelo para o decreto municipal, por analogia.
- **MP 2.200-2/2001**, art. 10, §1º (presunção de veracidade da ICP-Brasil) e §2º (outros meios de comprovar a autoria).
- **Lei 13.726/2018**, art. 3º, I e II: dispensa de reconhecimento de firma e de autenticação de cópia; o agente confere a assinatura com o documento de identidade.
- **Decreto 70.235/1972**, por analogia (a multa de posturas é receita não tributária do poder de polícia): art. 5º, parágrafo único (prazos só se iniciam ou vencem em dia de expediente); art. 23, I (pessoal, com assinatura do sujeito passivo, mandatário ou preposto), II (postal com prova de recebimento no domicílio), III (eletrônico com prova de recebimento), §1º (edital), §2º, II e IV (datas; o sistema afasta a presunção de 15 dias do AR sem data) e §3º (sem ordem de preferência).
- **CTN**, art. 127 (domicílio e domicílio eleito, para a origem do endereço do AR) e art. 210, parágrafo único (início do prazo em dia de expediente), por analogia. **Súmula 310 do STF** (intimação na sexta: prazo começa na segunda), por analogia.
- **CPC/2015**, de forma supletiva (art. 15) e por analogia: art. 75, VIII; art. 105 (poder específico para receber citação: exigido só no Auto); art. 224, §§1º e 3º (início no primeiro dia útil); art. 239, §1º (comparecimento espontâneo); art. 246, §§1º-A e 1º-B (meio eletrônico exige confirmação; sem ela, outro meio); art. 248, §§1º, 2º e 4º (postal: PF ao próprio; PJ a gerente ou funcionário de correspondência; portaria); art. 256, §3º (local incerto só após diligências, inclusive cadastros); arts. 408, 410, 411, 422 e 424 (documento particular e reproduções).
- **Código Civil:** art. 5º (maioridade); art. 47 (atos dos administradores obrigam a PJ); arts. 653 e 654 (mandato); arts. 1.172 e 1.178 (gerente; responsabilidade do preponente pelos atos dos prepostos no estabelecimento).
- **Súmula 414 do STJ** (edital só quando frustradas as demais modalidades) e **Súmula 429 do STJ** (citação postal exige AR), por analogia.
- **Súmula 9 do CARF:** ciência postal válida no domicílio, ainda que o recebedor não seja o representante. Fundamenta o AR recebido por terceiro no domicílio, de PF e de PJ, fora dos casos de Mão Própria.
- **STJ, EREsp 205.275/PR** (Corte Especial): teoria da aparência na citação postal de PJ recebida sem ressalva por funcionário. Precedente postal, usado por analogia no meio pessoal ⚖️ (confirmar a jurisprudência do tribunal local).
- **Súmula 312 do STJ** (notificações distintas da autuação e da penalidade), como princípio aplicável à Notificação de decisão.
- **Lei 11.419/2006**, art. 5º, §3º (ciência eletrônica tácita em 10 dias): **afastada** pela exigência de confirmação do Código de Posturas.
- **Lei 9.873/1999** (prescrição quinquenal e intercorrente da ação punitiva): referência para a retenção da prova e dos dados pessoais. ⚖️ **Atenção (v2.14):** a lei rege a ação punitiva **federal** e não se aplica a municípios (STJ, REsp 1.115.078/RS); o fundamento da retenção e da prescrição intercorrente está em revisão (seção 9 e quesitos Q-06 e Q-20).
- **Decreto 10.278/2020** (documento digitalizado): referência; por isso a via física original é guardada no M2.
- **LGPD (Lei 13.709/2018):** arts. 6º, III; 7º, II e III e §§3º e 4º; 9º; 11; 16, I; 23; 37; 46. **LAI (Lei 12.527/2011)**, art. 31.

## 7. Decisões para a procuradoria ⚖️

1. **Editar e publicar o decreto do nível mínimo** (Lei 14.063/2020, art. 5º), cobrindo os agentes (gov.br e SEI) e os administrados: S1 só em Termo de Orientação e Notificação meramente informativa; avançada (gov.br) nos demais; qualificada sempre. Modelo em `docs/MODELO-DECRETO-NIVEL-MINIMO.md`. Cadastrar em Preferências antes do fim da transição (30 dias).
2. **Confirmar o artigo do Código de Posturas sobre a ciência** e informar se há lei municipal de processo administrativo, que prevalece sobre a Lei 9.784/1999.
3. **Validar que as ciências da v2.10 em meio não vigente** (`LEGADO_*`, tácita, WhatsApp-envio e confirmação simples ou clique em Intimação, Auto e Notificação) sejam tratadas como **ciência a renovar**. Decidir, caso a caso, sobre os autos já lançados e os autos derivados (hipótese A) dessas intimações.
4. **Validar a aceitação da assinatura gov.br do agente** durante a transição sem decreto, ou exigir ICP desde já.
5. **AR de PF:** confirmar Mão Própria obrigatória só no Auto (padrão) e a aceitação de terceiro no domicílio nos demais tipos (Súmula 9 do CARF), ou ampliar a Mão Própria.
6. **Procurador:** confirmar a exigência de poderes específicos só no Auto (padrão) e a aceitação de procuração particular sem firma reconhecida, com conferência pelo agente (Lei 13.726/2018).
7. **Colaborador no Auto de PJ:** manter "exige gerente ausente" (padrão) ou adotar "não aceita". Confirmar os precedentes de teoria da aparência para entrega pessoal (o EREsp 205.275/PR é postal).
8. **Edital:** confirmar os 15 dias; a exigência cumulativa de AR frustrado + tentativa pessoal (mais rígida que o Dec. 70.235/1972, art. 23, §1º); o veículo (Diário Oficial do município); o conteúdo do extrato; o CNPJ completo de empresário individual; e a forma do ato de autorização (hoje o sistema exige a fundamentação da chefia **e** o despacho assinado anexado ou o protocolo SEI).
9. **Auto contra PF falecida:** confirmar o arquivamento (CF, art. 5º, XLV) em vez de intimar o espólio. Intimação de obrigação ligada ao imóvel: novo ato contra sucessor, possuidor ou proprietário.
10. **Prazo de confirmação eletrônica** de 5 dias úteis (o CPC usa 3) e validade do link de 30 dias.
11. **Início do prazo no primeiro dia útil seguinte à ciência** (padrão), por analogia ao Dec. 70.235/1972, art. 5º, parágrafo único, e à Súmula 310 do STF, ou contagem pura do art. 66 da Lei 9.784/1999.
12. **Notificação "meramente informativa"** impressa no ato: confirmar que a marca afasta a abertura de prazo e que basta S1. Sem a marca, vale N2.
13. **Estrangeiro sem CPF:** aceitar RNM ou passaporte, só com via física assinada (M2).
14. **QSA de dados abertos** como diligência suficiente para conferir o representante legal no pessoal e no remoto, com ato constitutivo e e-CNPJ como alternativas.
15. **Retenção dos dados pessoais** (8 anos, padrão) e tabela de temporalidade da via física (mínimo de 5 anos após o encerramento).
16. **Viabilidade de assinar o comprovante** com certificado do órgão (e-CNPJ ou selo), o que o converteria em certidão.
17. **Domicílio eletrônico:** só com lei. Se a lei local prever ciência tácita do domicílio, avaliar a compatibilidade com o "com confirmação" do Código de Posturas (fora desta versão).

## 8. Fora do escopo e por quê

- **Login Único gov.br (OIDC) para identificar o recebedor** sem baixar e assinar arquivo: exige credenciamento do município no gov.br, que o protótipo não tem. O método de identificação ficou plugável.
- **Código (OTP) por e-mail para o recebedor confirmar a ciência:** descartado, não adiado. O código iria para a mesma caixa do link, ou para um e-mail digitado pelo fiscal, e não acrescentaria fator independente. (Não confundir com o código por e-mail que o **servidor** usa para alterar a própria senha no app.)
- **API oficial de WhatsApp ou SMS:** sem contrato no protótipo. O WhatsApp segue manual (wa.me) e, por isso, sempre exige N2.
- **Consulta online de revogação (LCR/OCSP)** dos certificados do recebedor: exige infraestrutura e listas atualizadas. Fica gravado `revogacao_consultada = false`, e a chefia pode renovar a ciência se a revogação anterior for provada.
- **Assinatura do comprovante com certificado do órgão e carimbo do tempo ICP:** dependem de certificado e contrato do município. Até lá, o documento é "comprovante", com integridade pelo SHA-256 e pela âncora diária.
- **Integração com os Correios** (rastreamento e AR digital por API): exige contrato. O registro é manual, com imagens e print do rastreamento com SHA-256.
- **Integração com cadastro mobiliário ou imobiliário:** varia por município. A origem do endereço e do canal é declarada e evidenciada.
- **Procurador e colaborador remotos** (procuração enviada pela página pública, com fila de conferência): exigiria fila e prazo de análise. O remoto aceita o titular e o representante conferido (QSA ou e-CNPJ).
- **Domicílio eletrônico integrado e a sua ciência tácita:** não há lei nem sistema. Fica o registro manual pela chefia, só com a lei.
- **Biometria facial, selfie ou guarda de imagem do documento do titular:** dado sensível (LGPD, art. 11).
- **Reescrever as linhas antigas da trilha para tirar o CPF:** quebraria a gravação única e os hashes que servem de prova. Substituído por restrição de leitura e por dados pessoais cifrados nas linhas novas (ver `docs/CHECKLIST-JURIDICO-LGPD.md`).
- **Emissão automática da Notificação de decisão** a partir do Contencioso: é outra entrega. Aqui só se garante que toda Notificação não informativa exige N2.
- **Assinatura desenhada na tela:** abolida na v2.10 e não reintroduzida.

## 9. Cobrança do auto e integração com o e-Cidade e o SEI (v2.14)

As regras abaixo são aplicadas **no banco** (migrações `20261213000200_integracao_cobranca.sql` e `20261213000300_integracao_sei.sql`). Os itens com ⚖️ dependem de parecer: perguntas fechadas, o que o sistema faz hoje e o parâmetro que muda estão em `docs/integracao/PARECER-PROCURADORIA-QUESITOS.md` (número do quesito entre parênteses).

### 9.1 Quando o auto pode ser cobrado (constituição definitiva)

| Fundamento | Quando | Data da constituição |
|---|---|---|
| **Revelia** | Ciência vigente, prazo de defesa vencido, nenhuma defesa tempestiva, **carência de protocolo** cumprida e, se a lei exigir, termo de revelia registrado | Dia seguinte ao fim do prazo de defesa |
| **Sem recurso** | Decisão de 1ª instância desfavorável (improcedente ou parcial) **+ ciência da decisão** + prazo de recurso vencido sem recurso tempestivo + carência cumprida + sem reexame pendente | Dia seguinte ao fim do prazo de recurso |
| **Decisão final** | Decisão de última instância desfavorável **+ ciência da decisão** | Data da ciência da decisão |

- **Gravação única** por versão (`dfp_auto_constituicao`): data, fundamento, valor definitivo, vencimento, data-base e exercício. Só é anulada (com auditoria) se a situação mudar (defesa tempestiva registrada depois, ciência renovada, anulação, substituição de valor).
- **Não constitui** se: auto cancelado, retificado ou rascunho; assinatura não validada; contencioso em análise; defesa ou recurso intempestivo sem juízo de conhecimento; decisão parcial sem valor resultante; suspensão judicial ou óbito registrado; **petição no SEI a conferir** (seção 9.5).
- **Carência de protocolo** (J1): depois do prazo, espera `carencia_protocolo_dias_uteis` (padrão 10) antes de constituir, para a defesa postada ou protocolada no prazo chegar ⚖️ (Q-04).
- **Tempestividade:** defesa ou recurso protocolado até o vencimento é tempestivo e suspende. Fora do prazo, não suspende e fica **pendente de conhecimento** até a autoridade decidir (Lei 9.784/1999, art. 63). Por padrão vale a data do recebimento; a data da postagem só com `tempestividade_pela_postagem` ⚖️ (Q-04).
- **Ciência da decisão:** registrada pela chefia (data e meio: pessoal, AR, edital, eletrônico, comparecimento, domicílio eletrônico), de gravação única; o prazo de recurso é calculado pelo motor de prazos do município (`recurso_dias`, corridos ou úteis). Nesta versão, a ciência da decisão **não passa** pelo fluxo de entrega com nível mínimo usado na ciência do auto.
- **Decisão:** parcial exige o **valor resultante**; agravamento exige ciência prévia ao recorrente (Lei 9.784/1999, art. 64, parágrafo único); procedente anula o auto (e pede o cancelamento do débito, se houver); a autoridade de cada instância é conferida (`autoridades`).
- **Prescrição intercorrente** ⚖️ (Q-06): sem lei municipal cadastrada, **não há** rótulo "PRESCRITO" — só "alerta de razoável duração" depois de `alerta_parado_dias` (CF, art. 5º, LXXVIII; STJ, Tema 1.294).

### 9.2 Valor, vencimento e dados do devedor

- **Valor definitivo:** o resultante da última decisão de mérito ou da revisão (Lei 9.784/1999, art. 65), senão o originário. O valor originário vem do número informado na emissão; se só existir no texto do auto, a chefia **confirma** antes da constituição (`VALOR_A_CONFIRMAR`). ⚖️ O cálculo do valor pelo servidor a partir da tabela vigente está na fila de evolução (parecer técnico, item 15).
- **Vencimento** ⚖️ (Q-03): modo **A** (padrão) = fim do prazo que tornou o auto definitivo, **sem** prazo mínimo inventado; modo **B** = notificação para pagar em `pagamento_dias` depois da constituição. `pagamento_minimo_dias` só com resposta da Procuradoria (J2).
- **Encargos** ⚖️ (Q-02): o DFP **não calcula** juros, multa de mora nem correção; quem calcula é o e-Cidade, pela regra da receita. **Sem `fundamento.lei_encargos`, o lançamento real não liga.**
- **Data-base** do valor: a da constituição (padrão) ou a da conversão da unidade de referência (`data_base_valor`) ⚖️ (Q-18). **Exercício:** ano da constituição.
- **Devedor:** só o autuado, com CPF/CNPJ válido, nome completo e domicílio estruturado com código IBGE (LEF, art. 2º, §5º, I). O endereço do **local da infração** nunca vira domicílio do cadastro (CGM) no e-Cidade; do aparelho só valem o local do ato e o domicílio declarado pelo autuado (que consta do auto assinado); outras origens só valem confirmadas pela chefia.

### 9.3 Situações da cobrança

`AGUARDANDO → ENVIADO → LANÇADO → PAGO | PARCELADO | COBRANÇA ADMINISTRATIVA | DÍVIDA ATIVA | EXTINTO`; dívida ativa → protesto, execução fiscal, parcelamento, pagamento ou extinção; qualquer situação ativa ↔ suspensão judicial; PAGO e EXTINTO são finais.

- **Lançado, dívida ativa e pago só com retorno do e-Cidade** (B-07, B-09). À mão, com o e-Cidade integrado, a chefia só registra protesto e suspensão judicial (atos da Procuradoria).
- Sem e-Cidade integrado (ou no modo manual): **só auto definitivo** tem cobrança; dívida ativa exige **número e data da inscrição**; execução fiscal e protesto exigem a **CDA**; pago exige a data; extinto exige o motivo.
- **Anulação ou redução depois do lançamento:** cancelamento pela trilha oficial do e-Cidade (tipo 1, "Normal") e, na redução, novo lançamento; débito pago → restituição é rito próprio; débito parcelado, inscrito, protestado ou ajuizado → **ato da Procuradoria** (LEF, art. 2º, §3º), com o texto do ofício pronto.
- O DFP **não inscreve** em dívida ativa: reflete a inscrição feita pelo órgão competente ⚖️ (Q-17).

### 9.4 Parâmetros da cobrança (`tenants.settings.cobranca`)

Leitura pela chefia (`dfp_cobranca_parametros`, que lista o que falta configurar); gravação só pelo administrador (`dfp_admin_salvar_cobranca`, com auditoria antes e depois).

**Tela (2.14.0):** Administração → **Integrações** → aba **Parâmetros da cobrança** (aparece com o módulo do e-Cidade ou do contencioso). O quadro **"Falta configurar:"** lista o que ainda falta. Grupos: **Fundamento legal** (leis e artigos, incluindo a "Lei dos encargos do crédito não tributário"), **Prazos** (recurso, instâncias, pagamento, carência, alerta de processo parado, prescrição intercorrente e as opções de dias úteis, termo de revelia, defesa pela data da postagem e recurso de ofício) e **Proteção de dados**. O administrador grava em **Salvar parâmetros**; a chefia só lê ("Só o administrador altera os parâmetros."). Fonte: `app/integracoes.js`, `parametrosView`.

| Chave | Padrão | Limites | Quesito |
|---|---|---|---|
| `fundamento.lei_encargos` | vazio | texto até 300 | Q-02 — **obrigatória para o lançamento real** |
| `fundamento.lei_posturas`, `artigo_defesa`, `artigo_recurso`, `artigo_pagamento`, `lei_processo_administrativo` | vazio | texto até 300 | — |
| `fundamento.lei_prescricao_intercorrente` | vazio | texto até 300 | Q-06 |
| `fundamento.lei_valor_minimo_inscricao`, `ato_orgao_inscricao`, `ato_autoriza_rotina_inscricao` | vazio | texto até 300 | Q-17 |
| `fundamento.parecer_procuradoria` | vazio | texto até 300 | número e data do parecer |
| `prazos.pagamento_modo` | `A` | `A` / `B` | Q-03 |
| `prazos.pagamento_dias` | 30 | 1 a 365 | Q-03 |
| `prazos.pagamento_minimo_dias` | vazio | 1 a 90 | Q-03 |
| `prazos.carencia_protocolo_dias_uteis` | 10 | 0 a 30 | Q-04 |
| `prazos.tempestividade_pela_postagem` | não | sim/não | Q-04 |
| `prazos.recurso_dias`, `recurso_uteis` | 10, não | 1 a 90 | Q-16 |
| `prazos.instancias` | 2 | 1 ou 2 | Q-16 |
| `prazos.recurso_oficio`, `recurso_oficio_valor_minimo` | não, vazio | — | Q-16 |
| `prazos.termo_revelia` | não | sim/não | Q-16 |
| `prazos.decadencia_punitiva_anos` | 5 | 1 a 20 | — |
| `prazos.alerta_parado_dias` | 365 | 30 a 3.650 | Q-06 |
| `prazos.prescricao_intercorrente_dias` | vazio | 30 a 3.650 (só com a lei) | Q-06 |
| `autoridades.instancia_1` / `instancia_2` | coordenador, diretor, admin / diretor, admin | papéis | Q-16 |
| `valores_minimos.inscricao`, `protesto`, `ajuizamento` | vazio | número ou vazio | Q-17 |
| `data_base_valor` | `CONSTITUICAO` | `CONVERSAO` / `CONSTITUICAO` | Q-18 |
| `notificar_pagamento` | não | sim/não | Q-03 |
| `lgpd.compartilhamento_registrado` | não | sim/não | registro no inventário (P-12) |
| `lgpd.aviso_privacidade_versao` | `PRIVACIDADE_V1` | até 40 caracteres | — |
| `lgpd.outbox_retencao_dias` | 30 | 7 a 3.650 | Q-20 |

### 9.5 Parâmetros do SEI e do e-Cidade com efeito jurídico

| Onde | Chave | Padrão | Efeito | Quesito |
|---|---|---|---|---|
| Conector SEI | `hipoteses.PF` | — | Hipótese "Informação Pessoal" (LAI, art. 31) para PF e comprovante de ciência. Sem ela, nada é gravado no SEI | — |
| Conector SEI | `hipoteses.PJ` / `nivel_acesso` | — / `"1"` | Acesso de documentos de PJ: hipótese própria **ou** público (`"0"`). **Sem decisão, nenhuma escrita automática no SEI.** Nunca "Informação Pessoal" para PJ; sigiloso nunca é o padrão | Q-08 |
| Conector SEI | `interessado_pf_nome`, `interessado_com_documento` | não, não | Nome de PF e CNPJ de PJ em Interessados | Q-08 |
| Conector SEI | `estrategia_assinatura` | `externo_assinado_dfp` | PDF assinado no DFP (gov.br/ICP) como documento externo, ou documento gerado e assinado no SEI | Q-10 |
| Conector SEI | `andamentos` | ciência, contencioso, cancelamento, cobrança | Fatos que viram andamento no processo | — |
| Rotina do SEI | conferência de petição | ligada com PULL/DIRETO | Petição no SEI depois da ciência segura a revelia (`VERIFICAR_PETICAO`) | Q-07 |
| Conector e-Cidade | `origem_preferida` + `parecer_origem` | `CGM` | Débito pela inscrição ou matrícula só com o parecer (a troca de titular transfere o débito) | Q-05 |
| Conector e-Cidade | `cgm.criar_se_ausente` | não | Criação de cadastro no e-Cidade (também travada pelo DBA) | — |
| Conector e-Cidade | `cgm.enviar_contatos` | **sempre** não | Telefone e e-mail nunca vão ao e-Cidade (a CDA os imprime) | — |
| Conector e-Cidade | `aceita_cnpj_alfanumerico` | não | CNPJ com letras vai para lançamento manual até o e-Cidade suportar | — |
| Conector e-Cidade | `dry_run`, `homologado_em` | simulação | Nada é gravado no e-Cidade antes da ata de homologação | — |

### 9.6 Decisões para a procuradoria (v2.14) ⚖️

Ver `docs/integracao/PARECER-PROCURADORIA-QUESITOS.md`. **Urgente:** Q-01, base legal do meio eletrônico de ciência em Niterói (art. 492 da Lei 2.624/2008): até a resposta, recomenda-se retirar o meio eletrônico em Preferências → Ciência → Meios.

## Revisão adversarial da v2.11 (regras endurecidas)

- **Natureza do sujeito sem CPF/CNPJ:** o fiscal informa se é pessoa física ou jurídica (o servidor recusa a emissão sem isso); com CPF é PF, com CNPJ é PJ.
- **Provas da entrega:** cada arquivo (via assinada, procuração, AR, página do DO etc.) tem de ser do próprio documento e enviado por quem registra.
- **AR:** "é o titular" só se o nome de quem assinou for o do destinatário; um AR aceita um único resultado (recebido ou devolvido).
- **Confirmação eletrônica:** ato de pessoa física sem CPF não aceita a confirmação simples (S1) — só o Termo assinado com gov.br/ICP pelo titular de nome idêntico; representante de PJ a distância só com o QSA conferido pelo servidor para o CPF do certificado; colaborador só por canal cadastrado oficialmente.
- **Renovação:** não se renova a ciência de intimação que já fundamentou Auto da hipótese A sem antes decidir o Auto (cancelar/retificar ou levar à procuradoria).
- **Ciência só em ato válido:** documento cancelado, retificado ou sem assinatura válida não recebe ciência, nem por comparecimento.
