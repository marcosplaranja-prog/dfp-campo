# DFP Campo — Manual do usuário (v2.3)

> Para fiscais, coordenação, direção e administradores. A seção **Perguntas frequentes** no fim é a mesma que aparece no botão **Ajuda** do app.

## 1. O que é
O DFP Campo é o aplicativo da fiscalização de posturas: recebe as demandas, registra a vistoria com fotos e mapa, emite intimação e auto de infração com número oficial e QR Code de autenticidade, e envia ao contribuinte. Funciona no celular, inclusive **sem internet**.

## 2. Primeiro acesso
1. Abra o endereço do app que a sua chefia enviou.
2. Digite o e-mail institucional → **Enviar código** → cole o código de 6 dígitos que chegou no e-mail.
3. Instale na tela inicial (Android: menu ⋮ → *Instalar app*; iPhone: Compartilhar → *Adicionar à Tela de Início*).

No topo ficam: seu nome, o selo de conexão (**Online** / **Pendente**), o selo **LGPD** (proteção sempre ligada), **Ajuda** e o **menu do usuário** (círculo com as suas iniciais): **Aparência** (texto A / A+ / A++, alto contraste, reduzir animações), **Alterar senha** e **Encerrar sessão**.

## 3. Fiscal em campo
**Demandas →** toque em **Iniciar Vistoria** (ou **Nova Fiscalização de Ofício**).

**Ficha (na ordem do trabalho em campo)** — a barra numerada no topo leva a cada seção:
1. **Origem** e processo · 2. **Local** (estabelecimento, contatos, quem acompanhou, mapa/GPS) · 3. **Licenças** · 4. **Irregularidades** (frases prontas com um toque, botão Falar) · 5. **Fotos** (provas, logo depois das irregularidades; **Legendar fotos**) · 6. **Medidas** (notificação, intimação, auto, prazo de retorno e o botão **Emitir Intimação / Auto**) · 7. **Despacho** (**Gerar Despacho Automático** → **Copiar p/ SEI**).

**Finalizar:** **Gerar Despacho (PDF Completo)** → numeração, repositório e PDF único (ficha, mapa, relatório, fotos e anexos) → **Enviar pelo WhatsApp / compartilhar**. Sem assinatura desenhada (não tem validade jurídica): o despacho é assinado no SEI ou com gov.br/ICP-Brasil. A situação da ficha (em atendimento / concluída) e o nome do fiscal são preenchidos sozinhos.

## 4. Emitir intimação ou auto de infração
Na seção **6. Medidas**, toque em **Emitir Intimação / Auto**. Os dados da ficha já vêm preenchidos e o número oficial volta para a ficha depois de emitir.

**Intimação** — o modelo traz, nesta ordem: qualificação do intimado · **1. Fato constatado** · **2. Exigência** (o que fazer, com prazo em dias **contado da ciência**) · **3. Fundamento legal** (dispositivo infringido) · **4. Onde e como cumprir** · **5. Consequência do descumprimento** (com o artigo da penalidade) · **6. Defesa** · forma de registro da ciência · QR Code e código verificador · identificação do agente.

Três passos: **1. Emitir** (prazos prontos **5 / 10 / 15 / 30**; o app não emite sem intimado identificado por CPF/CNPJ ou inscrição, fato, exigência, artigo infringido, artigo da penalidade e prazo) → **2. Assinar** (gov.br, ICP-Brasil ou SEI — obrigatório) → **3. Entregar**: pessoalmente (nome, CPF, responsável legal ou colaborador; ele confirma no celular com o CPF, assina com gov.br/ICP-Brasil ou na via impressa), e-mail ou WhatsApp informados (com link de confirmação) ou, se recusar, AR ou edital. A ciência é registrada na entrega e o prazo conta dela.

**Auto de infração** — relato, data e local do fato, infringência, sanção e multa (valor da tabela vigente na data do fato). A sugestão da IA só entra depois de **Conferi e assumo o enquadramento**. Prazos de pagamento e de recurso vêm do cadastro do município.

