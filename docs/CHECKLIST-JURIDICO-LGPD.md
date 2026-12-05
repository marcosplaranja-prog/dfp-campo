# Checklist para a Procuradoria e o Encarregado de Dados (LGPD)

A tecnologia (v2.11; integrações na v2.14, seção E; assinatura interna do relatório na v2.14.2, seção F) está pronta para dar suporte às decisões abaixo, mas **as decisões são jurídicas**. Leve este roteiro à Procuradoria-Geral do Município e ao Encarregado (DPO) antes da implantação ampla. As perguntas fechadas, com o que o sistema faz hoje e o parâmetro que muda, estão em `docs/integracao/PARECER-PROCURADORIA-QUESITOS.md`.

## A. Procuradoria — validade dos atos

1. **Nível de assinatura** (Lei 14.063/2020): a lei classifica a assinatura eletrônica em simples, avançada e qualificada, e cabe ao ente, por ato próprio (art. 5º), fixar o nível exigido.
   - A assinatura desenhada na tela foi **abolida** (v2.10). O agente assina com gov.br (avançada), ICP-Brasil (qualificada) ou SEI.
   - **v2.11:** o recebedor também tem nível mínimo por tipo de ato (S1 só em Termo de Orientação e Notificação meramente informativa; N2 nos demais; Q3 sempre). **Decisão pendente:** editar o decreto do nível mínimo — minuta em `docs/MODELO-DECRETO-NIVEL-MINIMO.md`. Sem ele, em produção, não há S1 nem gov.br do recebedor e, após 30 dias, nem gov.br e SEI do agente.
2. **Intimação eletrônica:** o Código de Posturas admite meio eletrônico **com confirmação**. Na v2.11 o envio por e-mail ou WhatsApp nunca é ciência; vale a confirmação identificada (S1 só nos atos de menor impacto; gov.br ou ICP nos demais). A ciência tácita foi extinta.
   - O sistema registra o **envio** (comprovante do provedor e hash), o **acesso** ao inteiro teor e a **confirmação** identificada; o envio sozinho não prova leitura.
   - Lista completa das decisões jurídicas da ciência: `docs/PARAMETROS-JURIDICOS.md`, item 7.
3. **Talão digital:**
   - A numeração por faixas reservadas a cada fiscal substitui o talão físico?
   - Quem inutiliza números de faixas não usadas (aparelho perdido)? Esse ato precisa ser publicado?
4. **Emissão offline:** o documento traz a data e a hora do aparelho, e o registro no servidor traz o horário oficial. Qual vale para contagem de prazo?
5. **Retificação e cancelamento:** a competência é da chefia (cancelamento motivado) ou do fiscal emitente (ato retificador)? O motivo mínimo hoje é de 10 caracteres.
6. **Validador público:** os dados exibidos (razão social, CNPJ mascarado, nome do fiscal, situação) são adequados à publicidade do ato?
7. **IA:** é necessário informar no documento que houve sugestão automatizada do enquadramento?
   - Hoje o fiscal confirma obrigatoriamente.
   - O registro guarda a sugestão, a origem (IA ou catálogo) e se o fiscal a aceitou ou alterou.

## B. Encarregado de Dados — LGPD

1. **Base legal:** execução de competência legal e políticas públicas (arts. 7º, III, e 23). Registrar no inventário de dados.
2. **Relatório de Impacto (RIPD):** recomendado. Há tratamento em larga escala com fotos, áudio e documentos de terceiros.
3. **Operadores e contratos:**
   - Hospedagem: Supabase gerenciado (região São Paulo) **ou** servidor próprio da prefeitura (kit `deploy/`). No servidor próprio, banco e arquivos não saem do datacenter municipal.
   - A v2.1 não carrega bibliotecas de CDN de terceiros para abrir o app. Restam, sob demanda: SheetJS (planilhas), Tesseract (OCR), ArcGIS (mapa), BrasilAPI (consulta de CNPJ) e Google Maps embutido. Avaliar se algum deve ser desligado.
   - Google (API Gemini): usar o plano **pago**; confirmar nos termos que os dados não são usados para treino.
   - Provedor de e-mail (ex.: Resend).
   - Para cada um: contrato com cláusulas de proteção de dados.
