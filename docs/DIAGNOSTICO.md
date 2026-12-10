# Diagnóstico do DFP Campo — Fase 0 do roteiro de evolução

> **Data:** 03/12/2026. **Base:** branch `fase-0-diagnostico`, commit `ca777a6` (versão publicada **2.14.0** + banco da **2.15** em andamento, commit `bf00e57`).
> **Roteiro:** `docs/ROTEIRO_EVOLUCAO.md`. **Plano aprovado:** `docs/fases/FASE_0.md`.
> **Escopo:** só documentação. Nenhum arquivo de `app/`, `supabase/`, `agente/`, `tests/` ou `deploy/` foi alterado.
> **Anexo gerado:** `docs/diagnostico/BANCO-CATALOGO.md` (catálogo completo do banco), regenerável por `scripts/diagnostico/catalogo-banco.sh`.

**Convenções**

| Sinal | Significado |
|---|---|
| `arquivo:linha` | evidência conferida no código desta base |
| **P1 / P2 / P3** | severidade da dívida: P1 = pode causar ato inválido, vazamento de dado pessoal ou falha de segurança; P2 = defeito ou risco operacional relevante; P3 = higiene, manutenção, documentação |
| **P / M / G** | esforço **estimado** (não medido): P = dias; M = 1 a 3 semanas; G = mais de 3 semanas |
| *(estimativa)* | número ou afirmação que não foi medida |

---

## Sumário

1. O repositório real é **muito maior e mais maduro** do que o descrito no roteiro: 15 Edge Functions (não 3), agente do município, integração e-Cidade e SEI, 102 tabelas com RLS em todas, 1.242 verificações SQL (não 40), 13 suítes de tela com 191 verificações.
2. O **isolamento entre municípios já existe e é testado**: `tenant_id` em 86 tabelas (80 de texto, ligadas a `dfp_tenants`), resolvido no banco por `app.tenant_atual()` a partir do login (`auth.uid()` → `dfp_servidores`), com políticas permissivas por município e restritivas por módulo contratado e por sandbox.
3. O **app continua num arquivo único** (`app/index.html`, 16.883 linhas, ~1,2 MB), com todo o JavaScript dentro de uma única função (IIFE) e ~370 declarações de topo compartilhando estado. Já há **dois módulos extraídos** com padrões reaproveitáveis: `integracoes.js` (contexto injetado) e `importador.js` (função pura UMD, testada em Node).
4. O app **ainda depende de CDN externa** em dois pontos: planilhas (SheetJS em `cdn.sheetjs.com`) e OCR (Tesseract: worker e núcleo em `cdn.jsdelivr.net`, idioma em `tessdata.projectnaptha.com`). A CSP está em **Report-Only e sem destino de relatório**: nenhuma violação é coletada.
5. Os **riscos abertos mais altos** vêm do parecer técnico de 02/12 (22 de 23 itens ainda abertos ou parciais): sem segundo fator no login, validador público sem ressalvas, meio eletrônico de ciência ligado em Niterói sem base legal confirmada, trilha de auditoria com teto, sem consulta de revogação.
6. As **auditorias de qualidade** (seção 6.6) acharam **10 defeitos críticos**:
   - perda ou vazamento de dado no aparelho: ficha de um usuário gravada no município de outro, ficha que some na primeira gravação, fotos perdidas;
   - app inutilizável com sinal fraco;
   - ato inválido que recebe número oficial.

   O isolamento no servidor está sólido: nenhum vazamento em 191 RPCs sondadas. Recomendação: uma **correção urgente antes da Fase 1**.
7. Várias entregas das Fases 2 a 5 **já existem em parte**. A Fase 2, como escrita (`dfp_municipios` + `municipio_id` em todas as tabelas), **conflita** com o isolamento que funciona. A recomendação é consolidar sobre `dfp_tenants`/`tenant_id`, sem reescrever (seção 7.8).

---

## 1. Visão geral e números

### 1.1 Tamanho do código (arquivos versionados no git)

Total: **395 arquivos**, **116.147 linhas** (inclui bibliotecas de terceiros, migrações do e-Cidade usadas em teste e o WSDL de referência do SEI).

| Área | Arquivos | Linhas | Observação |
|---|---:|---:|---|
| `app/index.html` | 1 | 16.883 | HTML 97–2980; JavaScript 2981–16882 (uma IIFE) |
| `app/integracoes.js` | 1 | 1.501 | telas do e-Cidade/SEI, sob demanda (154 KB) |
| `app/importador.js` | 1 | 674 | extrator puro da importação 1 clique (53 KB) |
| `app/sw.js` | 1 | 102 | service worker |
| `app/vendor/` | 23 | 3.725 | bibliotecas de terceiros (minificadas), CSS compilado, SRI |
| `app/data/`, `app/municipios/`, `novidades.json`, manifest | 5 | 1.325 | FAQ, base jurídica de Niterói (638 KB), brasão |
| `supabase/migrations/` | 24 | 23.086 | esquema completo, idempotente |
| `supabase/municipios/`, `seed.sql`, `nuvem/`, `sql/`, `legado/` | 15 | 919 | dados públicos do município, agendamentos, migração da v1 |
| `supabase/functions/` | 48 | 9.013 | 15 funções (2.491 linhas) + `_shared` (6.522 linhas) |
| `supabase/tests/` | 22 | 9.924 | esboço do Supabase + 20 arquivos de teste + executor |
| `agente/src/` · `agente/sql/` · `agente/testes/` | 12 · 3 · 43 | 3.914 · 3.124 · 10.822 | agente on-prem (Deno), pacote SQL do e-Cidade, bateria |
| `tests/` (e2e, Deno, Node, integração, nuvem) | 64 | 14.812 | ver 1.4 |
| `contratos/integracao/v2/` | 55 | 2.862 | 10 esquemas JSON + 43 exemplos |
| `ferramentas/sei-simulador/` | 6 | 4.148 | simulador SOAP fiel ao WSDL |
| `deploy/` · `scripts/` · `docs/` | 12 · 12 · 25 | 553 · 689 · 6.184 | kit de servidor próprio, automações, guias |

### 1.2 Banco (montado do zero nesta fase)

| Item | Quantidade |
|---|---:|
| Migrações | 24 (`20261128000100` a `20261214000100`) |
| Tabelas em `public` | 102 — **RLS ligada em todas**; trava do sandbox em todas |
| Políticas RLS | 223 (217 em `public`, 6 em `storage.objects`); 104 permissivas, 119 restritivas |
| Funções | 616 (238 em `public`, 378 em `app`); **526 SECURITY DEFINER, todas com `search_path=""`** |
| RPCs (`public`) executáveis por `authenticated` | 194; por `anon`: **2** (`dfp_portal_consultar`, `dfp_portal_enviar`); só `service_role`: 44 |
| RPCs chamadas pelo app | 126 (84 no `index.html`, 46 no `integracoes.js`) |
| Gatilhos | 184 (102 são a trava do sandbox) |
| Buckets | 3, todos privados (`dfp-documentos`, `dfp-evidencias`, `dfp-leis`) |

Detalhes na seção 3 e no anexo.

### 1.3 Servidor

- **15 Edge Functions** (Deno) em `supabase/functions/`, com 6.522 linhas de bibliotecas compartilhadas (`_shared`: assinatura PDF/CMS, e-mail seguro, IA, integração v2, cliente SOAP do SEI).
- **Agente do município** (`agente/`, Deno, binário único): pull HTTPS de saída, diário local, execução no e-Cidade (PostgreSQL) e no SEI (SOAP).
- **Contrato de integração v2** (`contratos/integracao/v2/`): 10 esquemas JSON de lista fechada, 43 exemplos fictícios, HMAC por conector.
- **Kit de servidor próprio** (`deploy/`): Supabase auto-hospedado oficial + complemento do DFP (Compose), app em nginx, Caddy opcional, backup, agendamentos.

### 1.4 Testes — linha de base

Linha de base registrada em `docs/fases/FASE_0.md` (03/12/2026, commit `bf00e57`). Nesta fase, a suíte SQL foi **rodada de novo do zero** (`DFP_TEST_DB=dfp_f0_diag`): **1.242 verificações, 0 falhas**, igual à linha de base.

| Suíte | Comando | Resultado (linha de base) |
|---|---|---|
| Banco (segurança, RLS, regras), arquivos 01–20, 3 cenários de instalação | `DFP_TEST_DB=<banco> bash supabase/tests/rodar_testes.sh` | **1.242 verificações, 0 falhas** |
| Edge Functions e bibliotecas (Deno) | `deno test --allow-env --allow-read --allow-net --allow-run=pdftotext,openssl --allow-write tests/` | **176 aprovados**, 0 falhas, 2 ignorados (assinatura 57, e-mail 4, férias 3, leis 3, integração 46, SEI 63) |
| Importador (Node) | `node --test tests/importador/` | **40/40** |
| Agente | `cd agente && deno task testar` | **45 aprovados**, 2 ignorados |
| Novidades da versão | `node scripts/conferir-novidades.mjs` | ok (2.14.0) |
| Ponta a ponta no navegador (Python + Playwright) | `python3 tests/e2e/run_*.py` (13 suítes) | **191 verificações, 0 erros de JavaScript**; inclui `run_sw` (PWA offline) |
| Integração completa (DFP + Edge + agente + cópia do e-Cidade + simulador do SEI) | `bash tests/integracao/rodar.sh` | **8 testes / 51 etapas** |

Fora da linha de base (rodam à parte): `tests/integracao_edge/rodar.sh` (Edge com banco real, 47), `tests/sei/rodar_integracao_banco.sh` (SEI DIRETO ponta a ponta), `agente/testes/ecidade/rodar.sh` (pacote do e-Cidade: 367 + 367 em duas variantes do dump) e `tests/nuvem/checklist_*.py` (contra a demonstração na nuvem).

**Observações sobre os testes**
- Os testes de tela usam um **cliente Supabase simulado** (`tests/e2e/fake-supabase.js`) ligado a uma ponte Python (`tests/e2e/bridge.py`) que executa cada chamada no Postgres local com o papel e o usuário reais. Portanto, RLS, funções e gatilhos são os de verdade; supabase-js, GoTrue, Storage e Edge Functions reais **não** são exercitados nessas suítes.
- As suítes usam **portas fixas** (8765, 8766, 8767, 7777) e o Postgres em `/tmp:5433`: duas execuções simultâneas na mesma máquina colidem.
- `run_novidades` tem **intermitência conhecida** (1 falha em 5 execuções; causa raiz não encontrada, `RETAGUARDA-2.14 §7.11`).
- Não há testes unitários das regras de negócio **do cliente** (vigência de valores, numeração do talão, reincidência no aparelho). Essas regras são testadas no banco, mas o app tem cópias próprias (ex.: `NormaVersionEngine`, `app/index.html:14956`).

### 1.5 O roteiro descreve uma versão antiga

| Roteiro diz | Repositório hoje |
|---|---|
| 3 Edge Functions | 15 Edge Functions + agente do município |
| `supabase/seed/` com carga CONFIDENCIAL | carga confidencial **fora** do repositório; `.gitignore` bloqueia `*.CONFIDENCIAL.*` |
| 40 testes de segurança | 1.242 verificações SQL em 20 arquivos |
| 17 e2e + 1 offline | 13 suítes e2e (191 verificações), mais Deno, Node, agente e integração completa |
| Pilha com "Gemini 2.5 Flash (API paga)" | provedor de IA configurável: Anthropic (padrão no kit), Gemini ou simulado |
| `index.html` único | `index.html` + 2 módulos sob demanda com versão na URL e SRI |

---

## 2. Front-end

### 2.1 Arquivos do app

| Arquivo | Tamanho | Papel |
|---|---:|---|
| `app/index.html` | 1.245.910 B | todo o app: HTML (telas e modais) + JavaScript numa IIFE |
| `app/integracoes.js` | 154.194 B | e-Cidade/SEI: Administração › Integrações, painel, contencioso v3, situação do auto. Baixado só pela chefia/admin que vai agir |
| `app/importador.js` | 52.590 B | extrator puro de texto do SEI/Colab/e-CIGA/MP/Defensoria (LGPD), no app shell |
| `app/sw.js` | 5.875 B | service worker (seção 2.7) |
| `app/config.js` / `config.exemplo.js` | 1,7 KB | configuração por publicação (seção 2.8) |
| `app/_headers` | 2,2 KB | cabeçalhos de segurança no formato Cloudflare Pages (seção 2.9) |
| `app/manifest.webmanifest` | 883 B | PWA, `share_target` POST `./compartilhar` |
| `app/novidades.json` | 9,5 KB | destaques por versão, papel e módulo |
| `app/data/faq.json` | 45 KB | FAQ (fonte única com o manual) |
| `app/municipios/niteroi-rj/` | 687 KB | `base-juridica.json` (638 KB) e brasão |
| `app/estilos/` | — | entrada e configuração do Tailwind 3.4.17 (compilado para `vendor/tailwind.css` por `scripts/compilar-css.sh`) |

### 2.2 Estrutura do `index.html`

| Linhas | Conteúdo |
|---|---|
| 1–96 | `<head>`: CSS (`vendor/tailwind.css`, `leaflet.css`), `config.js`, **script inline** de preconnect (21–23), Leaflet, Lucide, supabase-js, jsPDF e QRCode (24–28), `<style>` (30–95) |
| 97–2980 | HTML de todas as telas e modais (tabela 2.3) |
| 2981–16882 | **um único `<script>` inline**, com tudo dentro de `(function () { 'use strict'; … })()` a partir da linha 2982 |

### 2.3 Telas (HTML)