**Assinatura digital (gov.br / ICP-Brasil):** baixe o PDF emitido, assine no assinador gov.br ou com seu certificado e use **Enviar PDF assinado**. O **servidor** confere a assinatura antes de aceitar: integridade, arquivo não alterado depois de assinado, que é exatamente o documento emitido, certificado de autoridade confiável e válido na data, e que o assinante é o fiscal responsável. Se não conferir, o arquivo é recusado com o motivo. O validador público mostra "Assinatura digital VÁLIDA", com quem assinou e quando.

**E-mail oficial com aviso de entrega:** o servidor envia o PDF oficial (ou a versão assinada) com o resumo SHA-256 no texto e um link **Confirmar recebimento**. A tela mostra a **Situação do envio**: aceito → entregue (ou devolvido) → recebimento confirmado pelo contribuinte (data, hora e conexão registradas). Limites: 1 destinatário, 3 envios por documento e 10 por endereço a cada 24 h.

**Depois de emitir:** envie por e-mail ou WhatsApp, ou entregue em mãos. Erro? **Ato retificador** ou cancelamento com motivo — documento emitido nunca é apagado.

## 5. Sem internet
Tudo do campo funciona offline. O talão digital garante número oficial sem conexão. Ao voltar a internet, o app **sincroniza sozinho, em segundo plano** (ao abrir, ao voltar para o app, ao reconectar e a cada 2 minutos) — não existe mais botão de sincronizar.

## 6. Coordenação e direção
- **Distribuição:** Nova Demanda, Importar da Aba SEI, Importar XLSX.
- **Validar:** abrir, validar ou pedir ajuste com parecer (a pré-revisão por IA só aponta lacunas).
- **Dados:** produção por fiscal, bairros, origem, medidas e mapa; Análise com IA.
- **Empresas:** histórico por estabelecimento, exportação XLSX.
- **Leis:** consulta com IA e busca de multas, com um toque nas sugestões (cada município cadastra as suas).

## 7. Administração (engrenagem)
Cinco assuntos, um por vez:

| Assunto | O que tem |
|---|---|
| **Equipe** | incluir servidor, mudar coordenação e perfil, desativar acesso; coordenações |
| **Município** | nome, brasão, endereço/horário de atendimento, protocolo digital, prazos legais (defesa da intimação, pagamento e recurso do auto), validador, fuso, bairros |
| **Leis** | base jurídica (envio de PDF de norma, vigências), **Sugestões de pesquisa** da aba Leis (do seu município) e **Atualizações a revisar** (fontes oficiais monitoradas) |
| **Segurança** | trilha de auditoria (verificar integridade), comunicações oficiais |
| **Integrações** | conexão com a nuvem, conectores/webhooks, ambiente |

**Atualização das leis:** cadastre a página oficial de cada norma. O servidor confere todo dia; se o texto mudar, aparece **Mudou — revisar**. Abra a fonte, publique a nova versão em *Base Jurídica* com a data de vigência e toque em **Já revisei**. Nada muda sozinho.

## 8. Privacidade (LGPD)
A proteção fica sempre ligada: dados pessoais aparecem borrados nas listas e mascarados nos relatórios; toque para ver por 8 segundos (acesso registrado). Cada município só vê os próprios dados; fiscais só veem as próprias fichas. Ao terminar num aparelho compartilhado, toque em **Sair**.

## 9. IA
A IA (Claude, configurada pela TI) lê documentos fotografados, sugere legendas, despachos, enquadramentos e análises — **sempre como sugestão**, usando somente os artigos e tabelas cadastrados. Ditado: use o microfone do teclado do celular.

## 10. Perguntas frequentes

### Primeiros passos

**Como entro no app pela primeira vez?** _(para: todos)_  
Digite seu e-mail institucional e toque em **Enviar código**. Abra o e-mail, copie o código de 6 dígitos e cole no app. Só entra quem foi cadastrado pela administração; e-mails de fora da lista são recusados.

**Como instalo o app no celular?** _(para: todos)_  
Abra o endereço do app no navegador. No Android (Chrome): menu ⋮ → **Instalar app**. No iPhone (Safari): botão Compartilhar → **Adicionar à Tela de Início**. Depois disso ele abre em tela cheia e funciona sem internet.

**Como atualizo o app?** _(para: todos)_  
Não precisa fazer nada: quando há versão nova, o app baixa sozinho e avisa **Nova versão do DFP Campo disponível**. Feche o app por completo e abra de novo (com internet) para aplicar.