4. **Transferência internacional (art. 33):** a IA e o e-mail podem processar dados fora do Brasil. Avaliar cláusulas-padrão da ANPD (Res. CD/ANPD nº 19/2024) e a minimização do que vai à IA (só o necessário de cada ficha).
5. **Retenção:** definir prazos com base na tabela de temporalidade (documentos fiscais, fotos, áudios e trilha de auditoria). Áudios usados para preencher a ficha não são guardados pelo app. Confirmar a mesma política no provedor de IA.
6. **Dados dos servidores:** o diretório agora fica só no banco. O arquivo de carga inicial é confidencial, não faz parte do pacote e deve ser descartado após o uso.
   - **Protótipo/demonstração:** usa só dados fictícios (município de demonstração). Testadores não devem inserir dados reais nem prints com dados reais.
7. **Direitos dos titulares:** definir o canal de atendimento (acesso, correção) para contribuintes e servidores.
8. **Incidentes (art. 48):**
   - Definir o plano de resposta.
   - A verificação da trilha de auditoria detecta adulteração.
   - O admin pode desativar acessos e inutilizar talões na hora.
9. **Aparelhos:** política de bloqueio de tela e criptografia do celular. A chave da fila offline não é exportável, mas a proteção final depende do aparelho. O logout apaga o cache local.

## C. Itens específicos de cada município

1. **Prefixos da numeração** (ex.: AI/INT) e quantidade de dígitos conforme a norma local. Eles travam após o 1º documento.
2. **Base jurídica** (`app/municipios/<id>/base-juridica.json`) revisada:
   - catálogo de infrações;
   - regras "irregularidade → exigência + base legal + prazo";
   - tabela de valores por vigência.
3. **Endereço/canal de apresentação** que sai nas intimações.

## D. Dados do recebedor na ciência (v2.11)

Para cada item, o que o sistema já faz e o que o Encarregado precisa confirmar ou registrar no inventário de dados.

### D.1 Bases legais
- **LGPD, art. 7º, II** (cumprimento de obrigação legal: provar a ciência exigida pelo Código de Posturas) e **III** (execução de política pública), com o **art. 23** (tratamento pelo poder público na sua competência legal).
- **Consentimento não é usado como base**, de propósito: a revogação do consentimento não pode derrubar a prova da ciência.
- **QSA (quadro de sócios) por dados abertos do CNPJ:** dados tornados públicos por lei, usados com finalidade compatível (art. 7º, §§3º e 4º). A conferência envia o CNPJ a um serviço público de terceiros (`DFP_QSA_URL`): registrar no inventário.
- **Aviso de privacidade versionado** (`PRIVACIDADE_V1`, art. 9º) na página de confirmação, no Termo de Ciência e no recibo impresso: finalidade, base legal, retenção, compartilhamento (procuradoria e Judiciário) e canal do encarregado. ☐ Confirmar o texto e cadastrar o contato do encarregado em Administração → Município.

### D.2 Minimização (art. 6º, III)
- **CPF, telefone e e-mail completos** do recebedor ficam **só cifrados** (`pgp_sym_encrypt`) na tabela `dfp_entrega_pii`, com a chave `dfp_pii_chave`. A tabela não tem acesso para nenhum usuário do app.
- **Leitura do dado completo:** só pela chefia ou administração, pela função `dfp_pii_ler`, com **motivo obrigatório** (mín. 15 caracteres) e registro na auditoria como **`PII_LIDA`**.
- **Nas tabelas de trabalho** ficam só o **HMAC-SHA256** do documento (chave `dfp_cpf_pepper`, por município) e o **CPF mascarado**. O HMAC nunca sai do banco (nem para Edge Functions, telas, comprovante ou validador): toda comparação de CPF é feita dentro do banco. Isso fecha a reversão "SHA-256 simples + máscara ≈ 1.000 candidatos" da versão anterior; o `cpf_sha256` dos links antigos foi apagado.
- **Segredos no próprio banco:** `dfp_cpf_pepper` e `dfp_pii_chave` são gerados aleatoriamente na tabela `app.segredos`, sem acesso para os papéis do app, e **nunca são exportados** (nem para homologação, documentos ou repositório). Em produção podem migrar para o Supabase Vault (`docs/IMPLANTACAO.md`, v2.11).
  - **Limite conhecido:** a chave fica no mesmo banco que o dado cifrado. A cifra protege contra acesso pelo app, exportações e cópias de tabela, **não** contra quem administra o banco com superusuário ou tem um backup completo. ☐ Tratar backups como sigilosos (cifrados e com acesso restrito) e registrar quem tem acesso de administração ao banco.
