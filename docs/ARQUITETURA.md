# Arquitetura e modelo de segurança — DFP Campo v2

## Princípio

**O navegador não decide nada que importe.** Na v1, login, papéis, numeração, auditoria e integridade rodavam no aparelho e podiam ser alterados pelo console. Na v2:

- o Supabase Auth autentica;
- o Postgres autoriza (RLS) e aplica as regras de negócio;
- as Edge Functions guardam os segredos.

O app cuida da experiência de uso e do trabalho offline.

```mermaid
flowchart LR
  subgraph Aparelho do fiscal (PWA)
    UI[index.html] --- SW[Service Worker<br/>app + base jurídica em cache]
    UI --- IDB[(IndexedDB<br/>fila AES-GCM + fotos)]
    UI --- TAL[Talão digital<br/>faixas reservadas]
  end
  UI -- JWT do usuário --> AUTH[Supabase Auth]
  UI -- RPC / select (RLS) --> PG[(Postgres<br/>RLS + gatilhos + funções)]
  UI -- upload gravação única --> ST[(Storage privado<br/>dfp-documentos / dfp-evidencias)]
  UI -- JWT --> LD[Edge: ler-documento<br/>IA + e-mail oficial]
  CID[Cidadão / QR Code] --> VD[Edge: validar-documento<br/>público, nº + código]
  LD --> GEM[Gemini API]
  LD --> RES[Provedor de e-mail]
  PG -- outbox --> WH[Edge: despachar-webhooks<br/>HMAC + reenvio] --> EXT[SEI / BIC / sistemas]
  VD --> PG
  LD --> PG
```

## Camadas de proteção

| Ameaça (v1) | Mitigação (v2) | Onde |
|---|---|---|
| Virar admin editando o `localStorage` | Sessão = JWT do Supabase Auth; papel lido do banco | `app.*_atual()`, RLS |
| Login sem senha (modal oculto), senha provisória = matrícula | Modal removido; 1º acesso por código no e-mail; senha ≥ 10, nunca guardada no aparelho | migração §3, `03_auth` |
| Banco aberto (`using (true)` + `grant all to anon`) | RLS por município, papel e coordenação; `anon` só acessa o validador | migração §14, §17 |
| Leitura de `senha_hash` de todos | Sem senhas no banco do app; `dfp_usuarios` fechada e zerada | migração §1 |
| PDFs públicos, com caminho previsível, sobrescrevíveis | Buckets privados; pasta por município; sem UPDATE/DELETE; links assinados de 10 min | migração §15 |
| Disparo de e-mail "oficial" por qualquer pessoa | Edge exige JWT de servidor ativo; PDF lido do storage (não enviado pelo cliente); texto fixo; limite por hora; comprovante com hash | `ler-documento` |
| Validador aceitava código vazio e comparava no navegador | Código obrigatório (10 caracteres aleatórios, ~50 bits); conferência no banco; bloqueio após 10 falhas/h por número e 30/h por IP; dados mínimos | `dfp_validar_documento` |
| Numeração duplicada (contador local) e "PENDENTE-OFFLINE" | Contador atômico no banco + talão digital: o número impresso já é o definitivo; reutilização barrada por índice único | §5, `dfp_emitir_documento` |
| "Imutável" que era editável | Sem escrita direta; gatilho bloqueia alterações de conteúdo, exclusão e transições de situação inválidas; retificação por novo ato | §7 |
| Auditoria escrita pelo cliente | Gatilhos no banco registram as mudanças; identidade e horário vêm do servidor; hash SHA-256 encadeado; verificação sob demanda | §4, §13 |
| Segredo HMAC no navegador | Segredo em tabela sem acesso pelo app; assinatura e reenvio no servidor | §11, `despachar-webhooks` |
| Município (tenant) escolhido pelo aparelho | Município vem do cadastro do servidor, na RLS | `app.tenant_atual()` |
| IA com "reincidência" fixa | Contexto real (tipo da ação, histórico, flagrante explícito) + confirmação obrigatória; sugestão e revisão gravadas no documento | `IaEnquadramento`, `ia_sugestao` |
| Fotos no `localStorage` (5 MB) e não enviadas | IndexedDB local + upload para bucket privado por hash (deduplicado e verificável) | `EvidenceStore` |
| Dados locais sobrescritos pela nuvem ao abrir | Envia primeiro o que está pendente, depois mescla; conflito de versão resolvido pelo usuário | `syncDemandasFromCloud` |
| pdf.js com CVE-2024-4367; SheetJS com CVEs | pdf.js 4.10 (ESM) com `isEvalSupported: false`; SheetJS 0.20.3; carga sob demanda | `loadLib`, `loadPdfJs` |