| Linha | Tela / bloco | Quem vê |
|---|---|---|
| 101–200 | `loginScreen`: senha, código por e-mail (OTP), primeiro acesso / troca de senha | todos |
| 201–321 | faixa do sandbox, cabeçalho (brasão, município, pílulas de ambiente e sincronização), notificações, menu do usuário, navegação `mainNav`, faixa offline, avisos | todos |
| 325 | `view-distribuicao` — Distribuição (demandas, importação, XLSX) | chefia/admin |
| 610 | `view-ferias` — Férias e CI | módulo `escalas_ferias` |
| 673 | `view-documentos` — Documentos fiscais (pendências, consulta, estatísticas, mapa de calor) | todos |
| 784 | `view-pos-campo` — Pós-Campo (vistoria remota, ciência/edital, custódia, contencioso, integrações) | chefia |
| 904 | `view-minhas-demandas` | fiscal |
| 972–1476 | `view-ficha` — Ficha de vistoria, seções `sec-origem` 1078, `sec-local` 1104, `sec-licenca` 1173, `sec-irreg` 1231, `sec-anexos` 1257, `sec-medidas` 1292, `sec-despacho` 1391, `sec-finalizar` 1454 | fiscal |
| 1477 | `view-repositorio` — Repositório & Validação | chefia |
| 1541 | `view-contribuintes` | módulo `dossie_reincidencia` |
| 1618 | `view-estatisticas` | módulo `painel_gestor` |
| 1718–2187 | `view-equipe` — **Administração**, assuntos `equipe`, `municipio`, `leis`, `seguranca`, `integracoes`, `plataforma` (botões 1727–1732) | admin; `plataforma` só admin da plataforma |
| 2188 | `view-legislacao` — Legislação e multas | todos |
| 2345–2980 | modais: fila de sincronização 2345, validador 2381, confirmação de recebimento 2424, detalhe do documento 2436, novidades 2447, PDF 2471, **emitir documento 2488–2931**, detalhe 2932, ajuda 2949 | conforme a tela |

As abas são montadas por papel e módulo em `renderHeaderAndNav` (`app/index.html:5171`): administrador (5204–5212), diretor/coordenador (5213–5220), fiscal (5221–5226), filtro por módulo `MODULO_DA_ABA` (5229) e abas condicionais Férias, Documentos e Pós-Campo (5230–5232).
Há ainda três **páginas públicas servidas pelo mesmo `index.html`**, roteadas em `bootstrap` (`app/index.html:16819`): `?portal=` (portal do contribuinte), `?confirmar=` (confirmação de recebimento) e `?validar=` (validador do documento).

### 2.4 Mapa dos módulos internos do JavaScript

A coluna "Fase 1" sugere a pasta de destino na modularização (`app/src/…`, ordem do roteiro). Faixas aproximadas: vão até a declaração seguinte.

| Linhas | Módulo / bloco | Responsabilidade | Fase 1 |
|---|---|---|---|
| 2985–3046 | constantes, `VERSAO_APP` (2988), `DFP_CONFIG` (3029), mapa, usuários-padrão | configuração | `config/` |
| 3047–3119 | `LIBS`, `loadLib`, `garantirGraficos`, `loadPdfJs` | bibliotecas e módulos sob demanda; SRI por `DFP_CONFIG.sri`; recusa módulo de outra versão (3059–3060) | `infra/` |
| 3120–3156 | validação de CPF/CNPJ (inclui CNPJ alfanumérico) → `window.DFP_VALIDADORES` | regra pura | `infra/` (1º alvo de Vitest) |
| 3157–3204 | `getDefaultState`, `sbClient`, `initSupabaseClient`, `cloudReady`, `modoSandbox` | cliente Supabase e modo | `infra/` |
| 3205–3270 | `Direitos` | módulos contratados (`get_my_entitlements`, fail-closed, cache offline) | `auth/` |
| 3271–3314 | `ConfigTela` | preferências de tela do município | `config/` |
| 3315–3382 | `Sandbox` | usuário de testes simulado só no aparelho | `auth/` |
| 3383–3438 | `ProdutividadeAuto` | produtividade do fiscal (`dfp_produtividade`) | `gerencial/` |
| 3439–3561 | `PreferenciasMunicipio` | Administração › Município | `gerencial/` |
| 3562–3842 | `PainelFiscal` | Demandas por fiscal (painel do gestor) | `gerencial/` |
| 3843–3854 | `erroDfp`, `$id`, `dataBR` | utilitários | `ui/` |
| 3855–3899 | `Dossie` | dossiê do alvo e reincidência | `fiscalizacao/` |
| 3900–4256 | `PosCampo` | vistoria remota, ciência/edital, custódia, contencioso, integrações | `documentos/` |
| 4257–4311 | `PortalPublico` | página pública do contribuinte (`?portal=`) | página separada (parecer, item 21) |
| 4312–4362 | `Rotas` | "perto de mim" e rota do dia (vizinho mais próximo, 4334) | `fiscalizacao/` |
| 4363–4456 | `Campanhas`, `Departamento`, `MultiFisc` | campanhas, departamento do fiscal, multi-fiscalizações | `fiscalizacao/` |
| 4457–4627 | `Ferias` | férias e CI de dupla assinatura | `gerencial/` |
| 4628–4660 | `Notificacoes` | sino de avisos | `ui/` |
| 4661–4688 | `MODULO_DA_ACAO_IA`, `MODULO_DA_ABA`, `friendlyDbError`, `upsertChains` | regras de módulo e erros | `infra/` |
| 4689–4808 | `SharePointAdapter` (nome legado da v1) | camada de dados das demandas; carrega **até 5.000** (4694–4695) | `infra/` (renomear) |
| 4809–4906 | `EvidenceStore` | fotos/documentos no IndexedDB + envio ao bucket com SHA-256 | `infra/` |
| 4907–5170 | `state`, `currentEditingId`, `tempFotos`, mapas, `loadState`/`saveState` (localStorage), `showToast`, `escapeHtml`, datas, badges | **estado global** e utilitários | `infra/` + `ui/` |
| 5171–5375 | `renderHeaderAndNav`, `switchTab`, `loginAsUser` | cabeçalho e navegação | `ui/` |
| 5376–5582 | `renderDistribuicao`, `renderMinhasDemandas` | listas de demandas | `fiscalizacao/` |
| 5583–6053 | ficha: abrir, mapa, compressão de fotos, anexos, `collectFichaIntoDemanda` | ficha de vistoria | `fiscalizacao/` |
| 6054–6557 | mapa estático, `buildUnifiedDispatchPdf` (jsPDF) | PDF da ficha/despacho | `documentos/` |
| 6558–6723 | `PdfViewer` | PDF.js em canvas | `ui/` |
| 6724–6791 | despacho e WhatsApp | compartilhamento | `documentos/` |
| 6792–6973 | `renderRepositorio`, `openRepoModal` | validação de fichas pela chefia | `gerencial/` |
| 6974–7119 | `renderEstatisticas` | estatísticas (Chart.js) | `gerencial/` |
| 7120–7298 | `renderEquipe` | Administração › Equipe | `gerencial/` |
| 7299–7518 | contribuintes | agrupamento e modal | `fiscalizacao/` |
| 7519–7742 | XLSX/CSV, cópia | importação/exportação (SheetJS de CDN) | `infra/` |
| 7743–8063 | login (senha e OTP), primeiro acesso, perfil offline (**PBKDF2 SHA-256, 210 mil iterações**, 7813–7819), sessão, `logout` com limpeza LGPD (8037) | autenticação | `auth/` |
| 8064–8141 | FAQ, suporte, `resolverLogin` | ajuda | `ui/` |
| 8142–8199 | `syncDemandasFromCloud`, `SyncAutomatico` (abrir, voltar, reconectar, 2 min) | sincronização | `infra/` |
| 8200–8318 | Nova demanda (cartão da chefia) | cadastro | `fiscalizacao/` |
| 8319–8511 | legendas automáticas e texto do despacho | redação | `documentos/` |
| 8512–8808 | texto do PDF, OCR (Tesseract, 8552–8562), `callGeminiEdge` → `ler-documento` (8719), `applyAiDocResult` | leitura de documentos e IA | `juridico/` |
| 8809–9009 | entrada de documentos e fotos | anexos | `fiscalizacao/` |
| 9010–9383 | `Importacao` | nova demanda em 1 clique (usa `importador.js`) | `fiscalizacao/` (ou dentro do `importador.js`) |
| 9384–9442 | rotas por `#`, layout e fonte | navegação | `ui/` |
| 9443–9724 | `MenuUsuario`, `Novidades` | menu e novidades | `ui/` |
| 9725–9775 | **fila offline v1** (ids no localStorage, `OFFLINE_Q_KEY`) | fila | `infra/` (duplicada com 15001) |
| 9776–10438 | irregularidades, ditado por voz (Web Speech, 9815), assinatura em canvas legada (9893), autosave, reincidência (9950), retorno (10024), áudio (10199) | ficha | `fiscalizacao/` |
| 10439–11289 | base jurídica (`loadBaseJuridica` 10455), valores por vigência (10504–10545), busca local, IA de consulta, tela Legislação, lista da Central | jurídico | `juridico/` |
| 11290–11405 | estado da emissão, enquadramento local e por IA (11324) | enquadramento | `juridico/` |
| 11406–11911 | `EmissaoUmToque`, `HipoteseAuto`, regras de exigência, `SugestaoIntimacao`, `AvisoMesmoAlvo`, `openEmitirDocModal` | emissão | `documentos/` |
| 11912–12034 | `TalaoDigital` (faixas offline), `DocumentoEmissor` (código verificador, upload, registro atômico) | numeração e emissão | `documentos/` |
| 12035–12088 | `IaEnquadramento` (confirmação humana obrigatória), reincidência remota | IA | `juridico/` |
| 12089–12397 | recibo de ciência, `buildTalaoPdfBlob` (12169) | PDF do ato | `documentos/` |
| 12398–13048 | `CienciaRegra` (nível mínimo, congelado no ato), `EntregaDoc` (pessoal, AR, edital, e-mail, WhatsApp) | entrega e ciência | `documentos/` |
| 13049–13217 | `DocsLocais` | documentos no aparelho, cifrados (AES-GCM), por município e usuário | `infra/` |
| 13218–14072 | `DocsFiscais` | aba Documentos fiscais, estatísticas, **mapa de calor** (13890) | `documentos/` + `gerencial/` |
| 14073–14124 | `SeiCaps`, `Integra` | ponte com `integracoes.js` | `integracoes/` |
| 14125–14438 | eventos do modal de emissão, domicílio declarado (14397), `sujeitoDoAuto` (14413) | emissão | `documentos/` |
| 14439–14642 | `PdfAssinaturaLocal`, `processarPdfAssinado` (14523), `conferirAssinaturaServidor` (14628) | PDF assinado | `documentos/` |
| 14643–14798 | validador público (`verifyDocumentOnline` 14692) | validação | página separada |
| 14799–14955 | `TenantCore` | configuração do município (cache local, identidade na tela) | `config/` |
| 14956–15000 | `NormaVersionEngine` | vigência na data do fato | `juridico/` (Vitest) |
| 15001–15341 | `OfflineCryptoSyncEngine` (AES-GCM 256, chave não exportável, IndexedDB) + formulários do município e pílula de sincronização | fila cifrada | `infra/` |
| 15342–15550 | `AuditTrailEngine`, `DocumentIntegrityEngine` | trilha local, geolocalização, SHA-256 | `infra/` |
| 15551–15654 | `AdminGrupos`, `MonitorLeis` | assuntos da Administração, monitor de leis | `gerencial/` |
| 15655–15877 | `Plataforma` | municípios, planos, módulos | `gerencial/` (admin da plataforma) |
| 15878–16125 | `CentralLeis` | Central de Legislação (PDF + IA, revisão em 1 toque) | `juridico/` |
| 16126–16436 | `SituacaoEnvio`, `ConfirmacaoRecebimento` (`?confirmar=`) | e-mail oficial e página pública de ciência | `documentos/` + página separada |
| 16437–16541 | `LgpdComplianceEngine` (máscara sempre ligada), `ComunicacaoOficialEngine` | LGPD e comunicação | `ui/` |
| 16542–16792 | `EnvironmentGuard`, `IntegrationsConnectorEngine` (conectores genéricos), `StandardizedExportEngine`, `validateLegalDocumentBeforeEmission` | ambiente, conectores, exportação, checagem antes de emitir | `infra/`, `juridico/` |
| 16793–16880 | `registerServiceWorker`, `bootstrap` | inicialização e rotas públicas | `infra/` |

### 2.5 Estado global e acoplamentos que importam para a Fase 1

Contagens no `index.html` (grep):

| Indicador | Ocorrências | Por que importa no *strangler* |
|---|---:|---|
| `document.getElementById` | 914 | módulos amarrados a IDs do HTML; os testes de tela também (~460 seletores) |
| `escapeHtml(` / `innerHTML` | 455 / 207 | telas montadas por texto; a regra de escapar precisa sobreviver à extração |
| `sbClient` | 199 | cliente global, sem camada de dados única |
| `catch (e) {}` (vazio) | 178 | erros engolidos: uma extração que quebre algo pode passar despercebida |
| `state.` / `saveState(` | 95 / 24 | estado global mutável, gravado inteiro no localStorage |
| `getCurrentUser(` | 74 | papel do usuário lido de todo lado |
| `Direitos.` / `TenantCore.` | 62 / 61 | módulos e configuração do município consultados diretamente |
| `localStorage` | 58 | estado, perfil offline, preferências, fila v1, caches |

