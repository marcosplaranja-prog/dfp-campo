# Produtividade do fiscal de posturas — análise de automação (Decreto Niterói nº 10.419/2008)

> Estudo para o DFP Campo. Base: Decreto nº 10.419, de 26/11/2008 (publicado em 27/11/2008), Anexo I (tabela de pontos) e Anexo II (Mapa Mensal de Produtividade Fiscal).
> Situação: análise concluída; implementação proposta no item 9. Os pontos marcados **[decidir]** dependem da chefia ou da procuradoria.

## 1. O que o decreto exige

| Regra | Artigo | O que o sistema precisa fazer |
|---|---|---|
| Pontos por tarefa efetivamente executada; várias tarefas num mesmo procedimento contam separadamente | arts. 2º e 11 | Uma visita com ficha + intimação + auto gera três lançamentos. |
| O fiscal informa o Mapa Mensal ao Coordenador **até o dia 5** do mês seguinte | art. 2º, §1º | Mapa gerado automaticamente; o fiscal revisa, completa e envia; lembrete antes do prazo. |
| O Superintendente ratifica e remete ao departamento de pessoal **em até 5 dias** | art. 2º, §2º | Ratificação no sistema, com prazo controlado e exportação para o DP. |
| Cota individual de **600 pontos/mês** | art. 3º | Mostra a cota, o realizado e o que falta. |
| Excesso vai para um **banco de pontos**, com saldo máximo de **150**; o que passar disso é desprezado | art. 4º | Livro-razão por fiscal; credita o excedente até o teto. |
| O saldo do banco pode completar o mês, limitado ao saldo disponível | art. 4º, parágrafo único | Débito automático do banco quando o mês fica abaixo de 600. |
| Auto julgado **improcedente ou insubsistente**: os pontos são **descontados** no mês seguinte à decisão administrativa final | art. 5º | Desconto automático a partir do contencioso. |
| Não desconta se o auto foi prejudicado por mudança de lei posterior ou cancelado por outra razão que não a nulidade | art. 5º, parágrafo único | Motivo obrigatório ao anular ou cancelar um auto. |
| Operações e plantões noturnos (18h–6h), em feriados e em pontos facultativos têm pontuação própria | art. 6º | Classificação automática pelo horário e por um calendário de feriados e pontos facultativos. |
| Cargo em comissão, função gratificada ou mandato no Conselho de Contribuintes recebe a gratificação integral | arts. 7º e 8º | Atributo do servidor com período; o sistema lança os 600 pontos. |
| Tarefa eventual em outros órgãos | art. 9º | Ver a divergência no item 8. |
| Fiscalização especial: pontos atribuídos por determinação do Diretor, mediante relatório | art. 10 | Lançamento exclusivo do Diretor, com relatório anexado. |

## 2. O que o DFP Campo já tem hoje

- **Tela de produtividade:** a RPC `dfp_produtividade` conta, por fiscal e por mês, os documentos emitidos, as fichas validadas, as revistorias e as atividades externas. Os pesos são simples (1, 2 ou 3) e o administrador pode configurá-los.
- **Atividade externa:** o fiscal declara (até 60 dias atrás) e a chefia aceita ou recusa. O fiscal não pode validar a própria atividade. Este é o embrião do fluxo "o fiscal declara, a chefia valida" que o decreto exige.

Para servir de base para a gratificação, o que existe hoje tem duas falhas confirmadas no código:

1. **Documento retificado conta duas vezes.** A contagem exclui só os documentos cancelados e os rascunhos. O original "RETIFICADO" e o novo documento entram os dois.
2. **O mês é apurado no fuso do servidor, não no do município.** O documento é comparado com o 1º dia do mês no fuso da sessão do banco, que é UTC na nuvem. Um auto lavrado às 22h do último dia do mês cai no mês seguinte.

Há também duas lacunas diante do decreto:

3. **Coordenadores ficam de fora.** O cálculo só considera o perfil "fiscal". Os coordenadores, e os demais ocupantes de cargo de chefia que são fiscais de posturas, também têm produtividade.
4. **Qualquer chefe valida qualquer fiscal.** Hoje qualquer coordenador, diretor ou administrador do município aceita a atividade declarada. A regra é a **chefia imediata** de cada um.

As quatro serão corrigidas no novo módulo. A tabela fixa de pesos dá lugar à tabela do decreto.

## 3. Onde estão os dados no DFP

| Fonte no DFP | Dados úteis para a pontuação |
|---|---|
| Fichas de campo (`dfp_demandas`) | Fiscal, situação (Concluída), validação da chefia (data e autor), data e horário da vistoria, canal de origem (Processo, Ouvidoria, Fiscalização de ofício e outros, configuráveis por município), tipo de ação (1ª diligência ou retorno), referência SEI, campanha/operação |
| Documentos fiscais (`dfp_documentos`) | Tipo (Termo de Orientação, Notificação, Intimação, Auto de Infração), fiscal, data do fato, data e hora da emissão, situação (emitido, cancelado, retificado), vínculo de retificação, motivo do cancelamento |
| Apreensões (`dfp_apreensoes`) | Número do auto de apreensão, fiscal, demanda, data |
| Lacres (`dfp_lacres`) | Tipo (Interdição, Embargo, Apreensão), quem aplicou, data e hora, demanda/documento |
| Revistorias (`dfp_revistorias`) | Fiscal, resultado (cumprida/descumprida) e data |
| Contencioso (`dfp_contencioso`) | Defesa ou recurso, instância, resultado (procedente, improcedente, parcial) e data da decisão |
| Integração SEI (2.14) | Processos vinculados e documentos do DFP incluídos e assinados no SEI, com data |
| Disponibilidade e férias | Dias em campo, em atendimento interno ou indisponível; férias aprovadas |
| Campanhas/operações | Operações criadas pela chefia, com fiscais designados |
| Configuração do município | Calendário de feriados (já existe para contar prazos) |

## 4. As 30 tarefas do Anexo I, uma a uma

Legenda:
- **AUTO:** o sistema lança sozinho a partir do que o fiscal já faz no app.
- **AGENDA:** quem tem acesso de cadastro registra a escala (Módulo Escalas, seção 10) ou a designação no sistema, e o sistema calcula os dias e a classificação (diurno, noturno, fim de semana/feriado) e lança.
- **DECLARADO:** o fiscal informa com comprovante e a chefia valida.

