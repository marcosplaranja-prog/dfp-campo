# DFP Campo — Roteiro de evolução para produto comercial

> **Como usar:** salve este arquivo na raiz do projeto como `docs/ROTEIRO_EVOLUCAO.md` e, no Claude Code, diga:
> "Leia `docs/ROTEIRO_EVOLUCAO.md` e execute a Fase 0. Ao terminar cada fase, pare e me mostre o resumo antes de seguir."

---

## Modelo e esforço por fase

Cada fase abaixo indica o **modelo** e o **nível de esforço** a usar no Claude Code. Ajuste antes de começar a fase:
- modelo: `/model opus` ou `/model fable` (ou `sonnet` para as tarefas de documentação);
- esforço: `/effort high` ou `/effort max` (ou `/effort medium` para documentação).

Regras:
1. **Antes de começar cada fase**, o Claude deve informar o modelo e o esforço recomendados para ela e pedir que eu confirme a troca, se necessário. O Claude não muda o próprio modelo; quem muda sou eu.
2. **Nunca abaixo de esforço alto** em código que mexa com banco, regras de acesso, autenticação, auditoria, migração de dados ou dados pessoais.
3. **Revisão de segurança independente:** nas fases marcadas com 🔒, ao final, abra uma **sessão nova** com **Opus 5.5 em esforço máximo** e peça apenas: "Revise as mudanças da Fase N com foco em segurança, regras de acesso (RLS), LGPD e possíveis regressões. Não altere nada; liste os problemas por gravidade." Corrija os problemas na sessão da fase antes de dar a fase por concluída.
4. **Se o Opus errar a mesma tarefa duas vezes** com o contexto certo, passe essa tarefa para o **Fable 5.2 em esforço alto**, em vez de aumentar o esforço indefinidamente.
5. O Fable custa mais por uso. Use-o só onde está indicado ou no caso da regra 4.

---

## Contexto para o Claude

Você vai evoluir o **DFP Campo v2**, sistema de fiscalização de posturas da SMF/FIPO de Niterói, para que ele possa ser **vendido a outros municípios**. O sistema já funciona em produção. Ele não pode quebrar.

Estrutura atual (confirme lendo o repositório antes de qualquer mudança):

```
app/                      PWA (index.html único, config.js, sw.js, manifest, data/base-juridica.json, _headers)
supabase/migrations/      migração de segurança v2 (idempotente)
supabase/functions/       ler-documento · validar-documento · despachar-webhooks
supabase/seed/            carga de servidores (CONFIDENCIAL)
supabase/tests/           40 testes de segurança (Postgres local)
tests/e2e/                17 testes ponta a ponta + 1 de PWA offline
scripts/, docs/
```

Pilha: Supabase (Postgres + RLS + Auth + Storage + Edge Functions), Gemini 2.5 Flash (API paga), Tailwind, pdf-lib, SheetJS, pdf.js, Tesseract.

### O que está sendo corrigido

| Ponto fraco | Fase |
|---|---|
| Front-end concentrado num único `index.html` | 1 |
| Legislação, valores e documentos amarrados a Niterói | 2 |
| Sem integração com tributário, protocolo e assinatura ICP-Brasil | 3 |
| Dependência de uma pessoa e de fornecedores estrangeiros | 4 |
| Falta de itens exigidos em edital (acessibilidade, LGPD, SLA, manuais) | 6 |

| Oportunidade | Fase |
|---|---|
| Plataforma configurável por município | 2 |
| Outras fiscalizações (sanitária, obras, ambiental, ISS) | 5 |
| Portal do cidadão (denúncia, acompanhamento, defesa online) | 5 |
| Inteligência de dados (mapa de calor, rotas, metas) | 5 |
| Hospedagem soberana / instalação no servidor do município | 4 |

---

## Regras obrigatórias (valem para todas as fases)

1. **Nada de regressão.** Antes de cada fase, rode todos os testes e registre o resultado. Ao fim da fase, todos os testes antigos devem passar, mais os novos que você criar.
2. **Uma fase por vez, um branch por fase** (`fase-1-modularizacao`, etc.). Commits pequenos e descritivos em português.
3. **Planeje antes de mexer.** No início de cada fase, escreva o plano em `docs/fases/FASE_N.md` (arquivos afetados, migrações, riscos, como reverter) e **pare para eu aprovar**.
4. **Banco de dados:**
   - Toda mudança de esquema é uma migração nova, idempotente e com reversão documentada.
   - Nunca rode migração nem script de teste contra o projeto Supabase real. Use Postgres local ou o projeto de homologação.
   - Toda tabela nova nasce com RLS ligada e testes de segurança correspondentes em `supabase/tests/`.
