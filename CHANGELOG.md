# Changelog

## 2.1.0 — 2026-11-28 · Pronto para qualquer prefeitura e protótipo sem depender dela

### Segurança (correções)
- **Validador público:** antes, qualquer pessoa conseguia bloquear por 1 hora a validação de um documento alheio errando o código 10 vezes (os números são sequenciais). Agora o bloqueio é por **número + IP**. A função do banco só é chamada pela Edge Function (o anônimo perdeu o acesso direto), então o IP não pode ser forjado. O validador também passou a considerar o **município** (`&m=` no QR Code).
- **Storage:** corrigida a precedência `A and B or C and D` na política de leitura, que deixava a chefia de **qualquer** município ler o bucket legado da v1. A leitura de PDFs e fotos passou a seguir a mesma regra das fichas: o fiscal não abre mais arquivos de fichas alheias.
- **Webhooks:** reserva atômica do lote (`FOR UPDATE SKIP LOCKED`); eventos presos em `ENVIANDO` voltam à fila após 5 minutos; orçamento de tempo por execução; segredo do cron comparado em tempo constante; sem seguir redirecionamentos.
- **Painel do município:** salvar os parâmetros apagava brasão, nomes oficiais e outros campos. Agora mescla com o cadastro atual.

### Portabilidade entre prefeituras
- Esquema-base **genérico** (`migrations/…_dfp_base.sql`) separado dos dados do município (`supabase/municipios/<id>.sql`, com `_modelo.sql`), da demonstração (`seed.sql`) e da migração da v1 (`legado/migrar_v1.sql`). Banco v1 sem município informado é recusado com mensagem clara.
- Por município: **fuso horário** (data do fato e ano da numeração), **prefixos e dígitos** da numeração (travados após o 1º documento), **bairros e centro do mapa**, **nomes oficiais e brasão** nos PDFs, endereço de atendimento, link da tabela de valores.
- **Valores por vigência:** fim das colunas fixas "2026/2027". O app, a IA e a nova função `dfp_valor_vigente` usam a vigência que cobre a **data do fato**; a tabela mostra as vigências da base jurídica.
- **Regras de exigência** (irregularidade → exigência + base legal + prazo) saíram do código e foram para a base jurídica do município.
- App sem nenhuma referência fixa a Niterói (o brasão de Niterói foi para `app/municipios/niteroi-rj/brasao.png`).
- **Bibliotecas no próprio pacote** (`app/vendor/`) e **Tailwind compilado** (fim do CDN Play): o app abre na intranet e offline, sem terceiros.

### Protótipo sem a prefeitura
- **Município de demonstração** com servidores, empresas e fichas fictícios e logins prontos; faixa "AMBIENTE DE DEMONSTRAÇÃO" no app e aviso no validador.
- **IA simulada** e **e-mail simulado** (respostas marcadas "[SIMULADO]"), recusados automaticamente em produção.
- `supabase/config.toml` completo para `supabase start`, com modelo do e-mail do código de acesso.
- `scripts/montar-sql.sh` gera um arquivo único para o SQL Editor (demonstração, instalação ou migração da v1).

### Servidor próprio
- Kit `deploy/` sobre o Supabase auto-hospedado oficial (versão fixada `self-hosted/v0.8.5`):
  - instalador idempotente com geração de segredos;
  - app em nginx com `config.js` gerado do `.env` e cabeçalhos de segurança;
  - HTTPS automático opcional (Caddy) sem expor o painel;
  - scripts de 1º administrador, backup com restauração testada, atualização e instalação offline.

### Talão
- `dfp_relatorio_talao` (chefia): faixas, números usados e **não usados**. `dfp_inutilizar_faixas_vencidas` (admin): inutilização motivada.

### Testes
- Banco: 3 cenários de instalação + 2º município (Manaus, fuso e prefixos próprios) — **74** verificações.
- E2E 17/17 e PWA offline com o app genérico. Testado também contra o Supabase local real e na instalação de servidor próprio.

## 2.0.0 — 2026-11-28 · Segurança, integridade e operação em campo

