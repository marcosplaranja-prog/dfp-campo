# Quesitos para a Procuradoria — DFP Campo 2.14 (cobrança no e-Cidade, SEI e ciência)

**Para:** Procuradoria-Geral do Município (com cópia à Controladoria e ao Encarregado de Dados, onde indicado).
**De:** coordenação da implantação do DFP Campo.
**Natureza:** pedido de parecer. Este documento **não é parecer jurídico** e não afirma a validade de nenhum ato. Ele descreve, para cada pergunta, o que o sistema faz hoje e o que muda conforme a resposta.

## Como usar
- Cada quesito tem: **contexto** curto, **pergunta fechada**, **o que o sistema faz hoje** (enquanto não há resposta) e **o parâmetro que muda** conforme a resposta.
- Responda por quesito: "sim", "não" ou a opção indicada, com o fundamento (lei, artigo, decreto). O administrador do DFP cadastra o fundamento no campo indicado.
- Ordem de prioridade: **Q-01 é urgente**. Q-02 a Q-08 condicionam a operação da 2.14. Q-09 a Q-20 fixam regras que o software aplica.
- Onde está "exige evolução do software", a resposta muda regra que ainda não é configurável: o pedido entra na fila de desenvolvimento.
- Referências técnicas: `docs/INTEGRACAO-ECIDADE.md`, `docs/INTEGRACAO-SEI.md`, `docs/PARAMETROS-JURIDICOS.md`.

| # | Tema | Prioridade | Bloqueia hoje |
|---|---|---|---|
| Q-01 | Base legal do meio eletrônico de ciência em Niterói | **URGENTE** | Não bloqueia: o meio está **ligado** — é esse o risco |
| Q-02 | Lei dos encargos do crédito não tributário | Alta | **Sim**: o lançamento real no e-Cidade não liga |
| Q-03 | Vencimento do pagamento e prazo mínimo | Alta | Não (usa o modo A, sem prazo mínimo) |
| Q-04 | Tempestividade: postagem × recebimento | Alta | Não (usa o recebimento + carência de 10 dias úteis) |
| Q-05 | Origem do débito pela inscrição ou matrícula | Média | Não (usa o CGM do autuado) |
| Q-06 | Prescrição intercorrente | Média | Não (só alerta) |
| Q-07 | Revelia × petição no SEI | Média | Segura a revelia enquanto a conferência está pendente |
| Q-08 | Hipótese legal de documentos de pessoa jurídica no SEI | Alta | **Sim**: nenhuma escrita automática no SEI |
| Q-09 a Q-15 | Assinatura, hora do prazo, recusa, Q3, provas | Média | — |
| Q-16 a Q-20 | Complementares da cobrança | Média | — |

---

## Q-01 — URGENTE — Base legal do meio eletrônico de ciência em Niterói

**Contexto.** O art. 492 da Lei 2.624/2008 (Código de Posturas de Niterói), pelo texto obtido por busca e sem as alterações posteriores confirmadas, prevê três formas de intimação: pessoal provada com assinatura, postal ou telegráfica com prova de recepção, e edital. O DFP vem com o meio **eletrônico com confirmação** ligado por padrão (`supabase/migrations/20261208000100_ciencia_nivel_minimo_parte1.sql:534`), e a configuração de Niterói não o desliga. A primeira ciência válida é **definitiva** (gravação única). Se o recebedor confirmar primeiro pelo link do e-mail, essa passa a ser a ciência do auto. Se a lei não admitir esse meio, o auto pode ser anulado. Niterói tem o Decreto 14.640/2022, que diz regulamentar a Lei 14.129/2021 (arts. 42-43 exigem **opção do usuário** pelo meio eletrônico).

**Perguntas.**
- **(a)** O art. 492 da Lei 2.624/2008, com as alterações vigentes, admite o meio eletrônico como forma de intimação de Intimação e Auto de Infração? **Sim / Não.**
- **(b)** O Decreto 14.640/2022 adota os arts. 42 e 43 da Lei 14.129/2021, e um decreto basta para admitir o meio eletrônico diante do Código de Posturas? **Sim / Não.**
- **(c)** O Termo de Ciência assinado pelo recebedor com gov.br ou certificado ICP-Brasil vale como "intimação pessoal provada com a sua assinatura"? **Sim / Não.**