**A letra está pequena no sol. Dá para aumentar?** _(para: todos)_  
Sim. Toque no **menu do usuário** (círculo com as suas iniciais, no topo) → **Aparência** e escolha **A+** ou **A++**. Ali também ficam **Alto contraste** (sob sol forte) e **Reduzir animações**. A escolha fica guardada neste aparelho.

**Como altero a minha senha?** _(para: todos)_  
Menu do usuário (círculo com as suas iniciais) → **Alterar senha**. Informe a senha atual e a nova (mínimo de 10 caracteres, com letras e números, diferente da atual). Por segurança, deixe marcado **Encerrar a sessão nos outros aparelhos**. É preciso estar online. Esqueceu a senha atual? Saia e use **Primeiro acesso ou esqueci minha senha** na tela de login.

**Como saio do app?** _(para: todos)_  
Menu do usuário (círculo com as suas iniciais) → **Encerrar sessão**. Se ainda houver registros não sincronizados, o app avisa antes: eles continuam guardados e sobem no próximo acesso. Em aparelho compartilhado, sempre encerre a sessão (LGPD).

**Quais são as abas e para que servem?** _(para: todos)_  
**Fiscal:** Demandas (o que a coordenação mandou para você) e Vistoria (a ficha). **Chefia:** Distribuição, Validar, Dados (estatísticas), Empresas e Leis. **Admin:** as mesmas, mais **Administração** (engrenagem).

**Como falo com o suporte?** _(para: todos)_  
Toque em **Ajuda** → **Falar com o suporte** (ou, antes de entrar, em **Dúvidas? Falar com o suporte** na tela de login). Abre o atendente do seu município em outra aba: ele explica o uso do app e consulta a legislação municipal. Nunca envie senha, código de acesso ou dados de contribuintes no chat. Bloqueios de acesso e cadastro são resolvidos pela administração.

**Como treinar sem gravar nada no sistema oficial?** _(para: todos)_  
Use o **usuário de testes** do município (ex.: login **mplaranja**, sem o domínio). Ele entra com a faixa amarela AMBIENTE DE TESTES: fichas, intimações, autos e fotos ficam só no aparelho, com numeração TESTE e selo de simulação no PDF; o banco oficial recusa qualquer gravação. **Resetar Simulação** recomeça do zero. O administrador não simula mais o trabalho de campo: o treino é sempre pelo usuário de testes.

**A tela de login diz que o município está suspenso. E agora?** _(para: todos)_  
O contrato do município está suspenso, cancelado ou a avaliação terminou. Os dados continuam guardados, mas ninguém do município opera até a regularização. Fale com a administração do município.

**O app pediu para trocar a senha no primeiro acesso. Por quê?** _(para: todos)_  
A administração criou sua conta com uma **senha provisória**. Por segurança, o primeiro acesso exige uma senha nova (pelo menos 10 caracteres, com letras e números); não dá para pular essa etapa.

### Vistoria em campo

**Como começo uma vistoria?** _(para: fiscal, admin)_  
Na aba **Demandas**, toque em **Iniciar Vistoria** na demanda. Para algo que você encontrou na rua, toque em **Nova Fisc. de Ofício**. A ficha já abre com os dados da demanda.

**Como ando rápido pela ficha?** _(para: fiscal, admin)_  
Use a barra no topo da ficha: cada número leva direto a uma seção, na ordem do trabalho em campo — **1 Origem · 2 Local · 3 Licenças · 4 Irregularidades · 5 Fotos · 6 Medidas · 7 Despacho** — e **Finalizar ✓** leva à assinatura e ao botão de gerar o PDF. Toque no título de uma seção para recolhê-la.

**O mapa não achou o endereço. O que faço?** _(para: fiscal, admin)_  
Confira o nome da rua e escolha o bairro na lista. Se ainda assim errar, permita a localização do celular: o app usa o GPS do aparelho na vistoria (aparece “GPS OK” na lista). O ponto vai para o PDF.

**Como anexo fotos e documentos?** _(para: fiscal, admin)_  
Na seção **5. Fotos**, logo depois das irregularidades: **Tirar Foto** (câmera) ou **Galeria**. As fotos são reduzidas automaticamente. **Legendar fotos** usa a IA quando há internet; sem ela, aplica as legendas padrão com os números das medidas.