### Segurança (bloqueadores de produção da v1)
- Login real com **Supabase Auth**. A sessão deixou de ser um `userId` no `localStorage`. Saíram o modal oculto de login sem senha e o "Acesso Rápido".
- 1º acesso e recuperação por **código no e-mail institucional**; senha com no mínimo 10 caracteres, letras e números. Saíram a senha provisória igual à matrícula, o hash SHA-256 com sal fixo e a dica de senha na tela.
- **Dados pessoais dos 36 servidores retirados do app**: o diretório é carregado do banco após o login. A carga inicial é um arquivo confidencial separado.
- **RLS real** por município, papel e coordenação. Saíram `using (true)` e `grant all to anon`, que deixavam qualquer pessoa ler, alterar ou apagar tudo.
- **Buckets privados**, escrita única, pasta por município e links assinados temporários.
- Edge Function de IA/e-mail **exige sessão de servidor**, aceita só uma lista fechada de ações, tem limite por hora, lê o PDF do storage, fixa o texto e registra comprovante.
- **Validador público:** código obrigatório, conferência no banco, bloqueio de força bruta e dados mínimos (CNPJ mascarado, sem endereço).
- Segredos HMAC e envio de webhooks passaram ao servidor (fila outbox com reenvio exponencial e dead-letter).
- Ambiente (produção/homologação) definido por publicação, não por um seletor no navegador. Município vem do cadastro do servidor.

### Integridade jurídica
- **Talão digital:** número oficial reservado no servidor e impresso já definitivo, inclusive offline. Saiu o "PENDENTE-OFFLINE" com renumeração posterior.
- Corrigida a falha da v1 em que a função de numeração era chamada com parâmetros inexistentes e o app caía, sem aviso, num contador local por aparelho (números duplicados).
- **Documentos imutáveis de fato:** sem escrita direta; gatilho bloqueia alteração, exclusão e transição inválida; retificação e cancelamento motivado por funções próprias.
- **Trilha de auditoria** gravada pelo banco, inclusive por gatilhos, com hash SHA-256 encadeado e botão "Verificar integridade".
- Validações jurídicas repetidas no servidor: data do fato (não futura, dentro de 5 anos), CNPJ/CPF, campos obrigatórios e prazo.
- **CNPJ alfanumérico** (em produção desde jul/2026) aceito e validado no app e no banco.
- Autoria da validação pela chefia definida pelo servidor. O fiscal não consegue se autovalidar nem redistribuir.

### IA auditável
- Corrigido o envio fixo de "Retorno / Reincidência" + flagrante no enquadramento do auto. Agora vai o contexto real: tipo da ação, histórico de medidas e flagrante marcado pelo fiscal.
- **Confirmação obrigatória do enquadramento** sugerido (IA ou catálogo); a sugestão e a revisão (aceita/alterada) ficam gravadas no documento.
- A IA indica quando os trechos legais não sustentam o enquadramento (`fundamentacao_suficiente`).

### Campo e offline
- **PWA** com Service Worker: abre sem sinal e guarda a base jurídica no aparelho.
- Fotos e documentos no **IndexedDB** (saíram do `localStorage` de 5 MB) e enviados ao bucket privado por hash.
- Sincronização segura: o pendente sobe antes da mescla com a nuvem; **controle de versão** com resolução de conflitos.
- Fila offline com chave AES **não exportável**, separada por servidor, com reenvio automático e erros classificados.
- Modo campo offline com verificação local da senha (PBKDF2), válido por 12 horas.
- Histórico do contribuinte no servidor para o alerta de reincidência, já que o fiscal agora só vê as próprias fichas.
- Logout apaga o cache local (LGPD em aparelho compartilhado).

### Técnico
- pdf.js 2.16 → **4.10** (ESM, `isEvalSupported: false`, CVE-2024-4367); SheetJS 0.18.5 → **0.20.3**; pdf-lib, SheetJS, pdf.js e Tesseract carregados sob demanda.
- Base jurídica (~600 KB) extraída para `data/base-juridica.json`; tabela de valores por vigência (dados, não código).
- Cabeçalhos de segurança e CSP (Report-Only); scripts para SRI e para hospedar as bibliotecas no próprio domínio.
- Corrigido o botão "Rota do Dia", que quebrava por usar variáveis inexistentes.
- Testes automatizados: 40 de segurança no banco, 17 ponta a ponta no navegador e 1 de PWA offline.
