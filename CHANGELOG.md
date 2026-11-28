# Changelog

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
