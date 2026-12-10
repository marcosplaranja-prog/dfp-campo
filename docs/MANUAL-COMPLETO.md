# DFP Campo — Manual completo do usuário

Versão 2.14.2 · para fiscais, coordenadores, diretores e administradores. Integrações com o e-Cidade e o SEI: capítulo 12.
Cada seção de nível 3 (###) deste manual também alimenta o **chatbot de suporte** (`python3 scripts/gerar-base-chatbot.py`). Ao mudar o app, atualize este arquivo e gere a base de novo.

---

## 1. Visão geral

### O que é o DFP Campo
O DFP Campo é o aplicativo da fiscalização de posturas do município. Com ele o fiscal recebe as demandas distribuídas pela chefia, faz a vistoria com fotos, mapa e GPS, emite intimação e auto de infração com número oficial, código verificador e QR Code, entrega o documento ao contribuinte (pessoalmente, por AR, por edital pela chefia ou por e-mail/WhatsApp com confirmação identificada), registra a **ciência** com a prova exigida pelo Código de Posturas e gera o despacho para o processo no SEI. A chefia distribui, valida e acompanha os números; a administração cadastra a equipe, os parâmetros do município e a legislação. O app funciona no celular e no computador, inclusive sem internet.

DFP quer dizer **Diligência e Fiscalização Pública**. O mesmo aplicativo tem dois nomes, conforme quem entra: o fiscal vê **DFP Campo**; coordenador, diretor e administrador veem **DFP Gestão**, a parte de distribuição, validação, produtividade, escalas e férias, contencioso e estatísticas. O slogan é *Fiscal e cidade do mesmo lado.*

### Perfis de acesso e o que cada um vê
- **Fiscal:** abas **Demandas** (o que a chefia mandou para você) e **Vistoria** (a ficha). Vê só as próprias fichas e documentos.
- **Coordenador e Diretor (chefia):** abas **Distribuição**, **Validar**, **Dados** (estatísticas), **Empresas** e **Leis**. Vê as fichas da sua coordenação (o diretor vê todas do município).
- **Administrador:** tudo o que a chefia vê, mais a aba **Administração** (engrenagem).
- Ninguém vê dados de outro município. As permissões ficam no banco de dados, não só na tela.

### Elementos do topo da tela
- **Nome do app:** *DFP Campo* para o fiscal e *DFP Gestão* para a chefia e a administração.
- **Departamento** de quem entrou, ao lado do nome do município (no celular, dentro do menu do usuário). Ele não aparece na tela de login, porque depende do servidor: com mais de uma fiscalização, cada um vê o da sua.
- **Nome e coordenação** do usuário logado.
- **Selo de conexão:** *Online* (tudo sincronizado), *Pendente (n)* (há n itens aguardando envio) ou *Entre online p/ sincronizar* (sessão expirou sem internet). Toque no selo para ver a fila.
- **Selo LGPD:** a proteção de dados pessoais está sempre ligada.
- **Menu do usuário** (círculo com as suas iniciais, no canto superior direito): **Aparência** (tamanho do texto A / A+ / A++, alto contraste para sol forte e reduzir animações — fica guardado no aparelho), **Alterar senha**, **Encerrar sessão** e **Sair de todos os aparelhos** (encerra a sua sessão em todos os aparelhos, inclusive num celular perdido; precisa de internet — veja *Boas práticas*, no capítulo 13).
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

### Alterar a senha (menu do usuário)
1. Toque no círculo com as suas iniciais → **Alterar senha** (precisa de internet).
2. Escolha como confirmar que é você:
   - **Com a senha atual:** digite a senha que você usa hoje;
   - **Com código por e-mail:** toque em **Enviar código por e-mail**. O código vai para o **seu e-mail institucional** (aparece mascarado na tela; não dá para trocar o destino). Abra o e-mail (confira o spam) e digite o código. Para pedir outro, espere 60 segundos e toque em **Reenviar código**. A senha **só muda depois que o servidor confere o código**.
3. Digite a **nova senha** duas vezes: pelo menos 10 caracteres, com letras e números, diferente da atual.
4. Deixe marcado **Encerrar a sessão nos outros aparelhos** (recomendado) e toque em **Salvar nova senha**.
A troca fica na auditoria com o meio de confirmação usado (senha atual ou código por e-mail). O acesso sem internet neste aparelho passa a usar a nova senha. O usuário do ambiente de testes não altera senha. Sem acesso ao app, use **Primeiro acesso ou esqueci minha senha** na tela de login.

### Senha de assinatura (menu do usuário, 2.14.2)
É a senha de **6 dígitos** com que você assina o relatório da ficha no app — a **assinatura eletrônica interna do DFP**. Ela não tem validade pública: a assinatura oficial continua sendo a do **SEI**. É diferente da senha de login.
1. Toque no círculo com as suas iniciais → **Senha de assinatura** (precisa de internet). A tela mostra a situação: sem senha, ativa, bloqueada ou zerada pela administração.
2. **Criar:** digite a sua **senha de login** (a de entrar no app) e a **nova senha de assinatura** duas vezes. **Trocar:** digite a sua **senha de assinatura atual** (não a de login) e a nova duas vezes; se a esqueceu, a administração a zera. O servidor recusa senhas fáceis: sequências (123456), repetições (111111), pares (121212) e trechos da sua matrícula.
3. Toque em **Criar senha** (ou **Trocar senha**).
4. **Senha criada aguarda a liberação:** ela só assina depois que outra pessoa — a chefia imediata, a direção ou a administração — a **libera**, confirmando com você que foi você quem a criou (a tela mostra quem libera). Até lá, assinar entrega só o rascunho "NÃO ASSINADO". A chefia libera em **Assinaturas da equipe** › **Liberar senha** (com motivo), e a pendência aparece em "Precisa de você".
Ninguém vê a sua senha — nem a administração: o servidor guarda só um resumo. Ela **não fica guardada no aparelho**. Cinco erros seguidos ao assinar **bloqueiam** a assinatura; quem desbloqueia é a chefia imediata (com motivo). A administração pode **zerar** a senha (por exemplo, se alguém a viu): aí você cria outra com a senha de login. Cinco erros de senha de login nesta tela, em 15 minutos, pedem para aguardar 15 minutos. Conta que entra só por código de e-mail, sem senha de login, cria a senha de login antes (**Alterar senha**).

### Como instalar no celular
- **Android (Chrome):** abra o endereço, toque no menu ⋮ e em **Instalar app** (ou *Adicionar à tela inicial*).
- **iPhone (Safari):** abra o endereço, toque em Compartilhar e em **Adicionar à Tela de Início**.
Depois disso o app abre em tela cheia, como um aplicativo, e funciona sem internet.

### Como atualizar o app
Não precisa fazer nada: quando há versão nova, o app baixa sozinho e avisa *Nova versão do DFP Campo disponível — ela será aplicada ao reabrir o app*. Feche o app por completo e abra de novo (com internet).

---

## 3. Fiscal: demandas

### Aba Demandas
Mostra as demandas que a chefia distribuiu para você, filtradas por situação (Cadastrada, Em atendimento, Concluída). Cada cartão traz endereço, bairro, origem e prazo. Toque em **qualquer parte do cartão** para abrir a ficha; no teclado, o cartão abre com Enter ou Espaço. Tocar no cartão só **abre** — conferir uma demanda não muda a situação dela: a ficha passa a *Em atendimento* no primeiro trabalho de verdade (digitar, salvar, anexar) ou com o botão do cartão **Iniciar Vistoria** (que muda conforme a situação: **Iniciar Vistoria**, **Continuar Ficha** ou **Ver / Editar Ficha**). Botões de dentro do cartão (como **Criar Retorno**, na Distribuição da chefia) fazem só o que dizem. No celular, a barra de baixo mostra todas as abas com o nome inteiro; quando são muitas (chefia), ela rola de lado.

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
No topo da seção fica **Emitir documento oficial pelo app (sai com número do talão)**, com um botão para cada tipo: **Termo de Orientação**, **Notificação**, **Intimação** e **Auto de Infração**. O formulário de emissão abre já no tipo escolhido, com os dados da ficha, e o número oficial volta sozinho para a ficha. De qualquer ponto da ficha, a pílula **Emitir Auto / Intimação / Notificação**, na barra do alto, leva a esses botões. O que já está registrado na ficha aparece logo abaixo (ex.: *Registrado nesta ficha: Intimação nº 123*).

O que foi lavrado **em papel** (talão manual) fica abaixo, no quadro recolhível **Lavrei o documento em papel (só registrar o número)** — o título mostra o resumo (ex.: *1 foto/PDF de papel · Intimação nº 123*). Dentro do quadro, marque **Notificado**, **Intimado** ou **Autuado (A.I.)** e informe os números; para anexar a foto ou o PDF do papel, use **Anexar Notificação / Intimação / Auto (Ler Auto)**: o app lê e preenche número, data, prazo e valor (confira sempre). Com foto ou PDF de papel anexado, a emissão pelo app **some desta ficha** (para não duplicar o ato); removendo as fotos, ela volta. Defina o **Prazo para Retorno**; a **Data Limite** é calculada sozinha.

Ao tocar em **Assinar e gerar relatório** numa ficha com irregularidade (seção 4) e sem nenhum documento — nem emitido nem de papel —, o app pergunta **"Foi constatada irregularidade. Emitir documento agora?"**, com os quatro tipos e **Não, só assinar e gerar o relatório**. A pergunta não impede o relatório e não aparece de novo naquela ficha depois do "não".

### Seção 7 — Relatório / despacho do fiscal
Toque em **Gerar Despacho Automático** para montar o texto formal com os dados da ficha (com IA quando há internet; sem ela, um modelo padrão). Revise, complete e toque em **Copiar p/ SEI** para colar no processo. O botão **Falar** também funciona aqui.

### Finalizar a ficha
1. Toque em **Assinar e gerar relatório** (a partir da 2.14.2; antes, "Gerar Despacho"). A ficha é concluída, recebe número sequencial e é enviada ao servidor; em seguida abre a **tela de assinatura** (veja abaixo).
2. Assinado, o PDF único (ficha, mapa, relatório, fotos e anexos) é baixado com o bloco **Assinado eletronicamente por…** e o **código verificador**, e fica guardado no servidor.
3. Use **Enviar pelo WhatsApp / compartilhar**, que aparece logo abaixo, para mandar o PDF. O despacho e o WhatsApp saem **do relatório assinado** (a mensagem leva o código verificador); sem assinatura, saem do rascunho marcado **NÃO ASSINADO**.
**Salvar Rascunho** guarda a ficha como *Em atendimento* para continuar depois. A assinatura do relatório é **interna do DFP**: a assinatura oficial do processo continua sendo a do SEI (ou gov.br/ICP-Brasil nos documentos fiscais).

### Assinar o relatório da ficha (2.14.2)
A tela de assinatura mostra o **resumo do que será assinado**, tirado da ficha como está gravada no servidor: estabelecimento, CNPJ/CPF, endereço, data e hora, constatações, medidas, documentos, fotos e despacho. Confira, marque **"Confirmo que sou … e assino este relatório"**, digite a **senha de assinatura** e toque em **Assinar e gerar relatório**.
- Precisa de internet: antes de assinar, o app envia o que falta da ficha. Se a ficha mudou no servidor depois que a tela abriu, o app avisa, recarrega a versão do servidor e pede para conferir de novo — nunca assina um conteúdo que você não viu.
- Toque duplo ou sinal fraco não geram duas assinaturas: o botão trava durante o envio e o servidor reconhece a repetição.
- Sem senha de assinatura, o app abre a criação da senha antes. Senha errada mostra quantas tentativas restam; na 5ª seguida, a assinatura é **bloqueada** até a chefia desbloquear.
- Quem assina é o **fiscal da ficha**. A chefia que abre a ficha de um fiscal não assina por ele; a ficha sem fiscal designado não é assinada.
- **Só o rascunho (NÃO assinado)**, na própria tela, baixa o PDF marcado, sem assinar.
- Fichas antigas, concluídas antes da 2.14.2, continuam como estavam e também podem ser assinadas.

### Ficha assinada: só leitura e "Pedir para alterar"
Assinado o relatório, a ficha fica **travada**: no app ela abre só para leitura, com o aviso e o código, e o servidor recusa qualquer mudança de conteúdo (de qualquer aparelho, também da chefia). Na ficha aparecem **Baixar relatório assinado**, **Pedir para alterar** e o **Histórico de versões** (cada versão com o seu PDF).
Para corrigir: toque em **Pedir para alterar**, explique o que precisa mudar (pelo menos 15 caracteres) e envie. O pedido vai para a chefia imediata e a situação aparece na ficha (*aguardando a chefia*, *autorizado*, *recusado* com o motivo). Só há um pedido pendente por vez; enquanto pendente, você pode **Cancelar o pedido**. Autorizado, a ficha destrava uma vez: corrija e toque em **Assinar e gerar relatório** de novo — sai a **versão 2** (a anterior fica no histórico como substituída).

### Sem internet: rascunho NÃO ASSINADO
Sem sinal, **nada é assinado** e nada que permita assinar fica no aparelho. O app gera o PDF com a faixa e a marca-d'água **NÃO ASSINADO — rascunho** em todas as páginas (não junte ao processo) e a ficha fica em **Precisa de você → assinatura do relatório**, na aba Demandas, como *Aguardando assinatura*. Quando o sinal voltar, toque em **Assinar agora** (um toque abre a tela de assinatura).

---

## 5. Emissão de intimação e auto de infração

### Como emitir um documento oficial
Na seção **6. Medidas**, toque no tipo de documento (**Termo de Orientação**, **Notificação**, **Intimação** ou **Auto de Infração**) — o formulário abre já nele (dá para trocar no campo **Tipo de Documento**). Confira os dados que vieram da ficha (contribuinte, endereço, CNPJ, contatos, data do fato) e preencha a parte específica. São três passos, nesta ordem: **1. Emitir** (o número sai do seu **talão digital**, mesmo sem internet, e o PDF oficial é gerado e registrado) → **2. Assinar** com gov.br, certificado ICP-Brasil ou no SEI → **3. Entregar** ao contribuinte e registrar a **ciência**. Sem assinatura válida o documento não produz efeitos e não pode ser entregue; sem ciência, nenhum prazo corre.
- **Natureza do sujeito:** o chip mostra **PJ (CNPJ)** ou **PF — sem CNPJ, vale a regra de pessoa física**. A natureza é definida pelo CNPJ informado (o fiscal não escolhe); se for empresa, informe o CNPJ.
- **Formas de ciência no PDF:** o ato imprime o mínimo exigido para aquele tipo e natureza e a regra de cada meio, e traz o bloco **Recibo de entrega e ciência** (nome, CPF, qualidade, função, data e hora, declarações e assinatura) para a via assinada à mão. Essa regra fica **congelada** no ato: se a administração mudar as preferências depois, o ato já emitido não muda. Se a regra mudar entre gerar o PDF e registrar, o app pede para gerar o PDF de novo.
- **Notificação meramente informativa:** marque a caixa só quando a notificação não comunicar decisão nem abrir prazo. O PDF sai com o aviso correspondente e a ciência pode ser a confirmação no celular (S1). Sem a marca, vale a regra mais rígida (N2).

### Campos da intimação
- **Fato constatado** (obrigatório): o que foi visto na vistoria.
- **Marcar no talão:** Alvará, Publicidade, Ocupação de solo, PTA, Outras exigências.
- **O que o contribuinte deve fazer (exigência)** (obrigatório).
- **Prazo em dias** (obrigatório; corridos ou úteis, conforme o município): botões **5, 10, 15, 30**. O prazo **conta da ciência**, nunca da emissão; o app mostra quando venceria se a ciência fosse hoje.
- **Dispositivo infringido** (obrigatório: artigo e lei), **Penalidade se descumprir** (obrigatória: artigo e lei da sanção) e **Local para apresentação** (vem do cadastro do município).
- O intimado precisa estar identificado por **CPF/CNPJ ou inscrição municipal**; o fato precisa de data e circunstâncias (mínimo de 20 caracteres) e a exigência deve dizer exatamente o que fazer ou deixar de fazer. O servidor recusa a emissão sem esses requisitos.

### O que sai impresso na intimação
Qualificação do intimado; **1. Fato constatado** (com a data da diligência); **2. Exigência** (prazo em dias, por extenso, contado da ciência — começa no 1º dia útil seguinte à ciência e vence pelo motor de prazos do município, com prorrogação para o primeiro dia útil); **3. Fundamento legal** (dispositivo infringido); **4. Onde e como cumprir**; **5. Consequência do descumprimento** (auto de infração com a penalidade e o seu dispositivo); **6. Defesa** (prazo contado da ciência, CF art. 5º, LV); **Formas de ciência** (o mínimo exigido para aquele tipo e natureza e a regra de cada meio, com a lei e o artigo do Código de Posturas); o **Recibo de entrega e ciência** para a via assinada à mão; QR Code; código verificador; resumo SHA-256; nome e matrícula do agente e o aviso de que o documento só vale com assinatura eletrônica válida. Textos longos continuam na página seguinte.

### Campos do auto de infração
**Relato**, **Local da infração**, **Infringência** (dispositivo violado), **Sanção** (artigo da penalidade) e **Multa imposta** (referência e valor vigente na data do fato). O botão **Enquadrar Valor e Base da Multa (IA)** sugere infringência, sanção e multa a partir do catálogo do município e da IA; a emissão só é liberada depois de marcar **Conferi e assumo o enquadramento**. A sugestão e as suas alterações ficam registradas. Os prazos de pagamento e de recurso impressos vêm do cadastro do município.

### Domicílio declarado pelo autuado (auto de infração, 2.14)
O endereço do auto é o **local da infração**. Ele não serve de endereço de cadastro no sistema tributário. Se o autuado **declarar** outro domicílio na hora da autuação, anote assim:
1. Na emissão do auto, abaixo da multa, toque em **O autuado declarou outro domicílio? (opcional)**.
2. Preencha **Logradouro**, **Número**, **Complemento**, **Bairro**, **CEP**, **Município** e **UF**. O **Município** em branco vale como este município.
3. Emita como de costume. Antes de emitir, o app confere:
   - preencheu qualquer campo → o **Logradouro** é obrigatório (*"Domicílio declarado: informe o logradouro (ou apague os outros campos para usar o endereço do ato)."*);
   - o **CEP** tem 8 dígitos (aceita `24020-000`);
   - a **UF** tem 2 letras (ex.: `RJ`);
   - **outro município** exige a UF.

Cuidados:
- **Não declarou nada? Deixe em branco.** Vale o endereço do ato, que **não** cria cadastro.
- Anote **só** o que o autuado declarou e que consta do auto. O app não confere esse endereço.
- A chefia confere o domicílio antes do cadastro no tributário (**Confirmar autuado e domicílio**, capítulo 12).
- Funciona **sem internet**: o domicílio vai junto com o auto na fila do talão.

### Entrega e ciência: o que vale e o que não vale
A ciência **não** é marcada na emissão: ela é registrada na **entrega**, depois da assinatura (passo **3. Entregar** da tela de emissão, ou depois, em **Pós-Campo → Entregas pendentes**). O Código de Posturas só admite quatro meios:
- **pessoal**, com o recebedor identificado e a assinatura no nível exigido;
- **AR** dos Correios, na data do recebimento comprovado;
- **edital** no Diário Oficial, registrado só pela chefia, quando os outros meios falharam;
- **meio eletrônico com confirmação** identificada do recebedor (e-mail ou WhatsApp).
**Não são ciência:** o envio por e-mail ou WhatsApp, a abertura do link, o aviso de entrega do provedor, a recusa, o AR sem data e a confirmação feita no aparelho do fiscal. **A ciência tácita deixou de existir** na v2.11, e o contribuinte "autorizar o canal" não substitui a confirmação. O comparecimento espontâneo (defesa ou petição que cita o ato) também vale, registrado pela chefia.

### Nível mínimo de ciência (régua da entrega)
No passo 3, a faixa do topo mostra a **régua** do ato, por exemplo: *Intimação · PJ — mínimo: via assinada à mão, gov.br ou ICP-Brasil. Recebem: representante (conferido), procurador, gerente, colaborador.* Os níveis são:
- **S1 — confirmação no celular do recebedor:** ele abre o documento no celular dele e confirma com o CPF. Só vale no **Termo de Orientação** e na **Notificação meramente informativa**.
- **N2 — via impressa assinada à mão** (com foto e a via original arquivada) **ou Termo de Ciência assinado com gov.br**. É o mínimo da Notificação, da Intimação e do Auto.
- **Q3 — Termo de Ciência assinado com certificado ICP-Brasil.** Sempre aceito. Se o município fixar Q3, a via assinada à mão deixa de valer para aquele ato.
Se o município ainda não cadastrou o **decreto do nível mínimo**, a faixa avisa *S1 e gov.br indisponíveis*: use a via assinada à mão, ICP-Brasil ou AR. O app só mostra as formas que atendem ao mínimo daquele ato.

### Quem pode receber pessoalmente
Para todos: **nome completo**, **CPF** (com dígito válido), **documento com foto conferido** (marque a caixa), **maior de 18 anos** e a **qualidade** de quem recebe. Recusar-se a informar o CPF é recusa.
- **Pessoa física (sem CNPJ):** **titular** (o CPF tem de ser o do ato; se o ato não tem CPF, o nome tem de conferir), **representante legal** de incapaz (anexe o documento de tutela, curatela ou guarda) ou **procurador**. Familiar, empregado, vizinho ou porteiro **não** recebem documento de pessoa física: use AR, e-mail com confirmação ou volte para entregar ao titular.
- **Pessoa jurídica (com CNPJ):**
  - **Representante legal:** toque em **Conferir no QSA** (dados abertos do CNPJ: *confere*, *não confere* ou *não conferido*). Só vale para quem tem **poder de administração** (sócio-administrador, administrador, diretor). Se não conferir, anexe a **foto do ato constitutivo** (contrato social/estatuto e ata) — o cartão CNPJ não prova poderes; se a pessoa gerencia o local mas não administra a empresa, registre como gerente.
  - **Procurador:** anexe a **procuração** e o **documento do outorgante** e marque que conferiu a assinatura do outorgante (não precisa de firma reconhecida). Informe se os poderes são gerais ou específicos; no **Auto**, só valem poderes **específicos** para receber a comunicação.
  - **Gerente ou encarregado:** informe a função; ele declara que responde pelo estabelecimento naquele momento.
  - **Colaborador** (funcionário que atende): informe a função; ele declara que recebe em nome da empresa e entregará ao responsável. No **Auto de Infração**, só se o gerente foi procurado e estava ausente: marque a caixa e informe quem foi procurado (o município pode proibir de vez).
  - Para gerente e colaborador, o app registra a **localização** do aparelho; se ela não vier (ou o app indicar que você está longe do endereço), escreva a justificativa.
- **Estrangeiro sem CPF:** escolha RNM ou passaporte e informe número e país; só pela **via assinada à mão**.

### Entregar pessoalmente: as três formas
- **Confirmação no celular do recebedor (S1):** toque na forma e mostre o **QR**. O recebedor lê com o celular **dele**, abre o documento e confirma digitando o CPF. O QR vale 30 minutos (padrão). Toque em **Já confirmou? Atualizar**. Se a confirmação for tentada num aparelho com sessão de servidor ou no aparelho do fiscal, ela é recusada.
- **gov.br ou ICP-Brasil (N2/Q3):** pelo QR, o recebedor abre o documento, **baixa o Termo de Ciência**, assina no assinador gov.br (ou com certificado ICP) e **envia o termo assinado** na mesma página, em até 24 h (padrão). O CPF do certificado tem de ser o do recebedor identificado por você. Sem decreto, aparece *somente ICP-Brasil*.
- **Via assinada à mão (N2):** o recebedor assina o **Recibo de entrega e ciência** impresso no próprio documento. Veja o item seguinte.

### Via assinada à mão: checklist, foto e arquivo
1. Confira e marque os **7 itens**: nº e código do ato, data e hora, nome legível, CPF ou documento, qualidade marcada, declaração e assinatura.
2. Diga como entregou o inteiro teor: **via impressa** (contrafé) ou **QR para baixar** no celular do recebedor (o app espera o download).
3. Confira a **data e a hora escritas no recibo** (padrão: agora). O registro aceita até 72 h depois; acima de 24 h, justifique.
4. **Fotografe a via** assinada (legível).
5. Informe o **lote do arquivo**, se já souber. Sem ele, fica a pendência **via física a arquivar** em Pós-Campo, até a chefia (ou você) informar lote e caixa.
A via original é a prova: guarde-a conforme a tabela de temporalidade do município. A foto é só uma cópia.

### Recusa e ninguém atendeu
- **Recusou-se a receber** (a receber, a informar o CPF ou a assinar): escolha o tipo, descreva as circunstâncias (quem recusou, como se identificou, hora). **Não é ciência** e o prazo não corre. Escolha o próximo meio: **AR** (já vem marcado), **e-mail com confirmação** (se houver canal válido) ou **edital** (só aparece se a lei local autorizar o edital logo após a recusa).
- **Ninguém atendeu** (fechado, responsável ausente): tire a **foto da fachada** (obrigatória) e descreva o que encontrou; a localização é registrada (sem ela, justifique). A tentativa conta como diligência para o edital.

### Prazo depois da ciência
Registrada a ciência, o documento mostra, por exemplo: *ciente em 14/03 (sábado) — via assinada à mão (N2; mínimo N2) · prazo começa 16/03 · vence 25/03 · Comprovante de ciência*. A data da ciência é a do **fato** (confirmação, recibo, AR ou edital); o prazo começa no **1º dia útil seguinte** e é contado pelo motor de prazos do município. Na intimação, a revistoria é agendada para o vencimento; no auto, corre o prazo de defesa. A ciência é de gravação única.

### Comprovante de ciência
O **Comprovante de Ciência e Entrega** (número do ato + **/CC**) é gerado no servidor uma única vez, com SHA-256. Traz: o ato e a assinatura do agente; o sujeito passivo; o meio, o **nível alcançado × mínimo exigido** (*atende*); a data e a regra da data (ex.: AR: vale a data mais tardia); o início e o vencimento do prazo; o recebedor (nome, **CPF mascarado**, qualidade, função) e as provas (QSA, procuração, ato constitutivo); as evidências técnicas (IP truncado, navegador, localização arredondada); a cronologia completa da entrega e a âncora do dia. Baixe pelo botão **Comprovante de ciência** (fiscal), na página de confirmação (recebedor) ou no validador público (qualquer pessoa com o número e o código). Chama-se *comprovante*, e não certidão, porque ainda não leva assinatura do órgão.

### Talão digital e numeração oficial
Ao entrar online, o app reserva para você uma faixa de números de intimação, auto e ficha. Por isso dá para emitir com número oficial sem internet, sem repetir número entre fiscais. O documento emitido offline sobe com o mesmo número quando a conexão volta.

**Emissão com o servidor sem resposta (sinal fraco).** Com internet, o ato só abre com a decisão do servidor; aos 8 s a tela fica livre com *Aguardando o servidor* (pode fechar e continuar). Se não chegar resposta nenhuma, o ato segue como emissão sem sinal (**Emitido (fila)**, mesmo número) quando a chamada desiste: cerca de **15 s** se só o registro do ato não responde, cerca de **60 s** se o envio do PDF trava e, no pior caso (envio do PDF + registro + nova conferência do número), **mais de 90 s**. Enquanto o servidor não confirmar o registro, a tela da emissão avisa **"Aguardando a confirmação do servidor — não entregue ainda"** e o PDF que sai do visualizador (baixar, compartilhar, abrir no navegador) leva faixas e marca d'água **AGUARDANDO CONFIRMAÇÃO DO SERVIDOR — NÃO ENTREGAR** e o nome *…-AGUARDANDO-CONFIRMACAO.pdf*: **não entregue essa via**. O app registra o ato sozinho quando a internet voltar (ou em **Sincronizar agora**, na fila); confirmado, o aviso some e **Ver PDF** (ou Documentos fiscais → Consultar) traz a via oficial, sem marca. Assinatura e registro da entrega só ficam disponíveis depois da confirmação. Se o servidor recusar, o documento não vale e o app mostra o motivo. Faixas antigas sem uso são inutilizadas pela administração, com registro.

### Corrigir ou cancelar documento emitido
Documento emitido nunca é apagado nem editado. Para corrigir, use **Emitir Ato Retificador**: o novo documento fica ligado ao original, que passa a constar como *Retificado*. Para anular, a chefia faz o **cancelamento** com motivo fundamentado (mínimo de 10 caracteres). As duas ações ficam na trilha de auditoria e aparecem no validador público.

---

### Qual documento usar (Fase 3)
- **Termo de Orientação:** preventivo/educativo. Registra a orientação dada; sem obrigação e sem penalidade.
- **Notificação:** só informa (ato, fato, pendência cadastral ou decisão). **Não cria obrigação de fazer ou deixar de fazer** e não tem prazo sancionatório; o app nem mostra o campo de prazo e não agenda revistoria. Marque **meramente informativa** só se ela não comunicar decisão (decisão abre prazo de recurso): sem a marca, a ciência exige N2 (via assinada, gov.br ou ICP).
- **Intimação:** ordem de fazer ou deixar de fazer, com **prazo legal** contado da **ciência** pelo motor de prazos do município (dias corridos ou úteis, feriados, prorrogação para o dia útil seguinte), o dispositivo infringido e a penalidade do descumprimento. A **revistoria é agendada** quando a ciência é registrada.
- **Auto de Infração:** só em duas hipóteses, escolhidas na tela (sem elas o servidor recusa):
  - **A — intimação descumprida:** toque na intimação vencida do mesmo contribuinte (a lista aparece sozinha). Só vale intimação **com ciência registrada** e prazo vencido. A revistoria dela é encerrada como *descumprida*.
  - **B — não admite intimação prévia:** informe (ou toque no chip do) dispositivo legal que autoriza a autuação direta. Se o dispositivo escolhido admitir intimação, o servidor recusa.

### Emitir, assinar e entregar
Os dados da ficha (contribuinte, endereço, CNPJ, fato) já vêm preenchidos — não redigite. Na **intimação**, a partir do fato e das leis do município o app também sugere a **exigência**, o **dispositivo infringido**, o **prazo**, o que **marcar no talão** e a **penalidade se descumprir** (do catálogo de infrações, com o valor da multa vigente; outras penalidades possíveis aparecem para tocar e trocar). Pode preencher em qualquer ordem: ao mudar o fato ou as marcações, os campos que você ainda não editou se ajustam sozinhos, e **Sugerir de novo** refaz tudo. O dispositivo aceita "Art. 121", "Arts. 191, 196" ou "artigos 113 e 121". Se o fato menciona intimação anterior ou reincidência, o app avisa que o ato cabível pode ser o **Auto de Infração (hipótese A)**. Dados secundários (inscrição, contatos) ficam em **Mais dados do contribuinte**. Um só botão primário: **Emitir documento**. Ao emitir, o PDF **abre na tela** (visualizador do próprio app, igual no iPhone, no Android e no computador), com **+/−** para ampliar, **Salvar / compartilhar** (no celular abre a folha de compartilhamento: salvar em Arquivos, WhatsApp, e-mail, imprimir) e **Baixar PDF**; o botão **Ver PDF**, no passo 2, abre de novo a qualquer momento (para documentos abertos pela aba Documentos fiscais ou pelo Pós-Campo, o PDF vem do servidor). Depois aparecem, na mesma tela, o passo **2. Assinatura** (gov.br/ICP-Brasil, SEI quando configurado; no ambiente de demonstração, uma assinatura simulada) e o passo **3. Entrega e ciência**.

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
  - **Entregas pendentes** (todos os planos): documentos que faltam assinar ou entregar, aguardando AR, confirmação ou edital, ciências a renovar e vias físicas a arquivar. Veja **Pós-Campo: entregas pendentes** (seção 7).
  - **Apreensões e lacres:** inventário por item, entrada no depósito, prazo de guarda, lacres numerados e, pela chefia, a destinação (devolução, doação, descarte). Cada termo tem SHA-256 encadeado ao anterior. **Vínculo pendente:** o registro feito com o número de uma ficha ou documento que ainda não existe no servidor do município (em geral, o fiscal registrou antes de a ficha sincronizar) aparece no alto do painel, com o número citado; o vínculo é feito sozinho quando a ficha chegar. Se continuar pendente depois de o fiscal sincronizar, confira com ele o número certo. O sistema nunca liga o registro a uma ficha de outro município.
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

### Assinatura interna do relatório (DFP) e assinatura oficial
Desde a 2.14.2 o **relatório da ficha de vistoria** é assinado no próprio app com a **senha de assinatura** (capítulo 2): é a assinatura eletrônica **interna** do DFP, que registra quem assinou, quando e o resumo (SHA-256) do conteúdo e do PDF. Ela não tem validade pública: os **documentos fiscais** (intimação, auto, notificação, termo) e o processo continuam assinados por gov.br/ICP-Brasil ou pelo **SEI**, como abaixo. A chefia confere um relatório pelo código em **Menu → Assinaturas da equipe → Conferir um relatório pelo código** (e, se quiser, escolhe o PDF recebido para saber se é o arquivo registrado).

### Assinatura eletrônica do fiscal
A assinatura desenhada na tela foi **abolida**: não tem validade jurídica. Todo documento é assinado por meio juridicamente válido (Lei 14.063/2020): **gov.br** (assinatura avançada), **certificado ICP-Brasil** (qualificada) ou **SEI**, quando o município integra o sistema. O PDF traz nome e matrícula do agente, código verificador e SHA-256; o validador mostra quem assinou e por qual meio. Sem assinatura válida, o documento não pode ser entregue.
**Decreto do nível mínimo:** o gov.br e o SEI dependem do decreto municipal que fixa o nível mínimo de assinatura. Se o município ainda não o cadastrou, eles são aceitos só durante a transição de 30 dias; depois, o servidor recusa (*gov.br sem decreto do nível mínimo*) e você assina com certificado **ICP-Brasil**. Em produção, a cadeia do certificado precisa ser conferida até uma raiz confiável.

### Assinar pelo SEI
**A partir da 2.14, o normal é assinar no próprio DFP com gov.br ou ICP-Brasil.** O PDF assinado vai para o processo SEI como documento externo (no SEI ele é anexado, não assinado de novo). Se você tocar em **Enviar para assinatura no SEI** (passo **2. Assinatura** da emissão) e o município usa esse padrão, o app responde *"assine com gov.br ou ICP-Brasil: o SEI recebe o PDF já assinado"*.

Só quando o município escolheu **assinar no SEI** (configuração da administração): toque em **Enviar para assinatura no SEI** no passo **2. Assinatura** (no detalhe do documento, o quadro do SEI tem o mesmo pedido: **Pedir assinatura no SEI**). O documento vai para o bloco de assinatura; quando **você** assina no SEI com o seu usuário, o app recebe a confirmação e libera a entrega. A assinatura de outra pessoa não vale como sua. Toque em **Atualizar** para ver a situação. Mais detalhes no capítulo 12.

### Assinar digitalmente com gov.br ou ICP-Brasil
1. Emita o documento: o PDF abre na tela. Use **Salvar / compartilhar** (ou **Baixar PDF**) para guardar o arquivo no aparelho — ou, depois, **Ver PDF** no passo 2.
2. Assine no assinador gov.br (assinador.iti.br) ou com o seu certificado ICP-Brasil.
3. No passo **2. Assinatura** da tela de emissão (ou em Pós-Campo → Entregas pendentes → **Assinar e entregar**), toque em **Enviar PDF assinado**.
4. O **servidor** confere a assinatura e mostra o resultado: *Assinatura digital conferida ✓* com o nome do assinante e a data, ou *Assinatura recusada* com o motivo.
É preciso estar online e com o documento original já sincronizado.
Antes de enviar, o app lê o arquivo no próprio aparelho: se não for PDF ou não tiver assinatura digital (por exemplo, o PDF emitido ainda sem assinar), avisa na hora e não envia. Todo resultado aparece no quadro do passo 2 e num aviso por cima da tela. No **ambiente de testes** a conferência é simulada no aparelho e nada é enviado ao servidor.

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
Qualquer pessoa pode conferir um documento: lendo o QR Code ou, na tela de login, tocando em **Validar Autenticidade de Intimação / Auto (QR Code)** e digitando o **Nº do documento** e o **Código verificador**. Se for autêntico, aparecem tipo, número, situação (emitido, assinado, enviado, cancelado, retificado), datas, contribuinte com documento mascarado, fiscal, a situação da assinatura digital e um link de 10 minutos para baixar a via oficial. Sem o código, não valida. Muitas tentativas erradas bloqueiam a conexão por 1 hora.
O quadro da **ciência** mostra: *Ciência registrada em DD/MM/AAAA — meio — nível (mínimo exigido: atende) — recebido por J. S. (gerente)* (só as **iniciais** e a qualidade de quem recebeu, nunca o CPF), quando o prazo começou e vence, o SHA-256 do comprovante e o botão **Comprovante de ciência**. Sem ciência: *ainda não registrada — os prazos não começaram a correr*, com a situação (ex.: aguardando AR). Em renovação: *ciência em renovação por vício formal — os prazos dependem da nova ciência*.

### Conferir se o arquivo recebido é o original
No validador, depois de validar o número e o código, selecione o PDF em **Verificação Criptográfica de Integridade do PDF**. O resumo SHA-256 é calculado no próprio aparelho (o arquivo não é enviado) e comparado com o original e com a versão assinada. Resultado: *Integridade confirmada* (indica se é o original ou a versão assinada) ou *Divergência detectada*.

---

## 7. Envio ao contribuinte

### Enviar por e-mail com confirmação
Depois de assinar, no passo **3. Entregar**, toque em **E-mail**, confira o endereço e informe a **origem** dele (*informado pelo contribuinte*, *cadastro mobiliário*, *CNPJ/Receita*, *termo de adesão* ou *petição*) e a **referência** (ex.: quem informou, nº do protocolo). O servidor recusa e-mail do domínio da prefeitura e e-mail de servidor. Ele envia o PDF oficial assinado com o resumo SHA-256, o link para validar, o **link de confirmação** (uso único; em produção o fiscal não vê o link), o endereço de atendimento e o aviso contra golpes. O texto avisa que **o envio não é ciência** e que a confirmação é identificada.
- Termo de Orientação e Notificação meramente informativa: o contribuinte confirma com o CPF (S1).
- Notificação, Intimação e Auto: o contribuinte assina o **Termo de Ciência** com gov.br ou ICP-Brasil (N2).
- Se o mesmo e-mail já foi usado para outro contribuinte (**canal compartilhado**), exige-se sempre gov.br ou ICP-Brasil e a chefia é avisada.

### Situação do envio e prazo de confirmação
Logo após o envio aparece a **Situação do envio**: *Aceito pelo provedor* → *Entregue na caixa do destinatário* (ou *DEVOLVIDO*, se o endereço não existe; *Entrega atrasada*; *Marcado como spam*). **Entregue não é ciência.** A ciência só aparece quando o contribuinte **confirma** na página de confirmação. O prazo para confirmar é de **5 dias úteis** (padrão do município): sem confirmação, o documento passa a *eletrônico sem confirmação*, você recebe um aviso e deve **entregar pessoalmente ou por AR**. O link continua valendo até expirar (padrão 30 dias): se o contribuinte confirmar depois, a ciência vale da data da confirmação. A chefia e o admin veem os envios em Administração → Segurança → Comunicações.

### Página de confirmação do recebedor
O link do e-mail ou do WhatsApp e o QR da entrega pessoal abrem a página de confirmação, que deve ser usada **no celular de quem recebe** (com sessão de servidor aberta ela avisa e não continua). Passos:
1. **Veja o documento:** abre o PDF oficial; o navegador fica vinculado (a confirmação só vale no mesmo navegador que abriu o documento).
2. **Quem é você:** nome completo, CPF, qualidade (titular, representante legal...), função e maioridade. No QR presencial, os dados já vêm do fiscal e o recebedor só digita o CPF.
3. **S1:** lê a declaração, marca a caixa e toca em **Confirmo o recebimento**. **N2/Q3:** toca em **Gerar Termo de Ciência**, abre o assinador gov.br (ou usa o certificado ICP), assina e toca em **Enviar termo assinado**.
4. **Baixar comprovante de ciência.**
Mensagens possíveis: documento não acessado (abra o documento antes), CPF não confere (com as tentativas restantes; 5 erros bloqueiam o link), qualidade não aceita, representação não conferida, nível insuficiente (ex.: precisa de ICP-Brasil), assinatura recusada (com o motivo), ciência já registrada por outro meio, link expirado ou substituído. A página traz o **aviso de privacidade**. Confirmar não é concordar com o conteúdo e não tira o direito de defesa.

### Limites e bloqueios do e-mail
Por segurança: um único destinatário válido por envio; até 3 envios do mesmo documento e 10 para o mesmo endereço a cada 24 horas; documentos cancelados ou retificados não são enviados; se o PDF guardado não conferir com o hash registrado, o envio é bloqueado; sem a origem do endereço, ou com e-mail da prefeitura ou de servidor, o envio é recusado. No ambiente de demonstração o e-mail é simulado (não sai de verdade) e a tela mostra o link de confirmação de teste.

### Enviar por WhatsApp
**WhatsApp** (passo 3): informe o número, a **origem** e a referência. O app abre o WhatsApp com o número do documento e o **link de confirmação**. Como o link passa pelo seu celular, **a confirmação pelo WhatsApp exige sempre assinatura gov.br ou ICP-Brasil** do contribuinte, em qualquer tipo de ato. O envio pelo WhatsApp **nunca** vale, sozinho, como ciência. Mesmo prazo de 5 dias úteis do e-mail. Para entrega em mãos, use **Pessoalmente**.

### Documentos fiscais (aba própria, separada das fichas de vistoria)
A aba **Documentos fiscais** (ícone de pastas, na barra de baixo do celular) é o **controle dos atos lavrados** — autos, intimações, notificações e termos de orientação —, separado das fichas de vistoria. O **fiscal** vê só os documentos que **ele** lavrou; a **chefia** (coordenação, direção, administração), todos do município. Para o fiscal, o número ao lado de **Documentos** na barra mostra quantos documentos esperam uma ação dele.

**Pendências (fiscal) — a próxima ação de cada documento, com um toque.** O prazo só corre depois da **ciência**; por isso a lista põe na frente o que destrava o processo, nesta ordem: **Prazo vencido** (intimação com ciência vigente e prazo esgotado), **Assinar**, **Entregar** e **Aguardando ciência**. Os botões coloridos no alto filtram por ação. Em cada cartão:
- **Assinar agora / Entregar agora / Ver situação:** abre direto o passo certo da tela de emissão daquele documento.
- **Lavrar Auto (hipótese A):** abre o Auto de Infração **já vinculado** à intimação descumprida, com contribuinte, endereço, CNPJ, relato ("Descumprimento da Intimação nº …, cujo prazo venceu em …") e infringência preenchidos. Confira o relato e a multa e emita.
- **Cumprida:** registra que a intimação foi cumprida na revistoria (pede confirmação) e tira o documento da lista.
- **Enviar PDFs assinados (vários):** assinou vários documentos no gov.br? Escolha todos os PDFs de uma vez. O app reconhece cada documento pelo **número no nome do arquivo** (ex.: `INT-2026-0012.pdf`) ou, sem número, pelo **conteúdo** (o PDF assinado contém o emitido). Cada arquivo é conferido pelo servidor como no envio individual; o resultado aparece linha a linha (conferido ✓, recusado com o motivo, sem assinatura, não encontrado).

**Como o fiscal consulta os próprios documentos em campo (2.13.1).** Há três caminhos, todos com um toque:
- **No início do modo de campo** (aba **Demandas**, logo abaixo do cartão "documentos esperam você"): o quadro **Consultar meus documentos** tem um campo só — **"CNPJ, CPF, razão social ou nº do documento"** — e os botões de período **Hoje**, **7 dias**, **30 dias**, **Este ano** e **Escolher datas**. Digite (ex.: `11.222.333/0001-81`, `padaria central`, `INT-2026-0012` ou só `12`) e toque em **Buscar**, ou toque direto num período: a aba Documentos abre em **Consultar** já filtrada e mostra o resultado. O app entende sozinho se o texto é o **número** do documento ou o **CNPJ/CPF/nome**. **Escolher datas** abre os campos "Emitido de / até".
- **No menu do seu nome** (no alto da tela): **Meus documentos** abre a consulta com todos os seus documentos, do mais recente para o mais antigo.
- **Na aba Documentos fiscais → Consultar**, com os filtros descritos abaixo. Sem pendências, a aba já abre em Consultar.

**Consultar.** Os campos dizem o que procurar: **CNPJ/CPF ou razão social** (nome ou razão social sem precisar de acentos — "sao joao" acha "São João" —, palavras em qualquer ordem, parte do nome; também inscrição e endereço; o CPF completo acha mesmo com a lista mostrando o CPF mascarado), **Nº do documento** (ex.: INT-2026-0012 ou só 12), **Tipo**, **Situação** (falta assinar, sem ciência, ciente, prazo vencido, cancelado) e **Data de emissão: de / até**, com os mesmos botões **Hoje / 7 dias / 30 dias / Este ano / Escolher datas**. Em **Mais filtros**: período pela **data do fato**, **origem** (emitidos no app ou **talão de papel** registrado na ficha) e, para a chefia, **fiscal**. Os resultados vêm do mais recente para o mais antigo, em **cartões grandes**: tocar no cartão abre os **Detalhes**; embaixo ficam **Ver PDF** (abre na tela) e **Entrega** (passos de assinatura e entrega). Cada cartão mostra número, situação, prazo vencido, defesa/recurso e resultado, situação da **cobrança** (autos), sujeito passivo (CPF mascarado), datas e prazo.

**Sem sinal de internet.** O celular guarda o **índice dos seus documentos** — os que você emitiu neste aparelho (inclusive os que ainda estão na fila para subir) e os que vieram das consultas com internet (ao abrir o app com sinal, os 100 mais recentes são atualizados). São até 500 documentos, **sem o PDF**, com o CPF mascarado, **cifrados** com a mesma proteção da fila segura e apagados quando você **sai da conta**. Sem internet, a busca rápida e a aba Consultar procuram nesse índice, com os mesmos filtros, e avisam **"Sem internet — mostrando o que está guardado neste aparelho"** (a situação pode estar desatualizada). Ver PDF, Entrega, Pendências e Estatísticas precisam de internet. Quando o sinal volta, a consulta volta a ser feita no servidor.

**Ambiente de testes (usuário de demonstração).** A aba Documentos também aparece. Os documentos que você emite na simulação ficam guardados **só no aparelho** (dados e PDF, os 50 mais recentes) com a marca **Simulação** — sem valor legal e **sem nada gravado no banco**. A busca rápida, a consulta (mesmos filtros), os Detalhes e o Ver PDF funcionam com eles; **Resetar Simulação** apaga tudo.

**Detalhes do documento.** Linha do tempo (emissão, assinatura, entregas, ciência e prazo), **documentos vinculados** (intimação ↔ auto da hipótese A, retificações), **defesa e recursos** com os resultados (improcedente — mantido; procedente — anulado; parcialmente procedente) e, no auto, a **multa** e o **processo de cobrança**. Com o módulo de contencioso, a chefia registra a defesa/recurso (protocolo e data) e a decisão fundamentada ali mesmo.

**Processo de cobrança do auto (chefia).** Em Detalhes → **Registrar cobrança**: situação (aguardando lançamento, lançado no tributário, cobrança administrativa, **inscrito em dívida ativa**, execução fiscal, parcelado, pago, extinto/cancelado), nº do processo (obrigatório a partir da cobrança administrativa), nº da CDA, valor (vem sugerido o da multa), data e observação. Cada atualização fica na auditoria; a situação aparece na consulta e nas estatísticas.

**Estatísticas (chefia).** Período (padrão: últimos 12 meses), tipo e fiscal. Indicadores: documentos, com ciência (% em até 7 dias), dias até a ciência, falta assinar (e dias até a assinatura), prazo vencido e **multas** lançadas em autos. Gráfico **por mês e tipo**; barras de situação, ciência por meio, defesas e recursos, cobrança e bairros; **mapa de calor** dos documentos lavrados com filtro **por tipo** (amarelo = poucos, vermelho escuro = muitos; pontos pela ficha com GPS ou pelo alvo cadastrado — os sem localização são contados à parte); e o **Resumo por fiscal**: total e por tipo, falta assinar, sem ciência, cientes, dias até a ciência, prazo vencido, cancelados, autos anulados em defesa/recurso (indicador de qualidade), multas e data do último documento. Clique num fiscal para filtrar o painel inteiro.

**Aviso ao lavrar.** Ao abrir a emissão (ou ao digitar CPF/CNPJ, inscrição, nome ou endereço), o app procura documentos já lavrados **no município** para a **mesma empresa ou pessoa** (mesmo CPF/CNPJ, mesma inscrição, mesmo nome sem "Ltda/ME") ou o **mesmo endereço** (logradouro e número, sem bairro ou complemento) e mostra a lista com a situação (ciente, sem ciência, prazo vencido, cancelado) e o motivo. Documentos de **outro fiscal** aparecem só com tipo, número, data, situação e nome do fiscal. Havendo intimação com prazo vencido, o botão **Lavrar Auto (hipótese A) vinculado à …** troca o tipo e vincula a intimação.

**Documentos de papel.** Os documentos lavrados no talão manual e registrados na ficha (marcados e numerados) aparecem na consulta como **talão de papel** (filtro *Origem*); a foto fica na ficha.

### Pós-Campo: entregas pendentes
A aba **Pós-Campo → Entregas pendentes** lista o que falta: entregar, aguardando AR, confirmação ou edital, eletrônico sem confirmação, pesquisa de endereço, bloqueado para a chefia, **ciência a renovar** e **via física a arquivar**.
- **AR postado:** código (ex.: AB123456789BR), serviço (AR ou **AR Mão Própria** — travado como obrigatório no Auto de pessoa física), endereço, **origem do endereço** (do ato, cadastro, CNPJ, informado pelo contribuinte ou diligência), comprovante de postagem e data.
- **AR recebido:** **data escrita no AR** e/ou **data do rastreamento** (vale a mais tardia; sem nenhuma data o registro é recusado), nome e documento de quem assinou, **é o titular?**, imagem da frente (obrigatória), verso e print do rastreamento. AR com Mão Própria assinado por outra pessoa **não gera ciência**: faça nova entrega. Sem Mão Própria, AR recebido por outra pessoa no endereço vale.
- **AR devolvido** (imagem obrigatória com o motivo dos Correios): *ausente, recusado ou não procurado* → se você ainda não tentou pessoalmente, tente com foto; *mudou-se, desconhecido, endereço insuficiente ou número inexistente* → **pesquisa de endereço**; *falecido* → **bloqueado** até a decisão da chefia.
- **Diligência de endereço:** tipo (cadastro mobiliário, imobiliário, CNPJ/Receita, concessionária, vizinhança, outra), fonte, resultado, endereço novo (se achou) e arquivo. Com endereço novo, o documento volta para entrega.
- **Edital** (só chefia): veja **Edital, comparecimento e decisões (chefia)** na seção 9.
- **Via física a arquivar:** informe **lote** e **caixa** (e o local) onde a via assinada foi guardada.
- **Ciência a renovar:** a ciência antiga foi registrada por meio que não vale mais (ex.: tácita, WhatsApp enviado, clique no link da versão anterior). Faça **nova entrega** por qualquer meio; a nova ciência substitui a antiga, que continua guardada.
- **Domicílio eletrônico:** só aparece se o município tiver lei do domicílio eletrônico; registro pela chefia, com comprovante.
- **Integrações (e-Cidade e SEI)** (só chefia, com o módulo contratado): pendências com a orientação do que fazer, envios com problema e o que falta fazer no SEI. Veja o capítulo 12.

---

## 8. Sem internet

### Como funciona o modo offline
Ficha, fotos, talão digital, emissão e PDF funcionam sem internet. Tudo fica guardado com criptografia no aparelho e sobe sozinho, em segundo plano: ao abrir o app, ao voltar para ele, quando a internet retorna e a cada 2 minutos. Não existe botão de sincronizar. O selo *Pendente (n)* mostra quanto falta subir.

### Ficha "alterada em outro aparelho" (conflito)
Se a ficha mudou no servidor (por exemplo, a chefia redistribuiu ou mudou a coordenação) enquanto a sua edição esperava envio, ela aparece na fila como **alterada em outro aparelho**, com quem mudou e quando. Escolha **Manter a minha** (a sua edição é gravada sobre a versão do servidor) ou **Usar a do servidor**. A **coordenação** da ficha é decisão da chefia: para o fiscal, a fila mostra só a coordenação atual do servidor ("definida pela chefia") e a sua edição é gravada com ela. O app só deixa de mostrar o conflito quando tem certeza de que a versão do servidor é exatamente a que o próprio aparelho enviou (gravação cuja resposta se perdeu).

### Ficha assinada recusada na fila
Se um aparelho desatualizado tentar enviar uma mudança numa ficha cujo relatório já foi assinado, o servidor recusa e a fila mostra **Recusado pelo servidor — ficha assinada**, com **Recusa definitiva: não é reenviada sozinha**. A sua alteração continua guardada como rascunho. Escolha **Pedir para alterar** (autorizado, toque em **Enviar de novo**) ou **Descartar minha alteração (usar a assinada)**. Na chefia, uma validação feita antes da nova assinatura do fiscal aparece como **validação antes da nova assinatura**, com **Desfazer a validação (usar a do servidor)**: valide depois que o fiscal assinar.

### Mensagem "Entre online p/ sincronizar"
A sessão expirou enquanto você estava sem internet. Conecte-se, saia e entre de novo com e-mail e senha; as pendências sobem em seguida. Nada se perde.

### O que precisa de internet
Primeiro acesso, alterar senha, **criar ou trocar a senha de assinatura**, **assinar o relatório** (sem sinal sai o rascunho NÃO ASSINADO), **pedir alteração** de ficha assinada, **Sair de todos os aparelhos**, envio por e-mail, envio do PDF assinado digitalmente, **registro da entrega e da ciência** (confirmação no celular do recebedor, gov.br/ICP, via assinada, AR, edital), IA (despacho, legendas, leitura de documentos, enquadramento), validador público, monitoramento de leis e as telas da chefia com dados da equipe. A via assinada à mão pode ser registrada quando a internet voltar, até 72 h depois (acima de 24 h, com justificativa).

---

## 9. Coordenação e direção

### Distribuir demandas
Aba **Distribuição** → **Nova Demanda**: escolha o fiscal, informe origem, processo, endereço, bairro e prazo. Para trazer os dados de um processo do SEI ou de um card do Colab sem digitar, use **Colar e preencher** (veja a seção seguinte). **Importar XLSX** cadastra várias de uma vez. O fiscal recebe na aba dele automaticamente.

### Nova demanda em 1 clique (SEI ou Colab, 2.14)
Só a **chefia** e a **administração** importam. Se um fiscal tentar (por exemplo, pelo favorito), o app avisa *"A importação de demandas é da chefia (Distribuição › Nova Demanda)"* e não preenche nada.

**Passo a passo:**
1. Copie o texto da tela do processo no SEI (pesquisa pública ou tela do processo), de um despacho, de um e-mail ou o card do Colab.
2. Aba **Distribuição** → **Nova Demanda** (cartão "Sinalizar Novo Processo / Chamado") → **Colar e preencher**. Também vale colar com **Ctrl+V** em qualquer lugar do cartão ou **arrastar** o texto até ele.
3. Abre a prévia **Confira antes de aplicar**. A etiqueta do alto mostra a origem: *Detectado: SEI*, *Detectado: Colab* ou *Origem não identificada*.
4. Cada campo traz a confiança (*confiança alta*, *confira* ou *baixa — confira*) e uma caixa de marcar. Desmarque o que não quer.
5. Se você já tinha digitado algo, o app mostra *"Você já digitou: … Marque para substituir"*. O que você digitou só muda se você marcar.
6. Leia os avisos em vermelho: demanda com a mesma referência, demanda em aberto no mesmo endereço ou estabelecimento e documentos já emitidos para o mesmo alvo. Se for o mesmo caso, cadastre como **Retorno**.
7. Toque em **Aplicar selecionados** (ou **Descartar** para desistir). O app diz quantos campos preencheu.
8. Complete o que falta, escolha o fiscal e o departamento e cadastre como de costume. CNPJ e localização no mapa, se encontrados, vão para a ficha.

**Outras formas de trazer os dados** (todas abrem a mesma prévia):

| Situação | Como fazer |
|---|---|
| O app não consegue ler o que foi copiado | **Mais formas** → cole na caixa → **Ler e mostrar o que achei** |
| Computador, na tela do SEI ou do Colab | Clique no favorito **Enviar ao DFP** (veja abaixo). O DFP abre com os dados para conferir. O favorito não envia nada ao SEI |
| Celular Android | Com o DFP Campo instalado, no app do Colab ou no navegador, toque em **Compartilhar › DFP Campo**. A Nova Demanda abre preenchida para conferir |
| iPhone | Copie o texto e toque em **Colar e preencher** (o iPhone pede para permitir colar) |
| Só o número do processo | **Mais formas** → **Buscar no SEI pelo número do processo** → digite o número → **Buscar no SEI** |

**Instalar o favorito (computador):** **Mais formas** → **Atalhos de 1 clique (computador e celular)**. Arraste o botão **Enviar ao DFP** para a barra de favoritos do navegador. Se não conseguir arrastar, use **Copiar o código do favorito** e crie o favorito à mão. Se você ainda não entrou no DFP, os dados são lidos depois do login. A administração tem o mesmo código no botão **Atalho 1-Clique SEI** (Administração → Integrações).

**Buscar no SEI:** só aparece quando a ligação automática com o SEI está ativa e liberada para consulta. A barra mostra o andamento e a resposta chega em até um minuto; **Parar** cancela. Número de outro órgão é recusado. A resposta não traz CPF nem nome de pessoa física. Há um limite de buscas por hora para cada usuário.

**Proteção de dados:**
- Nome, CPF, telefone e endereço de quem denunciou **nunca** entram na demanda. Quem denunciou nunca vira "razão social".
- O que ficou de fora aparece em **Não importado para proteger o cidadão**.
- O texto colado não é guardado.
- O importador **não escolhe o departamento**: quem escolhe é você.

### Validar vistorias
Aba **Validar** (Repositório & Validação): filtre por coordenação, situação, fiscal e validação. Toque em **Validar / Ver** para abrir a ficha, use **Pré-revisar com IA** (aponta lacunas e contradições) e decida: **Validar Ação Fiscal** ou **Não Validar (Solicitar Ajuste)**, com parecer. A autoria da validação é gravada pelo banco.
**Assinar → validar (2.14.2):** a ficha concluída a partir da 2.14.2 é validada **depois** que o fiscal assina o relatório — antes disso, **Validar** não aparece e a ficha mostra *relatório ainda não assinado*. A ficha assinada fica travada também para a chefia, mas a validação continua livre. **Não Validar** devolve a ficha ao fiscal e destrava o relatório (a assinatura vira *substituída por devolução*): o fiscal corrige e assina de novo, e só então a chefia valida. Fichas concluídas antes da 2.14.2 são validadas como antes.

### Pedidos de alteração e senhas de assinatura (chefia)
Pedidos para alterar ficha assinada e senhas de assinatura bloqueadas aparecem em **Precisa de você — assinaturas da equipe**, no alto da **Distribuição**, e em **Menu → Assinaturas da equipe**:
- **Autorizar alteração** ou **Recusar**, sempre com motivo (pelo menos 10 caracteres). Autorizado, a assinatura vigente vira *substituída* e o fiscal corrige e assina de novo; recusado, o fiscal vê o motivo.
- **Desbloquear** a senha de assinatura de um servidor da equipe (depois de 5 erros seguidos), com motivo. Ninguém vê a senha de outro.
- **Zerar** a senha (só a administração), com motivo: o servidor cria outra com a senha de login.
- **Conferir um relatório pelo código** verificador e, opcionalmente, o PDF recebido.
Cada decisão fica registrada com quem decidiu, quando e o motivo.

### Estatísticas e análise gerencial
Aba **Dados**: concluídos x validados por fiscal, bairros mais atendidos, origem das demandas, medidas aplicadas, carga por agente e mapa das diligências. **Análise Gerencial (IA)** sugere ações de ofício por território e gargalos (sem metas por número de autos). Exporte em **CSV (BOM)** ou **XLSX Gestão**; dados pessoais saem mascarados.

### Histórico de empresas
Aba **Empresas**: busque por nome, CNPJ ou inscrição e filtre por bairro, coordenação, alvará, medida e período. Aparecem todas as notificações, intimações e autos com número e data. Exporte em XLSX.

### Importar planilhas (chefia, 2.14.3)
Na aba **Empresas**, o botão **Importar planilha…** (coordenação, direção e administração) alimenta o banco a partir de arquivos **XLS, XLSX ou CSV**. Há três tipos:
- **Empresas:** razão social, CNPJ/CPF, inscrição municipal, endereço, bairro e origem. Nunca sobrescreve dado já cadastrado: só preenche o que estiver vazio.
- **Fichas de vistoria (histórico):** cada linha vira uma ficha **concluída na data da vistoria** (e não na data da importação), com o fiscal ligado pela **matrícula** (ou pelo nome, sem acento). Entra como **Pendente** para a chefia validar (ou **Validada**, se a chefia marcar a opção). Fichas importadas **não** exigem o relatório assinado, porque são anteriores à assinatura eletrônica, e **não consomem** a numeração oficial: recebem o número da planilha ou **IMP-xxxxxxxx**. A empresa da linha também entra no banco de empresas. "N/I", "S/N" e similares são lidos como vazio.
- **Documentos fiscais:** notificação, intimação ou auto em papel já emitidos, ligados à ficha pelo número dela (ficha inexistente é recusada).

**Fluxo:** escolher o tipo → escolher o arquivo (e a aba, se houver várias; a maior vem marcada) → conferir o mapeamento das colunas → **Conferir** (simulação completa no servidor, sem gravar) → **Importar**. Cada linha é tratada separadamente: uma linha com erro não impede as demais, e o relatório mostra a linha da planilha e o motivo. Reimportar o mesmo arquivo é seguro (nada duplica). Limites: 500 linhas por chamada (o app divide sozinho). A trilha de auditoria registra só as contagens, nunca o conteúdo.

**LGPD:** a planilha costuma trazer CPF de pessoas físicas (feirantes), nomes e matrículas. Não anexe o arquivo ao repositório, e-mail ou chat; apague-o do aparelho depois de importar.

### Edital, comparecimento e decisões (chefia)
Em **Pós-Campo → Entregas pendentes**, só a chefia (coordenação, direção, administração):
- **Autorizar o edital:** o app mostra se os pressupostos estão atendidos — AR frustrado (ausente, recusado ou não procurado) **mais** tentativa pessoal frustrada ou recusa; ou endereço incerto: AR devolvido por endereço e, depois dele, as diligências mínimas que **não localizaram** o sujeito (padrão 2, uma delas em cadastro oficial). Escreva a **fundamentação** (mínimo 30 caracteres: diligências feitas e por que os outros meios falharam) e anexe **obrigatoriamente** o **despacho assinado** (gov.br/ICP) ou informe o **protocolo SEI**. Qualquer fato novo depois da autorização exige autorizar de novo. Edital direto após recusa só se a lei local autorizar. Depois de AR devolvido por *falecido*, o edital é proibido.
- **Registrar a publicação:** edição, página, data (igual ou posterior à autorização), URL e o arquivo da página do Diário Oficial. A ciência é a data da publicação **+ 15 dias** (padrão do município).
- **Extrato para edital:** lista os atos que aguardam edital, com o conteúdo mínimo do art. 26, §1º, da Lei 9.784/1999 (nome, CNPJ completo ou CPF mascarado, inscrição, endereço, tipo e nº do ato, finalidade, prazo, lei e artigo do Código de Posturas). Não publique o inteiro teor.
- **Comparecimento espontâneo:** quando o contribuinte se manifesta citando o ato (defesa, recurso, petição), registre protocolo, data e descrição. A ciência é a data do protocolo. Ao protocolar defesa de Auto ainda sem ciência, o comparecimento é registrado sozinho.
- **Decisão em caso bloqueado** (AR devolvido por *falecido*): **Arquivar** (o documento é cancelado com o motivo; no Auto contra pessoa física a pena não passa da pessoa) ou **Nova entrega** (ex.: o endereço estava errado), sempre com fundamentação de pelo menos 30 caracteres. Em obrigação ligada ao imóvel, arquive e emita novo ato contra o sucessor, possuidor ou proprietário.
- **Abrir renovação:** ciência vigente com vício formal (ex.: certificado do recebedor revogado) — motivo de pelo menos 30 caracteres. O fiscal é avisado para nova entrega. Auto já lançado não se renova pelo app.

### Painel "Ciências a renovar" (chefia)
Mostra três listas: **a renovar** (documentos cuja ciência antiga não vale mais e que precisam de nova entrega), **autos lançados com ciência não vigente** (não são alterados pelo sistema: leve à procuradoria) e **autos derivados** (hipótese A) de intimações sem ciência vigente. Enquanto a ciência estiver a renovar, o Auto não fica definitivo, não é lançado e não serve de base para a hipótese A; a revistoria continua.

### Dados pessoais completos do recebedor (chefia)
O CPF completo, o telefone, o e-mail, o IP e a localização de quem recebeu ficam **cifrados** no servidor. A chefia e a administração podem ler um registro informando o **motivo** (mínimo 15 caracteres); cada leitura fica na auditoria (*PII_LIDA*). Use só quando necessário (ex.: pedido da procuradoria).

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
O que aparece no app depende do plano contratado pelo município: **Essencial** (campo: demandas, vistoria, documentos, offline, validador), **Gestão** (mais painel do gestor e estatísticas, dossiê e reincidência, ciência e revistoria, IA de enquadramento), **Enterprise** (mais portal de autorregularização, contencioso, roteirização, várias fiscalizações, API/webhooks e, desde a 2.14, **Integração e-Cidade** e **Integração SEI**) ou **Personalizado (Sem Cobrança)**, em que cada módulo é liberado individualmente. Módulo não contratado some da tela e o servidor também recusa. Município suspenso ou com a avaliação vencida não opera: a tela de login avisa e é preciso falar com a administração.

### Equipe: servidores e coordenações
Para incluir: preencha nome, matrícula, e-mail institucional, coordenação e perfil e toque em **Incluir**. O servidor ativa o acesso com o código enviado ao e-mail (aparece *Aguardando 1º acesso* até lá). Na lista, troque coordenação e perfil ou toque em **Desativar** para tirar o acesso (o histórico continua). Coordenações podem ser criadas, renomeadas e removidas.
Com o módulo **Integração SEI**, o administrador vê a coluna **Sigla SEI**: digite o usuário do servidor no SEI e toque em **Salvar**. A sigla serve para conferir quem assinou no SEI.

### Município: preferências de campo
Contagem dos prazos (corridos ou úteis), se o vencimento em dia não útil passa para o próximo dia útil, se o prazo **começa no 1º dia útil seguinte à ciência** (padrão: sim), feriados municipais, fluxo de assinatura (gov.br/ICP ou SEI), **modelo do despacho** (com campos como {{razao}}, {{irregularidades}}, {{medidas}} e {{complemento}}) e **pesos da produtividade**.

### Município: preferências da ciência
Só o administrador altera. Cada alteração fica na auditoria (antes e depois) e vale **só para atos emitidos depois** (cada ato guarda a regra da emissão).
- **Fundamento legal:** lei do **Código de Posturas** e **artigo** que trata da ciência; **decreto do nível mínimo** de assinatura (modelo em `docs/MODELO-DECRETO-NIVEL-MINIMO.md`); lei municipal de processo administrativo (se houver); lei do domicílio eletrônico (se houver); e se a lei local autoriza o **edital logo após a recusa**. Enquanto faltar o fundamento, aparece uma **faixa vermelha** para o administrador e a chefia recebe aviso diário. Ao fim da **transição** (data mostrada, só leitura), sem lei e artigo a entrega de documentos fica bloqueada; sem o decreto, não há confirmação no celular nem gov.br do recebedor, e o fiscal só assina com ICP-Brasil.
- **Nível mínimo:** grade com os 5 tipos (Termo de Orientação, Notificação informativa, Notificação, Intimação, Auto) × PF/PJ, com S1, N2 ou Q3. Os seletores não descem abaixo do piso legal (S1 só no Termo e na Notificação informativa). Com Q3, o app avisa: na prática a entrega pessoal exigirá certificado ICP do recebedor e os demais seguirão por AR.
- **Quem recebe e AR:** colaborador no Auto de PJ (*exige gerente ausente* ou *não aceita*); tipos em que a procuração precisa de **poderes específicos** e em que o AR de pessoa física é **Mão Própria** (o Auto sempre fica nas duas listas).
- **Edital:** dias depois da publicação (15 a 60) e diligências mínimas para endereço incerto (2 a 5).
- **Eletrônico e prazos:** prazo para o contribuinte confirmar (padrão 5 dias úteis), validade do link (padrão 30 dias), validade do QR presencial (padrão 30 min), prazo para enviar o termo gov.br/ICP (padrão 24 h), prazo para arquivar a via física (padrão 5 dias) e **retenção dos dados pessoais** (padrão 8 anos).
- Texto fixo: *Ciência tácita e envio de WhatsApp como ciência: não vigentes — o Código de Posturas exige confirmação.*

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
Conexão com a nuvem, ambiente (produção, homologação, demonstração) e conectores. Os webhooks genéricos aparecem com o módulo **API e Webhooks**; o **e-Cidade** e o **SEI** têm módulos próprios (Integração e-Cidade e Integração SEI). Com eles aparece o cartão da integração, com as abas **Painel**, **Conectores**, **De-para e-Cidade**, **Guia (manual)**, **Parâmetros da cobrança** e **SEI: descoberta e feriados** (cada aba só com o módulo correspondente). O botão **Atalho 1-Clique SEI** copia o código do favorito da Nova Demanda (capítulo 9). O que cada pendência quer dizer e o que fazer: capítulo 12.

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

## 12. Integrações: e-Cidade (cobrança) e SEI (processo)

Este capítulo é para a **chefia** (coordenação e direção) e a **administração**. O fiscal só vê a parte do SEI dos próprios documentos. Os nomes de telas e botões são os da versão 2.14.0.

### O que as integrações fazem
- **e-Cidade (cobrança):** quando o auto de infração fica **definitivo**, o DFP manda a multa para o sistema tributário (e-Cidade). Depois, o e-Cidade conta ao DFP o que aconteceu com o débito: pago, parcelado, inscrito em dívida ativa, com certidão (CDA), em execução fiscal ou cancelado. Ninguém precisa digitar a multa duas vezes.
- **SEI (processo):** os documentos assinados vão para o processo no SEI, e os fatos importantes (ciência, defesa, decisão, cobrança) viram andamento. No começo, isso é feito **à mão**, com a ajuda do DFP (modo manual); quando a ligação automática for liberada, o DFP faz sozinho.
- Um programa da prefeitura (o **agente**) faz a ponte com o e-Cidade e, em alguns casos, com o SEI. Se ele parar, o DFP avisa.

### Onde acompanhar
- **Chefia:** aba **Pós-Campo** → quadro **Integrações (e-Cidade e SEI)**.
- **Administração:** Administração → **Integrações** → aba **Painel**.

No alto aparecem os totais (**Pendências abertas**, **Envios com problema** e **Retornos não aplicados**) e um cartão por conector: ativo, em simulação ("Ativo — simulação"), pausado ou inativo, e há quanto tempo o agente falou com o DFP. Abaixo ficam as abas **Pendências**, **Envios com problema**, **Retornos** e **SEI a fazer** (esta só com o módulo do SEI). **↻ Atualizar** recarrega a lista.

No detalhe de cada documento, o quadro **Integrações** mostra o que foi enviado e o que voltou, sem expor dados pessoais. O auto de infração tem também o quadro **Situação do auto** (com **Ações da chefia sobre o auto**), o quadro **Contencioso e lançamento** (chefia, com o módulo do contencioso) e o quadro do **SEI**. Olhe o painel **todo dia útil**.

### O que é uma pendência e como resolver
Pendência é algo que o sistema não consegue resolver sozinho e precisa de uma pessoa. Cada uma traz um título, uma orientação e só os botões que servem para ela:
- **Reenviar:** tenta de novo depois que você corrigiu a causa. O DFP usa os dados atuais do auto.
- **Informar o CGM:** você informa o número do cadastro do contribuinte no e-Cidade (CGM) confirmado pela Fazenda.
- **Confirmar o valor:** você confere o valor da multa e a conta (memória de cálculo).
- **Confirmar autuado e domicílio:** você confirma nome, CPF/CNPJ e domicílio (com o município).
- **Informar o processo no SEI:** você informa o número do processo encontrado no SEI.
- **Marcar como resolvida:** você resolveu fora do sistema; descreva o que fez (pelo menos 15 caracteres).
- **Descartar:** a pendência não faz sentido; explique por quê (pelo menos 10 caracteres).
Tudo fica registrado na auditoria, com o seu nome. Algumas pendências **fecham sozinhas** quando o problema some (ex.: o agente voltou a falar com o DFP).

### Pendências da cobrança (e-Cidade)
| Título no app | O que aconteceu | O que fazer |
|---|---|---|
| Infração sem receita/procedência mapeada | Falta dizer ao DFP em que receita do e-Cidade essa infração é cobrada | A administração cadastra a linha em Administração → Integrações → aba **De-para e-Cidade**; depois, **Reenviar** |
| Dados do auto incompletos para o lançamento | Falta CPF/CNPJ válido, nome, domicílio com município ou valor | **Confirmar autuado e domicílio**; depois, **Reenviar** |
| Valor da multa precisa de confirmação | O valor foi lido do texto do auto | **Confirmar o valor** |
| Auto definitivo, mas a constituição está impedida | Há impedimento: assinatura não validada, óbito, suspensão judicial ou decisão parcial sem valor | Resolva a causa; o sistema tenta de novo |
| Domicílio do autuado não confirmado | O endereço do auto é o **local da infração**, que não serve como endereço de cadastro | **Confirmar autuado e domicílio** (cadastro, consulta do CNPJ ou o declarado pelo autuado) |
| Contribuinte sem cadastro (CGM) no e-Cidade | O autuado não tem cadastro no e-Cidade | Peça o cadastro à Fazenda e toque em **Informar o CGM** |
| Contribuinte com mais de um cadastro (CGM) no e-Cidade | Há dois cadastros com o mesmo CPF/CNPJ | Confirme com a Fazenda qual é o certo e toque em **Informar o CGM** |
| CNPJ alfanumérico sem suporte no e-Cidade | O e-Cidade ainda não aceita CNPJ com letras | A Fazenda lança na tela do e-Cidade e você registra a cobrança |
| Lançamento recusado pelo e-Cidade | O e-Cidade recusou; o motivo aparece no detalhe | Corrija a causa e Reenviar |
| Possível débito já lançado à mão no e-Cidade | Já existe um débito com a marca deste auto | Confira com a Fazenda. **Não lance de novo sem certeza** |
| Valor acima do teto aceito pelo e-Cidade | Passou do limite combinado com a Fazenda | Confirme o valor com a Fazenda |
| Débito passou a outro titular no e-Cidade | O débito foi parar no nome de outra pessoa (troca de titular) | A multa é do autuado: avise a Procuradoria; não inscreva contra o novo titular |
| Multa inscrita em procedência tributária | A dívida foi inscrita com a natureza errada | Avise a Procuradoria (a CDA sairia errada) |
| Cancelamento recusado: débito com pagamento | O auto foi anulado, mas a multa já foi paga | Devolução de valores é com a Fazenda |
| Cancelamento depende de ato da Procuradoria | O débito já está parcelado, inscrito ou na Justiça | Envie o ofício (texto pronto na pendência) à Procuradoria |
| Cancelamento com boleto ou PIX emitido | Há boleto ou PIX em aberto para o débito | Peça à Fazenda a baixa no banco e Reenviar |
| Cancelar o débito no sistema tributário | O auto foi anulado e o sistema antigo não recebe cancelamento | Cancele no tributário e registre a situação no auto |
| Divergência entre o DFP e o e-Cidade | A conferência diária achou diferença | Confira e registre a correção |
| Valor atualizado indisponível | O e-Cidade não conseguiu calcular juros e correção agora | Só aviso; some no próximo cálculo |

### Pendências do SEI
| Título no app | O que aconteceu | O que fazer |
|---|---|---|
| Operação no SEI sem confirmação | O DFP mandou ao SEI mas não recebeu resposta; não se sabe se gravou | Procure no SEI pelo código do documento que aparece na mensagem. Achou: **Informar o processo no SEI**. Não achou: **Reenviar** **depois de 1 hora** |
| Cópia do documento no processo do SEI | O documento entrou duas vezes no processo | Cancele a cópia a mais no SEI e marque como resolvida |
| Documento aguardando o número do processo SEI | A configuração só anexa a processo já existente | Informe o número do processo |
| Processo SEI informado não encontrado | O número não existe no SEI | Confira e informe de novo |
| Operação recusada pelo SEI | O SEI recusou (unidade, tipo, permissão) | A administração corrige a configuração; depois, Reenviar |
| Arquivo incluído no SEI difere do PDF assinado do DFP | O arquivo no SEI não é o mesmo que o fiscal assinou | Confira no SEI; se for o caso, cancele e inclua de novo |
| Documento aguardando assinatura no SEI | O documento está no bloco de assinatura há dias | Lembre o fiscal de assinar |
| Assinatura no SEI por usuário diferente do fiscal | Outra pessoa assinou no SEI | A assinatura não vale como do fiscal; trate com a chefia |
| Petição no SEI depois da ciência: confira antes de constituir | O autuado mandou documento pelo SEI dentro do prazo | Veja se é defesa ou recurso e registre no contencioso |

### Pendências do agente e da configuração
| Título no app | O que aconteceu | O que fazer |
|---|---|---|
| Agente sem contato com o DFP | O programa da prefeitura parou há mais de 2 horas | Avise a TI. Fecha sozinha quando ele voltar |
| Relógio do servidor do agente fora de hora | O relógio do servidor da prefeitura está errado | Avise a TI (ajuste de hora automática) |
| Conector pausado (acesso negado) | O e-Cidade, o SEI ou outro sistema recusou o acesso | A administração corrige e toca em **Retomar** no cartão do conector (Administração → Integrações → aba **Conectores**) |
| Configuração da integração com problema | O teste encontrou algo errado | A administração vê o detalhe e toca em **Testar** de novo (no SEI, **Testar e descobrir**) |
| e-Cidade atualizado: funções oficiais mudaram | O e-Cidade foi atualizado; o envio de multas parou por segurança | A TI refaz os testes; a administração toca em **Aprovar impressões digitais** no cartão do conector |
| Evento não entregue depois de várias tentativas | Algo não chegou ao destino | Avise a TI; depois, Reenviar ou Descartar |

### Quando a multa vai para o e-Cidade
1. O auto precisa estar **definitivo**: o prazo de defesa passou sem defesa, ou a decisão saiu, o autuado tomou ciência da decisão e o prazo de recurso passou. Sem **ciência**, nada é cobrado.
2. Depois do prazo, o sistema espera mais **10 dias úteis** (carência), porque uma defesa enviada pelo correio no último dia ainda pode chegar. Nesse período, o quadro **Situação do auto** mostra "Prazo vencido — aguardando defesas postadas no prazo (carência)".
3. Se o município ligou o **envio automático**, a multa vai sozinha, no horário combinado. Se não, a chefia abre o auto e toca em **Lançar no tributário**, no quadro **Contencioso e lançamento**. O app pede confirmação antes.
4. Enquanto a integração está **em teste (simulação)**, o e-Cidade só faz um ensaio: nada é gravado e a cobrança do auto não muda. O painel mostra o resultado do ensaio.
5. Quando o e-Cidade confirma, a cobrança passa a **Lançado**, com o número do débito (numpre).

### Situação da cobrança do auto
| Situação | O que quer dizer |
|---|---|
| Aguardando | Auto definitivo; a multa ainda não saiu |
| Enviado | A multa foi mandada; falta a confirmação do e-Cidade |
| Lançado | O débito existe no e-Cidade |
| Cobrança administrativa | A Fazenda está cobrando antes da dívida ativa |
| Parcelado | O contribuinte parcelou |
| Dívida ativa | A multa foi inscrita em dívida ativa (com número e data da inscrição) |
| Protestado | A certidão (CDA) foi a protesto |
| Execução fiscal | A cobrança está na Justiça |
| Suspenso judicialmente | Uma decisão judicial suspendeu a cobrança |
| Pago | Quitado |
| Extinto | Encerrado por outro motivo (cancelamento, prescrição, decisão judicial) |

Com o e-Cidade integrado, **a situação vem do e-Cidade**. Para pedir a mais recente, abra o auto e, no quadro **Situação do auto** → **Ações da chefia sobre o auto**, toque em **Atualizar a situação no e-Cidade** (o botão aparece depois que o débito foi lançado). À mão, a chefia só registra **protesto** e **suspensão judicial**.

### Registrar a cobrança à mão
Vale quando o município **não** tem o e-Cidade integrado (ou usa o modo manual). No detalhe do auto, quadro **Processo de cobrança**, abra **Registrar cobrança** (ou **Atualizar cobrança**), escolha a **Situação**, preencha os campos que aparecem e toque em **Salvar cobrança**. Regras do app:
- só **auto definitivo** tem cobrança; se não for, o app mostra a situação do auto;
- **dívida ativa** exige **Nº da inscrição em dívida** e **Data da inscrição**;
- **execução fiscal** e **protesto** exigem a CDA;
- **pago** exige a **Data do pagamento**; **extinto** exige o **Motivo da extinção**.
No modo manual do e-Cidade, abra Administração → Integrações → aba **Guia (manual)**. Cada auto definitivo à espera traz **Copiar os dados** (para colar na tela Diversos › Inclusão do e-Cidade). Depois que a Fazenda lançar, toque em **Abrir o auto (informar o numpre)** e preencha **Numpre no e-Cidade** em **Registrar cobrança**.

### Anular ou reduzir um auto já enviado
Quando um recurso é aceito, o auto é revisto ou cancelado, o DFP cuida da cobrança:
- se a multa ainda não saiu, ela simplesmente não sai;
- se já foi lançada e não foi paga, o DFP pede o **cancelamento** ao e-Cidade (e, na redução, lança o valor novo);
- se já foi paga, abre pendência para a Fazenda (devolução);
- se já está parcelada, inscrita ou na Justiça, abre pendência com o texto do **ofício à Procuradoria**.

### SEI no modo manual
1. Quando o documento fica assinado (gov.br ou ICP-Brasil), ele aparece na aba **SEI a fazer** do painel como **Protocolar no SEI (modo manual)**. Toque em **Abrir o documento**.
2. No quadro do SEI do documento, toque em **Pacote para protocolar no SEI**: ele diz se é para abrir processo novo ou usar um existente, o tipo, o texto da especificação, o nível de acesso, o arquivo e os passos. **Copiar os passos** copia a lista.
3. Faça o protocolo no SEI. Na especificação, **nunca** escreva CPF nem nome de pessoa física.
4. Volte ao DFP e toque em **Já protocolei: informar** (no pacote) ou **Informar o processo** (no quadro do SEI). Preencha **Número do processo no SEI** (ex.: `NIT-050133/000334/2026`) e, se houver, **Nº do documento no SEI**; escolha **Qual documento** e toque em **Informar**. Para trocar um número errado, use **Corrigir o processo**.
5. Depois, a cada ciência, defesa, decisão ou mudança na cobrança, aparece um andamento a lançar (aba **SEI a fazer**: **Lançar andamento no SEI (manual)**). Lance no SEI e, no quadro do SEI do documento, em **Andamentos**, toque em **Marcar como feito**.

### SEI: o que o fiscal pode e o que é da chefia
- O fiscal **pode** indicar o processo de um documento seu que ainda não foi para o SEI e, no modo manual, informar o processo e o documento que ele mesmo protocolou.
- É da **chefia**: confirmar documento incluído pelo envio automático e resolver qualquer **operação sem confirmação**. Se o fiscal tentar, o app explica e não grava.
- Processos antigos do **e-CIGA** (ex.: `9900007873/2026`) são aceitos como referência, mas nunca recebem documentos.

### Buscar um processo no SEI (Nova Demanda)
Com a ligação automática ativa e liberada para consulta, Distribuição → **Nova Demanda** → **Mais formas** mostra **Buscar no SEI pelo número do processo**. Digite o número e toque em **Buscar no SEI**: o DFP traz o resumo do processo em até um minuto, **sem** CPF e sem nome de pessoa física. Há um limite de buscas por hora para cada usuário. No modo manual, copie o texto da tela do SEI e use **Colar e preencher**. Passo a passo no capítulo 9, "Nova demanda em 1 clique".

### Simulação, homologação e travas (administração)
- A integração com o e-Cidade nasce **em teste** (simulação). Para lançar de verdade, três pessoas precisam liberar: a **administração do DFP** (com a ata de homologação), a **TI** (no agente) e o **DBA** do e-Cidade. Enquanto qualquer uma não liberar, nada é gravado no e-Cidade.
- O DFP também **não lança** sem a **lei dos encargos** cadastrada em Administração → Integrações → aba **Parâmetros da cobrança** (campo "Lei dos encargos do crédito não tributário").
- A gravação automática no SEI só começa depois do teste com o SEI real, das decisões sobre o acesso aos documentos e da homologação.
- Roteiros: `docs/integracao/HOMOLOGACAO-ECIDADE.md` e `docs/integracao/HOMOLOGACAO-SEI-NITEROI.md`.

### Cuidados importantes
- **Nunca lance a mesma multa duas vezes** (pelo e-Cidade e pelo DFP). Se houver dúvida, pare e confira com a Fazenda.
- **Não descarte** pendência só para limpar a lista: descartar fecha o aviso, mas o problema continua (a multa, por exemplo, não sai sozinha depois).
- **Dados pessoais:** telefone, e-mail, fotos e relato nunca vão para o e-Cidade. No SEI, documento de pessoa física é sempre restrito.
- **Ciência em Niterói:** até a Procuradoria responder sobre o meio eletrônico, siga a orientação da administração sobre entrega por e-mail (ver `docs/integracao/PARECER-PROCURADORIA-QUESITOS.md`, Q-01).

---

## 13. Privacidade e segurança

### Proteção LGPD sempre ativa
E-mails, CPF/CNPJ e nomes em listas aparecem borrados ou mascarados. Toque no dado para vê-lo por 8 segundos; cada visualização fica registrada na auditoria. Relatórios exportados saem mascarados.

### Quem vê os dados
Você, a sua chefia e a administração do seu município. Fiscais não veem fichas de outros fiscais; um município nunca vê dados de outro. O chatbot de suporte não tem acesso a nenhum dado do sistema.

### Dados de quem recebe o documento
O CPF, o telefone, o e-mail, o IP e a localização do recebedor ficam **cifrados** no servidor; as telas, o comprovante e a trilha mostram só o CPF mascarado, o IP truncado e a localização arredondada, e o validador público mostra só as **iniciais** e a qualidade. Só a chefia lê o dado completo, com motivo registrado. Nenhuma foto do documento do titular é guardada (o fiscal só marca que conferiu). Os dados pessoais são apagados (anonimizados) depois do prazo de retenção do município (padrão 8 anos), salvo se houver processo em andamento. A página de confirmação e o recibo trazem o aviso de privacidade.

### Boas práticas
Não compartilhe senha nem código de acesso (a prefeitura nunca pede por chat ou telefone). Em aparelho compartilhado, toque em **Sair** ao terminar. O bloqueio de tela do celular é a primeira proteção.

**Celular perdido ou roubado — o que fazer:**
1. De outro aparelho ou computador, entre no app e use o menu do usuário → **Sair de todos os aparelhos** (precisa de internet; sem internet o app explica e nada muda). As suas sessões são encerradas em todos os aparelhos, inclusive no perdido.
2. Avise a chefia e peça à administração para **desativar** o seu acesso (Administração › Equipe › **Desativar**). Isso **bloqueia na hora o acesso ao servidor** com a sua conta, em qualquer aparelho, até a reativação. (O "Sair de todos" sozinho deixa o acesso que o celular já tinha valer por até 1 hora.)
3. Reativado o acesso, troque a senha (**Alterar senha**).

**O que continua possível no aparelho perdido:** nada disso apaga o que está guardado nele. Quem estiver com o celular, **sem internet**, ainda consegue abrir o **modo campo** por até **12 horas** depois do seu último acesso online — sem pedir a senha, se a sessão estava aberta — e ver as fichas e documentos guardados no aparelho. O que for feito ali não chega ao servidor (a conta está desativada e a sessão, encerrada); o que ainda não tinha subido do celular perdido também não chega.

---

## 14. Solução de problemas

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
Confira o endereço (um só, sem espaços). *Devolvido* = o endereço não existe ou recusou: corrija ou entregue pessoalmente ou por AR. *Origem obrigatória* = informe de onde veio o e-mail; e-mail da prefeitura ou de servidor não serve. *Limite diário* = 3 envios por documento / 10 por endereço em 24 h. *PDF não confere com o hash* = avise a administração.

### Ficou "Pendente" e não sobe
Verifique a internet e se a sessão está ativa (selo do topo). Abra e feche o app. Se continuar, não saia do app (para não perder a fila) e fale com a administração informando quantos itens estão pendentes.

### Documento recusado pelo servidor na sincronização
O servidor recusa números fora do seu talão ou documentos com dados obrigatórios ausentes. Leia a mensagem, corrija com ato retificador se o documento já foi entregue, e avise a chefia.

### "A regra de ciência do município mudou; gere o PDF novamente"
A administração alterou as preferências da ciência depois que o PDF foi gerado. Gere o PDF de novo, para que ele imprima a regra vigente, e emita.

### "S1 e gov.br indisponíveis: falta o decreto do nível mínimo"
O município ainda não cadastrou o decreto. Entregue com a **via assinada à mão**, com **ICP-Brasil** ou por **AR**. A administração resolve em Preferências → Ciência → Fundamento legal.

### "Cadastre o fundamento legal da ciência ... antes de entregar documentos"
Terminou a transição e faltam a lei e o artigo do Código de Posturas sobre a ciência. Avise a administração; a entrega fica bloqueada até o cadastro.

### "Nível abaixo do mínimo deste ato" ou "qualidade do recebedor não aceita"
A forma escolhida não atende ao ato (ex.: confirmação no celular numa Intimação) ou a pessoa não pode receber (ex.: colaborador num documento de pessoa física). Escolha outra forma ou entregue a quem pode receber; se não houver ninguém, use AR.

### "O recebedor ainda não baixou o documento pelo QR"
Na via assinada com entrega do teor pelo QR, o recebedor precisa abrir o documento no celular dele antes do registro. Aguarde o download ou entregue a via impressa.

### "Informe a data escrita no AR e/ou a data do rastreamento"
Sem data não se presume a entrega. Consulte o rastreamento dos Correios, anexe o print e informe a data.

### "Representante legal sem conferência"
O QSA não confirmou, não foi consultado ou a pessoa é sócia sem poder de administração. Anexe a foto do ato constitutivo que lhe dê poderes ou, se ela gerencia o local, registre como **gerente ou encarregado**.

### "Só auto definitivo tem cobrança"
O auto ainda está em prazo de defesa, em análise, aguardando a ciência da decisão ou o prazo de recurso. A mensagem mostra a situação. Espere o auto ficar definitivo (capítulo 12).

### "O lançamento aguarda a carência de protocolo até dd/mm/aaaa"
O prazo venceu, mas o sistema espera alguns dias úteis porque uma defesa enviada no prazo ainda pode chegar. Depois da data, o lançamento sai (automático ou pela chefia).

### "Com o e-Cidade integrado, a situação da cobrança vem do e-Cidade"
Com a integração ligada, só protesto e suspensão judicial são registrados à mão. Para ver a situação mais recente, abra o auto e toque em **Atualizar a situação no e-Cidade** (quadro **Situação do auto** → **Ações da chefia sobre o auto**).

### "Informe a lei dos encargos do crédito não tributário"
A administração ainda não cadastrou a lei que define juros e correção da multa. Sem ela, nenhuma multa é lançada de verdade no e-Cidade. Avise a administração.

### "Assine com gov.br ou ICP-Brasil: o SEI recebe o PDF já assinado"
O município assina no DFP, não no SEI. Assine o documento com gov.br ou certificado ICP-Brasil (capítulo 6).

### "É da chefia" ou "operação incerta" ao informar o processo SEI
O fiscal não pode confirmar documento enviado automaticamente ao SEI nem mexer em envio sem confirmação. Peça à chefia.

### "Número de processo SEI inválido"
Confira o número. Em Niterói, os processos do SEI começam por `NIT-` (ex.: `NIT-050133/000334/2026`). Números antigos do e-CIGA são aceitos só como referência.

---

## 15. Glossário

### Termos usados no app
- **Ciência:** registro de que o contribuinte tomou conhecimento do documento, por um dos meios do Código de Posturas (pessoal, AR, edital ou eletrônico com confirmação). O prazo começa no 1º dia útil seguinte.
- **Nível S1 / N2 / Q3:** força da prova da ciência pessoal ou eletrônica — S1 confirmação no celular com CPF; N2 via assinada à mão (M2) ou gov.br (A2); Q3 certificado ICP-Brasil.
- **Régua da entrega:** faixa que mostra o mínimo exigido para o ato e quem pode receber.
- **Ciência a renovar:** ciência antiga registrada por meio que não vale mais; exige nova entrega.
- **Comprovante de Ciência e Entrega:** PDF (nº do ato + /CC) com o resumo da ciência, gerado uma vez e conferível no validador.
- **AR Mão Própria:** carta registrada que os Correios só entregam ao próprio destinatário.
- **Edital:** publicação no Diário Oficial, autorizada pela chefia quando os outros meios falharam.
- **QSA:** quadro de sócios e administradores do CNPJ (dados abertos), usado para conferir o representante legal.
- **Código verificador:** código aleatório impresso no documento, exigido para validá-lo.
- **Hash (SHA-256):** "impressão digital" de um arquivo; qualquer alteração muda o resumo.
- **Talão digital:** faixa de números oficiais reservada para o fiscal.
- **Ato retificador:** novo documento que corrige outro já emitido.
- **Vigência:** período em que uma norma ou tabela de valores vale; o app usa a da data do fato.
- **PAdES:** padrão de assinatura digital dentro do PDF (usado pelo gov.br e pela ICP-Brasil).
- **Trilha de auditoria:** registro encadeado e imutável de tudo o que acontece no sistema.
- **Ambiente de testes / Demonstração:** ambientes sem validade jurídica, para treino.
- **Auto definitivo (constituição definitiva):** auto que não pode mais ser contestado no processo administrativo (prazo de defesa ou de recurso vencido, ou decisão final com ciência). Só ele vai para a cobrança.
- **Carência de protocolo:** espera de 10 dias úteis (padrão) depois do prazo de defesa ou de recurso, antes de cobrar, para uma defesa enviada no prazo ainda chegar.
- **e-Cidade:** sistema tributário da prefeitura, onde a multa vira débito.
- **CGM:** cadastro do contribuinte no e-Cidade.
- **Numpre:** número do débito no e-Cidade.
- **CDA (Certidão de Dívida Ativa):** documento da dívida inscrita, usado no protesto e na execução fiscal.
- **Agente:** programa instalado na rede da prefeitura que leva as multas ao e-Cidade e traz a situação de volta.
- **Pendência (integrações):** aviso de algo que a integração não resolve sozinha e precisa de uma pessoa.
- **Simulação (integração em teste):** ensaio do lançamento no e-Cidade, sem gravar nada.
- **SEI LESTE:** SEI dos municípios do Leste Fluminense e de Niterói, mantido pelo Estado; em Niterói, os processos começam por `NIT-`.
- **Pacote SEI:** resumo pronto do que protocolar no SEI no modo manual.
