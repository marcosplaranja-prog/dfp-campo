# ADR-001 — Pilha atual do DFP Campo (registro da arquitetura vigente)

- **Status:** Aceito (registro retroativo das decisões tomadas até a versão 2.14.0)
- **Data:** 03/12/2026
- **Fase do roteiro:** 0
- **Decidido por:** responsável pelo produto, ao longo das versões 2.0 a 2.14 (registrado agora, na Fase 0)

## Contexto

O DFP Campo atende a fiscalização de posturas. Tem três características:
- **em campo:** o fiscal trabalha no celular, com 4G fraco ou sem sinal;
- **na chefia:** a coordenação distribui, valida e acompanha o processo até a cobrança;
- **atos com efeito jurídico:** intimação, auto de infração, ciência. Precisam de numeração oficial, rastreabilidade e validação pública.

O sistema precisa:
- funcionar offline;
- proteger dados pessoais (LGPD);
- servir a mais de um município sem código específico de cada um;
- poder ser instalado na nuvem gerenciada ou no servidor da prefeitura.

O roteiro de evolução (`docs/ROTEIRO_EVOLUCAO.md`) pede que a pilha atual seja explicada antes de mudar qualquer coisa. O estado real está em `docs/DIAGNOSTICO.md`.

## Decisão

A pilha vigente, e o motivo de cada escolha:

1. **App: PWA de arquivo único com módulos sob demanda.**
   - **Arquivos:** `app/index.html` (HTML + JavaScript numa IIFE), sem build, publicado como arquivos estáticos.
   - **Service worker** (`app/sw.js`): guarda o app shell e permite abrir sem sinal.
   - **Bibliotecas:** pesadas carregadas só quando usadas (`loadLib`, PDF.js, Chart.js, Tesseract, pdf-lib). O app shell (supabase-js, Leaflet, jsPDF, QRCode, Lucide reduzido, Tailwind compilado) fica no próprio domínio, em `app/vendor/`, com `SHA384SUMS`.
   - **Módulos do próprio app** (`integracoes.js`, `importador.js`): carregados sob demanda, com a versão na URL e SRI no `config.js` publicado.
   - **Dados no aparelho:** fila offline cifrada (AES-GCM 256, chave não exportável no IndexedDB), talão digital com faixas de numeração reservadas no servidor e perfil offline com verificador PBKDF2.
   - **Por quê:** abertura rápida em rede ruim, funcionamento sem sinal, publicação em qualquer servidor estático e nenhuma etapa de build para a TI da prefeitura.
2. **Retaguarda: Supabase** (PostgreSQL + RLS + RPC `SECURITY DEFINER` + Auth + Storage + Edge Functions em Deno).
   - **"O banco decide"**: as regras jurídicas e de acesso ficam no PostgreSQL. Isso inclui RLS em todas as 102 tabelas, funções com `search_path` fixo que conferem servidor, papel, módulo contratado e município, gatilhos de trilha encadeada, gravação única e trava do usuário de testes. O app só esconde o que não cabe ao papel.
   - **Município** = `tenant_id` (texto) resolvido no banco a partir do login (`app.tenant_atual()`). Planos e módulos ficam em tabelas (`plans`, `features`, `tenant_feature_overrides`).
   - **Auth:** senha e código por e-mail. **Storage:** privado, por município.
   - **Edge Functions:** IA, e-mail oficial, conferência de assinatura gov.br/ICP-Brasil, ciência pública, validação pública e integrações. Os segredos nunca chegam ao navegador.
   - **Agendamentos:** `pg_cron` + `pg_net` + Vault na nuvem; cron no servidor próprio.
   - **Por quê:** segurança concentrada num ponto que se testa com SQL, e o mesmo código roda na nuvem gerenciada (região São Paulo) e no **Supabase auto-hospedado** (kit `deploy/`, Docker).
3. **Hospedagem do app:**
   - **Cloudflare Pages** na demonstração (cabeçalhos em `app/_headers`, pasta gerada por `scripts/preparar-publicacao.sh`);
   - **nginx** (+ Caddy opcional) no servidor próprio (`deploy/app/`).
   - **Por quê:** o app é estático; qualquer servidor serve.
4. **Integração com sistemas do município por um agente on-premises em Deno, modelo *pull*** (`agente/`).
   - **Funcionamento:** o agente só faz conexões de saída (HTTPS ao DFP; PostgreSQL do e-Cidade e SOAP do SEI na rede local). Usa um diário local para retomar sem repetir. O e-Cidade é tocado só por funções de um pacote SQL instalado pelo DBA.
   - **Contrato v2:** JSON Schema de lista fechada (`contratos/integracao/v2/`), com assinatura HMAC por conector.
   - **Alternativas no mesmo contrato:** PUSH (middleware do município), DIRETO (Edge `sei-direto`) e MANUAL.
   - **Por quê:** a prefeitura não abre porta de entrada, e o DFP nunca acessa a rede interna.
5. **IA configurável, só como sugestão.**
   - **Provedor por instalação:** `DFP_IA_PROVEDOR` = `anthropic` (padrão no kit), `gemini` ou `simulado` (recusado em produção). Gateway único na Edge `ler-documento`, com limite por hora e registro de uso.
   - **Confirmação humana:** o enquadramento sugerido exige confirmação do fiscal, que fica registrada.
   - **Por quê:** não depender de um fornecedor e manter a decisão com o servidor público.