**Posso ditar a ficha em vez de digitar?** _(para: fiscal, admin)_  
Sim: use o botão **Falar** das seções de irregularidades e despacho, ou o microfone do teclado do celular em qualquer campo. O ditado que preenche a ficha inteira sozinho só aparece quando a prefeitura habilita esse recurso.

**Como gero o despacho para o SEI?** _(para: fiscal, admin)_  
Na seção **7. Despacho**, toque em **Gerar Despacho Automático**: o texto sai com os dados da ficha. Revise e toque em **Copiar p/ SEI** para colar no processo.

**Como finalizo e envio a ficha?** _(para: fiscal, admin)_  
Em **Finalizar**, toque em **Gerar Despacho (PDF Completo)**. O app numera a ficha, guarda no repositório e baixa o PDF único (ficha, mapa, relatório, fotos e anexos). Não há assinatura desenhada (ela não tem validade jurídica): o despacho é assinado no SEI ou com gov.br/ICP-Brasil. Logo abaixo aparece **Enviar pelo WhatsApp / compartilhar**.

**Como funciona minha produtividade?** _(para: fiscal)_  
É calculada sozinha dos atos válidos do mês, com os pesos do município. Veja os pontos em Minhas Demandas. Só atividades externas sem documento são lançadas à mão (**+ Atividade externa**) e contam depois que a chefia valida.

**O app avisou de intimação vencida na ficha. O que faço?** _(para: fiscal)_  
Toque em **Lavrar Auto de Infração (Hipótese A)**: o auto abre já vinculado à intimação descumprida. Complete relato, infringência, sanção e multa e emita.

### Intimação, auto e envio

**Quando é intimação e quando é auto de infração?** _(para: fiscal, admin)_  
Em regra, na 1ª vistoria sem risco imediato, **intima-se** (dá prazo para regularizar). O **auto de infração** vem no retorno, se a exigência não foi cumprida, ou de imediato quando a lei permite (risco, reincidência). Na dúvida, use a aba **Leis** → Consultar com IA, que responde com base nos artigos cadastrados.

**O que a intimação precisa ter?** _(para: fiscal, admin)_  
Intimado identificado (razão social e CPF/CNPJ ou inscrição municipal, endereço); o fato constatado com data e circunstâncias; a exigência determinada (o que fazer ou deixar de fazer); o dispositivo infringido (artigo e lei); o prazo em dias, **contado da ciência**; onde e como cumprir; a consequência do descumprimento com o artigo da penalidade; o direito de defesa; e a assinatura eletrônica válida do agente. O app e o servidor não deixam emitir sem esses requisitos.

**De onde vem o número oficial do documento?** _(para: fiscal, admin)_  
Do **talão digital**: ao entrar online, o app reserva uma faixa de números só sua. Assim você emite com número oficial mesmo sem internet, e não há número repetido entre fiscais.

**O contribuinte recusou-se a assinar. E agora?** _(para: fiscal, admin)_  
Na entrega (passo 3), toque em **Recusou-se a receber** e descreva as circunstâncias (quem recusou, como se identificou, hora). A recusa **não é ciência** e o prazo não corre: escolha o meio de comunicação — **AR (Correios)** ou **edital no Diário Oficial** — e registre o andamento em **Pós-Campo → Entregas pendentes**.

**Quando começa a contar o prazo da intimação?** _(para: fiscal, admin)_  
Da **ciência** do contribuinte, nunca da emissão: excluído o dia do começo e incluído o do vencimento; se vencer em dia sem expediente, passa para o primeiro dia útil. A ciência é registrada na entrega (pessoal com recebedor identificado, AR, edital ou e-mail/WhatsApp confirmados). Sem ciência não há prazo vencido e não cabe auto pela hipótese A.

**Quem pode receber a intimação pessoalmente?** _(para: fiscal, admin)_  
O **responsável legal** ou um **colaborador/preposto** do estabelecimento (informe a função). Registre o nome completo e o CPF de quem recebe. Ele assina a ciência no próprio celular (QR Code + CPF), com gov.br/ICP-Brasil, ou na via impressa (foto da via assinada). O município pode exigir só gov.br/ICP-Brasil.