**O que o sistema faz hoje.** O meio eletrônico com confirmação está disponível em todos os tipos de ato. A administração pode **retirar o meio eletrônico do município inteiro** em Preferências → Ciência → Meios (`tenants.settings.ciencia.meios`). Isso vale para todos os tipos, inclusive o Termo de Orientação: ainda não há configuração por tipo de ato. **Recomendação técnica:** retirar o meio eletrônico em Niterói até a resposta.

**Parâmetro que muda.**

| Resposta | Efeito |
|---|---|
| (a) ou (b) **Sim** | Manter `ELETRONICO_CONFIRMADO` em `ciencia.meios`. Cadastrar o fundamento em `fundamento.lei_posturas` / `artigo_ciencia`. Se valer (b), registrar a opção do usuário (exige evolução do software: hoje a "origem do canal" aceita cadastro mobiliário e CNPJ/Receita, que não são opção do usuário) |
| (a) e (b) **Não** | Retirar `ELETRONICO_CONFIRMADO` de `ciencia.meios`. Configuração por tipo (manter no Termo de Orientação) e modo "aviso eletrônico sem efeito de ciência" exigem evolução do software (parecer técnico, prioridade 0, item 1) |
| (c) **Sim** | A entrega pessoal com Termo assinado (gov.br/ICP) continua valendo como pessoal |
| (c) **Não** | Na entrega pessoal, só a via assinada à mão (M2) ou certificado ICP do próprio Termo, conforme a resposta; ajuste do nível mínimo em Preferências → Ciência |

---

## Q-02 — Lei dos encargos do crédito não tributário (J2)

**Contexto.** A CDA precisa indicar o termo inicial e a forma de calcular juros e encargos e, na atualização, o fundamento legal (LEF, art. 2º, §5º, II e IV). Quem calcula os encargos é o e-Cidade, pela regra da receita (`tabrec.k02_codjm`, `tabrecregrasjm`, `procedparag.v80_docmetcalculo`). O STF (Tema 1.217) limitou à Selic os índices municipais para créditos **fiscais**; a extensão à multa de posturas não está assentada.

**Pergunta.** Qual lei municipal rege a atualização, os juros e a multa de mora do crédito **não tributário** (multa de posturas)? A regra configurada no e-Cidade para a receita da integração está de acordo com ela e **não supera a Selic**? **Informe a lei e o artigo; Sim / Não para a Selic.**

**O que o sistema faz hoje.** O DFP **não calcula** encargos: envia o valor originário, a data-base e o vencimento. **Sem a lei cadastrada, o lançamento real no e-Cidade não liga** (`app.integracao_bloqueios_operacao`, migração 0100). O diagnóstico do agente mostra, para cada receita autorizada, o código de juros e multa e se há regra vigente, para a Fazenda conferir.

**Parâmetro que muda.** `cobranca.fundamento.lei_encargos` (texto até 300 caracteres). Se a regra do e-Cidade não estiver conforme, a Fazenda ajusta `tabrecjm`/`tabrecregrasjm` antes da homologação.

---

## Q-03 — Vencimento do pagamento e prazo mínimo (P-03)

**Contexto.** Há dois modelos: **A** "pagar ou defender-se em N dias" (o vencimento coincide com o fim do prazo de defesa ou de recurso) e **B** "depois da decisão definitiva, notificação para pagar em N dias". No modelo A, quando a constituição só é gravada depois do prazo (carência, conferência de petição), o débito pode nascer **vencido**. Adiar o vencimento por conta própria afasta encargos devidos; não adiar cobra encargos de um débito que o autuado não pôde pagar em dia.

**Perguntas.**
- **(a)** O Código de Posturas adota o modelo **A** ou **B**? Em B, quantos dias e contados como?
- **(b)** No modelo A, se o vencimento já passou na data da constituição, aplica-se um prazo mínimo para pagamento? **Sim (quantos dias) / Não.**
- **(c)** O DFP deve gerar a notificação de cobrança no modelo B? **Sim / Não.**

**O que o sistema faz hoje.** Modelo **A**, **sem** prazo mínimo (`pagamento_minimo_dias` vazio): o vencimento é o fim do prazo que tornou o auto definitivo (`app.auto_vencimento_pagamento`, migração 0200).

**Parâmetro que muda.** `cobranca.prazos.pagamento_modo` (`A`/`B`), `pagamento_dias` (1 a 365, padrão 30), `pagamento_minimo_dias` (1 a 90, padrão vazio), `cobranca.notificar_pagamento` (padrão falso).