Pontos de atenção:
1. **Uma única IIFE** com ~370 declarações de topo: os módulos se enxergam por escopo léxico, sem contrato. Extrair exige um **contexto explícito**, como o `integracoes.js` já faz (`DFP_Integracoes.iniciar(ctx)`, `app/integracoes.js:4`).
2. **Ordem de inicialização frágil:** `loadState()` roda antes de constantes do próprio módulo (comentário em `app/index.html:4930`).
3. **Duas filas offline:** a v1 (ids no localStorage, `app/index.html:9725`) e a cifrada (IndexedDB, `app/index.html:15001`), mais `EvidenceStore` e `DocsLocais`. O `logout` consulta as duas (`app/index.html:8038-8039`).
4. **Dados de demandas em claro no localStorage** (`state` com razão social, endereço e relatório, `app/index.html:4959-4970`), enquanto a fila e os documentos locais são cifrados. A limpeza acontece no `logout` (`app/index.html:8053-8058`).
5. **Os testes de tela dependem da estrutura atual:** trocam `vendor/supabase.js` pelo cliente simulado **pela URL** (`tests/e2e/run_e2e.py:138`), trocam o Lucide por um esboço (`:118`) e leem `window.jspdf`, `window.qrcode`, `window.L`, `window.DFP_CONFIG` e `window.DFP_VALIDADORES`. Um build que junte o supabase-js num pacote com hash quebra todas as suítes. É preciso manter esses arquivos com URL estável ou criar um ponto de injeção.
6. **Service worker com lista fixa de arquivos** (`app/sw.js:14-24`): com nomes gerados pelo build, a lista precisa ser gerada também.
7. **Script inline** (`app/index.html:21-23` e 2981–16882): sem tirá-los do HTML não há CSP sem `'unsafe-inline'`. Não há `onclick=` no HTML e só 7 atributos `style=`.
8. **Sem tratador global de erro** (`window.onerror`/`unhandledrejection` não existem): não há como medir regressão em campo.

### 2.6 Módulos já separados (modelos para a Fase 1)

| Módulo | Padrão | Carregamento | Testes |
|---|---|---|---|
| `app/importador.js` | **função pura UMD** (`ImportadorDemanda`, sem DOM, rede nem armazenamento; `module.exports` e `self`) | app shell do SW (funciona sem sinal) | `node --test tests/importador/` (40) + `run_importacao` |
| `app/integracoes.js` | **contexto injetado** (`iniciar(ctx)` com `sb`, `escapeHtml`, `toast`, `papel`, `tem`…) e API pública `window.DFP_Integracoes` | `loadLib('integracoes')`, só para quem vai agir; opcional no SW | `run_integracoes` |

Os dois levam a versão na URL (`?v=2.14.0`, `app/index.html:3051-3052`), conferem `versao === VERSAO_APP` ao carregar e recebem SRI no `config.js` publicado (`scripts/preparar-publicacao.sh:43-61`).

### 2.7 Service worker (`app/sw.js`)

- **Versão:** `dfp-campo-v2.14.0` (`app/sw.js:10`); caches `…-shell` e `…-runtime`. `scripts/nova-versao.sh` atualiza a versão junto com `config.js`, `index.html` e o kit.
- **Instalação** (`:28-34`): baixa o app shell com `cache: 'reload'` (`index.html`, `config.js`, manifest, FAQ, ícones, `novidades.json`, `importador.js?v=`, Tailwind, Leaflet, Lucide, jsPDF, QRCode, supabase-js). Os opcionais (PDF.js, Chart.js, mapa de calor, `integracoes.js?v=`) não impedem a instalação. Depois, `skipWaiting`.
- **Ativação** (`:36-43`): apaga caches de outras versões (inclusive o compartilhado não lido) e `clients.claim`.
- **Busca:** nunca guarda Supabase (`ehSupabase`, `:44-48`); navegação **rede primeiro**, com o `index.html` do cache como reserva (`:76-85`); mesma origem e CDNs (`cdn.sheetjs.com`, `cdn.jsdelivr.net`, `tessdata.projectnaptha.com`, `:26`) em **stale-while-revalidate** (`:87-103`).
- **Compartilhar** (Web Share Target, `:50-63`): POST `./compartilhar` vai para um cache efêmero; POST de outro site é recusado pelo `referrer`.
- **Base jurídica do município** entra no cache no 1º uso.

### 2.8 Configuração (`app/config*.js`)

`window.DFP_CONFIG` com `supabaseUrl`, `supabaseAnonKey` (chave pública), `ambiente` (`producao` | `homologacao` | `demonstracao`), `tenantPadrao`, `dominioEmail`, `validacaoBaseUrl`, `baseJuridicaUrl`, `municipio` (identidade antes do login), `suporteChatUrl`, `iaAudio`, `versao`, `libs` (troca de URL das bibliotecas) e `sri`.
- O `app/config.js` versionado aponta para o **protótipo local** (Supabase CLI) e usa a chave anon padrão do CLI, que é pública.
- O de cada publicação é **gerado** por `scripts/preparar-publicacao.sh` (Cloudflare Pages) ou `deploy/app/gerar-config.sh` (servidor próprio).
- O município é escolhido **por publicação** (`tenantPadrao`). O município efetivo vem do login (seção 3.9). Não há identificação pelo domínio.

### 2.9 Cabeçalhos e CSP (`app/_headers`; igual em `deploy/app/nginx.conf`)

- **Presentes:** HSTS com preload, `nosniff`, `X-Frame-Options: DENY`, `Referrer-Policy`, `Permissions-Policy` (câmera, microfone e localização só da própria origem) e COOP. `no-cache` em `sw.js`, `config.js` e `index.html`. `Link: preconnect` para a API.
- **CSP só em `Content-Security-Policy-Report-Only`** (`app/_headers:13`):
  - `script-src` com `'unsafe-inline'`, `'wasm-unsafe-eval'`, `cdn.sheetjs.com`, `cdn.jsdelivr.net` e `blob:`;
  - `connect-src` com BrasilAPI, ArcGIS e as CDNs;
  - `frame-src` Google Maps; `object-src 'none'`, `base-uri`, `form-action` e `frame-ancestors` presentes.
- **Falta destino de relatório** (`report-uri`/`report-to`): o conselho do próprio arquivo, "após 1–2 semanas sem violações, troque", **não tem como ser cumprido**, porque nenhuma violação chega a lugar nenhum.

### 2.10 Bibliotecas (`app/vendor/`)

`app/vendor/SHA384SUMS` confere com todos os arquivos (verificado nesta fase com `openssl dgst -sha384`). Os `<script>` do vendor **não** levam o atributo `integrity` (são da mesma origem); o SRI efetivo só vale para os dois módulos do app (pelo `config.js` publicado). Versões de `scripts/vendorizar-libs.sh:8-9`:

| Biblioteca | Versão | Tamanho | Uso / carregamento |
|---|---|---:|---|
| supabase-js (`supabase.js` + `591.supabase.js`) | 2.47.10 | 112 KB | cliente; app shell |
| Leaflet (+ `leaflet.css`, `images/`) | 1.9.4 | 148 KB | mapas; app shell |
| leaflet-heat | — | 5 KB | mapa de calor; opcional |
| Chart.js | 4.4.1 | 205 KB | gráficos; sob demanda (chefia) |
| Lucide (`lucide-dfp.js` gerado; `lucide.min.js` é só a fonte) | 0.460.0 | 24 KB (356 KB a fonte) | ícones; app shell. `lucide.min.js` sai do pacote publicado (`scripts/preparar-publicacao.sh:39`) |
| jsPDF | **2.5.1** | 364 KB | PDF; app shell. Atualizar pede comparação visual dos PDFs (parecer, item 17) |
| pdf-lib | 1.17.1 | 525 KB | PDF assinado/edição; sob demanda |
| PDF.js (`pdfjs/`) | 4.10.38 | 1,8 MB | visualizar e ler PDF; opcional |
| qrcode-generator | 1.4.4 | 57 KB | QR do validador; app shell |
| tesseract.js (`tesseract.min.js`) | 5.1.1 | 67 KB | OCR; sob demanda. **`worker.min.js` vendorizado não é usado:** a chamada `Tesseract.recognize(c, 'por')` (`app/index.html:8561`) usa os padrões da biblioteca, que buscam worker e núcleo no jsDelivr e o idioma no projectnaptha |
| Tailwind (CSS compilado) | 3.4.17 | 52 KB | app shell |
| **SheetJS** | 0.20.3 | — | **de `cdn.sheetjs.com`** (`app/index.html:3054`), sem SRI por padrão |

### 2.11 Dados (`app/data`, `app/municipios`)

- `app/data/faq.json`: FAQ usada na ajuda e no manual (`scripts/gerar-manual.py`).
- `app/municipios/<id>/base-juridica.json`: pacote jurídico do município (Niterói: 5 normas, 1.034 dispositivos). É **a fonte** importada para o banco por `scripts/importar-base-juridica.py` (`tenant_leis`/`tenant_lei_dispositivos`): o sentido é o **inverso** do que o roteiro pede na Fase 2.2.
- `app/municipios/<id>/brasao.png`.

---

## 3. Banco

### 3.1 Como foi levantado

```bash
export PGHOST=/tmp PGPORT=5433 PGUSER=postgres PGTZ=America/Sao_Paulo
DFP_TEST_DB=dfp_f0_diag bash supabase/tests/rodar_testes.sh        # 1.242 verificações, 0 falhas
DFP_DIAG_DB=dfp_f0_diag_catalogo bash scripts/diagnostico/catalogo-banco.sh   # gera docs/diagnostico/BANCO-CATALOGO.md
```

O script monta um banco do zero (esboço do Supabase de teste + 24 migrações + município de Niterói + base jurídica), lê o catálogo e apaga o banco. Limites:
- `auth` e `storage` são o esboço de teste, não o Supabase real;
- `pg_cron`, `pg_net` e Vault não existem no Postgres local.

### 3.2 Tabelas por área

| Área | Tabelas | Exemplos |
|---|---:|---|
| Plataforma e multi-município | 11 | `dfp_tenants`, `tenants`, `tenant_users`, `plans`, `features`, `plan_features`, `tenant_feature_overrides`, `platform_admins`, `fiscalizacao_tipos`, `tenant_fiscalizacoes` |
| Base jurídica | 5 | `tenant_leis`, `tenant_lei_dispositivos`, `dfp_tabela_valores` (vigência), `dfp_legislacao` (legado), `dfp_leis_monitoradas` |
| Equipe, férias e escalas | 11 | `dfp_servidores`, `dfp_coordenacoes`, `dfp_ferias*`, `dfp_escala*` (2.15), `dfp_disponibilidade*` |
| Campo | 4 | `dfp_demandas`, `dfp_alvos`, `dfp_campanhas`, `dfp_revistorias` |
| Documentos, numeração e validação | 5 | `dfp_documentos`, `dfp_numeracao(_reservas)`, `dfp_validacao_tentativas`, `dfp_verificacoes_assinatura` |
| Entrega e ciência | 13 | `dfp_entregas`, `dfp_entrega_pii`, `dfp_ciencias`, `dfp_ciencia_*`, `dfp_comunicacoes*`, `dfp_recebedor_provas` |
| Auto: valor, sujeito, constituição, cobrança, contencioso | 8 | `dfp_auto_valor`, `dfp_auto_sujeito`, `dfp_auto_constituicao`, `dfp_auto_cobranca`, `dfp_contencioso` |
| Integrações | 20 | `dfp_conectores(_segredos)`, `dfp_eventos_saida/entrada`, `dfp_integracao_*`, `dfp_ecidade_*`, `dfp_sei_*` |
| Produtividade (2.15, sem telas) | 14 | `dfp_prod_*` |
| Apreensão, lacres e custódia | 4 | `dfp_apreensoes`, `dfp_lacres`, `dfp_custodia_eventos` |
| Portal de autorregularização | 3 | `dfp_portal_tokens/envios/arquivos` |
| Auditoria, âncora, IA, notificações | 4 | `dfp_auditoria` (hash encadeado), `dfp_ancoras`, `dfp_ia_uso`, `dfp_notificacoes` |

Mais `app.segredos` (RLS sem política: só funções) e o esboço de `auth`/`storage`. **Nenhuma tabela ou função tem `COMMENT ON`**: a documentação do modelo está nos cabeçalhos das migrações e em `docs/ARQUITETURA.md`.

### 3.3 RLS e políticas — o padrão

- **102 de 102** tabelas de `public` com RLS ligada. Nenhuma com `FORCE RLS`. Isso é coerente: as funções `SECURITY DEFINER` são do dono e precisam passar.
- **21 tabelas com RLS e nenhuma política** ficam inacessíveis à API e são lidas só por funções. Exemplos: tokens, segredos, PII da entrega, nonces, âncoras, `dfp_ia_uso`, `platform_admins`.
- Padrão por tabela de negócio (exemplo `dfp_demandas`, anexo §4):
  - **permissiva** por município e papel: `tenant_id = (select app.tenant_atual()) and (papel/autor…)`;
  - **restritiva** `*_modulo`: `current_tenant_has_feature('<módulo>')`, isto é, o módulo contratado;
  - **restritiva** `*_sandbox`: `not is_sandbox_user()`.
- **Armazenamento:** a 1ª pasta do caminho é o município (`(storage.foldername(name))[1] = app.tenant_atual()`), mais a política restritiva do sandbox. Buckets privados, com limite de tamanho e tipo.
- Funções auxiliares das políticas são `STABLE SECURITY DEFINER` com `search_path=''` e são chamadas como `(select …)`, para o planejador avaliar uma vez.

### 3.4 Privilégios (grants)

- **`anon`: nenhum privilégio em tabela de `public`**. Executa só `dfp_portal_consultar` e `dfp_portal_enviar` (portal público com token).
- **`authenticated`:**
  - `SELECT` (sob RLS) na maioria das tabelas;
  - escrita direta (sob RLS) em 13: catálogo comercial e de fiscalizações (só admin da plataforma pela política), `tenant_users` (S/U), base jurídica (`tenant_leis`, `tenant_lei_dispositivos`, `dfp_legislacao`, `dfp_leis_monitoradas`) e `dfp_demandas`;
  - o resto se escreve **só por RPC**;
  - `dfp_eventos_saida` tem `SELECT` só em colunas (o payload não).