- **IP completo, navegador e localização exata** do recebedor ficam em `dfp_entrega_pii` (a tabela de limite de requisições da página pública guarda o IP de quem acessa por cerca de 3 dias, só para barrar abuso). O **comprovante** e a trilha mostram o **IP truncado** (/24, ou /48 no IPv6), a família do navegador e a **localização arredondada** (3 casas decimais, cerca de 100 m).
- **Validador público:** só as **iniciais** e a qualidade do recebedor; nunca nome por extenso nem CPF.
- **Edital:** publica o mínimo do art. 26, §1º, da Lei 9.784/1999 — nome, **CPF mascarado** + inscrição e endereço (PF) ou **CNPJ completo** (PJ), tipo e nº do ato — e **não** o inteiro teor (LAI, art. 31). ☐ Decidir o CNPJ completo de **empresário individual** (CNPJ que identifica pessoa física).
- **Sem biometria, selfie ou reconhecimento facial** (dado sensível, art. 11). Do **titular**, nenhuma imagem de documento é guardada: o fiscal só marca que conferiu. Imagens de documento ficam restritas a procuração, documento do outorgante e documento de representação de incapaz.

### D.3 Linhas antigas da v2.10
- A trilha da entrega da v2.10 (`dfp_entregas.detalhes`) pode conter **CPF completo** de recebedores. Essas linhas **não foram reescritas**: a trilha é de gravação única e encadeada por hash, e alterá-la quebraria a prova.
- Em troca, a **leitura direta** de `dfp_entregas` e `dfp_ciencias` foi **revogada** para os usuários do app. A leitura passa só por funções que retiram CPF, telefone, e-mail, HMAC, IP, navegador e localização.
- ☐ Registrar este fato no inventário e no RIPD (dado pessoal antigo retido em tabela sem acesso pelo app, pelo prazo de retenção).

### D.4 Retenção (art. 16, I)
- **Prazo:** `pii_retencao_anos` (Preferências → Ciência; padrão **8 anos** = prescrição quinquenal da Lei 9.873/1999 + 3 anos de margem; de 5 a 30). A data de anonimização é calculada quando o dado é registrado. ☐ **Rever o fundamento:** a Lei 9.873/1999 não se aplica a municípios (quesito Q-20). Desde a v2.14, o auto que vai à cobrança tem a retenção **suspensa** até PAGO ou EXTINTO e guardada por mais **5 anos** depois (Decreto 20.910/1932).
- **Anonimização mensal** (`dfp_srv_pii_anonimizar`, agendada pelo `agendar-eletronico-sem-confirmacao.sql`): apaga CPF, telefone e e-mail cifrados, IP, navegador e localização vencidos. Permanecem o HMAC e as máscaras, que sustentam a prova sem identificar diretamente.
- **Suspensão em contencioso:** quando se protocola defesa ou recurso do Auto, a retenção dos dados daquele documento fica suspensa (não são anonimizados enquanto houver processo).
- **Via física assinada à mão:** segue a tabela de temporalidade do município (mínimo sugerido: 5 anos após o encerramento). ☐ Confirmar a tabela.

