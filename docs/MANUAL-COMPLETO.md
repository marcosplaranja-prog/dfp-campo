# DFP Campo — Manual completo do usuário

Versão 2.3 · para fiscais, coordenadores, diretores e administradores.
Cada seção de nível 3 (###) deste manual também alimenta o **chatbot de suporte** (`python3 scripts/gerar-base-chatbot.py`). Ao mudar o app, atualize este arquivo e gere a base de novo.

---

## 1. Visão geral

### O que é o DFP Campo
O DFP Campo é o aplicativo da fiscalização de posturas do município. Com ele o fiscal recebe as demandas distribuídas pela chefia, faz a vistoria com fotos, mapa e GPS, emite intimação e auto de infração com número oficial, código verificador e QR Code, envia o documento ao contribuinte por e-mail (com aviso de entrega e confirmação de recebimento) ou WhatsApp, e gera o despacho para o processo no SEI. A chefia distribui, valida e acompanha os números; a administração cadastra a equipe, os parâmetros do município e a legislação. O app funciona no celular e no computador, inclusive sem internet.

### Perfis de acesso e o que cada um vê
- **Fiscal:** abas **Demandas** (o que a chefia mandou para você) e **Vistoria** (a ficha). Vê só as próprias fichas e documentos.
- **Coordenador e Diretor (chefia):** abas **Distribuição**, **Validar**, **Dados** (estatísticas), **Empresas** e **Leis**. Vê as fichas da sua coordenação (o diretor vê todas do município).
- **Administrador:** tudo o que a chefia vê, mais a aba **Administração** (engrenagem).
- Ninguém vê dados de outro município. As permissões ficam no banco de dados, não só na tela.

### Elementos do topo da tela
- **Nome e coordenação** do usuário logado.
- **Selo de conexão:** *Online* (tudo sincronizado), *Pendente (n)* (há n itens aguardando envio) ou *Entre online p/ sincronizar* (sessão expirou sem internet). Toque no selo para ver a fila.
- **Selo LGPD:** a proteção de dados pessoais está sempre ligada.
- **Menu do usuário** (círculo com as suas iniciais, no canto superior direito): **Aparência** (tamanho do texto A / A+ / A++, alto contraste para sol forte e reduzir animações — fica guardado no aparelho), **Alterar senha** (pede a senha atual; a nova precisa de 10+ caracteres com letras e números; opção de encerrar a sessão nos outros aparelhos) e **Encerrar sessão**.
- **Ajuda:** perguntas frequentes com busca, filtradas pelo seu perfil, e o botão **Falar com o suporte**.
- **Sair:** encerra a sessão e limpa os dados do aparelho (o que ainda não subiu fica guardado criptografado).
- A faixa **AMBIENTE DE DEMONSTRAÇÃO** quando for o protótipo e a faixa amarela **AMBIENTE DE TESTES** quando o login for o usuário de testes.

---

## 2. Acesso e instalação

### Qual é o endereço do sistema
O endereço do app é o que a sua prefeitura publicou (por exemplo, um endereço terminado em *.pages.dev* no protótipo, ou um domínio oficial *.gov.br* em produção). Peça o link à sua chefia ou à administração. O app só funciona depois de publicado: se o endereço não abrir, avise a administração.

### Como entrar pela primeira vez
1. Abra o endereço do app.
2. Toque em **Primeiro acesso ou esqueci minha senha**.
3. Digite o **e-mail institucional** e toque em **Enviar código**.
4. Abra o e-mail, copie o **código de 6 dígitos** e cole em **Código recebido por e-mail**; toque em **Confirmar código**.
5. Em **Defina sua senha**, crie uma senha com no mínimo 10 caracteres, com letras e números, repita e toque em **Salvar senha e acessar**.
Só entra quem foi cadastrado pela administração. E-mail de fora da lista é recusado.

### Como entrar nas próximas vezes
Digite o **E-mail Institucional** e a **Senha** e toque em **Entrar no Sistema**. Marque **Lembrar meu e-mail institucional neste aparelho** se o celular for só seu. A senha nunca fica gravada no aparelho.

### Esqueci a senha
Na tela de login, toque em **Primeiro acesso ou esqueci minha senha**, informe o e-mail, receba o código e defina uma senha nova. Se o código não chegar em 5 minutos, confira a caixa de spam e se o e-mail está escrito igual ao cadastro; persistindo, fale com a administração.

### Como instalar no celular
- **Android (Chrome):** abra o endereço, toque no menu ⋮ e em **Instalar app** (ou *Adicionar à tela inicial*).
- **iPhone (Safari):** abra o endereço, toque em Compartilhar e em **Adicionar à Tela de Início**.
Depois disso o app abre em tela cheia, como um aplicativo, e funciona sem internet.

### Como atualizar o app
Não precisa fazer nada: quando há versão nova, o app baixa sozinho e avisa *Nova versão do DFP Campo disponível — ela será aplicada ao reabrir o app*. Feche o app por completo e abra de novo (com internet).

---

## 3. Fiscal: demandas

### Aba Demandas
Mostra as demandas que a chefia distribuiu para você, filtradas por situação (Cadastrada, Em atendimento, Concluída). Cada cartão traz endereço, bairro, origem e prazo. O botão do cartão muda conforme a situação: **Iniciar Vistoria**, **Continuar Ficha** ou **Ver / Editar Ficha**.

### Fiscalização de ofício (sem demanda)
Para algo encontrado na rua, sem processo ou chamado, toque em **Nova Fisc. de Ofício**. A ficha abre em branco com a origem "Fisc. de Ofício".

### Alerta de reincidência
Ao digitar razão social, CNPJ ou inscrição, o app procura fichas anteriores do mesmo estabelecimento. Se houver, aparece um aviso com o histórico (**Ver Histórico**): use-o para decidir entre 1ª vistoria e retorno.

---

## 4. Fiscal: ficha de vistoria

### Como a ficha está organizada
A ficha segue a ordem do trabalho em campo: **1. Origem · 2. Local · 3. Licenças · 4. Irregularidades · 5. Fotos · 6. Medidas · 7. Despacho** e **Finalizar**. A barra de atalhos no topo leva direto a cada seção e fica verde (✓) quando a seção está preenchida. Toque no título de uma seção para recolhê-la ou abri-la. A ficha salva sozinha a cada alteração (aparece *Salvo às hh:mm*). Data, horário e o seu nome (Fiscal responsável) já vêm preenchidos; a situação da ficha muda sozinha.

### Seção 1 — Origem e tipo da diligência
Escolha o **Canal** (Processo, Colab, Fisc. de Ofício, Outros) e o **Tipo de ação** (1ª Diligência ou Retorno). Informe o **Nº do Processo / Chamado / Referência** (ex.: número do SEI). Se a ficha veio de uma demanda, esses campos já vêm preenchidos.

### Seção 2 — Local e estabelecimento
Preencha **Razão Social**, **Endereço** e **Bairro** (obrigatórios), **Inscrição Municipal** e **CNPJ** (o botão **Buscar** completa os dados quando disponível; CNPJ alfanumérico é aceito), **WhatsApp / Telefone** e **E-mail do contribuinte** (usados no envio dos documentos) e **Quem acompanhou a vistoria**. O mapa se ajusta sozinho ao endereço e bairro; com a localização do celular permitida, o GPS é registrado (aparece *GPS OK* na lista) e vai para o PDF. **Abrir no Google Maps** mostra o ponto em tela cheia.

### Seção 3 — Regularidade e licenciamento
Responda com um toque, **Sim** ou **Não**: Alvará válido, Letreiro/Publicidade (com Nº da autorização, se houver), Módulos no passeio (com Nº da autorização), Faixa amarela pintada, PTA aprovado e **Restrições** constantes no alvará/PTA. Essas respostas sugerem as exigências da intimação.

### Seção 4 — Irregularidades encontradas
Toque nas **frases prontas** para inserir as ocorrências mais comuns, use o botão **Falar** para ditar ou escreva no campo. Descreva o fato de forma objetiva (o que, onde, quanto). Esse texto vira o "Fato constatado" da intimação e o "Relato" do auto.

### Seção 5 — Fotos da diligência
Toque em **Tirar Foto** (câmera) ou **Fazer Upload (Galeria)**. As fotos são comprimidas automaticamente e entram no anexo fotográfico do PDF. **Legendar fotos** usa a IA quando há internet; sem ela, aplica legendas padrão com os números das medidas da ficha. Revise as legendas antes de gerar o PDF. Não fotografe documentos pessoais sem necessidade.

### Seção 6 — Medidas fiscais adotadas
Marque **Notificado**, **Intimado** ou **Autuado (A.I.)** e informe os números. Para documentos em papel, use **Anexar Notificação / Intimação / Auto (Ler Auto)**: o app lê a foto ou o PDF e preenche número, data, prazo e valor (confira sempre). Defina o **Prazo para Retorno**; a **Data Limite** é calculada sozinha. Para emitir o documento eletrônico agora, toque em **Emitir Intimação / Auto** no topo da seção: o número oficial volta sozinho para a ficha.

### Seção 7 — Relatório / despacho do fiscal
Toque em **Gerar Despacho Automático** para montar o texto formal com os dados da ficha (com IA quando há internet; sem ela, um modelo padrão). Revise, complete e toque em **Copiar p/ SEI** para colar no processo. O botão **Falar** também funciona aqui.

### Finalizar a ficha
1. O despacho sai **sem assinatura desenhada** (ela não tem validade jurídica): a assinatura válida é a eletrônica, no SEI ou com gov.br/ICP-Brasil.
2. Toque em **Gerar Despacho (PDF Completo)**: a ficha recebe número sequencial, vai para o repositório e o PDF único (ficha, mapa, relatório, fotos e anexos) é baixado.
3. Use **Enviar pelo WhatsApp / compartilhar**, que aparece logo abaixo, para mandar o PDF.
**Salvar Rascunho** guarda a ficha como *Em atendimento* para continuar depois.

---

## 5. Emissão de intimação e auto de infração

### Como emitir um documento oficial
Na seção **6. Medidas**, toque em **Emitir Intimação / Auto**. Escolha o tipo, confira os dados que vieram da ficha (contribuinte, endereço, CNPJ, contatos, data do fato) e preencha a parte específica. São três passos, nesta ordem: **1. Emitir** (o número sai do seu **talão digital**, mesmo sem internet, e o PDF oficial é gerado e registrado) → **2. Assinar** com gov.br, certificado ICP-Brasil ou no SEI → **3. Entregar** ao contribuinte e registrar a **ciência**. Sem assinatura válida o documento não produz efeitos e não pode ser entregue; sem ciência, nenhum prazo corre.

### Campos da intimação
- **Fato constatado** (obrigatório): o que foi visto na vistoria.
- **Marcar no talão:** Alvará, Publicidade, Ocupação de solo, PTA, Outras exigências.
- **O que o contribuinte deve fazer (exigência)** (obrigatório).
- **Prazo em dias** (obrigatório; corridos ou úteis, conforme o município): botões **5, 10, 15, 30**. O prazo **conta da ciência**, nunca da emissão; o app mostra quando venceria se a ciência fosse hoje.
- **Dispositivo infringido** (obrigatório: artigo e lei), **Penalidade se descumprir** (obrigatória: artigo e lei da sanção) e **Local para apresentação** (vem do cadastro do município).
- O intimado precisa estar identificado por **CPF/CNPJ ou inscrição municipal**; o fato precisa de data e circunstâncias (mínimo de 20 caracteres) e a exigência deve dizer exatamente o que fazer ou deixar de fazer. O servidor recusa a emissão sem esses requisitos.

### O que sai impresso na intimação
Qualificação do intimado; **1. Fato constatado** (com a data da diligência); **2. Exigência** (prazo em dias, por extenso, contado da data da ciência — excluído o dia do começo e incluído o do vencimento, com prorrogação para o primeiro dia útil); **3. Fundamento legal** (dispositivo infringido); **4. Onde e como cumprir**; **5. Consequência do descumprimento** (auto de infração com a penalidade e o seu dispositivo); **6. Defesa** (prazo contado da ciência, CF art. 5º, LV); a forma de registro da ciência; QR Code; código verificador; resumo SHA-256; nome e matrícula do agente e o aviso de que o documento só vale com assinatura eletrônica válida. Textos longos continuam na página seguinte.

### Campos do auto de infração
**Relato**, **Local da infração**, **Infringência** (dispositivo violado), **Sanção** (artigo da penalidade) e **Multa imposta** (referência e valor vigente na data do fato). O botão **Enquadrar Valor e Base da Multa (IA)** sugere infringência, sanção e multa a partir do catálogo do município e da IA; a emissão só é liberada depois de marcar **Conferi e assumo o enquadramento**. A sugestão e as suas alterações ficam registradas. Os prazos de pagamento e de recurso impressos vêm do cadastro do município.

### Entrega e ciência do contribuinte
A ciência **não** é marcada na emissão: ela é registrada na **entrega**, depois da assinatura (passo 3 da tela de emissão, ou depois, em **Pós-Campo → Entregas pendentes**).
- **Pessoalmente:** informe o **nome completo** e o **CPF** de quem recebe e marque se é o **responsável legal** ou **colaborador/preposto** (com a função). Ele assina a ciência de um destes modos: **no celular dele**, lendo o QR Code e confirmando com o próprio CPF (assinatura eletrônica com data, hora e conexão); com **gov.br ou certificado ICP-Brasil** (pelo QR Code; o CPF do certificado tem de ser o do recebedor); ou na **via impressa** (foto da via assinada). O município pode exigir só gov.br/ICP-Brasil.
- **Recusou-se a receber:** descreva as circunstâncias. A recusa **não é ciência**: escolha o meio de comunicação — **AR (Correios)** ou **edital no Diário Oficial**.
- **E-mail ou WhatsApp informados pelo contribuinte:** a mensagem leva o link de confirmação; a ciência é registrada quando ele confirma. Se ele **autorizou** o canal, a ciência tácita ocorre após o prazo do município (padrão: 15 dias do envio).
- **AR:** registre a postagem (código) e, no retorno, a data do recebimento, quem assinou e a imagem do AR (ciência nessa data). AR devolvido leva ao edital.
- **Edital:** só depois de recusa, AR devolvido ou endereço incerto declarado pela chefia; a ciência ocorre 15 dias após a publicação (configurável).
Registrada a ciência, o prazo da intimação passa a correr e a revistoria é agendada para o vencimento. A ciência é de gravação única.

### Talão digital e numeração oficial
Ao entrar online, o app reserva para você uma faixa de números de intimação, auto e ficha. Por isso dá para emitir com número oficial sem internet, sem repetir número entre fiscais. O documento emitido offline sobe com o mesmo número quando a conexão volta. Faixas antigas sem uso são inutilizadas pela administração, com registro.

### Corrigir ou cancelar documento emitido
Documento emitido nunca é apagado nem editado. Para corrigir, use **Emitir Ato Retificador**: o novo documento fica ligado ao original, que passa a constar como *Retificado*. Para anular, a chefia faz o **cancelamento** com motivo fundamentado (mínimo de 10 caracteres). As duas ações ficam na trilha de auditoria e aparecem no validador público.

---

### Qual documento usar (Fase 3)
- **Termo de Orientação:** preventivo/educativo. Registra a orientação dada; sem obrigação e sem penalidade.
- **Notificação:** só informa (ato, fato, pendência cadastral ou decisão). **Não cria obrigação de fazer ou deixar de fazer** e não tem prazo sancionatório; o app nem mostra o campo de prazo e não agenda revistoria.
- **Intimação:** ordem de fazer ou deixar de fazer, com **prazo legal** contado da **ciência** pelo motor de prazos do município (dias corridos ou úteis, feriados, prorrogação para o dia útil seguinte), o dispositivo infringido e a penalidade do descumprimento. A **revistoria é agendada** quando a ciência é registrada.
- **Auto de Infração:** só em duas hipóteses, escolhidas na tela (sem elas o servidor recusa):
  - **A — intimação descumprida:** toque na intimação vencida do mesmo contribuinte (a lista aparece sozinha). Só vale intimação **com ciência registrada** e prazo vencido. A revistoria dela é encerrada como *descumprida*.
  - **B — não admite intimação prévia:** informe (ou toque no chip do) dispositivo legal que autoriza a autuação direta. Se o dispositivo escolhido admitir intimação, o servidor recusa.

### Emitir, assinar e entregar
Os dados da ficha (contribuinte, endereço, CNPJ, fato) já vêm preenchidos — não redigite. Dados secundários (inscrição, contatos) ficam em **Mais dados do contribuinte**. Um só botão primário: **Emitir documento**. Depois aparecem, na mesma tela, o passo **2. Assinatura** (gov.br/ICP-Brasil, SEI quando configurado; no ambiente de demonstração, uma assinatura simulada) e o passo **3. Entrega e ciência**.

### Despacho em 1 toque
Ao concluir a ficha, o despacho é gerado sozinho pelo **modelo do município** (Administração → Município → Preferências de campo), com as medidas adotadas. Escreva só o **complemento técnico**, se precisar. O botão **Gerar despacho (1 toque)** refaz o texto a qualquer momento.

### Produtividade automática
A pontuação sai sozinha dos atos válidos (fichas validadas, orientações, notificações, intimações, autos e revistorias) com os pesos definidos pelo gestor. O fiscal vê os pontos do mês em **Minhas Demandas**; a chefia vê a equipe em **Estatísticas**. O único lançamento manual é **+ Atividade externa** (operação sem documento), que conta depois da validação da chefia.

---

### Demandas por Fiscal (chefia, Fase 4)
A aba **Distribuição** abre em **Pendentes por fiscal** (módulo Painel do Gestor). No topo, quatro números: **lead time** (triagem → campo → validação), **retrabalho** (% de fichas devolvidas), **desfechos** (notificado, orientado, intimado, autuado, regularizado, improcedente) e **endereços crônicos** (3+ ocorrências em 12 meses).
- **Chips:** Pendentes, Resolvidas, Todas, Revistorias vencidas e Em validação. **Filtros** (recolhidos): fiscalização, período, bairro, origem e prioridade.
- **Cartão de cada fiscal:** pendentes (1ª vistoria x revistorias), **carga ponderada** (Baixa = 1, Média = 2, Alta = 3; destaque de *sobrecarga* acima de 1,5× a média), barra do **semáforo** (verde 0–5 dias, âmbar 6–15, vermelho > 15 dias ou prazo crítico MP/Ouvidoria/Defensoria) e o **status** (Em Campo, Atendimento, Indisponível; com o módulo Escalas e Férias: Férias a Iniciar, Em Férias, Férias a Terminar). Toque no status para mudar.
- **Ver demandas:** a lista mostra o semáforo, revistoria, prazo crítico e o alerta de **reincidência** (mesmo CNPJ, endereço ou raio de 30 m em 12 meses).
- **Transferir em lote:** marque as demandas (ou *Selecionar todas*), toque em **Transferir**, escolha o fiscal (o app sugere o disponível com menor carga) ou a **Fila geral** e informe o **motivo** — fica na auditoria.
- Na **Nova Demanda**, informe a **complexidade** e o **prazo crítico**; na ficha, o **resultado sem documento** (regularizado no local / improcedente) entra nos desfechos.
- **Ver lista completa** volta à lista clássica de demandas.

---

### Módulos estratégicos (Fase 5) — aparecem só se o plano do município incluir
- **Dossiê e reincidência:** ao abrir a ficha (ou digitar CNPJ, inscrição ou endereço), o app mostra a **linha do tempo do alvo** e alerta **reincidência** e **intimação vencida**. O botão **Lavrar Auto (Hipótese A)** abre o auto já vinculado à intimação.
- **Pós-Campo** (nova aba):
  - **Vistoria remota:** o que o contribuinte enviou pelo QR do documento (fotos/comprovante ou pedido de prorrogação). **Deferir** um comprovante encerra a revistoria como cumprida; deferir a prorrogação move a revistoria.
  - **Entregas pendentes** (todos os planos): documentos que faltam assinar ou entregar, aguardando AR ou edital. Registre **AR postado / recebido (com imagem) / devolvido**, **edital publicado** e **domicílio eletrônico**; a chefia declara **endereço incerto**. A chefia baixa o **extrato para edital** com os atos que aguardam edital.
  - **Apreensões e lacres:** inventário por item, entrada no depósito, prazo de guarda, lacres numerados e, pela chefia, a destinação (devolução, doação, descarte). Cada termo tem SHA-256 encadeado ao anterior.
  - **Contencioso (chefia):** protocolo de defesa (1ª instância) e recurso (2ª), que suspendem a cobrança; decisão fundamentada; alerta de prescrição intercorrente; **Lançar multa no sistema tributário** quando o auto fica definitivo.
- **Portal do contribuinte:** a notificação, a intimação e o auto saem com um segundo QR (**Regularize pelo celular**). O contribuinte vê o ato, envia fotos ou pede prazo, sem login.
- **Perto de mim / Rota do dia:** em Minhas Demandas, ordena pelo GPS e monta a rota otimizada (Google Maps com paradas e Waze).
- **Campanha preventiva (chefia):** em Distribuição, crie demandas em lote sem denúncia, distribuídas entre os fiscais escolhidos.
- **Fiscalizações:** com mais de uma fiscalização ativa, o seletor no topo alterna as filas (Posturas, Obras...). Tributos aparece como **Em breve / A desenvolver**.

---

### Férias e CI com dupla assinatura (Fase 6 — módulo Escalas e Férias)
- **Pedir férias:** aba **Férias** → toque no 1º e no último dia no calendário (de 5 a 30 dias) → **Solicitar férias**. O calendário mostra dias **bloqueados** (com o motivo), a **lotação** da equipe e as suas férias. O pedido gera a **CI numerada** (CI-ano-número) já assinada por você (SHA-256).
- **Quem confirma:** fiscal → **coordenador** da coordenação (sem coordenador, a direção); coordenador → **diretor(a)**, obrigatoriamente; diretor → administração. Ninguém confirma o próprio pedido.
- **Confirmar (chefia):** em **Para confirmar**, toque em **Confirmar e assinar**. A CI recebe a 2ª assinatura e o código verificador; o sistema gera o **PDF oficial** com as duas assinaturas e envia por **e-mail** ao servidor (com registro do envio). Para **indeferir**, a justificativa é obrigatória e o servidor é avisado.
- **Bloqueios e lotação:** a chefia bloqueia períodos de alta demanda (o motivo aparece para o servidor) e define o máximo de servidores de férias ao mesmo tempo (número ou % da equipe). Atingido o limite, novos pedidos são recusados; a chefia só aprova acima do limite com **justificativa de quebra**.
- **Avisos:** o **sino** no topo mostra pedidos para confirmar, confirmações e indeferimentos. Na **véspera do início** e na **véspera do término**, o servidor e a chefia recebem aviso (app e e-mail). A chefia pode **simular** os avisos de uma data, sem enviar nada.
- **Destaques:** em Demandas por Fiscal o cartão mostra *Férias a Iniciar* (7 dias antes), *Em Férias* e *Férias a Terminar* (3 últimos dias), com destaque forte na véspera (*Férias começam amanhã* / *Retorna depois de amanhã*). Distribuir ou transferir demanda para quem está de férias pede confirmação.

---

## 6. Assinatura digital e validação

### Assinatura eletrônica do fiscal
A assinatura desenhada na tela foi **abolida**: não tem validade jurídica. Todo documento é assinado por meio juridicamente válido (Lei 14.063/2020): **gov.br** (assinatura avançada), **certificado ICP-Brasil** (qualificada) ou **SEI**, quando o município integra o sistema. O PDF traz nome e matrícula do agente, código verificador e SHA-256; o validador mostra quem assinou e por qual meio. Sem assinatura válida, o documento não pode ser entregue.

### Assinar pelo SEI
Com o SEI configurado pelo município (Administração → Integrações), toque em **Enviar para assinatura no SEI** no passo 2. O documento vai para o bloco de assinatura do processo; quando você assina no SEI, o app recebe a confirmação (protocolo e assinante) e libera a entrega. Toque em **Atualizar** para ver a situação.

### Assinar digitalmente com gov.br ou ICP-Brasil
1. Emita o documento e baixe o PDF.
2. Assine no assinador gov.br (assinador.iti.br) ou com o seu certificado ICP-Brasil.
3. No passo **2. Assinatura** da tela de emissão (ou em Pós-Campo → Entregas pendentes → **Assinar e entregar**), toque em **Enviar PDF assinado**.
4. O **servidor** confere a assinatura e mostra o resultado: *Assinatura digital conferida ✓* com o nome do assinante e a data, ou *Assinatura recusada* com o motivo.
É preciso estar online e com o documento original já sincronizado.

### O que o servidor confere na assinatura digital
- **Integridade:** o conteúdo não foi alterado depois de assinado.
- **Cobertura:** nada foi acrescentado ao arquivo depois da assinatura.
- **Vínculo:** o PDF assinado contém exatamente o documento emitido pelo sistema.
- **Certificado:** válido na data da assinatura e de autoridade confiável (ICP-Brasil / gov.br), quando as raízes estão configuradas.
- **Assinante:** o nome do certificado é o do fiscal responsável.
Se qualquer item falhar, o arquivo é recusado e apagado. Revogação do certificado (LCR/OCSP) ainda não é consultada.

### Por que a assinatura foi recusada
- *Conteúdo alterado depois de assinado:* o arquivo foi editado; assine de novo o PDF original.
- *O PDF assinado não contém o documento emitido:* foi assinado outro arquivo ou o assinador regravou o PDF; baixe o PDF oficial e assine esse.
- *O assinante não é o fiscal responsável:* use o seu próprio certificado/gov.br.
- *Certificado fora da validade* ou *autoridade não confiável:* use um certificado válido ICP-Brasil ou a conta gov.br.
- *Já tem versão assinada:* a versão assinada é de gravação única.

### Validador público (QR Code)
Qualquer pessoa pode conferir um documento: lendo o QR Code ou, na tela de login, tocando em **Validar Autenticidade de Intimação / Auto (QR Code)** e digitando o **Nº do documento** e o **Código verificador**. Se for autêntico, aparecem tipo, número, situação (emitido, assinado, enviado, cancelado, retificado), datas, contribuinte com documento mascarado, fiscal, a situação da assinatura digital, a entrega do e-mail e a ciência eletrônica, e um link de 10 minutos para baixar a via oficial. Sem o código, não valida. Muitas tentativas erradas bloqueiam a conexão por 1 hora.

### Conferir se o arquivo recebido é o original
No validador, depois de validar o número e o código, selecione o PDF em **Verificação Criptográfica de Integridade do PDF**. O resumo SHA-256 é calculado no próprio aparelho (o arquivo não é enviado) e comparado com o original e com a versão assinada. Resultado: *Integridade confirmada* (indica se é o original ou a versão assinada) ou *Divergência detectada*.

---

## 7. Envio ao contribuinte

### Enviar por e-mail oficial
Depois de assinar, no passo **3. Entrega**, toque em **E-mail informado**, confira o endereço e marque se o contribuinte **autorizou** comunicações por ele. O servidor envia o PDF oficial assinado com: link para validar, **link para confirmar o recebimento** (que registra a ciência), resumo SHA-256 do anexo, endereço de atendimento e aviso de segurança contra golpes.

### Situação do envio e aviso de entrega
Logo após o envio aparece a **Situação do envio**: *Aceito pelo provedor* → *Entregue na caixa do destinatário* (ou *DEVOLVIDO*, se o endereço não existe; *Entrega atrasada*; *Marcado como spam*) → *Recebimento CONFIRMADO pelo contribuinte*. Toque em **Atualizar situação** para ver novidades. A chefia e o admin veem o mesmo em Administração → Segurança → Comunicações.

### Confirmação de recebimento pelo contribuinte
O e-mail traz o link **Confirmar recebimento**. O contribuinte abre a página, vê qual documento é e toca em **Confirmo que recebi o documento** (pode informar o nome). Ficam registrados data, hora, conexão e navegador. Abrir o link sozinho não confirma (robôs de e-mail não confirmam). Confirmar o recebimento não é concordar com o conteúdo e não tira o direito de defesa. O link vale 60 dias e só pode ser usado uma vez.

### Limites e bloqueios do e-mail
Por segurança: um único destinatário válido por envio; até 3 envios do mesmo documento e 10 para o mesmo endereço a cada 24 horas; documentos cancelados ou retificados não são enviados; se o PDF guardado não conferir com o hash registrado, o envio é bloqueado. No ambiente de demonstração o e-mail é simulado (não sai de verdade) e a tela mostra o link de confirmação de teste.

### Enviar por WhatsApp ou entregar em mãos
**WhatsApp informado** (passo 3) abre o WhatsApp com o número do documento e o **link de confirmação**; a ciência é registrada quando o contribuinte confirma (ou, se ele autorizou o canal, após o prazo do município). Só por lei municipal expressa o envio pelo WhatsApp vale, sozinho, como ciência (Administração → Preferências). Para entrega em mãos, use **Pessoalmente** (recebedor identificado com nome, CPF e qualidade).

---

## 8. Sem internet

### Como funciona o modo offline
Ficha, fotos, talão digital, emissão e PDF funcionam sem internet. Tudo fica guardado com criptografia no aparelho e sobe sozinho, em segundo plano: ao abrir o app, ao voltar para ele, quando a internet retorna e a cada 2 minutos. Não existe botão de sincronizar. O selo *Pendente (n)* mostra quanto falta subir.

### Mensagem "Entre online p/ sincronizar"
A sessão expirou enquanto você estava sem internet. Conecte-se, saia e entre de novo com e-mail e senha; as pendências sobem em seguida. Nada se perde.

### O que precisa de internet
Primeiro acesso, envio por e-mail, envio do PDF assinado digitalmente, IA (despacho, legendas, leitura de documentos, enquadramento), validador público, monitoramento de leis e as telas da chefia com dados da equipe.

---

## 9. Coordenação e direção

### Distribuir demandas
Aba **Distribuição** → **Nova Demanda**: escolha o fiscal, informe origem, processo, endereço, bairro e prazo. **Importar da Aba SEI** lê o texto copiado do SEI e **Preencher Campos Automaticamente** completa o formulário. **Importar XLSX** cadastra várias de uma vez. O fiscal recebe na aba dele automaticamente.

### Validar vistorias
Aba **Validar** (Repositório & Validação): filtre por coordenação, situação, fiscal e validação. Toque em **Validar / Ver** para abrir a ficha, use **Pré-revisar com IA** (aponta lacunas e contradições) e decida: **Validar Ação Fiscal** ou **Não Validar (Solicitar Ajuste)**, com parecer. A autoria da validação é gravada pelo banco.

### Estatísticas e análise gerencial
Aba **Dados**: concluídos x validados por fiscal, bairros mais atendidos, origem das demandas, medidas aplicadas, carga por agente e mapa das diligências. **Análise Gerencial (IA)** sugere ações de ofício por território e gargalos (sem metas por número de autos). Exporte em **CSV (BOM)** ou **XLSX Gestão**; dados pessoais saem mascarados.

### Histórico de empresas
Aba **Empresas**: busque por nome, CNPJ ou inscrição e filtre por bairro, coordenação, alvará, medida e período. Aparecem todas as notificações, intimações e autos com número e data. Exporte em XLSX.

---

## 10. Legislação

### Aba Leis: consultar com IA
Escolha **Consultar com IA** para perguntas e comparações entre normas, ou **Buscar Multa & Sanções** para descrever a infração. Informe a **Data do Fato** (define a vigência da norma e da tabela de valores), a situação (**1ª Vistoria** ou **Retorno / Reincidência**) e marque **Risco / Não regularizável / Obstrução** quando for o caso. As sugestões abaixo da busca fazem a pesquisa com um toque (cada município cadastra as suas). A resposta cita os dispositivos e pode ser levada para a ficha com **Inserir na Ficha**. A IA só usa os artigos cadastrados; o enquadramento final é do fiscal.

### Valores de multa por vigência
Os valores vêm da tabela vigente na **data do fato**: um fato de 2026 usa a tabela de 2026 mesmo que o auto seja lavrado depois. Documentos já emitidos mantêm o valor da época. A tabela de referências fica na aba Leis.

---

## 11. Administração (engrenagem)

### Como a Administração está organizada
Um assunto por vez, no topo da tela: **Equipe**, **Município**, **Leis**, **Segurança** e **Integrações** (e **Plataforma**, só para a administração da plataforma). O app lembra o último assunto aberto. Um anel amarelo no botão **Leis** indica norma alterada a revisar. Logo abaixo dos assuntos aparecem o **plano** do município (com o selo *SEM COBRANÇA* quando for o caso), a situação do contrato e as fiscalizações ativas.

### Plano e módulos do município
O que aparece no app depende do plano contratado pelo município: **Essencial** (campo: demandas, vistoria, documentos, offline, validador), **Gestão** (mais painel do gestor e estatísticas, dossiê e reincidência, ciência e revistoria, IA de enquadramento), **Enterprise** (mais portal de autorregularização, contencioso, roteirização, várias fiscalizações e API/webhooks) ou **Personalizado (Sem Cobrança)**, em que cada módulo é liberado individualmente. Módulo não contratado some da tela e o servidor também recusa. Município suspenso ou com a avaliação vencida não opera: a tela de login avisa e é preciso falar com a administração.

### Equipe: servidores e coordenações
Para incluir: preencha nome, matrícula, e-mail institucional, coordenação e perfil e toque em **Incluir**. O servidor ativa o acesso com o código enviado ao e-mail (aparece *Aguardando 1º acesso* até lá). Na lista, troque coordenação e perfil ou toque em **Desativar** para tirar o acesso (o histórico continua). Coordenações podem ser criadas, renomeadas e removidas.

### Município: preferências de campo
Contagem dos prazos (corridos ou úteis), se o vencimento em dia não útil passa para o próximo dia útil, feriados municipais, fluxo de assinatura (na tela ou gov.br/ICP depois de emitir), **modelo do despacho** (com campos como {{razao}}, {{irregularidades}}, {{medidas}} e {{complemento}}) e **pesos da produtividade**.

### Município: parâmetros
Nome, sigla do órgão, nomes oficiais e brasão (saem nos PDFs), e-mail de atendimento (vira o "responder para" dos e-mails), **endereço e horário de atendimento**, **protocolo digital**, **prazos legais** (defesa da intimação, pagamento e recurso do auto), **URL oficial do validador** (vai no QR Code e nos e-mails), **endereço do chat de suporte**, fuso horário, bairros e camada de mapa (SIGeo/WMS). Os prefixos de numeração travam depois do primeiro documento.

### Leis: Central de Legislação, sugestões e atualizações
- **Central de Legislação:** há uma área permanente **Leis gerais do município** (valem para todas as fiscalizações) e uma área para cada fiscalização cadastrada (Posturas, Obras, Meio Ambiente…), que aparece sozinha quando a fiscalização é adicionada.
  - **Enviar para aprovação:** informe título, número e ano, escolha o PDF (com texto, não escaneado) e toque no botão. O texto é lido no aparelho, o arquivo original é guardado na pasta do município e os artigos são separados e classificados (fiscalização, se admite intimação prévia, prazo e penalidade).
  - **Buscar leis oficiais automaticamente (IA):** a IA procura as normas do município nas fontes oficiais (nome, UF, código IBGE e fiscalização), descarta as que já estão cadastradas e põe o resto na fila. Exige o módulo IA de Enquadramento.
  - **Fila de aprovação:** tudo o que chega fica *Pendente* e a equipe não vê. Confira a lei e os artigos classificados e toque em **Aprovar lei e N artigo(s)** (um toque) ou **Rejeitar**. Artigo errado: **Excluir** só aquele. Lei aprovada pode ser **Revogada** (o histórico fica).
  - **Normas em uso no app:** lista o que a equipe consulta na aba Leis (base do município + leis aprovadas na Central).
- **Sugestões de pesquisa:** até 8 consultas e 8 infrações, uma por linha, que aparecem com um toque na aba Leis.
- **Atualizações a revisar:** cadastre a página oficial de cada norma e toque em **Monitorar**. O servidor confere todo dia; se o texto mudar, aparece *Mudou — revisar*. Abra a fonte, publique a nova versão e toque em **Já revisei**. Nada muda sozinho.

### Segurança: auditoria e comunicações
**Verificar integridade** confere a trilha de auditoria encadeada por resumos (hash): qualquer alteração quebra a corrente e aparece. Abaixo ficam os últimos eventos e as **comunicações oficiais** com a situação de entrega de cada e-mail.

### Integrações
Conexão com a nuvem, ambiente (produção, homologação, demonstração) e conectores (webhooks assinados com HMAC) para SEI e outros sistemas. Os conectores só aparecem com o módulo **API e Webhooks**.

### Plataforma (administração da plataforma)
Exclusivo de quem administra a plataforma (cadastro feito pela TI direto no banco). Mostra todos os municípios em cartões: plano, situação (avaliação, ativo, suspenso, cancelado), selo **SEM COBRANÇA**, usuários ativos × limite do plano, fiscalizações e itens de lei a aprovar. Toque num município para:
- **Contrato:** trocar plano e situação, data final da avaliação e código IBGE.
- **Módulos:** cada módulo mostra a origem — *Plano* (vem do plano) ou *Personalizado* (só para este município). Para ligar ou desligar, toque no botão, escreva a **justificativa** (obrigatória) e, se quiser, a validade. **Voltar ao plano** remove a personalização.
- **Fiscalizações:** adicionar, ativar/desativar, nome exibido e secretaria. Todo município começa com Posturas; mais de uma ativa exige o módulo Multi-Fiscalizações; Tributos aparece como *A desenvolver* (pode ser preparada, desativada).
- **Trilha comercial:** cada mudança de plano, situação, módulo e fiscalização com data, autor e justificativa (não pode ser apagada).
- **Abrir a Central de Legislação deste município:** prepara as leis na implantação.

### Ambiente de testes (usuário de testes)
Para treinar sem risco existe um **usuário de testes** por município (ex.: login **mplaranja**, sem precisar digitar o domínio do e-mail). Ele entra como fiscal, com uma faixa amarela no topo: *AMBIENTE DE TESTES — ações computadas somente localmente, sem gravação no banco oficial*. Já vêm demandas fictícias (inclusive uma revistoria vencida e um caso de reincidência). Tudo o que ele faz — fichas, fotos, intimações, autos, assinaturas — fica só no aparelho, com numeração **TESTE** e o selo *SIMULAÇÃO — SEM VALOR LEGAL* no PDF. O banco oficial recusa qualquer gravação desse usuário e não mostra a ele fichas, documentos ou dados de servidores. **Resetar Simulação** (na faixa) apaga o que foi feito e recomeça. O antigo botão "Modo Teste" do administrador deixou de existir.

---

## 12. Privacidade e segurança

### Proteção LGPD sempre ativa
E-mails, CPF/CNPJ e nomes em listas aparecem borrados ou mascarados. Toque no dado para vê-lo por 8 segundos; cada visualização fica registrada na auditoria. Relatórios exportados saem mascarados.

### Quem vê os dados
Você, a sua chefia e a administração do seu município. Fiscais não veem fichas de outros fiscais; um município nunca vê dados de outro. O chatbot de suporte não tem acesso a nenhum dado do sistema.

### Boas práticas
Não compartilhe senha nem código de acesso (a prefeitura nunca pede por chat ou telefone). Em aparelho compartilhado, toque em **Sair** ao terminar. Perdeu o celular? Avise a administração para desativar o acesso e entre de novo em outro aparelho: os dados guardados no celular estão criptografados.

---

## 13. Solução de problemas

### O endereço do app não abre
O app precisa estar publicado pela prefeitura (Cloudflare Pages no protótipo, servidor próprio em produção). Confira o endereço com a chefia. Se abrir mas aparecer *Servidor não configurado nesta publicação*, a publicação foi feita sem o arquivo de configuração: avise a administração.

### O código de acesso não chega
Confira a caixa de spam, se o e-mail é o institucional cadastrado e espere até 5 minutos antes de pedir outro. Persistindo, a administração confere o cadastro e a configuração de e-mail do sistema.

### "Sessão expirada" ou "Sessão inválida"
Saia e entre de novo. Isso acontece depois de muito tempo sem uso ou sem internet.

### "Usuário sem servidor ativo vinculado" ou acesso negado
O seu cadastro está desativado ou não foi concluído. Fale com a administração do município.

### "Município suspenso ou avaliação terminou"
O contrato do município está suspenso, cancelado ou o período de avaliação acabou. Nada se perde, mas ninguém do município opera até a regularização: fale com a administração do município.

### "Recurso não incluído no plano do município"
O módulo (IA de enquadramento, painel do gestor, conectores…) não faz parte do plano. A administração do município pode pedir a inclusão à administração da plataforma.

### A IA não respondeu
Tente de novo em alguns segundos. Se persistir, preencha manualmente: nada depende da IA. *IA não configurada* significa que a chave da IA não foi cadastrada no servidor (tarefa da TI). Respostas marcadas **[SIMULADO]** são do ambiente de demonstração.

### "Limite de uso por hora atingido"
Há um limite de chamadas de IA e de e-mails por servidor a cada hora. Aguarde e tente mais tarde.

### O e-mail não foi enviado ou voltou
Confira o endereço (um só, sem espaços). *Devolvido* = o endereço não existe ou recusou: corrija ou use WhatsApp/entrega em mãos. *Limite diário* = 3 envios por documento / 10 por endereço em 24 h. *PDF não confere com o hash* = avise a administração.

### Ficou "Pendente" e não sobe
Verifique a internet e se a sessão está ativa (selo do topo). Abra e feche o app. Se continuar, não saia do app (para não perder a fila) e fale com a administração informando quantos itens estão pendentes.

### Documento recusado pelo servidor na sincronização
O servidor recusa números fora do seu talão ou documentos com dados obrigatórios ausentes. Leia a mensagem, corrija com ato retificador se o documento já foi entregue, e avise a chefia.

---

## 14. Glossário

### Termos usados no app
- **Ciência:** registro de que o contribuinte tomou conhecimento do documento.
- **Código verificador:** código aleatório impresso no documento, exigido para validá-lo.
- **Hash (SHA-256):** "impressão digital" de um arquivo; qualquer alteração muda o resumo.
- **Talão digital:** faixa de números oficiais reservada para o fiscal.
- **Ato retificador:** novo documento que corrige outro já emitido.
- **Vigência:** período em que uma norma ou tabela de valores vale; o app usa a da data do fato.
- **PAdES:** padrão de assinatura digital dentro do PDF (usado pelo gov.br e pela ICP-Brasil).
- **Trilha de auditoria:** registro encadeado e imutável de tudo o que acontece no sistema.
- **Ambiente de testes / Demonstração:** ambientes sem validade jurídica, para treino.