- **Sequências:** 11 de 27 mantêm `USAGE/SELECT/UPDATE` para `anon` e `authenticated`, herdados do privilégio padrão do Supabase. A API não expõe sequências (higiene, P3).
- **Esquema `app`:** `USAGE` para `authenticated` (as políticas chamam `app.*`), mas fora da API (`supabase/config.toml:15`: `schemas = ["public", "graphql_public"]`).

### 3.5 Funções `SECURITY DEFINER`

| Grupo | Quantidade | Quem executa |
|---|---:|---|
| `public` SD | 237 | 193 por `authenticated`; 2 por `anon`; 44 só por `service_role` (`dfp_srv_*`, `dfp_validar_documento`, `dfp_anexar_pdf_assinado`, `dfp_fila_reservar_eventos`) |
| `app` SD | 289 | 33 executáveis por `authenticated` (as usadas nas políticas) |
| Sem `search_path` fixo | **0** | — |

- Todas as RPCs do app **conferem o servidor** (`app.exigir_servidor()`): servidor ativo, contrato com `campo_core` e não sandbox. Conferem também o papel e o módulo **dentro** da função.
- **RPCs para `authenticated` que o app não chama** (65):
  - **50 da 2.15** (`dfp_prod_*`, `dfp_escala_*`, `dfp_admin_prod_*`): banco pronto, telas por fazer;
  - **7 auxiliares das políticas** (`is_sandbox_user`, `get_my_tenant_id`…);
  - **8 operacionais sem tela**: `dfp_cancelar_documento` (2 sobrecargas), `dfp_pii_ler` (leitura motivada de dado pessoal, citada em `docs/CHECKLIST-JURIDICO-LGPD.md:65`), `dfp_relatorio_talao`, `dfp_inutilizar_reserva`, `dfp_inutilizar_faixas_vencidas`, `dfp_valor_vigente`, `dfp_calcular_vencimento` e `dfp_ciencia_declaracoes_vigentes`. Hoje só se usam pelo SQL Editor (`docs/IMPLANTACAO.md:181`). Confirmar se é intencional (dívida D-27).

### 3.6 Gatilhos

184 gatilhos não internos (lista no anexo §7):
- **`zz_trava_sandbox` em 102 tabelas** (BEFORE INSERT/UPDATE/DELETE, por comando, `app.bloquear_sandbox()`);
- trilha com **hash encadeado** e imutável (`dfp_auditoria_encadear`, `dfp_auditoria_imutavel`);
- **gravação única** (`dfp_ancoras_unica` e outras);
- guardas de estado da 2.15 (`dfp_prod_*_guarda`);
- coerência de vínculos e gatilhos do SEI;
- `auth.users` → `app.vincular_usuario_auth`: o 1º acesso só vale para e-mail já cadastrado como servidor, por isso o cadastro do Auth fica aberto (`deploy/instalar.sh:77`).

### 3.7 Trava do sandbox (três camadas)

1. **Gatilho por comando** em todas as tabelas: o usuário de testes não grava nada (`app.bloquear_sandbox`).
2. **Políticas restritivas** `*_sandbox`: o usuário de testes não lê o que não deve.
3. **`app.exigir_servidor()`** recusa sandbox em toda RPC de escrita. No aparelho, `Sandbox` (`app/index.html:3315`) simula as operações.

Instalação: `select app.instalar_trava_sandbox();` ao fim das migrações. Testes: `07_testes_sandbox.sql` e `supabase/nuvem/usuario-sandbox.sql`.

### 3.8 Multi-município: como o município é resolvido

| Camada | Como |
|---|---|
| Identidade operacional | `dfp_tenants` (id **texto**, ex. `niteroi-rj`): nome, UF, sigla do órgão, domínio de e-mail, URL do validador, identidade (brasão, cores, nomes oficiais), canais, camadas de mapa, território, fuso, numeração (prefixos, dígitos, validade do talão), limites (IA e e-mail por hora), demonstração, legado v1 |
| Identidade comercial | `tenants` (id uuid; `slug` → `dfp_tenants.id`): plano, situação (trial/active/suspended/canceled), IBGE, `settings` (cobrança, preferências). Ponte automática: gatilho `app.dfp_tenants_ponte` cria e atualiza `tenants` ao gravar `dfp_tenants` |
| Usuário → município | `dfp_servidores.tenant_id` pelo `auth_user_id`: **`app.tenant_atual()`** = `select tenant_id from dfp_servidores where auth_user_id = auth.uid() and ativo` (STABLE SECURITY DEFINER, `search_path=''`); `tenant_users` (uuid) liga usuário, papel comercial e sandbox |
| Módulos | `features` (14) × `plans` (4) × `tenant_feature_overrides` (personalização com validade e justificativa) → `app.modulo_efetivo()`, `app.tem_modulo()`, `current_tenant_has_feature()`; leitura no app por `get_my_entitlements` (`Direitos`) |
| Dados | `tenant_id` texto em 80 tabelas e uuid em 6 (as do SaaS); 16 tabelas sem `tenant_id` (catálogos e só servidor) |
| Edge Functions | município vem do **servidor da sessão** (`exigirServidor`) ou do **conector** (integrações: "município sempre do conector") |
| Arquivos | 1ª pasta do objeto = município |

**Testes de isolamento:**
- banco: `03_testes_v2_1.sql` (multi-município), `06`, `14`, `17`, `18`, `19` e `20`;
- integração ponta a ponta: isolamento entre municípios em `tests/integracao/resiliencia_test.ts`;
- nuvem: `supabase/nuvem/demo-niteroi-sao-paulo.sql` + `tests/nuvem/checklist_*.py`.

**Lacuna:** não há um teste **genérico e guiado pelo catálogo**, que para toda tabela com `tenant_id` confira que um usuário do município B não lê, não altera e não apaga nada do município A. As invariantes de catálogo (RLS ligada, nada para `anon`, `search_path` fixo) só são conferidas para as funções novas da 2.14/2.15 (`17_testes_integracao_base.sql:193-200`).

### 3.9 Agendamentos (fora das migrações)

Ficam em `pg_cron` + `pg_net` + Vault na nuvem (`supabase/sql/agendar_*.sql`, `supabase/nuvem/agendar-*.sql`) e em cron do servidor no kit próprio (`deploy/agendar-*.sh`):

| Rotina | Frequência |
|---|---|
| `dfp_srv_integracao_rotina` | 15 min |
| `sei-direto` | 5 min |
| `despachar-webhooks` | — |
| `monitorar-leis` | diária |
| alertas de férias | — |
| eletrônico sem confirmação | — |
| âncora diária | — |
| ciência pendente | — |
| anonimização de PII | mensal |

O segredo do agendador fica no Vault (nuvem) ou é passado pela entrada padrão (kit).

---

## 4. Servidor

### 4.1 Edge Functions (15)

`verify_jwt` em `supabase/config.toml:430-476`.

| Função | Linhas | Propósito | Autenticação | RPCs / tabelas | Externos |
|---|---:|---|---|---|---|
| `ler-documento` | 440 | gateway único de **IA** (ler documento, áudio, legenda, despacho, revisão, análise, consulta de lei/multa) e de **e-mail oficial** | JWT (`:430`) + servidor ativo + lista fechada de ações + módulos (`ler-documento/index.ts:18-24, 415-421`) + limite por hora (`:130-139`) | `dfp_srv_email_destino_checar`, `dfp_srv_entrega_email`; `dfp_ia_uso`, `dfp_documentos`, `dfp_comunicacoes*` | Anthropic ou Gemini (`_shared/gemini.ts`, `_shared/anthropic.ts`); Resend (`:336`) |
| `leis-ia` | 317 | Central de Legislação: classifica artigos e **busca normas na web** | JWT (`:475`) + admin do município/plataforma | `dfp_srv_tem_modulo`; `tenant_leis`, `tenant_lei_dispositivos`, `dfp_ia_uso` | Anthropic com `web_search` (`leis-ia/index.ts:187`) |
| `verificar-assinatura` | 134 | confere o PDF assinado (gov.br/ICP) e registra a versão assinada | JWT (`:442`) | `dfp_srv_registrar_assinatura` | — (pkijs/asn1js locais) |
| `confirmar-recebimento` | 351 | página pública de **ciência**: consultar, confirmar eletronicamente, enviar termo assinado | pública; token de 256 bits de uso único + limite por token e IP (`:451`) | `dfp_srv_ciencia_*`, `dfp_srv_token_ciencia_dados` | — |
| `validar-documento` | 74 | validação pública (nº + código) e comprovante de ciência | pública (`:433`); limite por IP | `dfp_validar_documento` (só `service_role`) | — |
| `conferir-qsa` | 61 | confere representante legal no QSA (entrega a PJ) | JWT (`:454`) + `campo_core` | `dfp_srv_recebedor_prova` | BrasilAPI (`DFP_QSA_URL`, `_shared/qsa.ts:14`) |
| `email-eventos` | 43 | avisos de entrega do e-mail | assinatura do provedor (`RESEND_WEBHOOK_SECRET`) | `dfp_comunicacoes(_eventos)` | Resend (entrada) |
| `ferias` | 99 | PDF da CI de férias e alertas D-1 | JWT dentro (`emitir_ci`) ou `x-dfp-cron-secret` (alertas) | `dfp_srv_ferias_*`, `dfp_srv_notificacao_email` | Resend (`ferias/index.ts:23`) |
| `monitorar-leis` | 99 | baixa as fontes oficiais e detecta mudança (SHA-256) | `x-dfp-cron-secret` | `dfp_leis_monitoradas` | sites oficiais cadastrados (só https, sem rede interna) |
| `despachar-webhooks` | 285 | fila PUSH: assina (HMAC) e envia aos conectores | `x-dfp-cron-secret` | `dfp_fila_reservar_eventos`, `dfp_srv_integracao_envelope`, `dfp_srv_conector_pausar`, `dfp_srv_tem_modulo` | URL do conector (proteção SSRF, `_shared/integracao/rede.ts`) |
| `integracao-fila` | 88 | pull e ack do agente | HMAC do conector, nonce, ±300 s; resposta assinada | `dfp_srv_fila_pull`, `dfp_srv_fila_ack` | — |
| `integracao-retorno` | 43 | retornos `ecidade.*`/`sei.*` | HMAC do conector | `dfp_srv_integracao_retorno` | — |
| `integracao-pdf` | 67 | URL assinada (5 min) do PDF para o executor do SEI | HMAC do conector; só SEI e só o envio em andamento | `dfp_srv_integracao_pdf` | — |
| `sei-direto` | 269 | modo DIRETO: a função fala com o SeiWS | `x-dfp-cron-secret` | `dfp_srv_fila_pull/ack`, `dfp_srv_sei_chave` (Vault), `dfp_srv_integracao_retorno/pdf` | SeiWS da instância (SOAP), SSRF conferido |
| `sei-retorno` | 114 | retorno do middleware SEI (PUSH) | HMAC do conector v2; legado com `DFP_SEI_SEGREDO` até `DFP_SEI_LEGADO_ATE` (máx. 30 dias) | `dfp_srv_integracao_retorno`, `dfp_srv_sei_assinatura` | — |

**Dependências das funções:**
- `npm:@supabase/supabase-js@2` (versão maior flutuante);
- `pdf-lib@1.17.1`, `pkijs@4.0.1`, `asn1js@4.1.0`, `qrcode-generator@1.4.4`, `@anthropic-ai/sdk@1.14.0`;
- **sem lockfile**: `deno.json` da raiz tem `"lock": false`.

**Variáveis** (só nomes):
- `SUPABASE_URL`, `SUPABASE_SERVICE_ROLE_KEY`/`SUPABASE_SECRET_KEYS`, `DFP_AMBIENTE`, `DFP_ALLOWED_ORIGINS`, `DFP_CRON_SECRET`, `DFP_IP_CABECALHO`;
- IA: `DFP_IA_PROVEDOR`, `ANTHROPIC_API_KEY`, `ANTHROPIC_MODEL`, `ANTHROPIC_EFFORT`, `GEMINI_API_KEY`, `GEMINI_MODEL`, `LEIS_IA_MAX_BUSCAS`;
- e-mail: `DFP_EMAIL_PROVEDOR`, `RESEND_API_KEY`, `RESEND_WEBHOOK_SECRET`, `DFP_EMAIL_FROM`, `DFP_EMAIL_SANDBOX_PARA`;
- assinatura: `DFP_ASSINATURA_EXIGIR_CADEIA`, `DFP_ASSINATURA_EXIGIR_ORIGINAL`, `DFP_RAIZES_*_PEM`;
- outros: `DFP_QSA_URL`, `DFP_SEI_SEGREDO`, `DFP_SEI_LEGADO_ATE`, `DFP_WEBHOOK_REDE_INTERNA`.

### 4.2 Agente do município (`agente/`)

- **O que é:** Deno 2, compilável em binário único (Linux e Windows, `agente/deno.json` tarefas `compilar*`), com unidade systemd e Dockerfile.
- **Ciclo** (`agente/src/ciclo.ts`):
  1. retornos pendentes;
  2. pull assinado;
  3. confere o contrato v2;
  4. grava no diário (JSONL com soma, fsync);
  5. ack `ENTREGUE` com `tentativa`;
  6. executa um evento por vez;
  7. devolve o retorno.

  Também faz varredura de situação a cada hora e diagnóstico diário.
- **e-Cidade:** só por funções do pacote `dfp_integracao` (`agente/sql/dfp_integracao_ecidade.sql`), instalado pelo DBA. Papel `dfp_agente` só com `EXECUTE` em 9 funções, trava de lançamento real do DBA.
- **SEI:** mesmo executor de `_shared/sei` (SOAP RPC/encoded sem dependências).
- **Segredos:** nunca no arquivo de configuração. Ordem de busca: credencial do systemd, variável de ambiente, arquivo 0600 (`agente/src/segredos.ts:1-9`). Logs sem dado pessoal.
- **Só conexões de saída.** Três travas de simulação: DFP, `dry_run` do agente e DBA.
- **Não gerados neste ambiente:** binário, imagem Docker e unidade systemd real (`RETAGUARDA-2.14 §7.5`).