### D.5 Segurança (art. 46)
- **Links e QR:** token de **256 bits**, de **uso único**; no banco fica só o SHA-256. Validade por canal (QR presencial 30 min; termo gov.br/ICP 24 h; e-mail/WhatsApp 30 dias; QR do teor 30 min — configuráveis).
- **Vínculo do navegador:** ao abrir o documento, a página grava o SHA-256 de um código aleatório do navegador (nonce); a confirmação só vale no mesmo navegador que abriu o documento.
- **5 tentativas:** cinco CPFs errados bloqueiam o link (evento `TOKEN_BLOQUEADO`).
- **Aparelho do fiscal:** a confirmação é recusada se o navegador tiver sessão de servidor ou se o identificador do app for o do aparelho do fiscal.
- **Sinais de risco:** IP e navegador iguais aos do fiscal **não** bloqueiam (CGNAT e Wi-Fi compartilhado), mas avisam a chefia (`CIENCIA_SINAL_RISCO`) e ficam na ciência.
- **Limite de requisições** na página pública: 30 por hora por link e 60 por hora por IP, além da conferência de origem (CORS).
- **Arquivos de ciência** (fotos, procurações, AR, página do Diário Oficial) sobem para `{município}/ciencia/` no armazenamento, com SHA-256; o banco confere o caminho e quem enviou. Só quem enviou e a chefia leem esses arquivos.
- **Cadeia de certificação conferida** obrigatória em produção (assinaturas gov.br e ICP-Brasil).
- **Hora sempre do servidor**, no fuso do município.
- **Gravação única com hash encadeado** nas ciências, na trilha, nas provas, nas declarações, nas versões da regra e nos comprovantes.
- **Âncora diária** (`dfp_ancoras`): SHA-256 dos registros do dia por município. ☐ Publicar ou enviar as âncoras à controladoria **todo mês**: isso cobre até a hipótese de um superusuário que desligue os gatilhos.

### D.6 Registro das operações (art. 37)
- A auditoria registra cada entrega, ciência, prova, leitura de dados pessoais (`PII_LIDA`), mudança de preferência da ciência (valores antes e depois), renovação de ciência e decisão da chefia.
- **Troca de senha dos servidores** (menu do usuário): registrada como `SENHA_ALTERADA`, com o meio de confirmação (senha atual ou código enviado ao e-mail institucional). O código só é enviado ao e-mail da própria conta.

### D.7 Para o RIPD e o inventário
☐ Incluir: categorias de dados do recebedor (nome, CPF, qualidade, função, IP, navegador, localização, imagens de procuração e de documento do outorgante); operadores (hospedagem, provedor de e-mail, serviço de dados abertos do CNPJ); prazo de retenção; quem lê o dado completo e como (motivo + auditoria); o limite conhecido da chave no banco; e as linhas antigas da v2.10.

## E. Integração com o e-Cidade (cobrança) e com o SEI (v2.14)

O que o sistema já faz e o que a Procuradoria, a Controladoria e o Encarregado precisam decidir ou registrar. Detalhes técnicos: `docs/INTEGRACAO-ECIDADE.md` e `docs/INTEGRACAO-SEI.md`. Parâmetros: `docs/PARAMETROS-JURIDICOS.md`, seção 9.

### E.1 Procuradoria — cobrança da multa
- **Só auto definitivo é lançado:** revelia (prazo de defesa vencido, com ciência vigente e sem defesa tempestiva), sem recurso (decisão desfavorável + **ciência da decisão** + prazo de recurso vencido) ou decisão final com ciência. A constituição é gravada **uma vez** (data, fundamento, valor, vencimento). O DFP **nunca** marca lançado, dívida ativa ou pago sem retorno do e-Cidade; dívida ativa exige número e data da inscrição; execução e protesto exigem a CDA.
- ☐ **Lei dos encargos** do crédito não tributário e conformidade com a Selic (Q-02). **Sem ela, o lançamento real não liga.**
- ☐ **Modo de vencimento** e prazo mínimo de pagamento (Q-03).
- ☐ **Postagem × recebimento** e carência de protocolo (padrão 10 dias úteis) (Q-04).
- ☐ **Origem do débito** pela inscrição ou matrícula (Q-05). Hoje: só pelo CGM do autuado, porque a troca de titular da inscrição transfere o débito no e-Cidade.
- ☐ **Prescrição intercorrente** (Q-06). Sem lei municipal, o painel só mostra alerta de razoável duração (STJ, Tema 1.294).
- ☐ **Revelia × petição no SEI** (Q-07). Hoje a constituição espera a conferência.
- ☐ Instâncias, prazo de recurso, recurso de ofício, autoridades e termo de revelia (Q-16); órgão e agente da inscrição (Q-17); exercício e data-base (Q-18); autuado falecido (Q-19).
- ☐ **CDA de homologação** conferida pela Procuradoria com todos os itens do art. 2º, §5º, da LEF (`docs/integracao/HOMOLOGACAO-ECIDADE.md`, H-05.3), antes da produção.
- **Cancelamento:** auto anulado com débito lançado e sem pagamento é cancelado no e-Cidade pela trilha oficial (tipo 1, "Normal": anulação não é renúncia). Débito pago, parcelado, inscrito, protestado ou ajuizado **não** é cancelado pelo DFP: vira pendência para a Fazenda ou para a Procuradoria, com o texto do ofício.