| # | Tarefa (pontos) | Como entra | Fonte e regra de contagem | Cuidados |
|---|---|---|---|---|
| 1 | Informação fiscal de Ficha de Campo (15) | **AUTO** | 1 por ficha concluída pelo fiscal e validada pela chefia; entra no mês da conclusão | **[decidir]** O "Retorno" na mesma ficha conta de novo? Proposta: sim, se houve nova vistoria registrada (art. 11). |
| 2 | Informação fiscal de CAC (15) | **DECLARADO** hoje; **AUTO** depois | Hoje: o fiscal informa o número da CAC. Depois: a ficha passa a emitir a CAC quando aponta divergência cadastral (atividade diferente do alvará, endereço, razão social); a 2.14 já confere o cadastro do e-Cidade | Exige criar o documento "CAC" no app. |
| 3 | Informação fiscal em Processo Administrativo (20) | **AUTO** com SEI; **DECLARADO** sem SEI | Com a integração SEI (2.14): 1 por informação ou despacho do fiscal incluído e assinado em processo. Sem SEI: o fiscal informa o número do processo e do documento, e a chefia valida | Contar o documento no SEI, não a ficha: uma ficha pode gerar informações em processos diferentes. |
| 4 | Informação fiscal em Consulta ou Consulta Prévia (15) | **AUTO**, se configurado | Criar o canal/tipo "Consulta Prévia" na demanda; a ficha concluída desse canal pontua o item 4 | Sem o canal configurado, fica DECLARADO. |
| 5 | Informação fiscal em CI ou OS (15) | **AUTO**, se configurado | Canais "CI" e "OS" na demanda (o município já pode configurar os canais); a ficha concluída desse canal pontua o item 5 | **[decidir]** Conta junto com o item 1 (art. 11) ou no lugar dele? |
| 6 | Lavratura de Termo de Orientação (10) | **AUTO** | 1 por documento emitido | Não conta cancelado, rascunho nem retificação (ver item 5 desta seção). |
| 7 | Lavratura de Notificação (20) | **AUTO** | Idem | |
| 8 | Lavratura de Intimação (20) | **AUTO** | Idem | |
| 9 | Lavratura de Auto de Infração (30) | **AUTO** | Idem, com desconto do art. 5º (seção 5) | |
| 10 | Lavratura de Auto de Apreensão (50) | **AUTO** | 1 por auto de apreensão registrado (módulo Apreensão e Depósito) | Os itens apreendidos não contam separadamente. |
| 11 | Embargo ou Interdição (50) | **AUTO** | 1 por ato de embargo ou interdição: lacres do mesmo ato (mesma demanda, mesmo tipo, mesmo dia) contam uma vez | Vários lacres numa interdição não multiplicam pontos. |
| 12 | Plantão externo diurno (50/dia) | **AGENDA** | Módulo Escalas (seção 10): só o turno realizado; classificação pelo horário | A presença é comprovada pela atividade no app no turno (login, fichas, localização) e confirmada pela chefia. |
| 13 | Plantão externo noturno (60/dia) | **AGENDA** | Turno entre 18h e 6h (art. 6º) | Turno que cruza a meia-noite conta 1 dia. |
| 14 | Plantão externo ou interno em sábado, domingo, feriado ou ponto facultativo (100/dia) | **AGENDA** | Calendário do município com feriados **e pontos facultativos** | Prevalece sobre os itens 12, 13, 15 e 16 no mesmo dia (vale mais). |
| 15 | Plantão interno diurno (50/dia) | **AGENDA** | Escala interna | |
| 16 | Plantão interno noturno (60/dia) | **AGENDA** | Idem | |
| 17 | Fiscalização dirigida/especial diurna, por ordem expressa da chefia (30/dia) | **AGENDA** | A chefia cria a "operação" no sistema (data, turno, fiscais), e isso é a ordem expressa registrada. Conta 1 por dia por fiscal designado com atividade registrada na operação | A atividade é a ficha ou documento vinculado à operação, com data e hora. |
| 18 | Idem, noturna (60/dia) | **AGENDA** | Atividade da operação entre 18h e 6h | |
| 19 | Idem, em sábado, domingo, feriado ou ponto facultativo (75/dia) | **AGENDA** | Pelo calendário | |
| 20 | Pareceres, estudos e relatórios (60) | **DECLARADO** | O fiscal anexa o documento ou o número no SEI; a chefia valida | O texto não diz "por dia": 60 por trabalho entregue. |
| 21 | Informação fiscal de Documento de Vistoria Fiscal (15/vistoria) | **AUTO** **[decidir]** | Proposta: 1 por revistoria concluída (cumprida ou descumprida) | Confirmar o que Niterói chama de "Documento de Vistoria Fiscal". |
| 22 | Substituição eventual de direção (600) | **AGENDA** (admin) | Designação com período e ato (portaria) | **[decidir]** Mês parcial: proporcional aos dias ou integral? |
| 23 | Assessoria cadastral (600) | **AGENDA** (admin) | Idem | Idem |
| 24 | Assessoria da Chefia ou na SMF (600) | **AGENDA** (admin) | Designação com período e ato, **somente dentro da SMF** (definido pela chefia em 02/12/2026). "Chefia" inclui os ocupantes de cargo de chefia, como os coordenadores: o fiscal designado para assessorar um coordenador entra aqui. Tarefa eventual em outro órgão nunca usa este item | Mês parcial: ver o item 8 |
| 25 | Conselho de Contribuintes, inclusive substitutos (600) | **AGENDA** (admin) | Idem (art. 8º: integral) | |
| 26 | Tarefa eventual em outros órgãos (30/dia) | **AGENDA** (admin) | Designação com período; 1 por dia. É o item aplicado ao art. 9º (o item 24 vale só para a SMF) | **[decidir]** Dias corridos ou só úteis? |
| 27 | Função fiscal interna (50/dia) | **AGENDA** | Dias em que o fiscal ficou em atendimento interno. O DFP já registra a disponibilidade "Atendimento" e passa a guardar o histórico por dia | A chefia confirma a escala do mês. |
| 28 | Grupos de trabalho, comissões, reuniões, cursos — convocado ou autorizado oficialmente, com dedicação exclusiva (30/dia) | **DECLARADO** | O fiscal informa as datas e anexa a convocação ou autorização; a chefia valida | A dedicação exclusiva impede outros pontos de campo no mesmo dia (alerta). |
| 29 | Elaboração e controle do Mapa de Produtividade (600) | **AGENDA** (admin) | Designação com período | Com o mapa automático, esse trabalho fica muito menor; a decisão sobre a designação é do município. |
| 30 | Viagens de serviço (200/dia) | **DECLARADO** | Período e ato de autorização; a chefia valida | |