### 4.3 Contrato de integração v2 (`contratos/integracao/v2/`)

- **Esquemas** (10): envelope de saída, `auto.definitivo`, `auto.cancelamento`, `contribuinte.verificar`, `sei.documento_registrar`, `sei.comandos`, retornos e-Cidade e SEI, transporte (pull/ack/PDF/erro) e tipos comuns.
- **Exemplos:** 43, com dados fictícios.
- **Assinatura:** `HMAC-SHA256(segredo do conector, "<t>.<nonce>.<MÉTODO> <caminho>.<corpo>")`, janela ±300 s, nonce único, resposta assinada.
- **Cópia embutida** em `_shared/integracao/esquemas_gerado.ts`, com conferência `gerar_ts.ts --conferir`.
- **O que não é:** não é OpenAPI, nem API pública de leitura e escrita para terceiros.

### 4.4 Kit de servidor próprio (`deploy/`)

- **`instalar.sh`** (167 linhas, idempotente):
  - baixa o kit oficial do Supabase auto-hospedado (`git clone` de `supabase/supabase`, pasta `docker/`, `deploy/instalar.sh:42-44`; fica em `deploy/supabase/`, ignorado pelo git);
  - aplica o complemento `docker-compose.dfp.yml` (variáveis das funções, app nginx, Caddy opcional);
  - aplica migrações e município; copia as funções.
- `atualizar.sh`, `primeiro-admin.sh`.
- **`backup.sh`:** `pg_dump -Fc` + arquivos + segredos. A restauração é **manual**, descrita em `docs/INSTALACAO-SERVIDOR-PROPRIO.md §6`; não há script que restaure e rode os testes.
- `agendar-webhooks.sh` e `agendar-integracao.sh` (cron; segredo pela entrada padrão).
- `app/Dockerfile`, `app/nginx.conf` e `app/gerar-config.sh`.
- **Situação:** testado no desenvolvimento, segundo `docs/INSTALACAO-SERVIDOR-PROPRIO.md:10`. Instalação **offline** documentada (§8).

---

## 5. Dependências externas e onde os dados são processados

| Serviço | Para quê | O que sai | Onde (estimativa da localização) | Desligável / configurável | Evidência |
|---|---|---|---|---|---|
| **Supabase gerenciado** | banco, Auth, Storage, Edge Functions | tudo | região São Paulo (sa-east-1), segundo `docs/IMPLANTACAO.md` | troca por servidor próprio (`deploy/`) | `docs/IMPLANTACAO.md:5-8` |
| **Cloudflare Pages** | hospedagem estática do app (demonstração) | arquivos do app; IP e cabeçalhos dos acessos | rede global da Cloudflare | qualquer servidor estático; no kit, nginx | `app/_headers:1`, `scripts/preparar-publicacao.sh:2` |
| **Anthropic (Claude)** | IA: leitura de documento e foto, despacho, revisão, consulta de lei/multa, busca de normas na web | texto, imagens e PDFs do caso (podem conter dado pessoal) | EUA *(estimativa)* | `DFP_IA_PROVEDOR` **por instalação**; modelo `ANTHROPIC_MODEL` (padrão `claude-opus-5-5`, `_shared/anthropic.ts:9`) | `_shared/gemini.ts:30-37` |
| **Google Gemini** | IA alternativa; **áudio** (o Claude não recebe áudio) | idem + áudio do ditado | EUA *(estimativa)* | idem; **com provedor Anthropic, o áudio vai ao Gemini se houver chave** (`_shared/gemini.ts:39-46`) | `_shared/gemini.ts:10, 85` |
| IA simulada | desenvolvimento | nada | local | recusada em produção (`_shared/ia_simulada.ts:3`) | — |
| **Resend** | e-mail oficial (documento, CI de férias) e avisos de entrega | destinatário, assunto, PDF anexo, link de confirmação | EUA *(estimativa)* | `DFP_EMAIL_PROVEDOR` (resend/simulado; simulado recusado em produção, `ler-documento/index.ts:318-319`) | `ler-documento/index.ts:336`, `ferias/index.ts:23` |
| **SMTP do Auth** | código de acesso (OTP) e senha | e-mail do servidor | o configurado (no kit, SMTP institucional: `deploy/.env.exemplo:32-38`) | sim | `supabase/templates/codigo-acesso.html` |
| **gov.br / ICP-Brasil** | assinatura **fora do app** (o usuário baixa, assina em `assinador.iti.br` e reenvia); conferência **no servidor**, sem chamada externa | nada do servidor; o usuário leva o PDF ao assinador | — | raízes por `DFP_RAIZES_*_PEM` (`_shared/raizes_confianca.ts:10` vem vazio) | `app/index.html:2758, 16330`; parecer §4.1 |
| **e-Cidade** (tributário do município) | lançar multa, ler situação, cancelar, conferir contribuinte | dados do auto e do autuado (lista fechada) | **rede da prefeitura**, pelo agente (só saída) | módulo `integracao_ecidade`; modo PULL/MANUAL/PUSH | `agente/README.md` |
| **SEI LESTE** | processo, documentos, andamentos, consulta | ato em PDF, metadados minimizados | instância do Estado (PRODERJ), ainda não conhecida | módulo `integracao_sei`; MANUAL, PULL ou DIRETO | `RETAGUARDA-2.14 §7.1` |
| **BrasilAPI** | CNPJ (cadastro) no app e QSA no servidor | CNPJ | Brasil *(estimativa)* | `DFP_QSA_URL` no servidor; no app, fixo | `app/index.html:9858`, `_shared/qsa.ts:14` |
| **Esri ArcGIS** | mapa base (tiles) e **geocodificação de endereços** | coordenadas e **endereço digitado** | EUA *(estimativa)* | não (URL fixa no código) | `app/index.html:3004, 5812, 6081, 6150, 13890` |
| **Google Maps** | mapa embutido na ficha, links de rota | endereço/coordenadas (iframe e links) | EUA *(estimativa)* | não | `app/index.html:5799-5800, 4350` |
| Waze, WhatsApp (`wa.me`) | links de navegação e compartilhamento | o que o usuário compartilhar | — | — | `app/index.html:4352, 6787, 12956` |
| **Web Speech API** (navegador) | ditado por voz na ficha | áudio do fiscal (o Chrome processa no servidor do Google) | EUA *(estimativa)* | só se o navegador oferecer | `app/index.html:9815-9816` |
| **CDNs** | SheetJS (`cdn.sheetjs.com`); Tesseract (`cdn.jsdelivr.net`, `tessdata.projectnaptha.com`) | pedido do arquivo (IP, Referer) | global | não; trocar por `DFP_CONFIG.libs` só para SheetJS | `app/index.html:3054, 8561`; `app/sw.js:26` |
| Kit oficial do Supabase (GitHub) | instalação do servidor próprio | — | GitHub | instalação offline documentada | `deploy/instalar.sh:42` |
| Sites oficiais de normas | monitoramento de leis | — | os cadastrados | sim | `monitorar-leis` |

**Conferência de CDN (`http(s)://` em `index.html`, `sw.js`, `_headers`):**
- não há fonte externa (`font-src 'self'`) nem CSS externo;
- os únicos **scripts** de fora são SheetJS e o worker/núcleo do Tesseract;
- os demais endereços são de dados (BrasilAPI, ArcGIS), iframes (Google Maps) ou links.

O comentário do `README.md` "o app não depende de CDN" está **desatualizado**.

**Pontos de soberania** (entrada para a Fase 4):
- a escolha da IA é **por instalação**, não por município;
- o módulo `ia_enquadramento` só desliga as ações `consulta_legislacao` e `consultar_multa` (`ler-documento/index.ts:18-21`). Ler documento, áudio, legenda e despacho exigem só `campo_core`, então **um município não consegue desligar toda a IA** sem desligar a instalação;
- geocodificação e mapas mandam endereços a fornecedores estrangeiros sem opção de troca.

---

## 6. Dívidas técnicas

Fontes consolidadas (sem repetir o trabalho):
- (a) parecer técnico de 02/12/2026, seção 5 (23 itens; base 2.13.1), com o **estado conferido hoje no código**;
- (b) revisão independente do app 2.14 e correções (P3 não feitos);
- (c) riscos abertos da retaguarda 2.14 (`RETAGUARDA-2.14 §7`) e da correção final;
- (d) limites conhecidos do `CHANGELOG.md` 2.14.0;
- (e) achados novos deste diagnóstico.

### 6.1 Itens do parecer técnico (seção 5) — situação em 03/12/2026

| # | Item do parecer | Prior. no parecer | Sev. | Situação hoje (evidência) | Fase do roteiro |
|---|---|---|---|---|---|
| 1 | Meios de ciência por tipo de ato; "aviso sem efeito de ciência" | 0 | **P1** ⚖️ | **Aberto**: não há `meios_por_tipo` nas migrações nem no app; o meio eletrônico continua disponível para Intimação e Auto | antes da Fase 1 (urgente) |
| 2 | Segundo fator (TOTP) obrigatório | 0 | **P1** | **Aberto**: `supabase/config.toml:306-308` (`enroll_enabled = false`); nenhuma checagem de `aal2` | 6 (ou antes) |
| 3 | Hora do servidor na validade do certificado do fiscal | 0 | **P1** | **Aberto**: `verificar-assinatura` não passa `dataReferencia` (`confirmar-recebimento/index.ts:277` passa) | 3 |
| 4 | Validador público honesto ("revogação não consultada", hora informada × recebida) | 0 | **P1** | **Aberto**: o texto não existe no app (`blocoAssinaturaValidador`, `app/index.html:14656`) | 3/5 |
| 5 | Raízes de confiança oficiais com impressão digital | 0 | P2 | **Aberto**: `_shared/raizes_confianca.ts:10` vazio; depende de segredos | 3 |
| 6 | Política de algoritmos e `PENDENTE_ALGORITMO` | 0 | P2 | **Aberto** (sem `algoritmo_fraco` em `_shared/assinatura_pdf.ts`) | 3 |
| 7 | Trilha de auditoria sem teto | 0 | **P1** | **Aberto**: `dfp_verificar_cadeia_auditoria(p_limite default 20000)`, teto de 200.000 eventos | 6 |
| 8 | Hash do PDF emitido conferido no servidor + varredura | 1 | P2 | **Aberto** (`verificar-assinatura` não compara com `hash_pdf_sha256`) | 3 |
| 9 | Hora do ato com duas fontes (aparelho × servidor) | 1 | P2 ⚖️ | **Aberto** (só a 2.15 trata relógio divergente, para produtividade) | 2/3 |
| 10 | Identidade do fiscal por CPF (HMAC) | 1 | P2 | **Aberto** (`cpf_hmac` só para o recebedor; `dfp_servidores` sem CPF) | 3 |
| 11 | Âncora diária ampliada e publicada fora do banco | 1 | P2 | **Parcial**: âncora diária existe (`dfp_ancoras`, `dfp_srv_ancora_diaria`), não é publicada fora | 4 |
| 12 | Revogação (LCR/OCSP) com cache e INDETERMINADA | 1 | P2 | **Aberto**; decisão de motor pendente (DSS × pkijs) | 3 |
| 13 | E-mail sem pedido de confirmação de leitura; sem anexo quando `anexo=false` | 1 | P2 | **Aberto**: `ler-documento/index.ts:334` ainda põe `Disposition-Notification-To`/`Return-Receipt-To` | 1 (rápido) |
| 14 | IA: medição (tokens, modelo, versão do prompt), sem sobrescrita, trilha também na intimação | 1 | P2 | **Aberto**: `dfp_ia_uso` só tem ação, bytes e sucesso | 4 |
| 15 | Multa calculada pelo servidor | 1 | P2 ⚖️ | **Parcial (2.14)**: o app não envia `multa_valor`; o servidor extrai do texto e a chefia confirma (`dfp_auto_valor`); a IA ainda pode pôr valor no texto | 2 |
| 16 | IA assíncrona e salvaguardas (plano pago declarado, imagem reduzida) | 1 | P2 | **Aberto** (sem `ia_plano_pago_declarado`) | 4 |
| 17 | CI, varredura de vulnerabilidades, jsPDF, CSP efetiva | 1 | P2 | **Em andamento**: CI e ESLint são entregas paralelas desta Fase 0; jsPDF 2.5.1; CSP Report-Only sem relatório | 0/1 |
| 18 | Registro de erros e sincronização à prova de perda (idempotência da ficha) | 1 | P2 | **Aberto**: sem tratador global de erro; 178 `catch` vazios | 1 |
| 19 | Fuzzing e homologação cruzada com o Validar do ITI | 2 | P3 | Aberto | 3 |
| 20 | Fotos como prova (hora, local e hash na captura) | 2 | P3 ⚖️ | Aberto (a geolocalização com precisão existe só na entrega, `app/index.html:12539-12547`) | 5 |
| 21 | Portal público leve, código no fragmento, IP fixado | 2 | P2 | **Aberto**: código na query (`?validar=…&cod=…`, `app/index.html:14244`); as páginas públicas carregam o app inteiro; `DFP_IP_CABECALHO` configurável sem valor fixo | 1/5 |
| 22 | Itens da 2.14 (ciência da decisão; sigla SEI) | 2 | P3 | **Feito em grande parte na 2.14** (ciência da decisão no contencioso v3; Sigla SEI conferida no retorno). Confirmar na auditoria | — |
| 23 | Documentação (canvas abolido, prazos, comentário "Pro plan") | 2 | P3 | **Aberto**: `docs/ARQUITETURA.md:116`, `docs/IMPLANTACAO.md:199-201`, `supabase/config.toml:300` | 0/4 |