5. **Preserve o que já é diferencial:**
   - Funcionamento offline (PWA, IndexedDB, fila criptografada, sincronização com resolução de conflitos).
   - Confirmação humana obrigatória do enquadramento sugerido pela IA, com registro da sugestão e da revisão.
   - Aviso `fundamentacao_suficiente` quando a lei não sustenta o enquadramento.
   - Rastreabilidade de todas as ações e validação pública de documentos.
6. **Dados pessoais:** nunca leia, copie, versione ou envie para fora o arquivo `supabase/seed/*CONFIDENCIAL*`. Use dados fictícios em testes e exemplos.
7. **Segredos:** nada de chave, senha ou token no código. Tudo via `config.js` por ambiente ou `supabase secrets`.
8. **Ao terminar cada fase:** atualize `CHANGELOG.md`, a documentação afetada e me entregue um resumo com: o que mudou, testes (antes/depois), riscos pendentes e o que precisa de ação minha (ex.: configurar algo no painel do Supabase).

---

## Fase 0 — Diagnóstico e base de segurança

> **Modelo:** Opus 5.5 · **Esforço:** alto

Objetivo: entender o estado real e criar a rede de proteção para as próximas fases.

- Leia o repositório inteiro e produza `docs/DIAGNOSTICO.md` com: mapa de módulos/funções do `index.html`, tabelas e políticas RLS, funções do servidor, dependências externas, dívidas técnicas encontradas.
- Rode todas as suítes de teste e registre o resultado como linha de base.
- Crie **integração contínua** (GitHub Actions) que, a cada push, rode: testes de segurança do banco (Postgres em container), testes ponta a ponta (Chrome headless) e o teste offline do PWA.
- Adicione verificação de qualidade: ESLint + Prettier, sem alterar comportamento.
- Crie `docs/adr/` (registros de decisão de arquitetura) e escreva o ADR-001 explicando a pilha atual.

**Critério de pronto:** CI verde, diagnóstico escrito, nenhum comportamento alterado.

---

## Fase 1 — Modularização do front-end

> **Modelo:** Opus 5.5 · **Esforço:** alto · 🔒 revisão de segurança ao final (CSP, carregamento de bibliotecas, Service Worker)

Objetivo: sair do `index.html` único sem reescrever tudo de uma vez (padrão *strangler*: módulo por módulo).

- Introduza **Vite + TypeScript** (modo estrito gradual: `allowJs` no começo).
- Extraia, nesta ordem, para `app/src/`:
  1. `config/` e `infra/` (cliente Supabase, carregamento de bibliotecas sob demanda, armazenamento IndexedDB, fila offline, criptografia);
  2. `auth/` (login, primeiro acesso, modo offline com PBKDF2);
  3. `juridico/` (base jurídica, enquadramento, IA);
  4. `fiscalizacao/` (fichas, fotos, documentos, rota do dia, reincidência);
  5. `documentos/` (geração de PDF, numeração, validação);
  6. `gerencial/` (painéis e relatórios);
  7. `ui/` (componentes reutilizáveis).
- Após cada extração, rode os testes ponta a ponta. Se quebrar, corrija antes de extrair o próximo.
- Hospede as bibliotecas no próprio domínio (sem CDN) com SRI e passe a CSP de *Report-Only* para **aplicada**, depois de verificar que não há violações.
- Mantenha o Service Worker funcionando com os arquivos gerados pelo build (ex.: Workbox ou manifesto de precache gerado).
- Adicione testes unitários (Vitest) para regras de negócio puras: cálculo de valores por vigência, numeração, reincidência, validações.

**Critério de pronto:** `index.html` reduzido a casca; mesmos testes passando; teste offline passando; CSP aplicada.

---

## Fase 2 — Plataforma multimunicípio

> **Modelo:** Fable 5.2 · **Esforço:** alto · 🔒 revisão de segurança ao final (isolamento entre municípios). Fase mais longa e de maior risco: reescreve o banco e as regras de acesso.

Objetivo: um mesmo sistema atende vários municípios, cada um com sua legislação e identidade, **sem alterar código**.

### 2.1 Isolamento por município (multi-tenant)
- Crie a tabela `dfp_municipios` (nome, UF, código IBGE, CNPJ, brasão, cores, domínio, configurações).
- Adicione `municipio_id` em todas as tabelas de negócio. Migre os dados existentes para o município **Niterói** (primeiro tenant).
- Reescreva as políticas RLS para que nenhum usuário enxergue dados de outro município, nem por erro de consulta. Crie testes de segurança específicos de vazamento entre municípios.
- O `config.js` passa a identificar o município pelo domínio ou por parâmetro de implantação.