**Resumo:**

| Como entra | Itens |
|---|---|
| **AUTO**: o fiscal não digita nada além do que já faz | 1, 6, 7, 8, 9, 10, 11, 21, e também 3, 4 e 5 com o SEI ou os canais configurados |
| **AGENDA**: a chefia registra uma vez e o sistema calcula | 12 a 19, 22 a 27 e 29 |
| **DECLARADO**: o fiscal informa e a chefia valida | 20, 28 e 30, além de 2 e 3 enquanto não houver CAC no app ou SEI integrado, e o art. 10 (lançado pelo Diretor) |

Toda a produção de campo, que é o grosso dos pontos, entra sem digitação.

## 5. Regras de cálculo propostas (prova de erros)

1. **Mês de referência:** a data do ato no fuso do município (America/Sao_Paulo), e não a data em que o aparelho sincronizou. Um documento lavrado offline às 23h50 do dia 31 conta no mês 31.
   - Como a hora do aparelho pode estar errada ou ser manipulada, o sistema guarda as duas horas: a do aparelho e a de chegada ao servidor (parecer técnico, item 9).
   - Vale a do aparelho quando é coerente: anterior à chegada e dentro da janela offline normal.
   - Se o relógio do aparelho divergir, ou se o ato chegar depois do fechamento do mapa (dia 5), o item vai **marcado para a chefia conferir**, sem perda automática nem pontuação automática.
2. **Só conta o que vale:** documento cancelado ou rascunho não conta. **A retificação não gera pontos novos:** conta uma vez, no mês do documento original. Usuários de demonstração e dados de teste ficam fora.
3. **Art. 11:** cada tarefa conta separadamente no mesmo procedimento, mas a mesma tarefa não conta duas vezes. Exemplos: lacres do mesmo ato, ou a mesma ficha validada de novo.
4. **Desconto do art. 5º:**
   - Desconta quando o auto termina **anulado ou insubsistente na decisão administrativa final**, ou seja, defesa ou recurso "procedente" sem recurso pendente. O desconto (30 pontos) entra no mês seguinte ao da decisão e pode consumir o banco de pontos.
   - Decisão "parcial" que mantém o auto não desconta **[decidir com a procuradoria]**.
   - Todo cancelamento ou anulação de auto passa a exigir o motivo: nulidade, mudança de lei posterior, ou outra razão de autoridade. Só a nulidade desconta.