**Dependem do município ou de terceiros** (parecer §6, não são código): pareceres da procuradoria (urgente: meio eletrônico em Niterói), decreto do nível mínimo, credencial da API de Assinatura gov.br, domínio oficial, carimbo do tempo, cláusulas da ANPD com fornecedores estrangeiros (prazo vencido em 23/08/2025), armazenamento com retenção travada, confirmação da instância do SEI.

### 6.2 Revisão independente do app 2.14 — o que ficou aberto

Dos 22 achados (2 P1, 7 P2, 13 P3), todos os P1/P2 foram corrigidos com teste (8/8 mutações mortas, 16/16 reversões acusadas). Ficaram:

| Achado | Sev. | Situação |
|---|---|---|
| P3-17 — cobrança com e-Cidade integrado oferece as 9 situações (o servidor só aceita 2) | P3 | **não feito**: o app não sabe, no detalhe, se o e-Cidade está integrado. Sugestão: `dfp_documento_detalhe` devolver `cobranca_situacoes_permitidas` |
| P3-20 — sem service worker, POST `/compartilhar` → 405 no nginx | P3 | **não feito**: precisa de regra em `deploy/app/nginx.conf` |
| P3-14 e P3-22 — CGM informado como sucesso parcial; tela offline que "gruda" | P3 | corrigidos **sem teste e2e** |
| Abertura do app +65,6 KB (+20 KB gzip) sobre a 2.13.1; o `CHANGELOG` diz "a abertura não cresce" | P3 | **não feito**: mover o módulo `Importacao` (~30 KB) para o `importador.js` |
| `run_novidades` intermitente | P3 | causa raiz não encontrada |

### 6.3 Riscos abertos da retaguarda 2.14

| # | Risco | Sev. |
|---|---|---|
| R1 | Instância real do SEI LESTE desconhecida: só o modo MANUAL é utilizável | P2 (operação) |
| R2 | Aceite do pacote do e-Cidade só em cópia de produção do município; a variante 2024 tem 15 das ~730 migrações posteriores ao dump | P2 |
| R3 | Pareceres pendentes (encargos, postagem × recebimento, origem por inscrição, acesso de PJ no SEI, prescrição intercorrente) | P2 ⚖️ |
| R4 | SSRF por troca de DNS (rebinding) não barrada no código; mitigação por rede | P3 |
| R5 | Binário, imagem e systemd do agente não gerados; TLS `verify-full` até o e-Cidade não exercitado | P2 |
| R6 | Vault e Storage reais não exercitados (dublê nos testes) | P2 |
| R7 | Concorrência entre sessões reais apoiada em travas do banco (o ponta a ponta cobre dois agentes) | P3 |
| R8 | Conectores da 2.13.1 (TRIBUTARIO/CADASTRO_BIC_REGIN) reconhecidos mas não migrados | P3 |
| R9 | Petição no SEI segura a revelia enquanto o agente do SEI estiver parado (desenho seguro; precisa aparecer no painel) | P3 |
| R10 | Envelope do SEI com campo novo: agente e DFP publicados juntos | P3 |
| R11 | App 2.13.1 com banco 2.14 não registra dívida ativa à mão: publicar juntos | P2 (implantação) |
| R12 | Fora da versão: estorno de PAGO, restituição, inscrição em dívida pelo DFP, esquema mínimo do e-Cidade para CI (a bateria usa o dump de ~1 GB) | — |

Da correção final: o agente antigo, sem `tentativa`, continua compatível de forma conservadora. Combinações de versões de agente e DFP exigem publicar juntos (tabela da `CORRECAO-FINAL-2.14 §2`).

### 6.4 Achados novos deste diagnóstico

| ID | Dívida | Sev. | Evidência | Esforço | Fase |
|---|---|---|---|---|---|
| D-01 | CSP só Report-Only **e sem `report-uri`/`report-to`**: nenhuma violação é coletada | P2 | `app/_headers:13`; `deploy/app/nginx.conf` | P | 1 |
| D-02 | `'unsafe-inline'` no `script-src` por causa de dois scripts inline | P2 | `app/index.html:21-23, 2981` | M (sai com a Fase 1) | 1 |
| D-03 | Scripts de CDN: SheetJS (`cdn.sheetjs.com`, sem SRI por padrão) e Tesseract (worker/núcleo do jsDelivr, idioma do projectnaptha); `worker.min.js` vendorizado sem uso | P2 | `app/index.html:3054, 8561`; `app/sw.js:26`; `app/vendor/worker.min.js` | P | 1 |
| D-04 | Dados de demandas (razão social, endereço, relatório) em claro no localStorage enquanto a sessão dura | P2 | `app/index.html:4959-4970` | M | 1 |
| D-05 | Duas filas offline (v1 no localStorage e cifrada no IndexedDB) com lógica de sincronização separada | P2 | `app/index.html:9725-9775, 15001-15341` | M | 1 |
| D-06 | Carga de demandas limitada a 5.000 em silêncio (paginação até 5.000) | P2 *(a confirmar com volume real)* | `app/index.html:4694-4695` | P | 1/6 |
| D-07 | Sem tratador global de erro nem telemetria; 178 `catch (e) {}` vazios | P2 | grep em `app/index.html` | M | 1/4 |
| D-08 | Páginas públicas (portal, confirmação, validador) servidas pelo app completo (~1,2 MB + bibliotecas) | P2 | `app/index.html:16828-16836` | M | 1/5 |
| D-09 | IA não desligável por município (só por instalação); áudio vai ao Gemini mesmo com provedor Anthropic | P2 | `ler-documento/index.ts:18-21`; `_shared/gemini.ts:39-46` | P/M | 4 |
| D-10 | Endereço digitado vai à geocodificação da Esri e ao iframe do Google sem opção de troca | P2 ⚖️ | `app/index.html:5799, 5812, 6150` | M | 4 |
| D-11 | Funções operacionais sem tela (cancelar documento, leitura motivada de PII, relatório do talão, inutilização de faixas): só por SQL | P2 *(confirmar com a auditoria do app)* | anexo §5; `docs/IMPLANTACAO.md:181` | M | 2/6 |
| D-12 | 2.15: 50 RPCs e 14 tabelas de produtividade e escalas sem telas (banco commitado como `wip`) | P2 | anexo §5; commit `bf00e57` | G | 5.3 |
| D-13 | Sem teste genérico de isolamento entre municípios nem de invariantes do catálogo | P2 | seção 3.8 | P | 0/2 |
| D-14 | Edge Functions com `supabase-js@2` flutuante e sem lockfile | P3 | `supabase/functions/*/index.ts`; `deno.json` | P | 1 |
| D-15 | Nenhum `COMMENT ON` em 102 tabelas e 616 funções | P3 | anexo §1 | M | 4 |
| D-16 | Sequências com privilégio padrão para `anon`/`authenticated` (11) | P3 | anexo §10 | P | 2 |
| D-17 | Nome legado `SharePointAdapter` para a camada de dados do Supabase; assinatura em canvas (abolida) ainda no código | P3 | `app/index.html:4689, 9893` | P | 1 |
| D-18 | Testes de tela com portas fixas e cliente simulado (não exercitam supabase-js/GoTrue/Storage reais) | P3 | `tests/e2e/*.py`; `tests/e2e/fake-supabase.js` | M | 0/1 |
| D-19 | Regras de negócio duplicadas no cliente (vigência, numeração, reincidência) sem teste unitário | P3 | `app/index.html:10504-10545, 11912, 14956` | M | 1 |
| D-20 | Restauração de backup só manual; sem script que restaure e rode os testes | P2 | `deploy/backup.sh`; `docs/INSTALACAO-SERVIDOR-PROPRIO.md §6` | M | 4 |
| D-21 | Sem observabilidade (métricas, página de status, erros centralizados); só o healthcheck do contêiner | P2 | `deploy/docker-compose.dfp.yml:60` | M | 4 |
| D-22 | Sem varredura de dependências (npm/jsr/vendor) | P2 | — | P | 0/6 |
| D-23 | `README.md` desatualizado (v2.1, "74 verificações", "o app não depende de CDN", 3 funções) e com a credencial **fictícia** do protótipo local; confirmar que a nuvem usa senhas aleatórias (`supabase/nuvem/senhas-aleatorias-demo.sql`) | P3 | `README.md:1, 16, 25, 27, 50` | P | 0/4 |
| D-24 | `docs/ARQUITETURA.md` com título "v2.4" e "Limites" desatualizados (index de "~10 mil linhas", canvas) | P3 | `docs/ARQUITETURA.md:1, 114-116` | P | 4 |
| D-25 | Plataforma com cadastro de município por SQL (`supabase/municipios/<id>.sql`) e servidores um a um: sem assistente nem importação de servidores por planilha | P2 | `supabase/municipios/_modelo.sql`; `docs/NOVO-MUNICIPIO.md` | M | 2.4 |
| D-26 | Rota do dia só por distância (vizinho mais próximo), sem prioridade | P3 | `app/index.html:4334` | P | 5.3 |
| D-27 | `dfp_cancelar_documento` sem tela: confirmar o caminho oficial de cancelamento e retificação | P2 | anexo §5 | P | 2 |

### 6.5 Divergências da documentação

| Onde | Diz | Hoje |
|---|---|---|
| `CHANGELOG.md:56` (2.14.0, App) | "a abertura do app não cresce" | cresceu +65,6 KB (+20 KB gzip) sobre a 2.13.1 (medido em `APP-2.14`) |
| `CHANGELOG.md:113` (Limites conhecidos) | `dfp_documento_detalhe` sem fiscal e cobrança; mensagens com nome técnico; `municipio_nome` não copiado; SRI só do vendor | **resolvidos** na correção final da 2.14 (`CORRECAO-FINAL-2.14 §1.4`) e no lote do app (SRI dos módulos no `config.js` publicado) |
| `CHANGELOG.md:114` | `deno test tests/` pega `tests/integracao` e falha | **resolvido** pelo `deno.json` da raiz (`"test": {"exclude": ["tests/integracao/"]}`) |
| `CHANGELOG.md:78-85` (contagens) | 972 SQL, 175 Deno, 187 e2e, 34 importador, 42 agente | linha de base atual: 1.242, 176, 200, 40, 45 |
| `README.md` | v2.1; 74 verificações; sem CDN; 3 funções | ver D-23 |
| `docs/ARQUITETURA.md` | título v2.4; index de ~600 KB/10 mil linhas; canvas | 2.14; 1,2 MB/16,9 mil linhas; canvas abolido |
| `docs/IMPLANTACAO.md:199` e `:201` | "cabeçalhos de pedido de confirmação de leitura" (o parecer manda remover); link de confirmação com "60 dias" | desatualizado (parecer, itens 13 e 23) |
| `supabase/config.toml:300` | "MFA is available to Supabase Pro plan" | o TOTP é gratuito |
| `app/_headers:2-3` | "após 1–2 semanas sem violações, troque" | não há relatório de violações (D-01) |
| `docs/ROTEIRO_EVOLUCAO.md` ("Estrutura atual") | versão antiga | seção 1.5 |

### 6.6 Auditoria de qualidade (Fase 0)

Duas auditorias independentes rodaram em 03/12/2026, sem alterar o código. Relatórios completos, com evidência (arquivo:linha), reprodução, correção proposta e fase do roteiro para cada achado:
- **App:** [`diagnostico/auditoria-app/AUDITORIA-APP.md`](diagnostico/auditoria-app/AUDITORIA-APP.md). Cobre confiabilidade em campo, prova de erros, usabilidade e acessibilidade, e desempenho medido.
- **Retaguarda e garantia de qualidade:** [`diagnostico/auditoria-retaguarda/AUDITORIA-RETAGUARDA-QA.md`](diagnostico/auditoria-retaguarda/AUDITORIA-RETAGUARDA-QA.md).

Nenhuma das duas repete o parecer (§6.1) nem a revisão da 2.14 (§6.2).

| Auditoria | Crítico | Alto | Médio | Baixo |
|---|---:|---:|---:|---:|
| App (APP-*) | 9 | 13 | 15 | 4 |
| Retaguarda (SRV-*) | 0 | 5 | 8 | 7 |
| Garantia de qualidade (QA-*) | 1 | 2 | 3 | 1 |

**Perda, corrupção ou vazamento de dado causados só pelo sistema (críticos).** Todos foram reproduzidos com roteiro e registro.
- **APP-CONF-1:** a ficha pendente de um usuário fica no aparelho, sem cifra, depois do logout. Ela aparece para o próximo usuário e **é gravada no banco do município dele**, com autoria trocada. Contribui no servidor `dfp_salvar_demanda`, que aceita `fiscalId` de outro município.
- **QA-1:** a ficha nova **some do aparelho** se a sincronização automática rodar durante a primeira gravação. Com a rede caindo nessa hora, perde-se por inteiro, sob o aviso "Rascunho salvo!". É a causa da "intermitência" do `run_novidades`.
- **APP-CONF-2:** o "banco local" é um JSON único no `localStorage`. Acima de cerca de 1.500 demandas no histórico, ou com duas abas abertas, a ficha feita sem sinal some em silêncio.
- **APP-CONF-4:** sincronização lenta reverte a ficha e cria um falso conflito "com outro aparelho".
- **APP-CONF-5:** fotos anexadas se perdem (1 de 4 gravada em aparelho intermediário) e a foto removida volta.

**App inutilizável ou preso em condição comum de campo (críticos):**
- **APP-CONF-3:** a fila de sincronização não tem tela no celular, então conflitos e recusas ficam presos.
- **APP-CONF-6:** depois de um 503, o app não abre sem sinal.
- **APP-CONF-7:** com "sinal sem internet", o app desloga e não entra no modo campo.

**Documento errado (crítico):**
- **APP-ERR-1:** regras que só o servidor confere deixam sair ato inválido com número oficial, por exemplo CNPJ com dígito errado ou data futura. O PDF recusado abre como válido.