### E.2 Procuradoria e Controladoria — SEI
- ☐ **Acesso de documentos de pessoa jurídica** no SEI (Q-08). Sem a decisão, o DFP não grava nada no SEI de forma automática.
- **Pessoa física:** processo e documentos restritos com "Informação Pessoal" (LAI, art. 31); Especificação e Observação sem nome nem CPF; Interessados sem pessoa física; comprovante de ciência sempre restrito; sigiloso nunca é o padrão.
- ☐ Assinatura no SEI (Q-09, Q-10): o serviço web do SEI não informa a modalidade da assinatura; o padrão do DFP é assinar o PDF com gov.br/ICP e incluir no SEI como documento externo (no SEI, documento externo é **autenticado**, não assinado).
- ☐ Obter o **regulamento de assinatura do SEI-Niterói** (Decreto 589/2025 e atos do grupo de trabalho) — pedido em `docs/integracao/OFICIO-PRODERJ.md`.
- ☐ Conferir a **Pesquisa Pública** da instância na homologação (`docs/integracao/HOMOLOGACAO-SEI-NITEROI.md`, HS-4.3).

### E.3 Encarregado de Dados — LGPD
- **Bases legais:** LGPD, art. 7º, II e III, e art. 23 (cobrança do crédito e processo administrativo, na competência legal). Compartilhamento entre Fiscalização, Fazenda e Procuradoria dentro da própria administração; ☐ registrar no inventário e no RIPD (`cobranca.lgpd.compartilhamento_registrado`, P-12).
- **Minimização (lista fechada):** ao e-Cidade vão só nome, CPF/CNPJ, domicílio estruturado, fundamento, valor e memória, processo, datas e vencimento. **Nunca** telefone, e-mail, WhatsApp, dados de quem recebeu a ciência, IP, localização, fotos ou relato. Evento fora do contrato é retido no DFP. O e-Cidade não recebe PDF.
- **Domicílio do autuado:** o endereço do local da infração **nunca** cria cadastro (CGM) no e-Cidade; só domicílio confirmado pela chefia, declarado pelo autuado ou de cadastro oficial. A criação de CGM vem desligada (duas travas: DFP e DBA).
- **Operadores e acordos:** ☐ hospedagem do e-Cidade (prefeitura ou fornecedor); ☐ Estado (SETD/PRODERJ), que mantém a instância SEI LESTE — acordo de cooperação com cláusulas de proteção de dados (papel do Estado, incidentes, suboperadores, retenção e devolução).
- **Retenção:** payload da fila de integração apagado depois de `cobranca.lgpd.outbox_retencao_dias` (padrão 30), mantido o SHA-256; diário do agente cifrado, envelope apagado na conclusão e metadados por 7 dias; trilha de consultas no e-Cidade (`dfp_integracao.consulta_log`) por 730 dias (DBA); consultas ao SEI (importação) apagadas em 7 dias; dados pessoais do auto em cobrança guardados até PAGO/EXTINTO + 5 anos (☐ Q-20).
- **Segurança:** assinatura HMAC por conector com janela, nonce e rotação; resposta assinada; TLS até o banco do e-Cidade; papel do agente só com `EXECUTE`; parâmetros do e-Cidade só pelo DBA; logs sem dados pessoais nem segredos; chave do SEI no Vault ou só no agente.
- **Consultas de CPF/CNPJ:** a verificação do contribuinte no e-Cidade não grava nada, fica registrada (quem, quando, documento) e tem limite por hora (padrão 500), para não virar consulta livre de cadastro.
- **Achados de segurança do e-Cidade** (rotas sem autenticação, segredo OAuth público, SQL interpolado): ☐ enviados à TI e ao fornecedor com tratamento reservado (`docs/integracao/OFICIO-TI-DBSELLER.md`, seção 3).

