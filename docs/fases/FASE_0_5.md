# Fase 0.5 — Correções urgentes antes da Fase 1 (PLANO para aprovação)

> Origem: diagnóstico da Fase 0 (`docs/DIAGNOSTICO.md` §6.6 e as auditorias em `docs/diagnostico/`). Branch: `fase-0-5-correcoes-urgentes`.
> Versão resultante: **2.14.1** (correção; nenhuma funcionalidade nova).
> **Situação: CONCLUÍDA.** Plano aprovado em 03/12/2026; ajustes de uso em campo pedidos pelo cliente incluídos; **publicada na demonstração (homologação) em 04/12/2026** com a aprovação do cliente (registro em `docs/IMPLANTACAO.md`, seção v2.14.1).

## Modelo e esforço

| | Recomendado | Sessão atual | Troca? |
|---|---|---|---|
| Implementação | Opus 5.5, esforço **alto** (mexe em dados pessoais, armazenamento, sincronização e banco: regra 2 do roteiro) | Opus 5.5, extra-alto | Não |
| Revisão de segurança 🔒 ao final | Opus 5.5, esforço **máximo**, em contexto novo e independente, só listando problemas (regra 3) | — | Feita por um revisor separado, sem o histórico desta sessão |

## Linha de base

A da Fase 0, em `docs/fases/FASE_0_LINHA_DE_BASE.md`: SQL 1.242; Deno 176; importador 40; agente 45; 13 suítes de tela com 191 verificações; ponta a ponta 8/51. É rodada de novo antes de começar e registrada aqui.

## Escopo: só o que é perda, vazamento ou erro grave causado pelo sistema

### A. Perda e vazamento de dados no aparelho

| Id | Problema | Correção |
|---|---|---|
| **QA-1** | A ficha nova some se a sincronização automática cruzar a primeira gravação; "Rascunho salvo!" sem nada salvo | Registro prévio: a ficha entra na fila **antes** do envio e só sai com resposta confirmada. A mesclagem nunca descarta ficha local sem versão do servidor nem ficha com envio em andamento. A ficha que não é encontrada vira erro visível. A fila não descarta item órfão em silêncio. |
| **APP-CONF-1** | A ficha pendente de um usuário aparece para o próximo e é gravada no município dele | Armazenamento local **separado por município + servidor**: chave do estado, fila, talão, evidências e índice de documentos. Cada registro local leva o dono carimbado. Sincronização, fila e tela da fila ignoram o que não é do usuário atual. O logout com pendências oferece "Enviar agora" ou "Manter para quando EU voltar". **No servidor:** `dfp_salvar_demanda` recusa `fiscalId` e coordenação de outro município. |
| **APP-CONF-5** | Fotos anexadas se perdem; a foto removida volta | Gravação da foto confirmada antes de indicar sucesso, sem corrida entre anexos, e remoção persistida. |
| **Migração dos dados já guardados** | Aparelhos com dados no formato antigo | Na primeira entrada do dono, o conteúdo antigo passa para a chave separada. Itens de outro dono ficam **isolados** até ele entrar e nunca aparecem para terceiros. Nada é apagado sem envio confirmado. |

### B. App preso ou inutilizável em campo

| Id | Problema | Correção |
|---|---|---|
| **APP-CONF-3** | A fila não tem tela no celular | Acesso visível à fila em qualquer largura, com contagem, motivo de cada item e ações. |
| **APP-CONF-6** | Depois de um 503, o app não abre sem sinal | O service worker nunca guarda resposta de erro como página do app. |
| **APP-CONF-7** | "Sinal sem internet" desloga e não entra no modo campo | Falha de rede ou tempo esgotado não é tratada como sessão inválida. Entra no modo campo com o último acesso válido. |
| **APP-CONF-8** | Chamadas sem tempo-limite; "Aguardando emissão" eterno | Tempo-limite nas chamadas, com mensagem e retomada. |

### C. Documento errado

| Id | Problema | Correção |
|---|---|---|
| **APP-ERR-1** | Ato inválido (CNPJ com dígito errado, data futura) recebe número oficial; o PDF recusado abre como válido | O aparelho confere as **mesmas regras do servidor** antes de numerar. O PDF recusado nunca é mostrado como válido. |
| **APP-ERR-2** | A ficha já validada pode ser editada e fica em recusa eterna | Ficha validada fica só para leitura, com o motivo. |
| **APP-ERR-5** | Toque duplo grava dois despachos | Botão travado durante o envio e chave de idempotência. |
| **APP-ERR-6** | Campo inválido em seção recolhida faz o botão não fazer nada | Abre a seção, rola até o campo e mostra a mensagem. |
| **APP-ERR-10** | Emoji ou letra fora do Latin-1 corrompe o PDF oficial | Normalização do texto para o PDF, sem perder o original no registro. |

### D. Banco