---

## Q-04 — Tempestividade: data da postagem × data do recebimento (J1)

**Contexto.** A defesa pode chegar por papel, Correios ou peticionamento no SEI e é registrada à mão no DFP. Uma defesa postada no último dia pode chegar depois. Se o auto for constituído e lançado nesse intervalo, há risco de cerceamento de defesa.

**Perguntas.**
- **(a)** Para a tempestividade da defesa e do recurso, vale a data da **postagem** (ou do protocolo na origem) ou a do **recebimento** pelo órgão?
- **(b)** A carência de **10 dias úteis** depois do prazo, antes de constituir o auto, é adequada? **Sim / Não (quantos dias).**

**O que o sistema faz hoje.** Vale a data do **recebimento** (`tempestividade_pela_postagem` falso). O auto só é constituído depois de **10 dias úteis** do fim do prazo (situação "carência de protocolo"). A data da postagem pode ser registrada no contencioso (`protocolado_em_origem`), mas só conta se o parâmetro for ligado.

**Parâmetro que muda.** `cobranca.prazos.tempestividade_pela_postagem` (sim/não) e `cobranca.prazos.carencia_protocolo_dias_uteis` (0 a 30, padrão 10).

---

## Q-05 — Origem do débito pela inscrição municipal ou matrícula (E4)

**Contexto.** No e-Cidade, débito ligado à inscrição (ou ao imóvel) **muda de devedor** quando a inscrição troca de titular: um gatilho oficial regrava o CGM do débito. A multa de posturas é sanção pessoal do autuado, e a CDA não pode trocar o sujeito passivo (Súmula 392/STJ). Ligar só ao CGM do autuado evita isso, mas o débito não aparece na consulta pela inscrição.

**Pergunta.** A multa de posturas pode ser lançada vinculada à **inscrição municipal** (ou à matrícula do imóvel) do autuado, sabendo que a troca de titular transfere o débito no e-Cidade? **Sim / Não.**

**O que o sistema faz hoje.** Lança **só pelo CGM** do autuado (`origem_preferida = CGM`; no e-Cidade, `origens_permitidas = ["CGM"]`). Se alguém ligar a inscrição, o pacote só usa se o autuado for o titular ativo e a reconciliação acusa `TITULAR_ALTERADO` quando o titular mudar.

**Parâmetro que muda.** Se **Sim**: no conector, `origem_preferida = INSCRICAO_SE_TITULAR` (ou `MATRICULA_SE_PROPRIETARIO`) **com** `parecer_origem` (número e data deste parecer — o banco recusa sem ele); no e-Cidade, o DBA inclui `INSCRICAO` em `origens_permitidas`. Se **Não**: nada muda.

---

## Q-06 — Prescrição intercorrente no processo administrativo (A8)

**Contexto.** A Lei 9.873/1999 não se aplica a municípios (STJ, REsp 1.115.078/RS) e, pelo Tema 1.294 do STJ (dez/2025), o Decreto 20.910/1932 não serve de referência para a prescrição intercorrente administrativa estadual ou municipal. Sem lei municipal, não há prescrição intercorrente administrativa.

**Pergunta.** Niterói tem lei que preveja prescrição intercorrente no processo administrativo de posturas? **Sim (lei, artigo, prazo e marco interruptivo) / Não.**

**O que o sistema faz hoje.** Sem lei cadastrada, o rótulo "PRESCRITO" **não aparece**: o painel mostra "alerta de razoável duração" quando o processo fica parado por mais de 365 dias (`alerta_parado_dias`), sem efeito jurídico. O antigo padrão de 1.095 dias deixou de ser usado sem lei.

**Parâmetro que muda.** Se **Sim**: `cobranca.fundamento.lei_prescricao_intercorrente` + `cobranca.prazos.prescricao_intercorrente_dias` (30 a 3.650; o banco recusa o prazo sem a lei). Se **Não**: ajustar só `alerta_parado_dias` (30 a 3.650), se quiser.

---

## Q-07 — Revelia × petição no SEI

**Contexto.** Com o SEI integrado, perto do fim do prazo de defesa o DFP procura no processo documentos incluídos por usuário externo (peticionamento) depois da ciência. Enquanto essa conferência estiver pendente, ou se houver petição, a constituição por revelia **espera**. Se o agente do SEI parar, a revelia espera indefinidamente.