**Desempenho e escala:**
- Gestão com 5.000 demandas: 5 a 13 s por aba (APP-PERF-3).
- Painel do gestor com mais de 60 s com 40 mil fichas (SRV-1). Cai para 0,8 s com um índice.
- "Entrar" leva 7,2 s; o app instalado leva 25 s para abrir com sinal fraco.
- A trava única da auditoria por município causa deadlock (SRV-2).
- A rotina mensal da 2.15 trava o "Meu mapa" por 63 s (SRV-12).

**Usabilidade e acessibilidade:**
- 75 a 90 % dos alvos de toque têm menos de 44 px, e cerca de 90 % do texto tem menos de 14 px nas telas do fiscal.
- O axe encontrou 216 violações únicas, 105 delas críticas (APP-UX-1/2).

**Garantia de qualidade:**
- 7 de 8 mutações em fluxos centrais passam pelas suítes (QA-2).
- 33 das 126 RPCs do app não têm teste de tela, e só 6 têm caminho de erro testado (QA-4).
- A publicação não exige testes, não confere a versão do banco e não verifica nada depois de publicar (QA-3).

**O que está sólido e deve ser preservado (medido):**
- Isolamento entre municípios no servidor: 191 RPCs sondadas com ids de outro município, sem nenhum vazamento.
- 526 funções `SECURITY DEFINER` com `search_path` fixo e RLS nas 103 tabelas.
- Numeração sem duplicidade com reservas simultâneas.
- Nenhum erro de JavaScript e nenhum XSS em nenhum cenário.
- Fila de documentos cifrada e idempotente; PDF gerado em 0,5 s.

**Causas comuns:**
- O armazenamento local não é particionado por usuário e município, e é regravado inteiro a cada toque.
- Não há registro prévio da ficha antes do envio.
- A fila não tem tela no celular.
- Regras do servidor não são conferidas no aparelho.
- Listas desenham tudo.
- Faltam índices e há travas largas no banco.
- Os testes cobrem quase só o caminho feliz.

**Ordem recomendada pelas duas auditorias:**
1. **Antes da Fase 1, como correção urgente**, por ser perda de dado:
   - QA-1 e APP-CONF-1, incluindo a recusa, no servidor, de `fiscalId` de outro município;
   - APP-CONF-3, 5, 6, 7 e 8;
   - APP-ERR-1, 2, 5, 6 e 10;
   - SRV-1 e SRV-2;
   - rede de proteção: telemetria de erros, testes que matem as mutações e portas configuráveis nas suítes.
2. **Fase 1:** camada local em IndexedDB particionada, com fila e sincronização reescritas e testes por propriedades (APP-CONF-2, 4, 9 e 11; APP-PERF-1, 3 e 4).
3. **Fase 6:** acessibilidade (APP-UX-2).

**Orçamentos de desempenho propostos:**
- tela de entrada ≤ 2,5 s a frio e ≤ 1 s a quente;
- "Entrar" ≤ 3 s;
- resposta visual ≤ 100 ms;
- tela pronta ≤ 1 s;
- nenhuma tarefa longa acima de 200 ms em uso normal.

---

## 7. Análise de lacunas do roteiro

Situação: **Já existe** (onde) / **Parcial** (o que falta) / **Não existe**. Risco = risco de executar o item. Esforço P/M/G *(estimativa)*.

### 7.0 Fase 0 — Diagnóstico e base de segurança

| Item | Situação | Risco | Esforço |
|---|---|---|---|
| `docs/DIAGNOSTICO.md` | **Já existe** (este documento + anexo + script) | — | — |
| Linha de base dos testes | **Já existe** (`docs/fases/FASE_0.md`); a cópia em `FASE_0_LINHA_DE_BASE.md` é de outra entrega da fase | baixo | P |
| CI (GitHub Actions): banco, e2e, offline | **Parcial/em andamento** (entrega paralela). **Bloqueio:** o projeto não tem repositório no GitHub (`FASE_0.md`, decisão 1). A suíte `tests/integracao` precisa do dump do e-Cidade (~1 GB) e fica fora do CI | médio (portas fixas, intermitência do `run_novidades`) | M |
| ESLint + Prettier sem mudar comportamento | **Em andamento** (entrega paralela) | baixo | P |
| `docs/adr/` + ADR-001 | **Já existe** (`docs/adr/0000-modelo.md`, `docs/adr/ADR-001-pilha-atual.md`) | — | — |

### 7.1 Fase 1 — Modularização do front-end

| Item | Situação | Risco | Esforço |
|---|---|---|---|
| Vite + TypeScript (`allowJs`) | **Não existe** (não há `package.json` de app nem build; o kit publica arquivos estáticos) | médio: SW, e2e e CSP dependem de nomes de arquivo estáveis | M |
| Extrair `config/` e `infra/` (cliente, `loadLib`, IndexedDB, fila offline, cripto) | **Parcial**: `loadLib` com versão e SRI; padrões de módulo prontos (`importador.js`, `integracoes.js`); a infra está espalhada (5 armazenamentos locais, 2 filas) | **alto** (dados offline em campo) | M |
| `auth/` (login, primeiro acesso, offline PBKDF2) | **Não existe** separado (`app/index.html:7743-8063`) | alto (acesso) | M |
| `juridico/` (base, enquadramento, IA) | **Não existe** separado (10439–12088, 14956, 15878) | médio | M |
| `fiscalizacao/` (fichas, fotos, documentos, rota, reincidência) | **Não existe** separado | médio | G |
| `documentos/` (PDF, numeração, validação) | **Não existe** separado (6054–6557, 11406–14798) | **alto** (ato oficial) | G |
| `gerencial/` | **Não existe** separado | baixo | M |
| `ui/` | **Não existe** | baixo | M |
| e2e após cada extração | **Já existe** (13 suítes); atenção à troca do supabase-js pela URL nos testes (2.5, item 5) | médio | — |
| Bibliotecas no próprio domínio com SRI | **Parcial**: 11 bibliotecas vendorizadas com `SHA384SUMS`; faltam SheetJS e o worker/núcleo/idioma do Tesseract; SRI de `<script>` só nos 2 módulos | baixo | P |
| CSP Report-Only → aplicada | **Não existe**: falta destino de relatório (D-01) e tirar os scripts inline (D-02) | médio (quebrar mapa, PDF ou OCR em campo) | M |
| SW com arquivos do build | **Parcial**: SW versionado com lista fixa; precisa de manifesto gerado | médio | P |
| Vitest para regras puras | **Parcial**: `node --test` no importador (40); validadores expostos; regras de vigência, numeração e reincidência do cliente sem teste | baixo | M |

### 7.2 Fase 2 — Plataforma multimunicípio

| Item | Situação | Risco | Esforço |
|---|---|---|---|
| 2.1 `dfp_municipios` (nome, UF, IBGE, CNPJ, brasão, cores, domínio, configurações) | **Já existe** como `dfp_tenants` (nome, UF, identidade com brasão e cores, domínio de e-mail, URL oficial, fuso, numeração, território, limites) + `tenants` (IBGE, plano, situação, `settings`). Falta: CNPJ do órgão e consolidar o que está dividido | baixo | P |
| 2.1 `municipio_id` em todas as tabelas + migrar Niterói | **Já existe** como `tenant_id` (texto em 80 tabelas, uuid em 6); a v1 de Niterói migra por `supabase/legado/migrar_v1.sql` | **muito alto se reescrito** (ver 7.8) | — |
| 2.1 RLS sem vazamento + testes | **Já existe** (seção 3.3; testes 03, 06, 14, 17–20, integração). Falta o teste genérico guiado pelo catálogo (D-13) | baixo | P |
| 2.1 `config.js` identifica o município pelo domínio | **Parcial**: por publicação (`tenantPadrao`); o efetivo vem do login. Domínio → município só para a marca antes do login | baixo | P |
| 2.2 Normas, artigos, infrações, valores com vigência, unidades de referência em tabelas por município | **Parcial**: `tenant_leis`, `tenant_lei_dispositivos` (1.034 de Niterói), `dfp_tabela_valores` (vigência), Central de Legislação. Faltam: unidades de referência (UFINIT/UFIR) como entidade, histórico de alterações da norma, versionamento por publicação | médio | M |
| 2.2 Tela de administração jurídica + importação CSV/XLSX | **Parcial**: Central de Legislação (PDF + IA, aprovação em 1 toque) e Monitor de leis; falta importar planilha de infrações e valores | médio | M |
| 2.2 `base-juridica.json` **gerado** do banco (cache por município e versão) | **Não existe**: hoje o JSON é a **fonte** e alimenta o banco (`scripts/importar-base-juridica.py`) | médio (offline depende do JSON) | M |
| 2.2 IA usa só a base do município | **Parcial**: o app envia os trechos da base do município (`contextoLegal`, `ler-documento/index.ts:115-128`), mas o servidor não confere a origem | médio | P |
| 2.3 Modelos de documento editáveis com cabeçalho do município | **Parcial**: cabeçalho, nomes e brasão vêm de `dfp_tenants.identidade`; o corpo dos PDFs é código (jsPDF) | médio (validade do ato) | G |
| 2.3 Numeração configurável | **Já existe** (`dfp_tenants.numeracao`: prefixos, dígitos, talão; bloqueada depois do 1º documento) | — | — |
| 2.3 Prazos parametrizáveis | **Já existe** (prazos do município, regras de ciência, parâmetros da cobrança, calendário de prazos) | — | — |
| 2.4 Assistente de implantação | **Parcial**: `supabase/municipios/_modelo.sql`, `docs/NOVO-MUNICIPIO.md`, `deploy/instalar.sh` e `primeiro-admin.sh`, tela Plataforma (planos e módulos). Faltam: criar município pela tela e importar servidores por planilha (D-25) | baixo | M |
| Critério "Cidade Teste" sem enxergar Niterói | **Parcial**: a demonstração já roda Niterói + São Paulo fictícios (`supabase/nuvem/demo-niteroi-sao-paulo.sql`) | baixo | P |

### 7.3 Fase 3 — Integrações

| Item | Situação | Risco | Esforço |
|---|---|---|---|
| API REST com OpenAPI 3, chave por município e escopos | **Parcial**: contrato v2 em JSON Schema, HMAC por conector, funções de integração; não há OpenAPI nem API de leitura/escrita para terceiros com escopos | médio (superfície nova) | M |
| Adaptadores por destino, por município | **Já existe** para e-Cidade, SEI e webhook genérico (conectores por município, modos PULL/PUSH/DIRETO/MANUAL) | — | — |
| Tributário / dívida ativa com retorno de status | **Já existe** para o e-Cidade (lançamento, situação: pago, parcelado, dívida ativa, CDA, execução; cancelamento). Falta: layout configurável (CSV/TXT posicional) para outros tributários | médio | M |
| Cadastros municipais (imobiliário e mobiliário) com cache | **Parcial**: `contribuinte.verificar` e cache `dfp_ecidade_contribuinte`; conectores antigos `CADASTRO_BIC_REGIN` não migrados | médio | M |
| Protocolo eletrônico | **Já existe** (SEI: abrir, incluir, andamento, consultar; modo manual operacional). A instância real ainda não é conhecida (R1) | médio | — |
| Consulta de CNPJ pública | **Já existe** (BrasilAPI no app; QSA no servidor) | baixo | — |
| `ProvedorAssinatura` + PAdES por provedor externo | **Parcial**: conferência gov.br/ICP no servidor (integridade, cobertura, cadeia, incremental). Falta assinar **no app** (API de Assinatura gov.br: depende da credencial do município) e falta revogação (parecer, item 12) | **alto** (validade jurídica) | G |
| Login gov.br | **Não existe** (depende de credencial e domínio oficial) | médio | M |
| Webhooks ampliados | **Já existe** (`despachar-webhooks` v2, PUSH, classificação de respostas) | — | — |
| Log de envio, resposta e erro com reprocessamento | **Já existe** (fila v2, caixa de entrada, pendências, reenviar e regerar) | — | — |

### 7.4 Fase 4 — Continuidade, portabilidade e soberania

| Item | Situação | Risco | Esforço |
|---|---|---|---|
| `ARQUITETURA.md` com diagramas | **Parcial**: existe, desatualizado (D-24), sem diagramas atualizados | baixo | P |
| `ONBOARDING_DEV.md` (< 1 h) | **Não existe** (há `PASSO-A-PASSO-PROTOTIPO.md` e o README) | baixo | P |
| `RUNBOOKS/` (incidentes, backup, rotação de chaves, troca de e-mail) | **Parcial**: trechos em `IMPLANTACAO.md §8` e `INSTALACAO-SERVIDOR-PROPRIO.md §6-§9` | baixo | M |
| Supabase auto-hospedado documentado | **Já existe** (`deploy/`, `docs/INSTALACAO-SERVIDOR-PROPRIO.md`, inclusive instalação offline) | — | — |
| Evitar recursos exclusivos da nuvem | **Parcial**: usa Vault, `pg_cron`, `pg_net`, Storage e Edge (todos no kit auto-hospedado); falta o inventário formal | baixo | P |
| Infraestrutura como código | **Já existe** (Compose + scripts) | — | — |
| `ProvedorIA` com Gemini e outros | **Já existe** (Anthropic, Gemini, simulado; `_shared/gemini.ts`) | — | — |
| Município pode **desligar a IA** | **Parcial**: só por instalação; o módulo `ia_enquadramento` cobre 2 de 8 ações (D-09) | médio (LGPD) | P |
| Onde os dados são processados | **Parcial**: seção 5 deste diagnóstico + `CHECKLIST-JURIDICO-LGPD.md` | baixo | P |
| Backup e restauração automatizados e **testados** | **Parcial**: `deploy/backup.sh`; restauração manual (D-20) | médio | M |
| Observabilidade (erros, métricas, página de status) | **Não existe** (D-07, D-21) | médio | M |
| `SOBERANIA_DADOS.md` | **Não existe** (base: seção 5) | baixo | P |

### 7.5 Fase 5 — Novos módulos