### 2.2 Base jurídica configurável
- Leve normas, artigos, catálogo de infrações, tabela de valores (com vigência) e unidades de referência (ex.: UFINIT, UFIR municipal) para **tabelas no banco**, por município, com versionamento e histórico de alterações.
- Crie uma tela de **administração jurídica**: cadastrar/editar normas e infrações, importar planilha (modelo CSV/XLSX fornecido pelo sistema), publicar nova versão com data de vigência.
- O `base-juridica.json` passa a ser **gerado** a partir do banco para uso offline (cache por município e versão).
- O enquadramento por IA deve usar apenas a base do município do usuário.

### 2.3 Documentos e fluxos configuráveis
- Modelos de documentos (auto de infração, notificação, intimação, despacho) com campos variáveis e cabeçalho do município, editáveis pelo administrador.
- Numeração configurável por município (prefixo, ano, sequência).
- Prazos (defesa, recurso, cumprimento) parametrizáveis.

### 2.4 Implantação de novo município
- Crie um assistente de implantação (tela ou script): cria o município, administrador inicial, importa a legislação e os servidores (via planilha), aplica identidade visual.
- Documente em `docs/IMPLANTACAO_NOVO_MUNICIPIO.md`. Meta: um município novo operando em **até 1 dia** de configuração.

**Critério de pronto:** município fictício "Cidade Teste" criado só por configuração, com legislação própria, sem enxergar nada de Niterói, e Niterói funcionando como antes.

---

## Fase 3 — Integrações

> **Modelo:** Opus 5.5 · **Esforço:** alto · 🔒 revisão de segurança ao final (API, chaves de integração, assinatura digital)

Objetivo: o auto de infração deixa de terminar na fiscalização e vira processo e receita.

- Crie uma **API REST documentada** (OpenAPI 3) com autenticação por chave de integração por município e escopos (leitura, escrita).
- Crie uma camada de **adaptadores** (`supabase/functions/integracoes/`), um por destino, todos configuráveis por município:
  - **Tributário / dívida ativa:** exportação de autos não pagos e multas em layout configurável (CSV, TXT posicional ou chamada de API), com retorno de status (pago, inscrito em dívida).
  - **Cadastros municipais:** consulta a cadastro imobiliário (inscrição do imóvel) e mobiliário (CNPJ, alvará), com cache e funcionamento degradado se o serviço estiver fora.
  - **Protocolo eletrônico:** abertura e consulta de processos.
  - **Consulta de CNPJ** em fonte pública.
- **Assinatura digital ICP-Brasil:** defina uma interface `ProvedorAssinatura` e implemente a integração com um provedor externo de assinatura (PAdES). **Não implemente criptografia de assinatura por conta própria.** Mantenha a assinatura atual como alternativa.
- **Login gov.br** como opção adicional de autenticação (avaliar e documentar; implementar se viável).
- Reaproveite e amplie os webhooks existentes (`despachar-webhooks`) para eventos de integração.
- Toda integração registra log de envio, resposta e erro, com reprocessamento.

**Critério de pronto:** OpenAPI publicado, adaptador de dívida ativa funcionando com layout de exemplo, interface de assinatura com um provedor integrado em homologação, testes de cada adaptador com serviços simulados.

---

## Fase 4 — Continuidade, portabilidade e soberania

> **Modelo:** Opus 5.5 · **Esforço:** alto para infraestrutura, backup e IA desacoplada · Sonnet 5.5 · **Esforço:** médio para os documentos (`ARQUITETURA`, `ONBOARDING_DEV`, `RUNBOOKS`, `SOBERANIA_DADOS`)

Objetivo: o sistema não depende de uma pessoa nem de um fornecedor específico.

- **Documentação para outro desenvolvedor assumir:** `docs/ARQUITETURA.md` (com diagramas), `docs/ONBOARDING_DEV.md` (do zero ao ambiente rodando em menos de 1 hora), `docs/RUNBOOKS/` (incidentes comuns, restauração de backup, rotação de chaves, troca de servidor de e-mail).
- **Portabilidade de infraestrutura:**
  - Garanta que tudo roda também em **Supabase auto-hospedado** (Docker) e documente a instalação em nuvem brasileira ou no data center do município.
  - Evite recursos exclusivos da nuvem Supabase; onde não der, documente a alternativa.
  - Infraestrutura como código (docker-compose para auto-hospedagem; scripts de provisionamento).