| Id | Problema | Correção |
|---|---|---|
| **SRV-1** | Painel do gestor com mais de 60 s com 40 mil fichas | Índice em `dfp_documentos(demanda_id)` e o que mais a medição mostrar; meta abaixo de 1 s. |
| **SRV-2** | Trava única da auditoria por município causa deadlock | Ordem de trava consistente, ou trava mais fina, sem perder o encadeamento da trilha. Teste de concorrência. |

### E. Rede de proteção (para as correções não voltarem)

- **Telemetria de erros do cliente (LGPD):**
  - tabela e RPC de registro, com versão, tela, código e hora;
  - **sem** CPF, nome, e-mail nem conteúdo da ficha;
  - captura global no app;
  - painel simples para o administrador;
  - expurgo automático.
- **Testes novos:**
  - as reproduções das auditorias viram suítes automáticas: QA-1, CONF-1 (vazamento entre usuários e municípios), CONF-3, CONF-5, CONF-6, CONF-7, ERR-1 e ERR-10;
  - testes que **matem as 7 mutações** que passavam (QA-2);
  - teste de concorrência do SRV-2;
  - teste de volume do SRV-1.
- **Portas e banco configuráveis** nas suítes de tela, para não colidirem.

## Fora desta fase (vão para as fases do roteiro)

- **Fase 1:** troca do `localStorage` por IndexedDB com fila e sincronização reescritas (CONF-2, 4, 9 e 11; desempenho das listas).
- **Fase 6:** acessibilidade (alvos, contraste, axe).
- **Itens do parecer** (segundo fator, validador honesto, meios de ciência por ato): seguem a decisão anterior. Se você quiser antecipar algum, é só dizer.

## Arquivos afetados

- `app/index.html` (armazenamento local, fila, sincronização, logout, validação antes de numerar, PDF, emissão);
- `app/sw.js`;
- `app/novidades.json` (entrada 2.14.1);
- **migração nova** `supabase/migrations/20261215000100_correcoes_urgentes.sql`: `dfp_salvar_demanda`, índices, trava da auditoria e telemetria;
- teste SQL novo `supabase/tests/21_*`;
- `tests/e2e/` (suítes novas e portas configuráveis);
- `scripts/ci-local.sh` e `.github/workflows/ci.yml` (suítes novas);
- CHANGELOG e documentação afetada.

## Riscos e reversão

| Risco | Como trato |
|---|---|
| Perder dado já guardado nos aparelhos ao separar o armazenamento | Migração na primeira entrada do dono, sem apagar nada não enviado. Teste com o formato antigo cheio, inclusive de outro dono. |
| Regressão na sincronização | Todas as suítes atuais, mais as novas, mais as mutações. A Fase 1 reescreve essa parte de forma completa. |
| A recusa nova no servidor (`fiscalId` de outro município) quebrar um uso legítimo | Cobre só o que nunca deveria acontecer. Conferido contra o histórico de chamadas das suítes. |
| Trava da auditoria | Teste de concorrência antes e depois, e conferência da cadeia de hash. |

**Reversão:**
- App: voltar ao pacote 2.14.0 (commit `088a645` em `master`, marcado com a tag local `v2.14.0`; o envio de tags ao GitHub está bloqueado nesta sessão).
- Banco: a migração é idempotente e traz o script de reversão comentado (índices, função anterior, tabela de telemetria).

**Publicação:**
- Nada é publicado sem a sua aprovação no fim da fase.
- Na demonstração (homologação), com o mesmo procedimento seguro da 2.14.
- Produção nunca é tocada.

## O que preciso de você

- **Aprovar este plano.**
- Responder, quando puder: a produção de Niterói (`dfp-campo-fipo`) roda este código? Se rodar, recomendo publicar a 2.14.1 lá logo depois da homologação. Essa publicação seria feita por você ou pela TI.

## Resultado (04/12/2026)

- **Revisão de segurança independente 🔒 (regra 3 do roteiro):** cinco rodadas, sem o histórico desta sessão; cada achado foi corrigido
  com teste que falha antes e passa depois. A última rodada declarou a versão **apta para homologação**, sem achado alto ou médio aberto.
  - 1ª rodada: 13 achados (1 alto). 2ª: 8 (1 alto, XSS pelo id da ficha). 3ª: 1 alto (XSS por latitude/longitude, existente desde a
    v2.0), 1 médio (CI em checkout limpo), 2 baixos. 4ª: 1 baixo. 5ª: 1 baixo (pasta terminada em espaço), corrigido.
  - Itens conhecidos que ficam para as fases seguintes: `docs/IMPLANTACAO.md`, seção v2.14.1.
- **Testes (CI do GitHub verde):** suíte SQL com 1.461 verificações (1.208 sem a migração da 2.15); 15 suítes de tela com 312
  verificações; 8/8 mutações mortas; Deno, importador, agente, lint e novidades.
- **Publicação:** só a migração `20261215000100_correcoes_urgentes.sql` (a `20261214000100`, de produtividade, é da 2.15) e o app 2.14.1.
  Conferido na demonstração (somente leitura): nenhum dado existente fora das regras novas.