5. **Banco de pontos (art. 4º):** um livro-razão por fiscal (crédito, uso, desconto, valor desprezado), com o saldo nunca acima de 150. O mapa mostra o saldo anterior, o movimento e o saldo final.
6. **Integral (arts. 7º e 8º):** com o atributo "recebe integral" no período, o mapa mostra 600. Os pontos de campo do mês continuam registrados para estatística, sem gerar excedente para o banco **[decidir]**.
7. **Noturno e feriado (art. 6º):** pela hora do turno ou da atividade (18h–6h) e por um calendário anual de **feriados e pontos facultativos** mantido pelo administrador. Ele aproveita o calendário que já existe para contar prazos e acrescenta os pontos facultativos.
8. **Mês fechado não muda:** depois de ratificado, o mapa é congelado, com assinatura e hash. Itens validados com atraso e descontos do art. 5º entram como **ajuste no mês seguinte**, com referência ao fato original, nunca reescrevendo o passado.
9. **Quem recebe, ratifica e assina, segundo o decreto:**
   - O decreto não usa a palavra "validar".
   - Diz que o mapa é **entregue ao Coordenador a que o fiscal estiver subordinado**, até o dia 5 (art. 2º, §1º).
   - Diz que o **Superintendente de Fiscalização de Posturas**, "depois de ratificados os Mapas", os remete ao departamento de pessoal em até 5 dias (art. 2º, §2º). A frase está na voz passiva e não diz quem ratifica.
   - O modelo do Anexo II tem só dois campos de assinatura: **FISCAL** e **DIRETOR**.
   - O **Diretor da Fiscalização de Posturas** também é quem determina os pontos da fiscalização especial (art. 10).
   - O decreto não trata do mapa do próprio coordenador.
   - Os cargos citados são de 2008; conferir se a estrutura atual da SMF ainda os tem com esses nomes.

10. **Cadeia de validação** (definida pela chefia em 02/12/2026):
    1. **Chefia imediata.** Todo fiscal de posturas tem mapa, inclusive os ocupantes de cargo de chefia (coordenadores, por exemplo). O mapa do fiscal é validado pelo seu coordenador. O do coordenador pula para o nível seguinte.
    2. **Diretor.** Ratifica: confere o mapa inteiro e o que a chefia imediata aceitou ou recusou.
    3. **Secretário**, se houver um cadastrado para o departamento. **Sem Secretário cadastrado, a validação termina no Diretor.**

    Regras da cadeia:
    - O administrador cadastra, por departamento (fiscalização), o **Diretor** e, se houver, o **Secretário**.
    - O administrador também cadastra a **chefia imediata** de cada servidor. O padrão é o coordenador da sua coordenação.
    - Ninguém valida o próprio mapa nem o de seu superior. O mapa do **próprio Diretor** vai ao Secretário. Sem Secretário, fica "aguardando validador" e o administrador designa quem valida; o sistema não deixa o Diretor validar o próprio mapa.
    - Se quem valida estiver de férias ou afastado, a etapa passa ao **substituto designado** (item 22) ou ao nível seguinte da cadeia.
    - Recusa exige motivo e devolve o item ao fiscal, que pode corrigir ou contestar.
    - Tudo fica na trilha de auditoria, com quem fez, quando e o quê.
    - Quem recebe a gratificação integral (arts. 7º e 8º) passa pela mesma cadeia, que confirma o período do cargo ou da função.
    - A remessa ao departamento de pessoal (art. 2º, §2º) fica com o Diretor ou com os usuários autorizados (item 11).