6. **Testes em camadas:**
   - **SQL:** `supabase/tests/`, 3 cenários de instalação, 1.242 verificações, com o esboço do Supabase no pior caso de privilégios.
   - **Deno:** Edge Functions e bibliotecas (assinatura, SEI, integração).
   - **Node:** extrator do importador.
   - **Agente:** unidade e integração.
   - **Telas:** Python + Playwright, Chrome sem interface, com um cliente Supabase simulado ligado a uma ponte que executa no Postgres real com RLS, inclusive o teste do PWA offline.
   - **Integração completa:** DFP + agente + cópia do e-Cidade + simulador do SEI.
   - **Por quê:** cada camada é testada onde a regra mora. O banco é a camada mais coberta porque é onde estão as regras.

## Alternativas consideradas

| Alternativa | Por que não (na época) |
|---|---|
| SPA com framework (React/Vue) e build | Exigia build e pipeline para cada publicação municipal; reescrita sem ganho para o fiscal em campo. O parecer de 02/12/2026 desaconselha reescrever num framework ou converter tudo para TypeScript de uma vez |
| Backend próprio (API em Node/Java) com regras no servidor de aplicação | Mais uma camada para proteger e hospedar; RLS + RPC no Postgres dá o mesmo controle, testável em SQL e portátil para o auto-hospedado |
| Banco e serviços exclusivos de uma nuvem (Firebase, DynamoDB) | Sem caminho para o servidor da prefeitura; dificulta a soberania de dados |
| Integração por push do DFP para dentro da rede da prefeitura | Exige abrir porta de entrada e expõe a rede interna; o *pull* só usa saída |
| IA de um único fornecedor, decidindo o enquadramento | Dependência de fornecedor; a decisão automatizada contraria a LGPD (art. 20) e o desenho de confirmação humana |
| Assinatura desenhada na tela ou assinatura "própria" | Sem presunção legal nem verificação por terceiros; abolida. Valem gov.br (avançada) e ICP-Brasil (qualificada), conferidas no servidor |

## Consequências

**Positivas**
- Segurança e regras jurídicas concentradas e auditáveis no banco. Todas as tabelas com RLS; nada executável pelo anônimo além do portal com token; todas as 526 funções `SECURITY DEFINER` com `search_path` fixo.
- Funcionamento offline real (talão, fila cifrada, base jurídica em cache).
- Portabilidade: nuvem gerenciada (São Paulo) ou servidor próprio com o mesmo código.
- Novos municípios por dados (`supabase/municipios/<id>.sql`, `app/municipios/<id>/`), sem código.
- Integração com o município sem abrir a rede interna.

**Negativas e riscos**
- **Monólito no front-end:**
  - `app/index.html` tem 16.883 linhas numa só IIFE, com estado global e ~900 buscas por ID;
  - é difícil revisar, testar por unidade e aplicar CSP sem `'unsafe-inline'` (há scripts inline);
  - é o alvo da Fase 1.
- **Regras duplicadas** no cliente (vigência, numeração, reincidência offline) e no banco, sem teste unitário das cópias do cliente.
- **Muitas funções `SECURITY DEFINER`** (616 no total) exigem disciplina: `search_path`, `app.exigir_servidor()`, conferência de papel e módulo. Hoje mitigado pela bateria SQL. Falta um teste genérico de invariantes do catálogo.
- **Dependência de recursos do Supabase** (Vault, `pg_cron`, `pg_net`, Edge Runtime). Existem no auto-hospedado, mas os limites das Edge Functions (CPU e memória) restringem tarefas pesadas, como a consulta de revogação de certificados.
- **Testes de tela com cliente simulado:** não exercitam supabase-js, GoTrue e Storage reais. Portas fixas impedem execuções paralelas.
- **Escolhas por instalação, não por município:** a IA é escolhida por instalação (o município não desliga toda a IA). Mapas e geocodificação são de fornecedores estrangeiros sem opção de troca. SheetJS e Tesseract ainda vêm de CDN.
- **Publicação conjunta obrigatória** de app, banco, funções e agente quando o contrato muda (já exigido na 2.14).

## Quando revisitar

- **Fase 1:** ao introduzir build (Vite) e módulos, registrar em ADR próprio:
  - (a) estrutura de módulos e contexto injetado;
  - (b) como o service worker recebe os arquivos gerados;
  - (c) como os testes de tela injetam o cliente simulado;
  - (d) CSP aplicada.
- **Fase 2:** ADR "município = `dfp_tenants`/`tenant_id`" (equivalência com o `dfp_municipios` do roteiro), antes de qualquer migração.
- **Fase 3:**
  - assinatura dentro do app (API de Assinatura gov.br), quando houver credencial;
  - motor de revogação (serviço próprio × biblioteca), pelos limites das Edge Functions.
- **Fase 4:** IA e geocodificação escolhidas por município; observabilidade; restauração testada.
- **Gatilhos de revisão:**
  - volume que exceda o desenho atual (o app carrega até 5.000 demandas; a trilha de auditoria é conferida até 200.000 eventos);
  - mudança de fornecedor (Supabase, provedores de IA ou de e-mail);
  - lei de domicílio eletrônico no município;
  - exigência de edital que a pilha não atenda.

## Referências

- `docs/DIAGNOSTICO.md` (seções 2 a 5) e `docs/diagnostico/BANCO-CATALOGO.md`.
- `docs/ARQUITETURA.md`, `docs/IMPLANTACAO.md`, `docs/INSTALACAO-SERVIDOR-PROPRIO.md`, `docs/INTEGRACAO-ECIDADE.md`, `docs/INTEGRACAO-SEI.md`.
- `supabase/tests/rodar_testes.sh`, `tests/e2e/`, `tests/integracao/rodar.sh`, `agente/README.md`, `contratos/integracao/v2/README.md`.