**O envio por e-mail ou WhatsApp já vale como ciência?** _(para: fiscal, admin)_  
Não sozinho. A ciência é registrada quando o contribuinte **confirma** pelo link. Se ele informou o e-mail/número e **autorizou** receber comunicações por ali, a ciência tácita ocorre após o prazo do município (padrão: 15 dias do envio). Só uma lei municipal expressa pode fazer o envio pelo WhatsApp valer, sozinho, como ciência (opção em Administração → Preferências).

**Como envio o documento ao contribuinte?** _(para: fiscal, admin)_  
Primeiro assine (gov.br, ICP-Brasil ou SEI). Depois, no passo **3. Entrega**: **Pessoalmente** (nome, CPF e se é responsável legal ou colaborador; ele assina a ciência no celular dele com o CPF, com gov.br/ICP-Brasil ou na via impressa), **E-mail** ou **WhatsApp** informados pelo contribuinte (com link de confirmação de recebimento) ou, se ele recusar, **AR** ou **edital**. Todo passo fica registrado e não pode ser alterado.

**Como o contribuinte confere se o documento é verdadeiro?** _(para: todos)_  
Pelo QR Code impresso no documento, ou digitando o número e o código verificador na página de validação. Se for autêntico, ele pode baixar a via oficial em PDF.

**Errei um documento já emitido. Posso apagar?** _(para: fiscal, chefia, admin)_  
Não: documento emitido não se apaga. Use **Ato retificador** (corrige e mantém a ligação com o original) ou peça o **cancelamento** com motivo. As duas ações ficam na auditoria.

**Onde emito a intimação ou o auto durante a vistoria?** _(para: fiscal, admin)_  
Na seção **6. Medidas**, botão **Emitir Intimação / Auto**. Os dados da ficha já vêm preenchidos e, depois de emitir, o número oficial volta sozinho para a ficha (e o prazo de retorno, no caso da intimação).

**Como assino digitalmente (gov.br / ICP-Brasil) e como o sistema confere?** _(para: fiscal, admin)_  
A assinatura é obrigatória: sem ela o documento não produz efeitos e não pode ser entregue. Depois de emitir, baixe o PDF, assine no assinador gov.br ou com seu certificado ICP-Brasil e use **Enviar PDF assinado** no passo 2. O **servidor** confere: integridade, se o arquivo não foi mexido depois, se é exatamente o documento emitido, se o certificado é de autoridade confiável e válido na data, e se quem assinou é você. Com o SEI configurado, use **Enviar para assinatura no SEI**.

**Como alguém confere a assinatura digital de um documento?** _(para: todos)_  
No validador (QR Code ou número + código), aparece **Assinatura digital VÁLIDA** com o nome de quem assinou e a data. Para conferir o próprio arquivo recebido, selecione o PDF na verificação de integridade: o resumo SHA-256 é calculado no aparelho (o arquivo não é enviado) e comparado com o original e com a versão assinada registrada.

**Como sei se o e-mail chegou e se o contribuinte recebeu?** _(para: fiscal, chefia, admin)_  
Depois de enviar, a tela mostra a **Situação do envio**: aceito pelo provedor → **entregue** (ou **devolvido**, se o endereço não existe) → **recebimento confirmado**, quando o contribuinte toca no link de confirmação do e-mail. Tudo fica gravado com data e hora, sem poder ser alterado, e também aparece no validador público.

**Por que o e-mail foi bloqueado?** _(para: fiscal, chefia, admin)_  
Por segurança: um único destinatário válido por envio; no máximo 3 envios do mesmo documento e 10 para o mesmo endereço a cada 24 h; e o PDF precisa conferir com o hash registrado. Se o e-mail voltar como **devolvido**, confira o endereço ou use WhatsApp/entrega em mãos.

**Notificação, intimação ou auto: qual usar?** _(para: todos)_  
**Notificação** só informa (não cria obrigação nem prazo). **Intimação** manda fazer ou deixar de fazer, com prazo e revistoria agendada. **Auto** só em duas hipóteses: (A) intimação anterior descumprida — toque nela na lista — ou (B) infração que a lei não deixa intimar antes — informe o artigo. Para orientar sem obrigação, use o **Termo de Orientação**.