11. **Geração do mapa em PDF com assinatura gov.br** (definida pela chefia em 02/12/2026):
    - **Quem gera:** o **Diretor** e os **usuários autorizados**. O administrador concede a permissão "Gerar mapas de produtividade", por exemplo ao fiscal designado para o item 29. A geração pode ser feita por fiscal ou em lote, para todo o departamento no mês.
    - **Só gera mapa com a cadeia completa:** chefia imediata e Diretor, mais o Secretário quando houver. O sistema mostra quais mapas ainda faltam e em que etapa estão.
    - **O PDF** segue o modelo do Anexo II: tarefa, quantidade, valor unitário e valor total. Leva também o saldo do banco de pontos, os descontos do art. 5º, uma página de detalhamento por ato e a trilha da validação (quem validou cada etapa e quando, incluindo o Secretário, se houver). Tem número, código verificador e QR, como os documentos fiscais.
    - **Assinaturas gov.br:** primeiro o **fiscal** assina o PDF final (campo FISCAL), depois o **Diretor** (campo DIRETOR).
      - O servidor confere cada assinatura, como já faz com os documentos fiscais. Confere também que a do Diretor foi feita sobre o mesmo PDF já assinado pelo fiscal, sem nenhuma alteração.
      - O fiscal assina a versão validada. Se discordar de uma recusa, contesta antes de assinar, e o mapa volta à cadeia.
    - **Hoje** a assinatura gov.br é feita baixando o PDF, assinando no assinador gov.br e enviando de volta, como nos documentos fiscais. **Quando** o município obtiver a credencial da API de Assinatura gov.br (parecer técnico, seção 6), passa a ser dentro do app e em lote.
    - Depois das duas assinaturas, o mapa fica **congelado** e sai também a planilha para o departamento de pessoal. Com a integração SEI, o mapa assinado pode ser incluído no processo do mês.
12. **Alertas que evitam erro:**
    - dois plantões no mesmo dia;
    - plantão em dia de férias;
    - pontos de campo em dia de "dedicação exclusiva" (item 28);
    - declaração duplicada (mesmo período e tipo);
    - mapa não enviado até o dia 3;
    - ratificação vencendo.

## 6. Fluxo do Mapa Mensal (Anexo II) no app

1. **Dia 1º:** o sistema monta o **rascunho do mapa** de cada fiscal, com os itens AUTO e AGENDA já preenchidos. Cada número abre a lista dos atos que o compõem, com número do documento, ficha e data.
2. **Até o dia 5:** o fiscal (ou o coordenador, para o próprio mapa) confere, acrescenta os itens DECLARADOS com comprovante e **envia** à sua chefia imediata. Se não enviar, o sistema avisa no dia 3 e no dia 5.
3. **Chefia imediata:** valida item a item o que foi declarado (aceita ou recusa com motivo) e confere a escala (plantões, operações, função interna).
4. **Diretor:** ratifica o mapa.
5. **Secretário:** valida, se houver Secretário cadastrado para o departamento. Sem Secretário, a cadeia termina no Diretor.
6. **Geração e assinatura:** o Diretor ou um usuário autorizado gera o PDF do Anexo II (por fiscal ou em lote). O **fiscal** assina com gov.br, e depois o **Diretor** assina com gov.br. O servidor confere as duas assinaturas. Saem:
   - o PDF assinado, com detalhamento por ato e trilha da validação;
   - a planilha para o departamento de pessoal (matrícula, pontos, banco e situação), que o Diretor ou o usuário autorizado remete em até 5 dias (art. 2º, §2º).

   Com a integração SEI, o mapa assinado pode ser incluído no processo do mês.
7. **Painel da chefia:** em que etapa está cada mapa (rascunho, enviado, chefia imediata, Diretor, Secretário, aguardando assinatura do fiscal ou do Diretor, assinado). Mostra também quem está atrasado, o total por fiscal, o uso do banco e os descontos do art. 5º do mês.

## 7. Configuração por município

A tabela de pontos vira **configurável por município**, porque o DFP atende outros municípios: itens, valores, unidade (por ato, por dia, por mês), regra de classificação, cota, teto do banco e prazos. Niterói recebe o modelo pronto do Decreto 10.419/2008. Mudança de decreto vira **nova versão da tabela com data de vigência**, e cada mês é calculado pela tabela vigente nele.

## 8. Pontos para a chefia ou a procuradoria decidirem