**Perguntas.**
- **(a)** Petição incluída no processo SEI pelo autuado, depois da ciência e dentro do prazo, deve ser tratada como defesa até a chefia conferir? **Sim / Não.**
- **(b)** Se a conferência no SEI não puder ser feita (sistema indisponível), a constituição por revelia deve esperar ou pode seguir só com a carência de protocolo (Q-04)? **Esperar / Seguir.**

**O que o sistema faz hoje.** (a) Sim: abre a pendência `VERIFICAR_PETICAO` e não constitui. (b) Espera. No modo SEI MANUAL não há conferência automática: vale só a carência.

**Parâmetro que muda.** Se (b) = **Seguir**: exige evolução do software (prazo máximo de espera da conferência). Hoje não há parâmetro.

---

## Q-08 — Hipótese legal de documentos de pessoa jurídica no SEI (S3)

**Contexto.** O DFP grava no SEI os autos e intimações como **restritos** com a hipótese "Informação Pessoal" (LAI, art. 31) quando o autuado é pessoa física. O art. 31 protege informação de **pessoa natural**; não serve para pessoa jurídica. Atos administrativos são, em regra, públicos; documento preparatório tem acesso a partir do ato decisório (LAI, art. 7º, §3º).

**Pergunta.** Documentos (auto, intimação, notificação) de autuado **pessoa jurídica** devem entrar no SEI como **(1) públicos**, **(2) restritos com outra hipótese legal** (qual?) ou **(3) restritos como documento preparatório até a decisão definitiva**? (Com a Controladoria e o Encarregado de Dados.)

**O que o sistema faz hoje.** Sem decisão, o conector SEI (PULL ou DIRETO) **não grava nada** no SEI — nem documento de pessoa física (`app.sei_conferir_config`, migração 0300). O modo MANUAL não é afetado: o pacote mostra o nível de acesso "a definir" para PJ. "Informação Pessoal" nunca é usada para PJ; sigiloso nunca é o padrão. O comprovante de ciência é sempre restrito (traz dados do recebedor).

**Parâmetro que muda.** (1) `nivel_acesso: "0"` (só PJ fica pública; PF continua restrita). (2) ou (3) `hipoteses.PJ` = ID da hipótese da instância (lista do "Testar e descobrir").

---

## Q-09 — Assinatura gov.br (avançada) do agente fiscal no auto de infração

**Contexto.** O DFP aceita a assinatura do fiscal com certificado ICP-Brasil (qualificada) sempre, e com gov.br (avançada) ou SEI se houver o decreto do nível mínimo (Lei 14.063/2020, art. 5º). Sem o decreto, gov.br e SEI do fiscal são aceitos só durante a transição. O "decreto" hoje é qualquer texto não vazio na configuração.

**Pergunta.** A assinatura **avançada gov.br** do agente é suficiente para o **auto de infração**, ou o auto exige assinatura **qualificada** (ICP-Brasil)? **Avançada basta / Exige qualificada.**

**O que o sistema faz hoje.** Aceita gov.br do agente com o decreto cadastrado (ou na transição).

**Parâmetro que muda.** `ciencia.fundamento.ato_nivel_minimo` (número, data e Diário Oficial do decreto — exigir os três é evolução do software). "Exige qualificada" para o auto: exige evolução do software (nível mínimo do agente por tipo de ato).

---

## Q-10 — Equivalência do login e senha do SEI

**Contexto.** No SEI, o documento gerado pode ser assinado por login e senha, gov.br ou certificado. O serviço web do SEI **não informa a modalidade** usada. Documento externo (PDF do DFP) é **autenticado** no SEI, não assinado. O regulamento do SEI-Niterói (Decreto 589/2025 e atos do grupo de trabalho) não foi obtido.

**Perguntas.**
- **(a)** A assinatura do fiscal **no SEI por login e senha** equivale, para o auto de infração, à assinatura avançada exigida pelo decreto do nível mínimo? **Sim / Não.**
- **(b)** O auto deve continuar assinado no DFP (gov.br/ICP no PDF, que entra no SEI como documento externo) ou deve ser gerado e assinado no SEI? **No DFP / No SEI.**