### E.4 Ciência em Niterói (parecer técnico de 02/12/2026)
- ☐ **URGENTE — base legal do meio eletrônico** (Q-01): o art. 492 da Lei 2.624/2008, pelo texto obtido, não lista o meio eletrônico. O sistema vem com o meio eletrônico com confirmação **ligado**, e a primeira ciência válida é definitiva. **Recomendação técnica:** retirar o meio eletrônico em Preferências → Ciência → Meios até o parecer (hoje isso desliga o meio para todos os tipos de ato, inclusive o Termo de Orientação).
- ☐ Demais quesitos do parecer técnico (Q-09 a Q-15): gov.br do agente no auto, login e senha do SEI, qual hora vale para o prazo, selo do órgão, recusa certificada, Q3 × via manuscrita, força probatória das fotos e da trilha.

## F. Assinatura eletrônica interna do relatório (v2.14.2, Fase 0.6)

O que o sistema já faz e o que o Encarregado e a Procuradoria precisam decidir ou registrar. Detalhes técnicos: `docs/fases/FASE_0_6_CONTRATO.md`.

### F.1 Dados novos e bases legais
- **Senha de assinatura** de cada servidor: só o resumo (bcrypt com sal e pimenta), nunca a senha; datas de criação, troca, liberação (e quem liberou), bloqueio, desbloqueio e zeramento. **Tentativas de senha** (servidor, tipo, acerto, data). **Assinaturas do relatório**: nome, matrícula e declaração do signatário, data e hora, resumo do conteúdo e do PDF, cópia canônica do conteúdo da ficha (que pode ter dados pessoais de terceiros: nome, CPF, endereço, fotos). **Pedidos para alterar** (justificativa, decisão, motivo). Avisos na caixa de notificações (senha criada, a liberar, liberada).
- **Bases:** LGPD, art. 7º, II e III, e art. 23 — prova da autoria e da integridade do relatório do ato fiscalizatório, na competência legal; dados dos servidores também na relação funcional. ☐ Registrar no inventário e no RIPD.

### F.2 Retenção
- **Tentativas de senha:** 90 dias (como a telemetria de erros do app). Saem pelo job diário `dfp-assinatura-tentativas-expurgo` (onde há pg_cron, agendado pela migração) e, para o próprio servidor, a cada conferência de senha. Servidor próprio sem pg_cron: `select public.dfp_srv_assinatura_tentativas_expurgar();` periodicamente.
- **Assinaturas e pedidos (inclusive as versões substituídas):** permanentes e imutáveis no sistema, por serem a prova do ato. ☐ **Definir a temporalidade documental com o arquivo** (tabela de temporalidade do município) — o prazo segue o do processo/relatório fiscal a que se referem.
- A leitura direta pela API das assinaturas mostra só identificação, versão, situação, signatário e PDF; o conteúdo canônico, a declaração e as justificativas só saem pelas funções, para quem vê a ficha.

### F.3 Segurança
- **Pimenta no mesmo banco** (`app.segredos` → `dfp_assinatura_pepper`): com um backup completo, a senha de assinatura de um servidor pode ser descoberta por força bruta (10⁶ combinações). ☐ **Backups cifrados e com acesso restrito** (como em D.2); registrar no RIPD.
- Senha criada só assina depois de **liberada** por chefia, direção ou administração, que confirma com o servidor; a troca exige a senha de assinatura atual; esquecida, só a administração zera, e a nova volta a aguardar liberação. Tudo na trilha de auditoria (sem a senha).

### F.4 Pendente — Fase 6
- ☐ **Procedimento excepcional para tarjar dado pessoal em versões substituídas** (pedido do titular, ordem judicial, fim da temporalidade, dado de terceiro lançado por engano): hoje nenhum papel altera a assinatura nem a ficha assinada. A proposta é uma rotina do dono do banco, com autorização registrada (Encarregado + Procuradoria), que substitua o trecho pelo marcador de tarja **mantendo o resumo SHA-256 original** (a prova de que existiu outro conteúdo) e registre a operação na trilha. ☐ Decidir quem autoriza e implementar na Fase 6.
