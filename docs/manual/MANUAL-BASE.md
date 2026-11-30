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