**O que o sistema faz hoje.** Estratégia padrão: assinatura no DFP (`externo_assinado_dfp`). A assinatura no SEI (`gerado_bloco_sei`) é opcional, exige o decreto e confere a sigla do fiscal, mas não sabe a modalidade.

**Parâmetro que muda.** Conector SEI: `estrategia_assinatura` (`externo_assinado_dfp` / `gerado_bloco_sei`). Se (a) = Não, manter `externo_assinado_dfp`.

---

## Q-11 — Qual hora vale para o prazo

**Contexto.** A emissão offline grava a data e a hora do **aparelho** do fiscal; o servidor registra a hora em que recebe. A hora do aparelho pode estar errada ou ser manipulada. Na ciência pessoal com Termo assinado, eletrônica e por QR, vale a hora do **servidor**; na via assinada à mão, a data escrita no recibo.

**Pergunta.** Para os efeitos do ato (data da lavratura, início de prazos, reincidência), vale a hora do **aparelho** ou a do **servidor**? Na divergência, qual prevalece?

**O que o sistema faz hoje.** A emissão grava e exibe a hora do aparelho, sem limite. A ciência usa a hora do servidor (ou a data do recibo, no M2).

**Parâmetro que muda.** Exige evolução do software (gravar as duas horas, sinalizar divergência; parecer técnico, item 9).

---

## Q-12 — Selo do órgão como prova de ciência de pessoa jurídica

**Contexto.** Selo eletrônico (certificado do órgão) prova **origem e integridade** do documento, não manifestação de vontade de quem recebe.

**Pergunta.** O comprovante de ciência selado com certificado do órgão pode substituir, para pessoa jurídica, a confirmação identificada do representante? **Sim / Não.**

**O que o sistema faz hoje.** O comprovante de ciência é um PDF com SHA-256, sem assinatura do órgão. A ciência de PJ exige a confirmação do recebedor no nível mínimo do ato.

**Parâmetro que muda.** Nenhum hoje. Selar o comprovante depende de certificado do órgão e de evolução do software.

---

## Q-13 — Recusa certificada pelo agente

**Contexto.** Hoje a recusa (de receber, de informar o CPF ou de assinar) **não é ciência**: o fiscal descreve as circunstâncias e o sistema exige outro meio (AR, eletrônico ou edital, este só se a lei autorizar o edital logo após a recusa).

**Pergunta.** A recusa certificada pelo agente (com descrição e prova) equivale à ciência? Se não, a lei local autoriza o **edital logo após a recusa**? **Equivale / Não equivale; edital após recusa: Sim / Não.**

**O que o sistema faz hoje.** Recusa não é ciência; edital após recusa desligado.

**Parâmetro que muda.** `ciencia.fundamento.edital_pos_recusa` (sim/não). "Equivale" exige evolução do software.

---

## Q-14 — Nível Q3 contra a via assinada à mão

**Contexto.** Se o município fixar o nível mínimo **Q3** (ICP-Brasil) para um tipo de ato, a via impressa assinada à mão deixa de atender. Na esfera federal, o Decreto 10.543/2020 (art. 4º, §2º) veda usar o nível mínimo para recusar assinatura presencial; a minuta de decreto do projeto mantém a via à mão.

**Pergunta.** Com nível mínimo Q3, a via assinada à mão deve continuar aceita na entrega pessoal? **Sim / Não.**

**O que o sistema faz hoje.** Com Q3, a via à mão **não** é oferecida.

**Parâmetro que muda.** Nível mínimo em Preferências → Ciência. "Sim" exige evolução do software (impedir que Q3 derrube a via manuscrita).

---

## Q-15 — Força probatória das fotos e da trilha

**Contexto.** As fotos são recomprimidas no aparelho; o original e os metadados (EXIF) são descartados; o hash é da imagem comprimida, calculado no aparelho. A trilha de auditoria é encadeada por hash no próprio banco.

**Pergunta.** Para o contencioso do município, as fotos e a trilha como hoje registradas são suficientes, ou é preciso guardar o original da foto e registrar hora e local por foto? **Suficientes / Guardar original e metadados.**

**O que o sistema faz hoje.** Guarda a foto comprimida com SHA-256.

**Parâmetro que muda.** Nenhum hoje; a segunda opção exige evolução do software e decisão do Encarregado de Dados sobre retenção.

---

## Q-16 — Instâncias, prazo de recurso, recurso de ofício e termo de revelia (P-02)