**Por que o auto de infração não emite?** _(para: todos)_  
Falta a **hipótese**: A (vincule a intimação vencida do mesmo contribuinte) ou B (informe o dispositivo que autoriza a autuação direta). Se o prazo da intimação ainda não venceu, o servidor recusa: aguarde a revistoria.

**Para que serve o segundo QR Code do documento?** _(para: todos)_  
É o **Portal do contribuinte**: apontando a câmera, ele vê o ato e pode enviar fotos/comprovante do cumprimento ou pedir prorrogação, sem login. O envio cai em **Pós-Campo → Vistoria remota**; deferir o comprovante encerra a revistoria sem deslocamento.

### IA e legislação

**A IA decide por mim?** _(para: todos)_  
Não. A IA só **sugere** com base nos artigos e tabelas cadastrados. Você confere e marca **Conferi e assumo o enquadramento**; a sugestão e as suas alterações ficam registradas.

**A IA deu erro ou não respondeu. O que faço?** _(para: todos)_  
Tente de novo em alguns segundos. Se persistir, preencha manualmente: nada depende da IA para funcionar. Respostas marcadas **[SIMULADO]** indicam ambiente de demonstração sem IA real.

**Como consulto uma multa ou um artigo?** _(para: todos)_  
Aba **Leis**: escolha **Consultar com IA** (perguntas e comparações) ou **Buscar Multa & Sanções** (descreva a infração). Os botões de sugestão abaixo da busca fazem a pesquisa com um toque. O valor mostrado é o da tabela vigente na data do fato.

**A IA consegue ler um documento fotografado?** _(para: todos)_  
Sim: ao anexar a foto ou o PDF de uma notificação, intimação ou auto, o app lê o documento e preenche número, data, prazo e valor; confira sempre, principalmente em documentos manuscritos.

**Como saber se a lei mudou?** _(para: chefia, admin)_  
Em **Administração → Leis**, o aviso **Atualizações a revisar** mostra normas novas ou alteradas encontradas na fonte oficial. Nada muda sozinho: o admin abre, confere e publica a nova versão com data de vigência.

### Sem internet e sincronização

**Funciona sem internet?** _(para: todos)_  
Sim. A ficha, o talão digital, a emissão e o PDF funcionam offline. O que você faz fica guardado com criptografia no aparelho e sobe sozinho quando a internet voltar.

**Preciso apertar algum botão para sincronizar?** _(para: todos)_  
Não. O app sincroniza em segundo plano: ao abrir, ao voltar para ele, quando a internet retorna e a cada dois minutos. O selo no topo mostra **Online** ou **Pendente (n)**; tocar nele mostra o que falta subir.

**Apareceu “Entre online p/ sincronizar”. O que significa?** _(para: todos)_  
Sua sessão expirou enquanto estava sem internet. Conecte-se e entre de novo com o código do e-mail; as pendências sobem logo em seguida. Nada se perde.

**Posso usar o app num aparelho compartilhado?** _(para: todos)_  
Pode, mas sempre toque em **Sair** ao terminar: o app apaga o que estiver guardado no aparelho (menos o que ainda não subiu, que fica criptografado até você entrar de novo).

### Coordenação e direção

**Como distribuo demandas para os fiscais?** _(para: chefia, admin)_  
Aba **Distribuição** → **Nova Demanda**. Você também pode colar o texto do SEI (**Importar da Aba SEI**) ou carregar uma planilha (**Importar XLSX**). O fiscal recebe na aba dele automaticamente.

**Como valido uma vistoria?** _(para: chefia, admin)_  
Aba **Validar** → **Validar / Ver**. Escolha **Validar** ou **Solicitar ajuste** com parecer. A pré-revisão por IA aponta lacunas e contradições, mas a decisão é da chefia.

**Onde vejo números da equipe e do território?** _(para: chefia, admin)_  
Aba **Dados**: concluídos x validados por fiscal, bairros mais atendidos, origem das demandas, medidas aplicadas e mapa das diligências. A **Análise com IA** sugere ações de ofício.

**Como vejo o histórico de uma empresa?** _(para: chefia, admin)_  
Aba **Empresas**: busque por nome, CNPJ ou inscrição e filtre por bairro, medida e período. Aparecem todas as notificações, intimações e autos, com número e data; dá para exportar em XLSX.