| Item | Situação | Risco | Esforço |
|---|---|---|---|
| 5.1 Tipo de fiscalização (posturas, sanitária, obras, ambiente, ISS) | **Parcial**: `fiscalizacao_tipos`, `tenant_fiscalizacoes`, módulo `multi_fiscalizacoes`, departamento do fiscal (2.13.1), lei por fiscalização (`tenant_leis.fiscalizacao_tipo_key`). Faltam: formulário de campo configurável (a ficha é fixa), documentos e prazos por tipo | **alto** (posturas não pode mudar) | G |
| 5.2 Denúncia pública com foto, local, anonimato, antiabuso e triagem | **Não existe** (as demandas entram pela chefia e pela importação 1 clique de SEI/Colab) | alto (público, dado pessoal) | G |
| 5.2 Acompanhamento por protocolo | **Parcial**: portal de autorregularização por token (`dfp_portal_consultar`) | médio | M |
| 5.2 Defesa e recurso online | **Não existe** (o contencioso v3 é registrado pela chefia) | alto ⚖️ | G |
| 5.2 Validação pública integrada ao portal | **Já existe** (validador, comprovante de ciência); falta a página leve (parecer, item 21) | médio | M |
| 5.2 LGPD (coleta mínima, retenção, denunciante oculto) | **Parcial**: importador já descarta dados do denunciante; anonimização mensal de PII; retenção da cobrança | médio | M |
| 5.3 Mapa de calor | **Já existe** para documentos por tipo (`app/index.html:13890`); faltam denúncias e o recorte por bairro | baixo | P |
| 5.3 Roteirização otimizada | **Parcial**: vizinho mais próximo sem prioridade (D-26) | baixo | P |
| 5.3 Metas e produtividade | **Parcial**: produtividade automática e painel por fiscal; **banco da 2.15** pronto (Decreto 10.419/2008), sem telas (D-12) | médio (remuneração ⚖️) | G |
| 5.3 Indicadores de arrecadação | **Parcial**: situação da cobrança vem do e-Cidade; falta o painel | baixo | M |
| 5.3 Dados abertos sem dado pessoal | **Não existe** (há `StandardizedExportEngine` interna) | médio (anonimização) | M |

### 7.6 Fase 6 — Pronto para licitação

| Item | Situação | Risco | Esforço |
|---|---|---|---|
| WCAG 2.1 AA / eMAG + axe no e2e | **Parcial**: foco visível, alvos de 44 px nas telas novas, alto contraste, menos animação, tamanho de texto; **sem axe** | baixo | M |
| RIPD, registro de operações, retenção e descarte | **Parcial**: `CHECKLIST-JURIDICO-LGPD.md` (bases, minimização, retenção, D.6, D.7), anonimização mensal | médio ⚖️ | M |
| Atendimento ao titular (consulta e correção) | **Não existe** | médio | M |
| Trilha de acesso a dado pessoal | **Parcial**: `dfp_pii_ler` com motivo (sem tela, D-11); toque em dado mascarado registra acesso (`LgpdComplianceEngine`) | médio | P |
| Relatório de testes de segurança | **Parcial**: revisões independentes por versão (fora do repositório) | baixo | P |
| Política de senhas | **Já existe** (mínimo 10, letras e dígitos: `supabase/config.toml:185-188`; kit com caracteres obrigatórios) | — | — |
| 2FA para administradores | **Não existe** (parecer, item 2) | **alto** | P/M |
| Varredura de dependências no CI | **Não existe** (D-22) | baixo | P |
| Testes de carga (município de 500 mil habitantes) | **Não existe** relatório; há medições brutas de desempenho; limite de 5.000 demandas no app (D-06) | médio | M |
| `docs/comercial/` (funcionalidades, requisitos, SLA, manuais por perfil, notas de versão, versionamento) | **Parcial**: `MANUAL-COMPLETO.md`, `MANUAL-DO-APP.md`, guia da TI (.docx), `CHANGELOG.md`, `novidades.json`, `scripts/nova-versao.sh`; faltam SLA, lista por módulo para TR, manuais do gestor e do administrador separados e política de versionamento escrita | baixo | M |

### 7.7 Resumo por fase

| Fase | Já existe | Parcial | Não existe | Leitura |
|---|---:|---:|---:|---|
| 0 | 3 | 2 | 0 | CI depende do repositório no GitHub |
| 1 | 1 | 4 | 8 | o grosso do trabalho do roteiro está aqui |
| 2 | 5 | 7 | 1 | **menor do que o roteiro supõe**: consolidar, não reescrever |
| 3 | 6 | 3 | 1 | o núcleo existe; faltam OpenAPI, assinatura no app e gov.br |
| 4 | 3 | 6 | 3 | documentação, observabilidade, restauração testada |
| 5 | 2 | 6 | 3 | denúncia e defesa online são novos; 2.15 sem telas |
| 6 | 1 | 5 | 4 | 2FA e axe são os itens críticos |

(Contagem dos itens das tabelas acima; "Em andamento" conta como Parcial.)

### 7.8 Onde o roteiro conflita com decisões já tomadas

1. **Fase 2.1 — `dfp_municipios` + `municipio_id` em todas as tabelas.**
   - **Hoje:** o sistema já isola por `tenant_id` texto (FK para `dfp_tenants.id`) em 80 tabelas, uuid em 6 (SaaS), com 217 políticas, 102 travas e 1.242 verificações que dependem desses nomes.
   - **Risco da reescrita:** renomear coluna e tabela tocaria todas as políticas, ~600 funções, o contrato v2 (o município vai no envelope), o agente, o app (`tenantPadrao`, caminhos de Storage) e os testes. É o maior risco de regressão possível, sem ganho funcional.
   - **Recomendação, caminho de menor risco:**
     - (a) tratar `dfp_tenants` como a tabela de município do roteiro e **documentar a equivalência** num ADR;
     - (b) se o nome for exigido por edital ou documentação, criar uma **visão** `dfp_municipios` (só leitura, `security_invoker`) sobre `dfp_tenants` + `tenants`;
     - (c) acrescentar o que falta (CNPJ do órgão; IBGE consolidado num lugar só);
     - (d) escrever o **teste genérico de isolamento** guiado pelo catálogo (D-13);
     - (e) manter `tenant_id`.
2. **Fase 2.2 — `base-juridica.json` gerado do banco.**
   - **Hoje:** é o inverso, o JSON é a fonte e o banco é importado dele.
   - **Recomendação:** inverter de forma gradual. O banco vira a fonte, com publicação versionada, e uma rotina exporta o JSON do município por versão para o cache offline. Antes disso, conferir a igualdade dos dois com um teste.
3. **Fase 1 — "Vite + TypeScript" e "converter".**
   - **O que diz o parecer:** "Reescrever o app num framework, ou converter tudo para TypeScript de uma vez" (§8, o que não fazer).
   - **Compatibilidade:** o roteiro já fala em *strangler* e `allowJs`, então é compatível se a regra for **um módulo por vez, sem framework de UI**, seguindo os padrões do `importador.js` (puro) e do `integracoes.js` (contexto injetado).
   - **Requisitos do build:** manter URLs estáveis para o supabase-js e o Lucide (testes) e para os arquivos do SW, ou ajustar os testes antes.
4. **Fase 3 — "Interface `ProvedorAssinatura` e integração com provedor externo PAdES".**
   - **Hoje:** o desenho atual (assinar fora com gov.br/ICP, conferir no servidor) foi escolhido de propósito.
   - **O que diz o parecer:** o passo moderno é a **API de Assinatura gov.br** dentro do app, que depende de credencial pedida por gestor público e de domínio oficial (§6, itens 4 e 5). Também alerta contra assinatura "própria" e certificado A1 no servidor (§8).
   - **Recomendação:** a interface faz sentido, mas o 1º provedor deve ser o gov.br, e só depois que o município obtiver a credencial.
5. **Fase 3 — "API REST OpenAPI".**
   - **Hoje:** o contrato v2 (JSON Schema, HMAC por conector) é o contrato **com o executor do município**, e não deve ser trocado.
   - **Recomendação:** a API pública nova deve ser uma camada à parte (com escopos e chave por município) e gerar OpenAPI, reaproveitando os esquemas.
6. **Fase 4 — "IA desacoplada: interface `ProvedorIA` com implementação Gemini".**
   - **Hoje:** a interface já existe, com Anthropic como padrão no kit (`deploy/docker-compose.dfp.yml`) e o Gemini como alternativa.
   - **O que falta:** escolher e desligar **por município** (D-09) e medir antes de trocar de modelo (parecer, item 14 e §8).
7. **Fase 5.2 — "Defesa e recurso online pelo autuado".**
   - **Hoje:** o contencioso v3 pressupõe protocolo registrado pela chefia, e há pareceres pendentes (postagem × recebimento, R3). Defesa online muda o rito ⚖️.
   - **Recomendação:** depende de parecer da procuradoria antes de virar código.
8. **Fase 6 — "2FA para administradores".**
   - **O que diz o parecer:** pede TOTP obrigatório **já** (Prioridade 0), por papel, inclusive para quem pontua produtividade.
   - **Recomendação:** antecipar para antes da Fase 1 (é pequeno e reduz o risco de todas as fases seguintes).

---

## 8. Recomendações para as próximas fases

**Ordem sugerida** (esforço estimado):

1. **Fechar a Fase 0 com redes de proteção baratas (P):**
   - teste genérico de invariantes do catálogo e de isolamento entre municípios (D-13);
   - CSP com `report-uri`/`report-to` ainda em Report-Only (D-01);
   - tratador global de erro com registro mínimo, sem dado pessoal (D-07, início);
   - CI rodando ao menos banco + Deno + Node + `run_sw` (falta só o repositório).
2. **Itens P1 do parecer antes de ampliar o uso (P/M):**
   - TOTP obrigatório para administradores e chefia (item 2);
   - meios de ciência por tipo de ato (item 1, conforme parecer da procuradoria);
   - validador honesto (item 4);
   - hora do servidor no certificado (item 3);
   - trilha sem teto (item 7);
   - tirar os cabeçalhos de confirmação de leitura do e-mail (item 13).

   São pequenos, isolados e não dependem da modularização.
3. **Fase 1 em fatias verticais pequenas, com os testes de tela como guarda:**
   1. `infra/` puro (validadores, vigência, numeração) com Vitest;
   2. armazenamento local e **uma só fila offline** (D-05), cifrando também o cache de demandas (D-04);
   3. `auth/`;
   4. a seguir, as telas.

   **Reaproveitar** `loadLib` (versão + SRI), o padrão de contexto do `integracoes.js` e o extrator puro do `importador.js`.
   **Antes do build:** ponto de injeção do cliente Supabase para os testes e manifesto do SW gerado.
   **Trazer para o próprio domínio** SheetJS e Tesseract (worker, núcleo e `por.traineddata`) (D-03), e então aplicar a CSP.
   **Separar as páginas públicas** (validador, confirmação, portal) num HTML leve (parecer, item 21; D-08).
4. **Fase 2 reduzida a consolidação (M, não G):**
   - ADR "município = `dfp_tenants`/`tenant_id`" (7.8, item 1);
   - CNPJ e IBGE num lugar;
   - unidades de referência e histórico de normas;
   - exportação do JSON jurídico a partir do banco;
   - telas para as funções operacionais sem tela (D-11, D-27);
   - assistente de município (D-25).
5. **Fase 3 só no que falta:**
   - OpenAPI da API pública;
   - assinatura no app pela API gov.br, quando houver credencial;
   - revogação (decidir o motor);
   - hash do PDF no servidor;
   - layouts genéricos de tributário.

   Não mexer no contrato v2 nem no agente sem necessidade.
6. **Fase 4:**
   - restauração testada por script (D-20);
   - observabilidade (D-21);
   - IA por município (D-09);
   - `SOBERANIA_DADOS.md` a partir da seção 5;
   - geocodificação e mapa configuráveis (D-10);
   - lockfile e versões fixas nas Edge Functions (D-14).
7. **Fase 5:**
   - começar pelas **telas da 2.15** (banco pronto e testado, D-12);
   - depois, rota com prioridade e mapa de calor por bairro;
   - denúncia pública e defesa online só depois do parecer ⚖️ e da página pública leve.
8. **Fase 6:**
   - axe nos testes de tela existentes;
   - varredura de dependências no CI;
   - teste de carga com volume de 500 mil habitantes (revisar o limite de 5.000, D-06);
   - documentação comercial a partir dos manuais existentes.

**Riscos transversais:**
- (i) regressão no uso **offline em campo**: toda mudança em armazenamento local precisa de teste de migração dos dados já guardados no aparelho;
- (ii) **publicação conjunta** de app, banco, funções e agente (a 2.14 já exige);
- (iii) dependência de **decisões jurídicas** pendentes (ciência eletrônica, defesa online, produtividade);
- (iv) **testes de tela com cliente simulado**: complementar com um teste de fumaça contra um Supabase local real antes de cada publicação.

**O que reaproveitar sem reescrever:**
- isolamento multi-município e módulos;
- trava do sandbox;
- contrato v2, agente e simulador do SEI;
- conferência de assinatura no servidor;
- fila cifrada e talão offline;
- `loadLib` com versão e SRI;
- kit `deploy/`;
- a bateria SQL de 1.242 verificações;
- o padrão de revisão independente com mutação usado na 2.14.

---

## Anexos

- `docs/diagnostico/BANCO-CATALOGO.md`: catálogo completo (tabelas, políticas, funções, gatilhos, armazenamento, planos e módulos, sequências), gerado.
- `scripts/diagnostico/catalogo-banco.sh` e `catalogo-banco.sql`: geram o anexo num Postgres **local** (nunca no projeto real):
  `PGHOST=/tmp PGPORT=5433 PGUSER=postgres bash scripts/diagnostico/catalogo-banco.sh`
- `docs/adr/0000-modelo.md` e `docs/adr/ADR-001-pilha-atual.md`.