**Pergunta.** Informe: número de instâncias (1 ou 2); prazo de recurso (dias, corridos ou úteis); se há recurso de ofício e a partir de qual valor; quais cargos decidem em cada instância; se a lei exige **termo ou julgamento de revelia**.

**O que o sistema faz hoje.** 2 instâncias; recurso em 10 dias corridos da ciência da decisão (Lei 9.784, art. 59, subsidiária); sem recurso de ofício; 1ª instância: coordenador, diretor ou administrador; 2ª: diretor ou administrador; sem termo de revelia.

**Parâmetro que muda.** `cobranca.prazos.instancias`, `recurso_dias`, `recurso_uteis`, `recurso_oficio`, `recurso_oficio_valor_minimo`, `termo_revelia`; `cobranca.autoridades.instancia_1` e `instancia_2`; fundamento em `cobranca.fundamento.artigo_recurso` e `lei_processo_administrativo`.

---

## Q-17 — Órgão e agente da inscrição em dívida ativa (P-07)

**Pergunta.** Qual órgão inscreve a multa de posturas em dívida ativa (Procuradoria ou Fazenda)? A rotina de inscrição em lote do e-Cidade é admitida (com ato autorizativo) ou cada inscrição exige despacho?

**O que o sistema faz hoje.** O DFP **não inscreve**: só reflete a inscrição devolvida pelo e-Cidade, com número e data (B-09).

**Parâmetro que muda.** `cobranca.fundamento.ato_orgao_inscricao` e `ato_autoriza_rotina_inscricao` (texto). Também os valores mínimos de inscrição, protesto e ajuizamento (`cobranca.valores_minimos`), se houver lei.

---

## Q-18 — Exercício e data-base do valor (E15)

**Perguntas.**
- **(a)** O exercício do débito (que vai para a dívida e para a CDA) é o ano da **constituição definitiva**? **Sim / Não (qual).**
- **(b)** A data-base do valor é a da **conversão** da unidade de referência em reais (lavratura) ou a da **constituição definitiva**?

**O que o sistema faz hoje.** (a) Ano da constituição (fixo). (b) Data da constituição (`data_base_valor = CONSTITUICAO`).

**Parâmetro que muda.** (b) `cobranca.data_base_valor` (`CONVERSAO` / `CONSTITUICAO`). (a) "Não" exige evolução do software.

---

## Q-19 — Autuado pessoa física falecido depois da constituição

**Pergunta.** Falecido o autuado pessoa física depois da constituição definitiva, a cobrança segue contra o espólio ou o débito é arquivado?

**O que o sistema faz hoje.** Óbito registrado **antes** da constituição impede a constituição (`AUTO_NAO_CONSTITUIVEL`). Depois dela, nada automático: a situação é tratada no e-Cidade.

**Parâmetro que muda.** Nenhum hoje.

---

## Q-20 — Retenção dos dados pessoais (A9, L-09)

**Contexto.** A retenção padrão de 8 anos dos dados do recebedor foi justificada por "Lei 9.873/1999 + 3 anos", fundamento inaplicável ao município. A 2.14 já suspende a retenção enquanto houver cobrança e, depois de PAGO ou EXTINTO, guarda por mais 5 anos (Decreto 20.910/1932).

**Pergunta.** Confirma a retenção vinculada ao crédito (suspensa durante a cobrança; 5 anos depois da extinção) e qual prazo vale para autos que **não** vão à cobrança? (Com o Encarregado de Dados.)

**O que o sistema faz hoje.** Autos em cobrança: suspensa até PAGO/EXTINTO, depois 5 anos. Demais: `pii_retencao_anos` = 8 (5 a 30).

**Parâmetro que muda.** `ciencia.pii_retencao_anos` (Preferências → Ciência) e `cobranca.lgpd.outbox_retencao_dias` (7 a 3.650, padrão 30, para os dados enviados na fila de integração).

---

## Registro das respostas

| Quesito | Resposta | Fundamento (lei, artigo, ato) | Parâmetro ajustado em | Por quem | Data |
|---|---|---|---|---|---|
| Q-01 | | | | | |
| Q-02 | | | | | |
| … | | | | | |

O número e a data do parecer devem ser cadastrados em `cobranca.fundamento.parecer_procuradoria` e, para Q-05, em `parecer_origem` do conector.