### Administração

**Onde fica cada coisa na Administração (engrenagem)?** _(para: admin)_  
São 5 assuntos no topo da tela: **Equipe** (servidores e coordenações), **Município** (nome, brasão, endereço de atendimento, numeração, validador), **Leis** (base jurídica e atualizações), **Segurança** (auditoria e comunicações) e **Integrações** (conexão com a nuvem e webhooks). O app lembra o último assunto aberto.

**Como cadastro um servidor novo?** _(para: admin)_  
Administração → **Equipe** → preencha nome, matrícula, e-mail institucional, coordenação e perfil e toque em **Incluir**. O próprio servidor ativa o acesso com o código enviado ao e-mail.

**Como tiro o acesso de quem saiu da equipe?** _(para: admin)_  
Administração → **Equipe** → no servidor, toque em **Desativar**. O histórico dele continua guardado; só o acesso é bloqueado.

**Como atualizo a legislação?** _(para: admin)_  
Administração → **Leis**: envie o PDF da norma, confira os artigos reconhecidos e publique informando a data de vigência. Valores de multa ficam por vigência: os documentos antigos continuam com o valor da época.

**Como confiro se a auditoria não foi adulterada?** _(para: admin)_  
Administração → **Segurança** → **Verificar integridade**. Cada registro carrega o resumo (hash) do anterior; qualquer alteração quebra a corrente e aparece na verificação.

**Como troco as sugestões de pesquisa da aba Leis?** _(para: admin)_  
Administração → **Leis** → **Sugestões de pesquisa**: uma por linha, até 8 consultas e 8 infrações. Elas aparecem com um toque abaixo da busca da aba Leis, só para o seu município.

**Como cadastro uma lei nova do município?** _(para: admin)_  
Administração → **Leis** → **Central de Legislação**. Abra a área certa (Leis gerais do município ou a da fiscalização), informe título, número e ano, escolha o PDF com texto e toque em **Enviar para aprovação**. Os artigos são separados e classificados; nada vale para a equipe até você aprovar na **Fila de aprovação**.

**O que é a fila de aprovação de leis?** _(para: admin)_  
Tudo o que chega à Central de Legislação (PDF enviado ou norma achada pela busca automática) fica Pendente. Confira e toque em **Aprovar lei e N artigo(s)** (um toque) ou **Rejeitar**. Artigo mal classificado: **Excluir** só ele. Lei aprovada pode ser **Revogada** depois, sem perder o histórico.

**Como funciona a busca automática de leis?** _(para: admin)_  
Na área da fiscalização, toque em **Buscar leis oficiais automaticamente (IA)**. A IA procura nas fontes oficiais pelo nome do município, UF, código IBGE e fiscalização, descarta as já cadastradas e coloca o resto na fila. Só entram normas com endereço de uma fonte realmente consultada. Exige o módulo IA de Enquadramento.

**Por que uma aba ou botão sumiu?** _(para: admin, chefia)_  
O app mostra só o que o plano do município inclui (veja o plano logo abaixo dos assuntos da Administração). Estatísticas dependem do Painel do Gestor; Empresas, do Dossiê; IA de enquadramento e conectores têm módulos próprios. Para incluir, a administração do município fala com a administração da plataforma.

### Privacidade e segurança

**Por que alguns dados aparecem borrados?** _(para: todos)_  
A proteção LGPD fica **sempre ligada**: e-mails, CPF/CNPJ e nomes em listas aparecem mascarados. Toque no dado para vê-lo por 8 segundos; cada visualização fica registrada na auditoria. Relatórios exportados também saem mascarados.

**Quem vê os dados que eu registro?** _(para: todos)_  
Você, a sua chefia e a administração do seu município. Fiscais não veem fichas de outros fiscais, e um município nunca vê dados de outro. As regras ficam no banco de dados, não só na tela.

**Perdi o celular. O que faço?** _(para: todos)_  
Avise a administração para desativar seu acesso e entre de novo em outro aparelho. Os dados guardados no celular estão criptografados e não abrem sem o seu login.

_FAQ versão 2.10.0 — gerada de app/data/faq.json._