## Fluxos críticos

**Emissão (online ou offline — mesmo caminho):**
1. Consome um número do talão digital, que é uma faixa reservada no servidor para este fiscal.
2. Gera o código verificador com `crypto.getRandomValues`.
3. Monta o PDF já com o número definitivo, o código e o QR.
4. Calcula os hashes e grava tudo na fila criptografada **antes** de qualquer envio.
5. Com rede, envia o PDF ao storage e chama `dfp_emitir_documento`. A função confere se o número é de uma reserva **dele**, se o arquivo existe e foi enviado **por ele**, e repete as validações jurídicas. Depois grava.
6. O registro é idempotente: reenviar o mesmo documento não duplica.

**Controle de concorrência das fichas:** cada ficha tem `versao`. O app envia a versão que conhece. Se outra pessoa gravou antes, o banco devolve `conflito` sem sobrescrever, e o usuário escolhe "manter a minha" (a anterior fica na trilha) ou "usar a do servidor".

**Modo campo offline:** sem rede, o servidor entra com a mesma senha do último acesso online, até 12 horas depois. A verificação usa um hash PBKDF2 com 210 mil iterações guardado no aparelho. Nesse modo nada vai ao servidor: a fila sobe quando a sessão é renovada.

## Modelo de dados (principais)

| Tabela | Conteúdo | Acesso pelo app |
|---|---|---|
| `dfp_tenants`, `dfp_coordenacoes` | Município e estrutura | leitura do próprio município |
| `dfp_servidores` | Diretório (sem senha), vínculo `auth_user_id` | leitura; escrita só admin via RPC |
| `dfp_demandas` | Fichas/demandas, com `versao` | RLS por papel; gravação via `dfp_salvar_demanda` |
| `dfp_documentos` | Intimações e autos (imutáveis) | leitura por RLS; escrita só via RPC |
| `dfp_numeracao`, `dfp_numeracao_reservas` | Contadores e talões | reservas: leitura própria/chefia |
| `dfp_auditoria` | Trilha encadeada | leitura direção/admin (e eventos próprios) |
| `dfp_comunicacoes` | Envios (e-mail, WhatsApp, entrega) com hash | leitura por RLS |
| `dfp_legislacao`, `dfp_tabela_valores` | Base jurídica e valores por vigência | leitura; escrita admin |
| `dfp_conectores`, `dfp_eventos_saida` | Integrações e fila de saída | só admin; segredos inacessíveis |

## Limites conhecidos e próximos passos técnicos

- **Monólito:** o `index.html` caiu de 1,3 MB para ~700 KB porque a base jurídica foi para `data/`. O próximo passo é modularizar com Vite e compilar o Tailwind no build, já que o CDN Play não é recomendado para produção.
- **jsPDF 2.5.1:** mantido por compatibilidade. Atualizar para 3.x exige um teste visual dos PDFs.
- **Assinatura:** a assinatura no canvas continua sendo simples. A integração com a API de assinatura do Gov.br (avançada/qualificada) depende do credenciamento do município.
- **Hash do PDF:** é calculado no aparelho e gravado uma única vez. Para uma prova mais forte, a Edge Function pode recalcular o hash ao receber o arquivo e aplicar carimbo do tempo ICP-Brasil.
- **IA:** os prompts e esquemas da Edge Function seguem o contrato do app, mas precisam de avaliação com casos reais antes do uso amplo. Recomendo um conjunto de ~50 casos de referência revisados pela chefia.
- **Antes de produção:** fazer testes de carga e um pentest externo.