1. ~~**Art. 9º × Anexo I**~~ **— decidido em 02/12/2026:** o item 24 (600) vale **só para o fiscal designado para a SMF**. A tarefa eventual em outros órgãos (art. 9º) é pontuada pelo **item 26** (30/dia), embora o art. 9º remeta ao "item 24", provavelmente pela numeração antiga.
2. O que é o **"Documento de Vistoria Fiscal"** (item 21)? Proposta: revistoria concluída.
3. A ficha originada de **CI/OS** ou de **Consulta Prévia** conta junto com o item 1 (art. 11) ou só no item específico?
4. O **retorno** à mesma ficha (nova vistoria) conta de novo no item 1?
5. Designações (itens 22–25 e 29) em **mês parcial**: proporcional ou integral?
6. Itens "por dia" de designação (26): **dias corridos ou úteis**?
7. Decisão **parcial** no contencioso desconta? Qual é a **decisão administrativa final** (1ª instância sem recurso no prazo, ou 2ª instância)?
8. Fiscal com **integral** (arts. 7º e 8º) acumula excedente no banco?
9. ~~Papéis~~ **— decidido em 02/12/2026:** "Chefia" inclui os ocupantes de cargo de chefia (coordenadores, por exemplo). A cadeia de validação é: chefia imediata → Diretor → Secretário, se houver um cadastrado para o departamento; sem ele, termina no Diretor. O PDF é gerado pelo Diretor ou por usuários autorizados e assinado com gov.br pelo fiscal e pelo Diretor (seção 5, itens 10 e 11).

## 9. Proposta de implementação

- **Banco:**
  - tabela de pontos versionada por município (Niterói pré-carregada);
  - lançamentos de produtividade (origem automática, agenda ou declarada; evidência; validação);
  - Módulo Escalas (seção 10): escalas do departamento e da coordenação, acessos de consulta e cadastro, trocas e realizado; designações;
  - calendário de feriados e pontos facultativos;
  - livro-razão do banco de pontos;
  - mapa mensal com estados (rascunho, enviado, chefia imediata, Diretor, Secretário, aguardando assinatura do fiscal, aguardando assinatura do Diretor, assinado, enviado ao DP) e congelamento;
  - Diretor e Secretário (opcional) cadastrados por departamento; chefia imediata por servidor; permissão "Gerar mapas de produtividade";
  - PDF do Anexo II com número, código verificador e QR; conferência no servidor das duas assinaturas gov.br (fiscal e Diretor) sobre o mesmo PDF, sem alteração entre elas;
  - motivo obrigatório no cancelamento e na anulação de auto;
  - correção das duas falhas da seção 2.
- **App:**
  - aba **Produtividade** para o fiscal: meu mapa do mês, detalhe por ato, declarar atividade com comprovante, enviar;
  - para a chefia: escala e operações, validar declarações;
  - para Diretor e Secretário: ratificar e validar;
  - painel de etapas;
  - para o Diretor e os usuários autorizados: gerar os PDFs (por fiscal ou em lote), acompanhar as assinaturas gov.br e exportar a planilha para o DP.
- **Testes:**
  - casos do decreto (cota, banco com teto, desconto do art. 5º e suas exceções, noturno, feriado, prevalência do item 14, retificação, lacres agrupados, fuso no fim do mês);
  - travas: ninguém valida o próprio mapa nem o do superior; cadeia sem Secretário termina no Diretor; PDF só com a cadeia completa; segunda assinatura sobre PDF alterado é recusada; mês assinado congelado; só Diretor ou usuário autorizado gera.
- **Quando:** logo depois da 2.14, que está em fase final. Os pontos do item 8 podem ser respondidos depois, porque ficam como parâmetros com o valor proposto acima, alteráveis sem nova versão.

## 10. Módulo Escalas

Definido pela chefia em 02/12/2026. As escalas são a fonte dos itens 12 a 19 e 27 (plantões, fiscalização dirigida e função interna). Para os itens 17 a 19, a escala é também o registro da "ordem expressa da chefia".

### 10.1 Dois níveis de escala