- **IA desacoplada:** crie a interface `ProvedorIA` com implementação Gemini e espaço para outros provedores. O município deve poder **desligar a IA** e usar só o catálogo. Documente onde os dados são processados.
- **Backup e restauração** automatizados e **testados** (script que restaura em ambiente limpo e roda os testes).
- **Observabilidade:** registro centralizado de erros, métricas de disponibilidade e tempo de resposta, página de status.
- Documento `docs/SOBERANIA_DADOS.md`: onde cada dado fica, quem o processa, como migrar para hospedagem nacional.

**Critério de pronto:** sistema instalado do zero em ambiente auto-hospedado seguindo só a documentação; restauração de backup testada; IA desligável por município.

---

## Fase 5 — Novos módulos

> **Modelo:** Opus 5.5 · **Esforço:** alto · 🔒 revisão de segurança ao final (portal do cidadão é público e recebe dados pessoais)

### 5.1 Outras fiscalizações
- Generalize o conceito de **tipo de fiscalização** (posturas, vigilância sanitária, obras, meio ambiente, ISS) com: base jurídica própria, formulários de campo configuráveis (campos, fotos e checklists obrigatórios), documentos e prazos próprios.
- Posturas continua sendo o tipo padrão e deve funcionar exatamente como antes.

### 5.2 Portal do cidadão
- Área pública separada do app do fiscal:
  - **Denúncia** com foto, localização e opção de anonimato; proteção contra abuso (captcha, limite por IP/dispositivo); triagem pelo gestor antes de virar ação fiscal.
  - **Acompanhamento** por número de protocolo.
  - **Defesa e recurso online** pelo autuado, com anexos e prazo controlado, entrando no fluxo do gestor.
  - Validação pública de documentos (já existe; integrar ao portal).
- LGPD: coleta mínima, aviso de privacidade, retenção definida, dados do denunciante nunca visíveis ao autuado.

### 5.3 Inteligência de dados
- **Mapa de calor** de infrações e denúncias por tipo, período e bairro.
- **Roteirização otimizada** de visitas a partir da rota do dia (ordem de visitas por distância e prioridade).
- **Metas e produtividade** por fiscal e equipe, com painel para o gestor.
- **Indicadores de arrecadação:** autos emitidos × pagos × inscritos em dívida (depende da Fase 3).
- Exportação de dados abertos (sem dados pessoais) para transparência.

**Critério de pronto:** um tipo novo (ex.: vigilância sanitária) configurado sem código novo de regra de negócio; portal com denúncia → triagem → ação fiscal funcionando ponta a ponta; mapa e rota otimizada operando com dados fictícios.

---

## Fase 6 — Pronto para licitação

> **Modelo:** Opus 5.5 · **Esforço:** alto para acessibilidade, segurança, LGPD em código e testes de carga · Sonnet 5.5 · **Esforço:** médio para a documentação comercial e os manuais

Objetivo: atender o que editais e equipes técnicas das prefeituras costumam exigir.

- **Acessibilidade:** conformidade com WCAG 2.1 nível AA e eMAG. Rode auditoria automatizada (axe) nos testes ponta a ponta e corrija.
- **LGPD:** modelo de Relatório de Impacto (RIPD), registro das operações de tratamento, política de retenção e descarte por tipo de dado, atendimento a pedidos do titular (consulta e correção), trilha de auditoria de acesso a dados pessoais.
- **Segurança:** relatório de testes de segurança, política de senhas, autenticação em dois fatores para administradores, varredura de dependências no CI.
- **Desempenho:** testes de carga simulando um município de 500 mil habitantes; registre os resultados.
- **Documentação comercial e técnica** em `docs/comercial/`:
  - lista completa de funcionalidades por módulo (útil para responder a termos de referência);
  - requisitos técnicos de implantação;
  - modelo de SLA (disponibilidade, tempo de resposta a chamados, janelas de manutenção);
  - manual do usuário (fiscal), manual do gestor e manual do administrador;
  - notas de versão e política de versionamento.

**Critério de pronto:** auditoria de acessibilidade sem erros graves, documentação completa, teste de carga registrado.

---

## Fora do escopo do código

Estes pontos **não** são tarefa do Claude e devem ser resolvidos por mim com advogado e contador:
- titularidade do software e eventual termo com a Prefeitura de Niterói;
- abertura de empresa, enquadramento tributário e participação societária compatível com o estatuto do servidor;
- registro do programa no INPI;
- contratos de licença, termos de uso e preços.

Se alguma tarefa técnica depender de uma dessas decisões, pare e me avise.