| Escala | Abrange | Quem vê |
|---|---|---|
| **Do departamento** | Qualquer servidor do departamento (fiscalização) | Todos os servidores do departamento |
| **Da coordenação** | Os servidores daquela coordenação (equipe) | A própria equipe e a chefia (coordenador, Diretor, Secretário) |

O fiscal vê a escala do departamento e a da sua equipe, mas não a de outras coordenações.

### 10.2 Dois acessos

| Acesso | O que permite | Quem tem por padrão | Quem pode ganhar |
|---|---|---|---|
| **Consulta** | Ver as escalas do departamento e da própria equipe; "Minha escala" (meus turnos do mês); pedir troca de turno | Todos os servidores do departamento | — |
| **Cadastro: coordenação** | Criar e alterar a escala da **própria** coordenação (cada coordenador faz a da sua equipe) | **Coordenadores** | Fiscal da coordenação designado |
| **Cadastro: departamento** | Criar e alterar a escala do departamento inteiro | **Diretor** | Fiscal ou coordenador designado |

- O administrador e o Diretor concedem e retiram os acessos de cadastro. Cada concessão fica registrada, com quem concedeu, quando e, se houver, o número do ato.
- Quem tem acesso só à coordenação não mexe na escala do departamento, nem na de outra coordenação.
- **[decidir]** Escala cadastrada por fiscal designado vale como "ordem expressa da chefia" (itens 17 a 19)? Proposta: sim, pela delegação registrada. A trilha mostra quem cadastrou e com base em qual designação.

### 10.3 O que tem uma escala

- **Tipo:**
  - plantão externo ou interno (itens 12 a 16);
  - fiscalização dirigida ou operação (itens 17 a 19);
  - função interna (item 27).
- Data, início e fim do turno, local ou observação e os servidores escalados.
- **Classificação automática** pelo art. 6º: diurno, noturno (18h às 6h) ou sábado/domingo/feriado/ponto facultativo, pelo calendário do município. Quem cadastra não escolhe o item: o sistema mostra a pontuação que o turno vai gerar.
- Atalhos:
  - repetir semanalmente;
  - copiar a escala do mês anterior;
  - rodízio automático entre os servidores escolhidos.

### 10.4 Prova de erros

O sistema alerta ou bloqueia antes de gravar:
- **Mesmo servidor em dois turnos que se sobrepõem.** Vale também entre a escala do departamento e a da coordenação.
- **Servidor de férias aprovadas ou afastado no dia.** Usa o módulo Férias, que já existe.
- **Servidor fora do alcance de quem cadastra.** Um coordenador só escala a sua equipe.
- **Turno sem servidor, com fim antes do início ou maior que o limite configurado.**
- **Dedicação exclusiva no mesmo dia (item 28).**

### 10.5 Publicação, troca e realizado

1. **Publicar.** A escala fica visível e os escalados recebem aviso no sino do app. Mudança depois de publicada avisa os afetados e fica na trilha.
2. **Troca de turno.** O fiscal pede a troca indicando um colega. O colega aceita, e quem tem o cadastro daquela escala aprova.
3. **Realizado.** No fim do mês, quem tem o cadastro confirma o que foi cumprido: compareceu, faltou ou cumpriu parcialmente. A atividade registrada no app ajuda nessa conferência: entrada no sistema, fichas e documentos no horário e localização.
   - **Só o realizado vai para o mapa de produtividade.**
   - Depois que o mapa do mês é assinado, a escala daquele mês não muda mais; qualquer acerto vira ajuste no mês seguinte.

### 10.6 Telas

- **Fiscal:** "Minha escala", com os próximos turnos no painel inicial e lembrete na véspera. Também vê a escala do departamento e a da equipe, em lista ou calendário.
- **Quem tem cadastro:** calendário do mês com os servidores, criação rápida (tipo, turno, servidores), alertas em tempo real, publicar, aprovar trocas e confirmar o realizado.
- **Diretor e administrador:** conceder e retirar acessos de cadastro e ver a cobertura de turnos do departamento.
