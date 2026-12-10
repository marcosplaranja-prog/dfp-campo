# Auditoria da retaguarda e da garantia de qualidade — DFP Campo 2.14.0 (+ banco da 2.15 em andamento)

Fase 0 do roteiro (`docs/ROTEIRO_EVOLUCAO.md`, `docs/fases/FASE_0.md`). **Só diagnóstico:** nada foi alterado em `/home/user/dfp`, nenhum
commit, nada de nuvem. Dados 100% fictícios. 03/12/2026, Postgres 16 local (`/tmp:5433`), Chromium sem interface, máquina compartilhada.
`$F` = `/tmp/claude-0/-home-user/7dd4fe6b-aed5-5d96-ac70-e25a9d849518/scratchpad/fase0/auditoria-retaguarda` (todos os scripts e saídas citados).
Não repito o que já está no parecer (§5), na RETAGUARDA-2.14 (§2.2, §7), na CORRECAO-FINAL-2.14 e no PONTA-A-PONTA-2.14; quando um
achado encosta neles, cito o item.

## Resumo

1. **Crítico (QA-1), perda de dado:** ficha nova some do aparelho se a sincronização automática roda durante a 1ª gravação (2 min, volta da câmera,
   reconexão); com a rede caindo nessa hora, perde-se por inteiro, sob o aviso "Rascunho salvo!". Reproduzido sempre; é a "intermitência" do `run_novidades`.
2. **Isolamento sem furo:** 191 RPCs sondadas com ids reais de outro município → 0 vazamento; 526 `SECURITY DEFINER` com `search_path=''`; RLS em 103/103
   tabelas; numeração sem duplicidade com 24 reservas simultâneas.
3. **Retaguarda — 5 altos:** SRV-1 painel do gestor > 60 s com 40 mil fichas (0,8 s com um índice); SRV-2 trava única da auditoria por município (deadlock
   em 6/10 rodadas, fiscal esperando outro); SRV-3 ficha transferida prende o trabalho do fiscal anterior com erro cru; SRV-4 5 rotinas legais (inclui a
   anonimização LGPD) sem agendamento no servidor próprio; SRV-12 rotina mensal 2.15 com 77 s numa transação, travando "Meu mapa" por 63 s.
4. **Retaguarda — 8 médios, 7 baixos:** buscas de 3–7 s com volume, REST direto contornando validações, limites de uso furáveis em paralelo,
   migração fora de transação, backup sem teste de restauração.
5. **Qualidade:** 7 de 8 mutações em fluxos centrais passam pelas suítes (QA-2: conflito ignorado, "Indeferir" que aprova, devolução que valida);
   33 das 126 RPCs do app sem teste de tela, 7 sem teste algum, só 6 com caminho de erro na tela (QA-4); concorrência e volume fora das suítes (QA-5);
   publicação sem portão de testes, sem conferência posterior e sem checar a versão do banco (QA-3).
6. **Primeiro:** QA-1, depois SRV-1/SRV-2; antes da Fase 1, telemetria, testes que matem as mutações e portas configuráveis nas suítes.

## Pontos fortes (com evidência)

- **Isolamento entre municípios sólido.** Sonda automática chamou **todas as 191 RPCs públicas** como admin e como fiscal de Manaus,
  com ids reais de Niterói em todos os argumentos de id e dentro do `p jsonb` (376 chamadas, cada uma numa subtransação desfeita):
  **0 vazamento, 0 gravação** em Niterói (`$F/iso/sonda_isolamento.py`, `$F/iso/sonda_resultado.tsv`, `$F/iso/sonda_alvos.out`).
  A mesma sonda como **outro fiscal do mesmo município** não achou acesso fora do desenho (`$F/iso/sonda_papel_resultado.tsv`).
- **Catálogo limpo:** 526 funções `SECURITY DEFINER` (public + app), **todas** com `search_path=''`; nada executável por `anon` além de
  `dfp_portal_consultar`/`dfp_portal_enviar`; 103/103 tabelas de `public` com RLS; nenhuma vista (`$F/cat_01_secdef.out`, `$F/cat_02_grants.out`).
- **Numeração de documento correta sob concorrência:** 24 reservas de talão simultâneas (6 fiscais × 4) → 24 faixas distintas,
  **0 sobreposição** (`app.alocar_numeros` faz upsert com trava de linha); `unique (tenant_id, numero_doc)`; a retificação dupla é barrada
  pelo gatilho de imutabilidade (`retificado_por_documento_id` de gravação única, `app.documentos_imutaveis`) (`$F/conc/c1_talao.out`).
- **Versão otimista na ficha:** `dfp_salvar_demanda` faz `select … for update` e compara `versao` (`20261128000100_dfp_base.sql:683`);
  conflito vai para a fila com tela de resolução.
- **Migrações:** idempotentes (a suíte aplica 2x) e **as 24 aplicam em transação única** (`psql -1`) sem erro (medido; ver SRV-10).
- **Escape de HTML disciplinado:** 62 interpolações de campos de texto em `innerHTML`; as 10 que a heurística marcou eram montadores já
  escapados (`$F/qa/innerhtml_texto_sem_escape.txt`). Nenhum `onclick=` inline (bom para a CSP da Fase 1).
- **Testes de banco amplos e com caminho negativo:** 1.242 verificações em 33 s, ~670 bloqueios esperados (`deve_falhar` e afins) nos
  arquivos 02–20 (`$F/montagem_banco.log`); ponta a ponta sobre o banco real (ponte `tests/e2e/bridge.py`), não sobre dublê.
- **Edge Functions:** segredo do agendador comparado em tempo constante, HMAC no contrato de integração, limites de corpo em quase todas,
  mensagem genérica "Erro interno." no 500 das públicas, tempo limite em webhooks, Gemini e monitor de leis.

## Medições (método e resultado)

| # | O quê | Método | Resultado | Evidência |
|---|---|---|---|---|
| M1 | Banco do zero | `DFP_TEST_DB=dfp_f0_srv bash supabase/tests/rodar_testes.sh` | exit 0, **1.242 ✓**, 33 s | `$F/montagem_banco.log` |
| M2 | Isolamento | sonda gerada do catálogo (191 RPCs × 2 usuários de Manaus; 1 fiscal de outra coordenação) | 0 vazamento | `$F/iso/` |
| M3 | Concorrência | `dblink`: N sessões reais, barreira por trava consultiva, cada uma como um usuário `authenticated` (`$F/conc/00_harness.sql`) | ver C1–C5 abaixo | `$F/conc/*.out` |
| M4 | Volume | banco `dfp_f0_srv_vol`: 2 municípios, 315 servidores, 50.020 demandas, 200.126 documentos, 132 mil entregas, 100 mil notificações, 601 mil eventos de auditoria (562 MB; carga em 48 s) | tabela abaixo | `$F/vol/carga_volume.sql`, `$F/vol/medir.sh`, `$F/vol/m_*.txt` |
| M5 | Ponta a ponta (cópia do repositório, portas 8871–8876, banco `dfp_f0_qa_e2e`) | 13 suítes, ponte registrando cada chamada | **191 ✓** em ~7,5 min; 2 falhas na 1ª rodada (porta ocupada por outra equipe; a "intermitência" que é o QA-1) e verdes ao repetir | `$F/qa/logs/` |
| M6 | Cobertura | chamadas reais da rodada M5 × referências nos testes SQL/Deno | mapa abaixo | `$F/qa/cobertura_rpcs_uniao.tsv` |
| M7 | Mutações | 8 mutações pontuais no `index.html` da cópia, só as suítes relevantes | 7 de 8 sobreviveram (só M4 foi pega); 1ª rodada do M2 "morta" pela intermitência — repetida, sobreviveu | `$F/qa/mutacoes.py`, `$F/qa/mutacoes_resultado.json` |
| M8 | Manutenibilidade | contagens por texto com conferência manual | ver QA-8 | `$F/qa/manutenibilidade.json`, `$F/qa/rpc_sem_tratamento.txt` |

**Concorrência (M3)**

| Caso | Cenário | Resultado |
|---|---|---|
| C1a | 24 `dfp_reservar_talao` simultâneas | 24 faixas, 0 sobreposição ✔ |
| C1b | 12 reservas simultâneas do mesmo fiscal (limite: 6 em 24 h) | **12 aceitas** ✘ (SRV-14) |
| C3 | 2 fiscais da mesma coordenação pedem férias sobrepostas, lotação = 1 | sequencial: 2º recusado ✔; simultâneo: **5/5 rodadas aceitam os dois** ✘ (SRV-15) |
| C4 | chefia redistribui 40 fichas enquanto o fiscal sincroniza uma delas | **deadlock em 6 de 10 rodadas** (40P01 em ~1 s) ✘ (SRV-2) |
| C5a | transação que gravou 1 ficha e demora 3 s × outro fiscal, outra coordenação, outra ficha | o outro fiscal **esperou 3,0 s** ✘ (SRV-2) |
| C5b | 20 gravações simultâneas de 20 fichas | todas ok; a última em 143 ms (1 sozinha: 15 ms) — serializadas |

**Volume (M4)** — tempo **no banco** (ms, mediana; RLS real como o usuário; Niterói com 40 mil demandas e 160 mil documentos; sem rede).
Na coluna do fiscal, as chamadas de chefia são recusas.

| Chamada (o que o app faz) | Fiscal (vf001) | Coordenador | Diretor |
|---|---:|---:|---:|
| `dfp_meu_perfil()` (abertura) | 7 | 8 | 6 |
| `get_my_entitlements()` (abertura) | 7 | 7 | 5 |
| `dfp_servidores` (diretório, abertura) | 3 | 3 | 3 |
| `dfp_demandas` pág. 1 (500, `updated_at desc`) (abertura) | 41 | 68 | 68 |
| `dfp_demandas` pág. 10 (offset 4.500) (abertura) | 34 | 65 | 105 |
| `dfp_notificacoes_minhas()` (abertura) | 6 | 6 | 5 |
| `dfp_documentos_consulta` 100 mais recentes (abertura) | 36 | **1.008** | **1.164** |
| `dfp_documentos_consulta` por sujeito | 73 | **6.375** | **6.264** |
| `dfp_documentos_consulta` por número | 64 | **2.888** | **2.747** |
| `dfp_documentos_proximas_acoes()` | 24 | 8 | 11 |
| `dfp_entregas_pendentes()` | 75 | 243 | 223 |
| `dfp_produtividade(null)` (tela 2.13) | 23 | **3.765** | **3.884** |
| `dfp_ferias_calendario(hoje)` | 9 | 13 | 10 |
| `dfp_custodia_painel()` | 9 | 6 | 8 |
| `dfp_prod_pendencias()` (2.15) | 28 | 53 | 26 |
| `dfp_escala_minha(mês)` (2.15) | 8 | 11 | 11 |
| `dfp_painel_fiscais(pendentes)` (chefia) | recusa | 219 | 491 |
| `dfp_painel_indicadores` (chefia) | recusa | **> 60.000 (cancelada)** | **> 60.000 (cancelada)** |
| `dfp_documentos_estatisticas` (chefia) | recusa | **7.161** | **6.897** |
| `dfp_contencioso_painel()` | 839 | 476 | 599 |
| `dfp_prod_painel(mês)` (chefia 2.15) | recusa | 490 | 11 |
| `dfp_admin_integracao_painel` (2.14) | recusa | 15 | 13 |
| `dfp_auditoria` últimos 30 | 4 | 185 | 3 |

Com `create index on dfp_documentos (demanda_id)` (numa transação desfeita), `dfp_painel_indicadores` cai de **>60 s** para **0,78–0,87 s**
(`$F/vol/p1_indicadores_indice.out`). A carga das demandas na abertura (chefia) traz **5.000 de 40.020** fichas visíveis, **6,7 MB** de `payload`.
Rotinas agendadas com o mesmo volume (transação desfeita, `$F/vol/p4_rotinas.out`): `dfp_srv_prod_rotina` (2.15) **77–80 s** numa transação para os 241
servidores de Niterói (903 mapas, 25.402 lançamentos, 243 avisos); `dfp_srv_integracao_rotina` 8 ms (sem conectores). Com a rotina mensal rodando, um
fiscal já apurado abriu "Meu mapa" (`dfp_prod_meu_mapa`) 15 s depois e **esperou 62,9 s** (`$F/vol/p5_rotina_bloqueio_*.out`).

---

## Dimensão 1 — Retaguarda (SRV)

Critérios: **crítico** = perda/corrupção, documento errado/duplicado, vazamento entre usuários/municípios; **alto** = indisponibilidade de
função central, perda provável ou obrigação legal/LGPD não cumprida; **médio** = defeito real com contorno ou impacto limitado;
**baixo** = higiene/defesa em profundidade. Esforço: P (≤ 1 dia), M (≤ 1 semana), G (> 1 semana).

**Crítico na retaguarda: nenhum encontrado.** As sondas de isolamento e a numeração sob concorrência não mostraram vazamento nem duplicidade.
O único crítico deste relatório está no app e foi achado pela garantia de qualidade (QA-1).

### Alto

**SRV-1 — Painel do gestor inutilizável com volume: `dfp_painel_indicadores` passa de 60 s (falta índice em `dfp_documentos.demanda_id`).**
- Evidência: `20261204000100_fase4_painel_gestor.sql:164-171` (`app.desfecho_demanda` faz `where d.demanda_id = p_id` por ficha concluída
  dos últimos 90 dias); nenhum índice com `demanda_id` em `dfp_documentos` (`\d dfp_documentos`). Medido: coordenador e diretor > 60 s
  (cancelado por `statement_timeout`), **0,8 s com o índice** (`$F/vol/m_coord.txt`, `m_diretor.txt`, `p1_indicadores_indice.out`). Uma auditoria
  de desempenho anterior (2.13, `/tmp/claude-0/-home-user/7dd4fe6b-aed5-5d96-ac70-e25a9d849518/scratchpad/qualidade/desempenho/out/m3_banco_diretor.txt`) já media 23 s com 20 mil demandas; **não foi corrigido**
  e agora cresce de forma superlinear.
- Impacto: a aba de distribuição da chefia chama `dfp_painel_fiscais` e `dfp_painel_indicadores` juntas (`app/index.html:3614-3615`); no Supabase,
  o tempo limite padrão do papel `authenticated` (8 s) derruba a chamada — o painel fica vazio para a chefia e o banco gasta CPU à toa.
- Correção: `create index concurrently dfp_documentos_demanda_idx on dfp_documentos (demanda_id) where demanda_id is not null` (é o índice
  medido; a consulta de `desfecho_demanda` não filtra `tenant_id`, então um índice que comece por `tenant_id` não serviria); reescrever `desfecho_demanda` como agregação única (`group by demanda_id`) em vez de subconsulta por linha. Esforço **P**.
- Teste que provaria: teste de desempenho com a carga `$F/vol/carga_volume.sql` e orçamento (`< 1,5 s` para chefia) no CI noturno.
- Fase: **2** (o banco é reescrito ali), mas o índice cabe como correção pontual antes.

**SRV-2 — Uma trava por município na cadeia de auditoria serializa todas as gravações, gera deadlock com operações em lote e congela o município durante transações longas.**
- Evidência: `20261128000100_dfp_base.sql:339` — `pg_advisory_xact_lock(hashtext('dfp_auditoria:' || tenant_id))` num gatilho `before insert`
  de `dfp_auditoria`; a trava fica até o fim da transação. Toda gravação auditada (ficha, documento, entrega, férias, produtividade…) passa por ela.
  - **C4** (`$F/conc/c4_deadlock.out`): `dfp_rebalancear_demandas` (40 fichas) × `dfp_salvar_demanda` do fiscal numa delas → **40P01 em 6/10 rodadas**
    (a chefia trava a linha A e a auditoria; o fiscal trava a linha B e espera a auditoria; a chefia espera a linha B).
  - **C5a** (`$F/conc/c5_trava_auditoria.out`): um fiscal de outra coordenação, gravando outra ficha, **esperou 3,0 s** por uma transação de chefia.
  - Transações longas que auditam seguram a trava até o fim: redistribuição de até 500 fichas (`dfp_rebalancear_demandas`, uma auditoria por ficha),
    a rotina da integração quando constitui/lança autos (`app.cobranca_mudar` audita cada transição; até 700 autos por execução). (A rotina mensal da
    2.15 não audita — 0 eventos —, mas tem o mesmo padrão com a sua própria trava: SRV-12.)
- Impacto: sincronização do campo parada ou com erro enquanto qualquer transação longa roda; deadlock vira falha esporádica (o app reenfileira,
  mas a chefia recebe erro no lote); teto prático de ~140 gravações auditadas/s por município (C5b).
- Correção (M): manter a cadeia, mas encadear **fora da transação de negócio** — gravar o evento sem hash e encadear num trabalhador único
  (fila + `pg_cron` a cada poucos segundos, ou `seq_cadeia` por `sequence` e hash calculado na verificação/âncora); alternativa mínima: `try_lock` com
  re-tentativa e auditoria das rotinas em transações menores (um servidor/auto por transação). Ordenar as atualizações em lote por `id`.
- Teste: os scripts C4/C5 viram teste de concorrência (2 sessões) no CI: 0 deadlock em 20 rodadas; gravação de outro fiscal < 200 ms com transação longa aberta.
- Fase: **2** (reescrita das regras do banco) — antes da Fase 5 (mais volume).

**SRV-3 — Ficha transferida pela chefia: a edição feita em campo pelo fiscal anterior nunca sincroniza; o erro aparece cru ("duplicate key … dfp_demandas_pkey").**
- Evidência: `$F/srv_v2_demanda_transferida.out` — depois de `dfp_rebalancear_demandas`, o fiscal A envia sua edição (versão esperada 1, como o app):
  a RLS esconde a ficha, `dfp_salvar_demanda` tenta **inserir** (`dfp_base.sql:683`, ramo "não existe") e estoura `23505`. No app,
  `app/index.html:4754` trata `23505` como erro definitivo: mostra "Não sincronizado: duplicate key value…" e a ficha fica na fila para sempre.
  O mesmo `23505` é um oráculo de existência de id entre municípios (`$F/iso/sonda_alvos.out`).
- Impacto: relatório/fotos (metadados) do trabalho de campo ficam presos no aparelho, sem caminho de envio nem aviso compreensível; se o
  fiscal limpar o aparelho ou trocar de celular, **perde-se**. A chefia não recebe o que foi feito antes da transferência.
- Correção (M): `dfp_salvar_demanda` distingue "existe mas não é mais sua" (consulta privilegiada só do `id`) e devolve `status: 'transferida'`
  com o destino; o app oferece "enviar como anotação ao novo responsável" (RPC que anexa ao `payload` sem trocar o dono, auditada) e nunca mostra
  a mensagem do Postgres.
- Teste: e2e — fiscal edita sem rede, chefia transfere, fiscal reconecta → anotação chega ao novo fiscal, fila vazia, nenhuma mensagem técnica.
- Fase: **1** (fila e sincronização extraídas) com a RPC na mesma entrega.

**SRV-4 — No servidor próprio, cinco rotinas legais não são agendadas (inclui a anonimização LGPD); a rotina da 2.15 não é agendada em lugar nenhum; nenhuma falha de rotina chega a alguém.**
- Evidência: `docs/INSTALACAO-SERVIDOR-PROPRIO.md` §9 ("O servidor próprio não tem `pg_cron`") só agenda `agendar-webhooks.sh` e `agendar-integracao.sh`;
  `deploy/` não chama `dfp_srv_eletronico_sem_confirmacao`, `dfp_srv_ancora_diaria`, `dfp_srv_config_ciencia_pendente`, **`dfp_srv_pii_anonimizar`**
  nem `dfp_srv_ferias_alertas` (na nuvem: `supabase/nuvem/agendar-eletronico-sem-confirmacao.sql`, `agendar-alertas-ferias.sql`, aplicados à mão no SQL Editor)
  — `grep` em `deploy/` sem ocorrência. `dfp_srv_prod_rotina` (`20261214000100_produtividade_escalas.sql:3108`) não aparece em nenhum script nem documento
  de agendamento. Nenhum lugar lê `cron.job_run_details` (só um comentário em `supabase/sql/agendar_integracao.sql:46`).
- Impacto: em servidor próprio, dados pessoais cifrados **nunca** são anonimizados (retenção LGPD descumprida, `docs/CHECKLIST-JURIDICO-LGPD.md:81`),
  não há âncora diária (prova de integridade), envio eletrônico sem confirmação não volta para entrega pessoal, avisos de férias não saem.
  Na 2.15, mapas e lembretes do mês não são gerados. Na nuvem, se o agendamento falhar ou for esquecido, ninguém fica sabendo.
- Correção (M): `deploy/agendar-rotinas.sh` com todas as rotinas (ou habilitar `pg_cron`, que a imagem do Supabase traz); tabela
  `dfp_rotinas_execucoes` (início, fim, status, erro) gravada por cada `dfp_srv_*` agendada e um quadro "Rotinas" na Administração que acusa atraso
  (> 26 h sem execução) — vale também para a nuvem.
- Teste: script de instalação em contêiner confere `crontab -l`/`cron.job` com as 7 rotinas; teste SQL de que cada rotina registra a execução.
- Fase: **4** (continuidade e soberania).

**SRV-12 — Rotina mensal da produtividade (2.15): 77 s numa só transação para todos os municípios, bloqueando o "Meu mapa" e sem isolar falhas.**
- Evidência: `20261214000100_produtividade_escalas.sql:3108-3150` — laço por município e por servidor chamando `app.prod_apurar` (que pega
  `pg_advisory_xact_lock('dfp_prod_apurar:'||servidor)`, `:1338`) sem `begin … exception` por item (compare com `dfp_srv_integracao_rotina`, que isola).
  Medido com volume: **77–80 s** para 241 servidores (`$F/vol/p4_rotinas.out`); "Meu mapa" de um fiscal já processado esperou **62,9 s**
  (`$F/vol/p5_rotina_bloqueio_B.out`), porque `dfp_prod_meu_mapa` também chama `prod_apurar` e espera a trava até o fim da transação da rotina.
  Não está agendada em lugar nenhum (SRV-4).
- Impacto: no dia da virada do mês, "Meu mapa" e as telas que recalculam ficam paradas até a rotina terminar (no Supabase, o tempo limite de 8 s
  derruba antes). A duração cresce com cada município, porque todos ficam na mesma transação. Um erro em um servidor desfaz a geração de **todos** os mapas
  de **todos** os municípios, sem aviso.
- Correção (P): uma transação por servidor (ou chamada da rotina por município/servidor a partir do agendador), `exception` por item com registro
  do erro (SRV-4), e `pg_try_advisory_xact_lock` na apuração disparada pela tela (se a rotina estiver apurando, mostrar o último cálculo).
- Teste: SQL — servidor com dado inválido não impede os demais; teste com duas sessões: "Meu mapa" durante a rotina responde em < 1 s.
- Fase: **5** (5.3 metas e produtividade = 2.15) — corrigir antes de publicar a 2.15.

### Médio

**SRV-5 — Consulta de documentos, estatísticas e produtividade (2.13) levam de 1 a 7 s para a chefia com 160 mil documentos.**
- Evidência (tabela M4): consulta inicial 1,0–1,2 s; por número **2,7–2,9 s**; por sujeito **6,3 s**; `dfp_documentos_estatisticas` **6,9–7,2 s**;
  `dfp_produtividade` **3,8–3,9 s**. Planos (`auto_explain`): a busca por número aplica `app.numero_confere(...)` a **160.123 linhas** e varre as 40 mil fichas
  no ramo "papel" (`20261212000200_consulta_documentos.sql:121`; `$F/vol/p2_explain_consulta.out`); as estatísticas fazem uma subconsulta por fiscal
  sobre a CTE inteira (**205 × 29 ms = 6,1 s**, `$F/vol/p3_explain_estatisticas.out`, linhas 229-248).
- Impacto: cada busca da chefia custa segundos de CPU do banco; num município de 500 mil habitantes ao longo de anos (milhões de atos) passa do
  tempo limite. O fiscal não é afetado (filtra pelo próprio `fiscal_id`).
- Correção (M): caminho rápido para número exato (`upper(numero_doc)` indexado; `numero_confere` só como filtro residual); índice trigrama
  (`pg_trgm`, disponível) sobre `app.sem_acento(razao_social||' '||endereco)`; estatística por fiscal com um único `group by`; `dfp_produtividade`
  (tela antiga) agregando por fiscal em vez de `lateral` por documento.
- Teste: o mesmo orçamento de desempenho do SRV-1.
- Fase: **6** (teste de carga), com as correções de índice já na **2**.

**SRV-6 — O caminho REST direto em `dfp_demandas` (grant de INSERT/UPDATE ao `authenticated`) contorna as validações do `dfp_salvar_demanda`.**
- Evidência: `$F/srv_v1_rest_direto.out` e `$F/srv_v4_fk.out`. Pela RPC, ficha de 5 MB é recusada (`54000`, limite de 600 KB). Pelo PATCH direto,
  o fiscal grava **6 MB** de `payload`, `isTest: true`, foto com `dataUrl` de 1 MB, `status = 'Qualquer Coisa 🙂'` (coluna sem CHECK) e `numero_ficha`
  arbitrário; cria ficha própria já "Concluída" com `id` de **5.013 caracteres**; o coordenador distribui ficha para fiscal **inexistente** e para o id de um
  fiscal **de Manaus** (sem FK em `fiscal_id`). Grants: `$F/cat_03_tabgrants.out` (13 tabelas com escrita direta).
- Impacto: fichas que quebram listas/PDF, inflam a carga da abertura (SRV-13), somem dos painéis por status fora do domínio, ou ficam órfãs.
  Não vaza entre municípios (a política de leitura filtra o tenant).
- Correção (P/M): revogar INSERT/UPDATE/DELETE diretos de `dfp_demandas` (o app já grava só por `dfp_salvar_demanda`; o e2e confere que não há
  escrita direta em documentos — estender a fichas); ou, no mínimo, levar as regras para o gatilho (`pg_column_size`, formato do id, domínio de
  `status`, `fiscal_id` do mesmo município e ativo). FKs `fiscal_id → dfp_servidores(id)`.
- Teste: SQL — cada uma das 6 gravações de `$F/srv_v1_rest_direto.sql`/`srv_v4_fk.sql` deve falhar.
- Fase: **2**.

**SRV-7 — Emissão de documento oficial (imutável) aceita `payload` sem limite e `hashes_anexos` sem forma.**
- Evidência: `$F/srv_v3_emissao_tamanho.out` — intimação emitida com 8 MB de lixo no `payload`, 2 MB em `norma_snapshot` e **100.000 inteiros**
  em `hashes_anexos` (deveriam ser SHA-256 hex); `20261212000100_artigos_plural.sql:187-201` grava `p_doc - …` inteiro, sem `pg_column_size`
  nem `jsonb_typeof`. `hash_conteudo_sha256`/`hash_manifesto_sha256` também não têm formato conferido. No esquema há 69 colunas `jsonb`
  e só 18 CHECKs de forma/tamanho sobre elas; `dfp_documentos` tem 6 CHECKs, nenhum sobre `payload`, `norma_snapshot` ou `hashes_anexos` (`$F/cat_09_jsonb.txt`).
- Impacto: o documento é imutável (gatilho) — o lixo fica para sempre na base, no backup e no validador; `hashes_anexos` inválido enfraquece a prova
  de integridade dos anexos.
- Correção (P): na emissão, limite de tamanho (como a ficha), lista fechada de chaves do `payload`, `hashes_anexos` = array de até N strings `^[0-9a-f]{64}$`,
  formatos dos demais hashes. Teste SQL com os três casos.
- Fase: **2** (documentos configuráveis, 2.3).

**SRV-8 — Os limites de uso das Edge Functions (IA, e-mail, busca de leis) são "conta e depois grava": rajadas paralelas passam do limite.**
- Evidência: `supabase/functions/ler-documento/index.ts:130-139` conta `dfp_ia_uso` da última hora e só grava o uso **depois** da chamada à IA
  (`:427`); `leis-ia/index.ts:273-277` idem (busca na web, a operação mais cara, limite 10/h por município), contando sem índice por
  `(tenant_id, acao, ocorrido_em)` (só `dfp_ia_uso_idx (servidor_id, ocorrido_em)`). Mesma classe medida no banco em C1b/C3.
- Impacto: um usuário (ou sessão roubada) dispara N pedidos simultâneos e todos passam — custo de API paga sem teto; o limite por destinatário
  de e-mail também.
- Correção (P): reservar a cota **antes** (inserir o uso como "em andamento" numa RPC com trava por servidor/município e contar a reserva) e
  fechar depois; índice `(tenant_id, acao, ocorrido_em)`.
- Teste: Deno — 20 pedidos simultâneos com limite 5 → exatamente 5 chegam ao dublê do provedor.
- Fase: **4** (IA desacoplada).

**SRV-9 — `monitorar-leis` não usa a proteção de rede da 2.14: sem conferência de DNS (SSRF cego com oráculo) e lê a página inteira antes do limite.**
- Evidência: `supabase/functions/monitorar-leis/index.ts:12-20` (só texto do host) e `:44-45` (`arrayBuffer()` e depois compara com 5 MB); grava
  `HTTP <status>`, "tempo limite" e `ultimo_tamanho` visíveis ao admin. A 2.14 corrigiu exatamente isso para webhooks/SEI (RETAGUARDA §2.2 #9 e #10,
  `_shared/integracao/rede.ts`), não aqui. **Nenhum teste** cita a função.
- Impacto: um admin de município cadastra `https://algo.que-resolve-para-10.0.0.5/` e sonda a rede interna (no servidor próprio, a da prefeitura) pelo
  status/tamanho; página enorme consome memória da função.
- Correção (P): usar `_shared/integracao/rede.ts` e leitura em fluxo com corte; teste como `rede_test.ts`.
- Fase: **3**.

**SRV-10 — Atualização aplica migrações fora de transação e registra só o nome do arquivo.**
- Evidência: `deploy/atualizar.sh:9-12` e `deploy/instalar.sh:133-135` rodam `psql < arquivo` (cada comando confirma sozinho);
  `dfp_migracoes_aplicadas` guarda só `arquivo` (sem hash). Medido: as 24 migrações aplicam com `psql -1` sem erro.
  A 2.14 corrigiu migrações **no próprio arquivo** antes de publicar (CORRECAO-FINAL §0) — depois de publicada, uma correção assim não chegaria a
  quem já aplicou.
- Impacto: falha no meio de uma migração deixa o banco meio migrado com o app em uso; migração editada após aplicada passa despercebida.
- Correção (P): `psql -1 -v ON_ERROR_STOP=1`; coluna `sha256` e recusa (ou aviso) quando o arquivo aplicado mudou; o mesmo registro na nuvem
  (hoje só o kit de servidor próprio cria a tabela).
- Teste: script do kit em contêiner — migração com erro no fim não deixa nada aplicado; arquivo alterado é detectado.
- Fase: **4**.

**SRV-11 — Backup e restauração documentados, mas manuais e não testados automaticamente; reversão = restauração total.**
- Evidência: `deploy/backup.sh` (pg_dump + `tar` do storage em momentos diferentes, sem conferir que o dump restaura); restauração só no texto
  (`docs/INSTALACAO-SERVIDOR-PROPRIO.md` §6, "ensaie a cada trimestre", conferência por 3 contagens); rollback de versão = restaurar o backup
  (`docs/IMPLANTACAO.md:186, 335`). Na nuvem, depende do plano do Supabase.
- Impacto: o roteiro (Fase 4) exige "restauração testada"; hoje ninguém sabe se o último backup volta, e o PDF guardado pode não bater com o banco
  restaurado (arquivos gravados entre o dump e o `tar`).
- Correção (M): `deploy/restaurar-e-testar.sh` que sobe um ambiente limpo, restaura o último backup, roda `rodar_testes.sh` em modo leitura +
  conferência de hashes de PDF por amostragem; `tar` antes do dump (ou dump com lista de objetos) e checagem `SHA256SUMS`.
- Teste: o próprio script no CI semanal.
- Fase: **4**.

**SRV-13 — A abertura do app traz no máximo 5.000 fichas, sem aviso, e 6,7 MB de `payload` para a chefia.**
- Evidência: `app/index.html:4695` (`for (let from = 0; from < 5000; from += 500)`, ordenado por `updated_at`), retaguarda sem RPC paginada de fichas;
  no volume M4 a chefia vê 40.020 e recebe 5.000 (6,7 MB). `syncDemandasFromCloud` descarta do aparelho as fichas que não vieram (`:8167`).
- Impacto: listas, contadores e filtros locais da chefia ficam incompletos sem indicação; consumo de rede/memória a cada sincronização (2 min).
- Correção (M): RPC de lista paginada e com filtros no servidor (como já existe para documentos), carga incremental por `updated_at > último`.
- Teste: e2e com 6.000 fichas — a contagem na tela bate com o banco.
- Fase: **1**.

### Baixo

**SRV-14 — Limite diário de reservas de talão (6 por série em 24 h) contornável em paralelo.** `20261207000300_talao_limite.sql:19-22` conta e depois insere;
C1b: **12 de 12** aceitas (`$F/conc/c1_talao.out`). Números reservados e não usados viram lacunas a inutilizar. Correção P: `pg_advisory_xact_lock` por
servidor+série antes da contagem. Teste: C1b no CI. Fase **2** (numeração configurável).

**SRV-15 — Lotação de férias contornável no pedido.** `20261206000100_fase6_ferias.sql:166-169` confere a lotação **antes** da trava (`:175`); C3: 5/5 rodadas
aceitam dois pedidos sobrepostos com lotação 1 (`$F/conc/c3_ferias.out`). A aprovação reconfere e exige justificativa, o que limita o dano. Correção P: trava por
coordenação antes da conferência. Teste: C3 no CI (0 rodada com os dois aceitos). Fase **5**.

**SRV-16 — Pequenos oráculos e ordem de conferência.** (a) `23505` com nome da restrição revela que um id de ficha existe em outro município (`$F/iso/sonda_alvos.out`);
(b) `is_tenant_active(uuid)` responde sobre qualquer município (`tenant_has_feature` já se protege); (c) várias RPCs conferem o **estado** antes do **papel**
(ex.: `dfp_ferias_decidir` "pedido já decidido", `dfp_prod_mapa_validar` "não está em validação" para um fiscal qualquer — `$F/iso/sonda_papel_resultado.tsv`).
Sem dado sensível. Correção P: mesma resposta para id inexistente e de outro município; papel antes do estado. Teste: a sonda `$F/iso/sonda_isolamento.py` no CI, comparando as mensagens. Fase **2**.

**SRV-17 — Erros engolidos sem trilha visível e mensagens cruas.** `app.cobranca_sei` devolve `'ERRO: …'` e só emite `WARNING` (log do servidor), e
`20261213000200_integracao_cobranca.sql:2353` descarta esse retorno (andamento da ciência da decisão pode não ir ao SEI sem pendência);
`app.sei_sincronizar_seguro` (`20261213000300_integracao_sei.sql:1141-1143`) idem no 2º nível; `confirmar-recebimento/index.ts:91, 334` devolve ao **público**
`error.message` do banco quando não é erro `DFP:`. Impacto: andamento do SEI que não sai sem ninguém saber; detalhe interno exposto ao cidadão. Correção P: abrir pendência ou registrar em tabela; mensagem genérica ao público. Teste: SQL com `app.sei_enfileirar` forçado a falhar → pendência aberta; Deno com erro não-`DFP:` → corpo sem a mensagem do banco. Fase **3/4**.

**SRV-18 — Chamadas ao provedor de e-mail sem tempo limite; férias sem chave de idempotência.** `ler-documento/index.ts:336` e `ferias/index.ts:23` fazem `fetch`
sem `AbortSignal`; a de férias não manda `Idempotency-Key` (reexecução da rotina pode repetir e-mail). Impacto: função presa até o limite da plataforma se o provedor travar. Correção P: `AbortSignal.timeout(15000)` e chave de idempotência. Teste: Deno com provedor que não responde → resposta em < 20 s e uso registrado como falha. Fase **4**.

**SRV-19 — Crescimento sem expurgo e RLS por linha nas tabelas novas.** Sem rotina de expurgo: `dfp_notificacoes` (31 MB/100 mil), `dfp_ia_uso`,
`dfp_comunicacoes_eventos`, `feature_audit_log` (`$F/cat_*`, `grep "delete from"` nas migrações); `dfp_auditoria` cresce ~310 bytes/evento (185 MB/600 mil) — é
legal guardar, mas pesa na verificação (parecer item 7). Políticas de leitura da 2.15 chamam `app.prod_pode_ver(...)`/`app.escala_pode_ver(...)` por linha
(`$F/cat_07_rls_por_linha.txt`) — hoje o app só lê por RPC. Correção P: política de retenção por tabela e expurgo agendado (registrado no SRV-4). Teste: SQL — rotina de expurgo remove só o vencido. Fase **6**.

**SRV-20 — 47 colunas `*_id` sem chave estrangeira nas tabelas centrais** (ex.: `dfp_demandas.fiscal_id`, `dfp_documentos.demanda_id`,
`dfp_documentos.retifica_documento_id`, `dfp_entregas.registrado_por`; lista em `$F/cat_08_fk_ausentes.txt`). As RPCs conferem, mas o REST direto (SRV-6) e
as rotinas não. Impacto: registros órfãos que somem das telas sem erro. Correção M (com limpeza prévia dos órfãos). Teste: SQL — `$F/srv_v4_fk.sql` deve falhar. Fase **2**.

---

## Dimensão 2 — Garantia de qualidade (QA)

### Crítico

**QA-1 — CRÍTICO — Ficha nova some do aparelho se a sincronização automática rodar durante a primeira gravação; com a rede caindo nessa hora, a ficha se perde. A "intermitência" do `run_novidades` é este defeito.**
- Reprodução determinística (`$F/qa/repo/tests/e2e/sonda_rascunho_sync.py` → `$F/qa/sonda_rascunho_sync.out`), fiscal no celular:
  1. "Nova (ofício)", razão social, **Salvar rascunho**. A ficha está no aparelho, **fora da fila** (`fila: 0`), com a gravação no ar.
  2. A sincronização automática roda: evento `online`, que é o mesmo disparo de "voltar ao app" e do intervalo de 2 min. **A ficha some do aparelho**
     (`no_aparelho: false`).
  3. A conexão cai antes da resposta. O id entra na fila, mas não existe mais ficha no aparelho.
  4. O fiscal continua digitando e salva de novo: aparece **"Rascunho salvo!"**, mas nada é guardado.
  5. A rede volta: a fila descarta o id órfão. Resultado: **0 ficha no banco, 0 no aparelho, fila vazia, nenhum aviso**.
- Causa:
  - `syncDemandasFromCloud` (`app/index.html:8167`) só mantém do aparelho o que está **na fila** ou veio do servidor. Uma ficha nova gravando agora não
    está em nenhum dos dois: `_upsertDemanda` só põe na fila depois da falha (`:4726-4758`).
  - `collectFichaIntoDemanda` devolve `null` quando a ficha não está no estado (`:5975-5976`), e o botão mostra "Rascunho salvo!" mesmo assim (`:8896-8898`).
  - `flushOfflineQueue` remove sem aviso o id que não tem ficha local (`if (!d …) removeOfflineQueueId(id)`).
- Ligação com o já sabido: a RETAGUARDA-2.14 §7 #11 registrou a falha do `run_novidades` como "espera sob carga". Nesta auditoria ela se repetiu em
  2 de 7 rodadas (linha de base e M2), sempre com `{"achou": false, "fila": 0}`: é este estado. Quando a sincronização não cruza a gravação, o teste passa;
  quando cruza, nem a nova tentativa de 60 s do próprio teste recupera a ficha, e a suíte é simplesmente repetida. A área é a do item 18 do parecer
  (sincronização à prova de perda); este caminho não estava entre os casos da auditoria de confiabilidade (`/tmp/claude-0/-home-user/7dd4fe6b-aed5-5d96-ac70-e25a9d849518/scratchpad/qualidade/confiabilidade/out/`).
- Impacto: perda silenciosa de ficha de campo (relato, irregularidades) em sinal fraco, que é a condição normal de campo. Com rede boa, perde-se o que for
  digitado até a próxima sincronização.
- Correção (M):
  - gravação com registro prévio: a ficha entra na fila **antes** do envio e só sai com resposta confirmada;
  - a mesclagem nunca descarta ficha local sem `_versao` do servidor, nem ficha com envio em andamento (`upsertChains`);
  - `collectFichaIntoDemanda` sem ficha vira erro visível, e não "Rascunho salvo!";
  - `flushOfflineQueue` registra (telemetria) em vez de descartar sem aviso.
- Teste que provaria: a própria sonda como suíte e2e. Ao final, a ficha com o texto digitado depois tem de estar no banco **ou** na fila com a ficha local.
  Mais o teste por propriedades da fila (parecer item 18).
- Fase: **1**, como primeiro item e antes de qualquer extração (é correção de perda de dado; não deve esperar a modularização). A fila é extraída depois,
  já com este teste.

### Alto

**QA-2 — Sete de oito mutações em fluxos centrais passam pelas suítes (só a do QR do portal foi pega).**
- Método: `$F/qa/mutacoes.py` troca uma linha do `index.html` da **cópia**, roda só as suítes relevantes (portas 8871–8876) e restaura
  (`$F/qa/mutacoes_resultado.json`, `$F/qa/logs/mut_*`).

| # | Fluxo | Mutação | Suítes (verificações) | Resultado |
|---|---|---|---|---|
| M1 | Sincronização | resposta `conflito` do servidor tratada como sucesso (`:4733`) — edição perdida em silêncio | novidades, e2e, consulta_campo (82 ✓) | **sobreviveu** |
| M2 | Abertura | teto de carga 5.000 → 500 fichas (`:4695`) | e2e, fase4, novidades (76 ✓) | **sobreviveu** (1ª rodada falhou pela intermitência do QA-1; repetida, verde) |
| M3 | Logout | fichas **não sincronizadas** apagadas do aparelho (`:8055`) | e2e, menu_usuario, novidades (75 ✓) | **sobreviveu** |
| M4 | Emissão | QR do portal nunca ativado (token errado, `:12012`) | fase5, fase3, e2e | **morta** por `run_fase3` (confere o token de cada documento) ✔ |
| M5 | Férias | "Indeferir" **aprova** o pedido (`:4582`) | fase6 (8 ✓) | **sobreviveu** |
| M6 | Ciência por AR | data de recebimento gravada = hoje (`:4073`; prazo contado da data errada) | entrega_ciencia (23 ✓) | **sobreviveu** (o teste preenche a data com `current_date`) |
| M7 | Sincronização | ficha que falha ao gravar **sai** da fila de reenvio (`:4758`) | novidades, e2e, consulta_campo (82 ✓) | **sobreviveu** |
| M8 | Validação | "Solicitar ajuste" grava a ficha como **Validada** (`:6948`) | e2e, fase4 (63 ✓) | **sobreviveu** |

- Impacto: as suítes passam com defeitos de **perda de dado** (M1, M3, M7), **ato errado** (M5, M8; M8 também entra na produtividade da 2.15) e **prazo
  errado** (M6). A rede de proteção da Fase 1 ("se quebrar, corrija antes de extrair o próximo") não pega esses casos.
- Correção (M): um teste por mutação sobrevivente, preferindo conferir o **efeito no banco** (a ponte já registra as chamadas). Exemplos: `p_aprovar` falso
  no indeferimento; `validacao_status = 'Não Validada'`; data do AR diferente de hoje; fila não vazia depois de erro 500 e de logout. Rodar as 8 mutações a
  cada PR da Fase 1 que tocar nesses módulos.
- Fase: **1** (antes da primeira extração).

**QA-3 — A publicação não tem portão de testes, nem conferência depois de publicar, nem reversão rápida, nem aperto de mão de versão app × banco.**
- Evidência: `scripts/preparar-publicacao.sh:29-37` só roda ícones, novidades e os testes do agente; **não roda** SQL, Deno, importador nem e2e, nem confere
  sintaxe do JS do `index.html`. `scripts/nova-versao.sh` só troca números. O zip anterior é apagado (`rm -f "$NOME.zip"`, `:66`): não há artefato versionado
  para voltar. Não existe RPC de versão da retaguarda: o app conhece só a própria versão (`app/index.html:2988-2989`) e trata banco antigo caso a caso
  (`loadUsers` com 3 tentativas, `:4786-4789`; `PGRST202` em `integracoes.js:89`). A RETAGUARDA-2.14 §7 #12 já registrou a janela app 2.13.1 × banco 2.14 —
  o problema de fundo é a falta do mecanismo.
- Impacto: dá para publicar um `index.html` com erro de JavaScript ou um app que chama RPC ainda não migrada; aparelhos com PWA em cache continuam no app
  velho contra banco novo; o defeito só aparece no uso.
- Correção (M): `preparar-publicacao.sh` chama `scripts/ci-local.sh` (em construção pela Fase 0) e recusa sem verde; guarda `build/publicar/<nome>-<versão>.zip`;
  `dfp_versao_retaguarda()` → `{versao_esquema, app_minima}` lida no login (app abaixo do mínimo: aviso "atualize"; banco abaixo do esperado: modo
  compatível declarado); conferência pós-publicação (`curl` do `sw.js`/`config.js` publicados, versão e SRI batendo, login de fumaça no ambiente de homologação).
- Teste: e2e com banco "uma versão atrás" (ex.: sem a migração 2.15) → app mostra o aviso e não quebra.
- Fase: **1** (CI e build), com o mecanismo de versão no banco na **2**.

### Médio

**QA-4 — Testes de tela quase só no caminho feliz; 33 RPCs usadas pelo app sem teste de tela, 7 sem teste nenhum.**
- Evidência (`$F/qa/cobertura_rpcs_uniao.tsv`, chamadas reais da rodada M5): das 126 RPCs que o app chama, **93** têm e2e e SQL, **26** só SQL (a tela não é
  exercitada) e **7 nenhum** (`dfp_admin_salvar_coordenacao`, `dfp_admin_remover_coordenacao`, `dfp_cobranca_atualizar`*, `dfp_entrega_teor_qr`, `dfp_ferias_cancelar`,
  `dfp_ferias_desbloquear`, `dfp_registrar_comunicacao`; *só no ponta a ponta da integração). Das 93 exercitadas na tela, **só 6** têm alguma chamada que volta erro
  (caminho de erro). Na 2.15, 8 RPCs não aparecem em nenhum teste (`dfp_escala_copiar`, `_repetir_semanal`, `_rodizio`, `dfp_prod_art10_cancelar`,
  `dfp_prod_designacao_encerrar`, `dfp_prod_designacoes`, `dfp_admin_prod_tabela_salvar`, `_banco_saldo_inicial`; `$F/qa/cobertura_sql_rpcs.tsv`).
  Edge Functions sem teste: `monitorar-leis` e `email-eventos` (a verificação Svix é testada na biblioteca).
- Impacto: regressões no tratamento de erro (mensagem, fila, botão travado) passam sem aviso; as telas de contencioso e cobrança da 2.14 são as menos
  exercitadas (15 RPCs sem tela testada).
- Correção (M): uma suíte "erros na tela" que, para cada RPC central, força 42501/22023/rede caída pela ponte (`bridge.py` já registra chamadas — basta um
  modo de injeção de falha) e confere a mensagem e a fila. Teste que provaria: `$F/qa/cobertura.py` no CI com meta (0 RPC sem teste; caminho de erro
  em todas as RPCs de gravação). Fase **1**.

**QA-5 — Concorrência e volume estão fora de todas as suítes.** Nenhum teste SQL usa duas sessões (o único teste de concorrência é o da integração 2.14,
`tests/integracao/concorrencia_test.ts`, fora do CI); nenhuma suíte passa de algumas dezenas de linhas. Por isso SRV-1, SRV-2, SRV-5, SRV-14 e SRV-15 passam
verdes hoje. Correção (M): levar `$F/conc/00_harness.sql` (dblink) + C1/C3/C4/C5 para `supabase/tests/21_concorrencia.sql`; job noturno com
`$F/vol/carga_volume.sql` + `$F/vol/medir.sh` e orçamento por chamada. Fase **1** (concorrência) e **6** (carga).

**QA-6 — Robustez das suítes de tela: portas fixas e banco único, esperas fixas, relógio.**
- Portas fixas (8765–8768, 8862, 8863) e um só banco `dfp_e2e` para as 13 suítes: impossível rodar duas vezes ao mesmo tempo (CI + desenvolvedor, duas
  equipes). **Aconteceu nesta auditoria**: `run_importacao` falhou na cópia porque outra equipe usava a 8862 (`$F/qa/logs/base/run_importacao.log`); com as portas
  remapeadas, passou (`$F/qa/logs/base2/`). Ao mesmo tempo, outra equipe rodava as suítes originais em `dfp_e2e` — duas rodadas originais teriam apagado o banco uma
  da outra (`drop database if exists dfp_e2e`, `tests/e2e/run_e2e.py:99`).
- Esperas fixas: 85 `wait_for_timeout` (≈ 54 s) + 15 `time.sleep` (13,7 s) nas 13 suítes. A intermitência do `run_novidades` (RETAGUARDA §7 #11) **reapareceu**
  sob carga: 2 falhas em 7 rodadas — e não é só do teste: é o defeito do QA-1 (`$F/qa/logs/base/run_novidades.log`, `mut_M2/`).
- Datas: testes SQL usam competência fixa `2026-09` e `now()/current_date` (test 17: 34 ocorrências; 19: 29; 20: 11) — sem relógio controlado, viradas de mês/ano
  podem mudar resultados (não reproduzido aqui; risco).
- Tempo: SQL 33 s; e2e ≈ 7,5 min em série; integração completa ~110 s (mais ~1 GB do e-Cidade). O `scripts/ci-local.sh` em construção resolve o "um comando",
  mas não a paralelização.
- Correção (P/M): portas e nome do banco por variável (`DFP_E2E_PORTA_BASE`, `DFP_E2E_DB`) com padrão livre (porta 0); trocar esperas fixas por espera de
  condição; relógio do banco controlável nos testes (função `app.hoje()` já centraliza — expor um "agora de teste" só no esboço). Teste: duas rodadas
  completas simultâneas verdes; 10 rodadas seguidas sem repetição. Fase **1**.

**QA-7 — Não há telemetria de erros do cliente** (nenhum `window.onerror`/`unhandledrejection`; `$F/qa/manutenibilidade.json`). **Já apontado no parecer, item 18**
— não repito como achado; o desenho mínimo pedido está na seção "Telemetria" abaixo. Fase **4** (observabilidade), mas recomendo antes da Fase 1 (é a rede de
proteção da modularização).

### Baixo

**QA-8 — Manutenibilidade que ameaça a confiabilidade (contagens).**

| Medida | Valor | Observação / evidência |
|---|---|---|
| Tamanho | `index.html` 16.884 linhas; `integracoes.js` 1.502; `importador.js` 675 | 50 módulos IIFE (`const X = (() => {`) + 196 funções no nível de cima |
| Chamadas `rpc()` | 152 (index 96 + integracoes 56) | **11 ignoram o erro** (8 leituras + `dfp_notificacoes_marcar_lidas` + `dfp_portal_ativar`) — `$F/qa/rpc_sem_tratamento.txt` (lista conferida à mão; as 9 da entrega checam `r.error` depois do `switch`) |
| `dfp_portal_ativar` | `app/index.html:12012` | `try/catch` que **nunca dispara**: o supabase-js devolve `{error}` em vez de lançar → se a ativação falhar, o QR do portal fica inativo em silêncio (a mutação M4 foi pega porque o `run_fase3` confere os tokens no banco, não a tela) |
| `innerHTML` com interpolação | 268 atribuições; 419 interpolações; 62 de texto | 0 sem escape confirmado (ver Pontos fortes) |
| `catch` vazio | 235 | maioria `localStorage`/ícones; os perigosos estão em `loadDemandas` (`return null` sem aviso) e no portal |
| Funções > 100 linhas | 37 (5 > 300) | `DocsFiscais` 849, `EntregaDoc` 477, `buildUnifiedDispatchPdf` 400, `Importacao` 372, `PosCampo` 354 |
| Duplicação (blocos de 6 linhas) | 1 | baixa — o código repete padrões, não blocos |
| Estado global | 37 declarações no nível de cima; 16 `window.x =`; 19 chaves de `localStorage` | estado da sessão em `state` + `localStorage` |

Impacto: falhas silenciosas (11 chamadas e 235 `catch` vazios) e módulos grandes demais para testar isoladamente. Correção (M, ao longo da Fase 1):
o cliente RPC único (passo 3 abaixo) elimina as chamadas sem tratamento; ESLint `no-empty` sem `allowEmptyCatch` nos arquivos novos; funções > 300 linhas
divididas na extração. Teste: ESLint no CI (a Fase 0 já prepara a configuração) + contagem deste script sem regressão. Fase **1**.

---

## Mapa de cobertura (funcionalidade × testes)

Fonte: RPCs que o app chama, agrupadas pelo módulo do `index.html`/`integracoes.js` onde estão; "e2e" = a RPC foi **chamada de verdade** na rodada M5;
"SQL" = citada em `supabase/tests`. Tabela completa por RPC: `$F/qa/cobertura_rpcs_uniao.tsv`; por módulo: `$F/qa/cobertura_modulos_uniao.tsv`.

**Por área do app** (126 RPCs chamadas pelo `index.html`/`integracoes.js`/`importador.js`):

| Área (abas / telas) | RPCs | exercitadas no e2e | com teste SQL | com caminho de erro na tela | RPCs **sem** teste de tela |
|---|---:|---:|---:|---:|---|
| Fichas e sincronização (Minhas demandas, Ficha, Repositório, importação) | 7 | 7 | 7 | 0 | — (mas: ficha nova × sincronização — QA-1; conflito, fila e logout com pendência — M1/M3/M7) |
| Documentos (emissão online/talão, consulta, aviso de mesmo alvo) | 14 | 14 | 14 | 2 | — |
| Pós-campo (entrega, ciência, AR, edital, apreensão/lacre, portal) | 31 | 21 | 29 | 1 | assinatura_demo, ciencia_comparecimento, entrega_decisao_chefia, entrega_teor_qr, entrega_via_arquivada, lacre_atualizar, portal_arquivo, registrar_ciencia, registrar_comunicacao, sei_solicitar_assinatura |
| Painel do gestor e distribuição (inclui campanhas) | 6 | 5 | 6 | 0 | ferias_registrar |
| Férias e CI | 8 | 6 | 6 | 1 | ferias_cancelar, ferias_desbloquear (e o "Indeferir" — M5) |
| Produtividade 2.13 e atividades externas | 3 | 2 | 3 | 0 | validar_atividade_externa |
| Equipe, município e plataforma (admin) | 11 | 7 | 9 | 0 | admin_definir_ativo, admin_salvar_coordenacao, admin_remover_coordenacao, admin_salvar_tenant |
| Integrações e-Cidade/SEI e contencioso (2.14, `integracoes.js`) | 42 | 27 | 41 | 2 | admin_aprovar_fingerprints, admin_regerar_evento, admin_retomar_conector, admin_salvar_chave_sei, auto_impedimento, auto_registrar_revelia, auto_revisar, auto_valor_confirmar, cobranca_atualizar, contencioso_{cientificar_agravamento, conhecimento, reexame, valor_resultante}, ecidade_guia_implantacao, sei_manual_concluir |
| Notificações, auditoria, login/perfil | 4 | 4 | 4 | 0 | — |
| **Total** | **126** | **93** | **119** | **6** | **33** (7 sem teste algum) |

**Outras partes do sistema**

| Parte | Teste que exercita | Lacuna |
|---|---|---|
| Fila offline cifrada, sincronização, conflito | `run_e2e` (talão offline), `run_novidades` (atualizar com sinal fraco, intermitente), auditoria de confiabilidade anterior (`qualidade/confiabilidade`) | sem teste de: conflito (M1), erro do servidor tirando a ficha da fila (M7), logout com pendência (M3), ficha nova × sincronização automática (QA-1), ficha transferida (SRV-3) |
| PWA offline | `run_sw` (3 ✓) | atualização do SW com versão quebrada / reversão |
| Validador público, confirmação de recebimento, portal | `run_e2e`, `run_entrega_ciencia`, `run_fase5` | falha na ativação do QR não aparece na tela (`try/catch` que não dispara — QA-8); o `run_fase3` confere os tokens no banco (matou M4) |
| Legislação (REST direto em `tenant_leis`/`dispositivos`) | `run_e2e` (insert/update), teste SQL 06 | — |
| Edge Functions | Deno: assinatura (57), e-mail (4), férias (3), leis (3), integração (46), SEI (63); e2e via ponte (dublê) | `monitorar-leis` e `email-eventos` sem teste; limites concorrentes (SRV-8); provedor fora do ar só no SEI |
| Banco 2.15 (produtividade e escalas) | teste SQL 20 (253 verificações) | 8 RPCs sem teste; sem tela ainda; rotina sem teste de falha isolada (SRV-12) |
| Concorrência | só `tests/integracao/concorrencia_test.ts` (integração 2.14, fora do CI) | C1b, C3, C4, C5 desta auditoria |
| Volume / desempenho | nenhum | SRV-1, SRV-5, SRV-13 |
| Publicação e implantação | `conferir-novidades.mjs`, ícones, testes do agente | ver QA-3; `deploy/*.sh` sem teste automatizado |

## Telemetria de erros do cliente — desenho mínimo (LGPD)

Hoje: **nada** — nenhum tratador global (`window.onerror`, `unhandledrejection`, `securitypolicyviolation`), 8 `console.warn/error` que ninguém lê, e as
falhas do lado do servidor que interessam ao app (ex.: `dfp_portal_ativar`; o `23505` cru do SRV-3; a ficha descartada da fila no QA-1) somem. O parecer (item 18) pede o registro; abaixo, o menor desenho que
funciona e respeita a LGPD.

1. **Tabela `public.dfp_erros_cliente`** (RLS ligada, sem grant direto a ninguém):
   `id bigint identity`, `tenant_id text not null`, `servidor_id text` (servidor público, não cidadão; base: interesse legítimo/execução de política pública),
   `dia date not null`, `primeiro_em`/`ultimo_em timestamptz`, `contagem int`, `versao_app text` (≤ 20), `tela text` (≤ 60, nome da aba/módulo, nunca a URL),
   `tipo text check (tipo in ('js','promessa','rpc','sync','csp','sw'))`, `codigo text` (SQLSTATE/HTTP, ≤ 20), `mensagem text` (≤ 300, **saneada**), `pilha text`
   (≤ 1.500, só `arquivo:linha:coluna`), `navegador text` (família + versão maior, não o user-agent inteiro), `online boolean`, `assinatura text`
   (SHA-256 de `tipo|codigo|mensagem normalizada|1º quadro da pilha`); `unique (tenant_id, assinatura, dia)` → repetição só incrementa `contagem`.
2. **RPC `dfp_registrar_erros_cliente(p_itens jsonb)`** (`SECURITY DEFINER`, `search_path=''`): exige servidor (tela de login usa a versão anônima limitada a
   `tipo in ('js','sw')` sem `servidor_id`, com limite por IP na Edge Function); até 20 itens por chamada; **limite por servidor com trava**
   (`pg_advisory_xact_lock` + contagem: no máximo 100 eventos/hora — não repetir o SRV-8); **saneamento no servidor** (a regra vale mesmo se o app
   esquecer): remove e-mails, CPF/CNPJ (com e sem máscara), telefones, sequências de ≥ 6 dígitos, `token=`/`#importar=`/query string de URLs, e trunca;
   `on conflict (tenant_id, assinatura, dia) do update set contagem = contagem + excluded.contagem, ultimo_em = now()`.
3. **Captura no app** (script inline no topo do `index.html`, antes dos módulos, para pegar erro de carga): `error`, `unhandledrejection`,
   `securitypolicyviolation` (dá a lista de violações para passar a CSP de *Report-Only* para aplicada na Fase 1), falha de registro do *service worker*,
   e um envoltório único das chamadas `rpc()` que registra `5xx`/rede/erro inesperado (não os `22023` de validação esperados). Fila em memória +
   `localStorage` (no máximo 50 itens, sem dados de ficha), envio a cada 60 s ou ao voltar a rede. **Nunca** enviar argumentos de RPC, conteúdo de
   formulário, texto de ficha/documento ou a URL completa.
4. **Painel do admin** (Administração → "Saúde do app"): top 20 assinaturas dos últimos 7 dias (contagem, usuários distintos, versões, telas, primeiro/
   último), filtro por versão (para conferir uma publicação nas 2 primeiras horas — ver QA-3), botão "marcar como resolvido"; a plataforma vê só contagens
   agregadas por município. Chefia e fiscal não veem.
5. **Retenção**: 90 dias (`dfp_srv_erros_expurgar` mensal, registrado no RIPD/registro de operações); servidor desligado → `servidor_id` anonimizado junto com o
   resto (mesma rotina do SRV-4).
6. **Testes**: SQL (fiscal não lê a tabela; CPF/e-mail/token na mensagem saem mascarados; 200 eventos em paralelo respeitam o limite; deduplicação);
   e2e (`window.__dfpTesteErro()` provoca erro → linha com versão, tela e código, sem dado pessoal; offline → enviado na reconexão).

## Publicação — o que deixa passar versão quebrada

| Etapa | Hoje | O que passa | Proposta (QA-3) |
|---|---|---|---|
| Número da versão | `scripts/nova-versao.sh` troca o número em 8 arquivos | nada a observar (é só substituição) | — |
| Antes de publicar | `scripts/preparar-publicacao.sh`: ícones (`:29`), novidades (`:31`), testes do agente (`:37`) | JS com erro de sintaxe; RPC renomeada; regressão de tela, SQL ou Edge; app que depende de migração ainda não aplicada no ambiente | chamar `scripts/ci-local.sh` (Fase 0) e recusar sem verde; conferir que todas as RPCs citadas no app existem no banco de destino (`select proname … where proname = any(...)` com a lista extraída do app) |
| Artefato | `build/publicar/<nome>.zip`, **sobrescrito** a cada publicação (`:66`) | não há o zip anterior para voltar | guardar `<nome>-<versão>.zip` + `SHA256SUMS`; manter os 5 últimos |
| Depois de publicar | nada | publicação parcial (Cloudflare/Pages), `config.js` errado, SRI que não bate, SW velho | fumaça automática: baixar `sw.js`/`config.js`/`index.html` publicados, conferir versão e SRI, login do usuário de homologação e 3 RPCs de leitura; acompanhar a telemetria da versão por 2 h |
| Reversão | republicar a versão anterior à mão (reconstruir o zip de um commit antigo); banco: restaurar backup (`docs/IMPLANTACAO.md:335`) | — | reverter o app = republicar o zip guardado com **número de versão novo** (o SW só troca se `sw.js` mudar); banco: migrações só aditivas e app novo compatível com banco anterior por uma versão |
| App novo × banco velho | sem verificação; `PGRST202` vira "função ainda não disponível" em `integracoes.js:89`; `loadUsers` tenta 3 formatos (`app/index.html:4786-4789`) | telas quebradas até migrar | `dfp_versao_retaguarda()` lida no login; publicar **banco antes do app** (ordem documentada e conferida pelo script) |
| Banco novo × app velho (PWA em cache) | depende de cada RPC continuar aceitando os parâmetros antigos (sobrecargas mantidas, ex.: `dfp_cancelar_documento/2` e `/3`) | app sem campos novos obrigatórios (RETAGUARDA §7 #12) | `app_minima` no banco + aviso "Atualizar agora" forçado abaixo dela |

## Caminho de menor risco para a Fase 1 (strangler com Vite/TS)

Premissa: o `index.html` já está dividido em **50 módulos IIFE** com nome (`DocsFiscais`, `EntregaDoc`, `OfflineCryptoSyncEngine`…), sem `onclick=` inline e
com 2 módulos externos carregados sob demanda com SRI. Isso permite extrair por fronteira existente, sem reescrever. Ordem proposta (cada passo = 1 PR,
e2e + mutações de fumaça verdes antes do próximo):

0. **Rede de proteção antes de mexer** (fim da Fase 0 / início da 1): telemetria (seção acima); testes que matam as mutações sobreviventes deste relatório
   (QA-2); modo de injeção de falha na ponte `bridge.py` (QA-4); portas/banco das suítes por variável (QA-6); contrato das RPCs — instantâneo dos nomes e
   parâmetros que o app usa conferido contra o catálogo do banco a cada CI (pega app × banco fora de sincronia).
1. **Vite em modo "casca"**: o build produz exatamente o app atual (o `index.html` passa inteiro; `vendor/` copiado; `sw.js` com lista de precache gerada
   pelo build mas com a mesma lógica). As 13 suítes rodam contra `build/` — se nada muda no comportamento, o build entrou sem risco.
2. **Folhas puras primeiro** (sem DOM, sem rede), com Vitest: validação de CPF/CNPJ e número de documento, `CienciaRegra`, `NormaVersionEngine`,
   `DocumentIntegrityEngine`, cálculo de prazos/valores, formatações. Expostas de volta em `window.DFP.*` para o resto do `index.html` não mudar.
   `tsconfig` com `allowJs` e `strict` só nos arquivos novos.
3. **Infra de chamadas**: `src/infra/rpc.ts` — um cliente único (tempo limite, mapeamento de erro hoje espalhado em `friendlyDbError`/`erroDfp`/`mensagemErro`,
   telemetria, re-tentativa só em leitura idempotente) e **tipos gerados do banco** de teste (`supabase gen types` contra o banco montado pela suíte SQL).
   Trocar as 152 chamadas aos poucos; as 11 que ignoram erro primeiro.
4. **Armazenamento e fila offline** (`EvidenceStore`, `OfflineCryptoSyncEngine`, `SharePointAdapter`, `SyncAutomatico`) — o trecho de maior risco de perda
   (QA-1 e mutações M1/M3/M7): só depois de 0–3, com testes por propriedades da fila (parecer item 18) e o caso "ficha transferida" (SRV-3).
5. **Telas grandes por último**, uma por vez: `DocsFiscais` (849 linhas), `EntregaDoc` (477), `PosCampo` (354), `Importacao` (372), `PainelFiscal` (275).
6. **CSP aplicada** só quando a telemetria de `securitypolicyviolation` ficar zerada por uma semana em homologação.

O que **não** fazer na Fase 1: mudar contrato de RPC junto com a extração (separar as mudanças de banco — SRV-1/2/3/6 — em PRs próprios); trocar a
biblioteca de PDF ou o service worker no mesmo passo de outra extração.

## Não coberto (e por quê)

- **Supabase real** (Kong/PostgREST/GoTrue/Storage/Vault/pg_cron): tudo foi medido no Postgres local com o esboço `00_stub_supabase.sql`. Limites do
  gateway (tamanho de corpo, tempo limite por papel), *rate limit* do Auth e o pool de conexões não foram exercitados — os tempos da tabela M4 são **só do banco**.
- **Edge Functions em execução**: SRV-8, SRV-9, SRV-17 e SRV-18 são por leitura de código (arquivo:linha) — não subi as funções contra provedor simulado
  fora do ar (as suítes `tests/integracao_edge` e `tests/sei` cobrem parte disso e não foram repetidas aqui: a linha de base da Fase 0 já registra 176 ✓).
- **Verificação da cadeia de auditoria com volume**: os 600 mil eventos da carga foram inseridos sem hash (gatilho desligado), então não medi
  `dfp_verificar_cadeia_auditoria` em escala (o teto e a cobertura já estão no parecer, item 7).
- **Restauração de backup**: não executei `deploy/backup.sh`/restauração (exigem Docker e o kit do Supabase; sem Docker aqui).
- **Agente do município e e-Cidade/SEI**: fora desta auditoria (cobertos pelo PONTA-A-PONTA-2.14).
- **Relógio**: a dependência de data dos testes SQL é risco apontado (QA-6), não reproduzido (não há relógio falso no ambiente).
- **Telas da 2.15** (produtividade e escalas): ainda não existem no app — só o banco foi sondado (isolamento, RLS por linha, rotina).
- **Mutações**: 8, escolhidas em fluxos centrais sem teste conhecido; não é uma medida de cobertura de mutação do app inteiro.
- **Carga concorrente de muitos usuários** (ex.: 300 fiscais sincronizando às 8h): só o teste de 20 gravações simultâneas (C5b) e o efeito da trava; teste de
  carga real fica para a Fase 6.

## Arquivos desta auditoria

| Arquivo (em `$F`) | Conteúdo |
|---|---|
| `montagem_banco.log` | suíte SQL completa (M1) |
| `cat_01_secdef.*`, `cat_02_grants.*`, `cat_03_tabgrants.*`, `cat_04_politicas_escrita.out`, `cat_05_triggers.out`, `cat_06_rpcs_publicas.txt`, `cat_07_*`, `cat_08_fk_ausentes.txt`, `cat_09_jsonb.txt` | catálogo: SECURITY DEFINER, grants, políticas, gatilhos, RPCs, RLS por linha, FKs |
| `iso/sonda_isolamento.py`, `iso/sonda_papel.py`, `iso/sonda_*resultado.tsv`, `iso/sonda_alvos.*`, `iso/t20_commit.sql` | sondas de isolamento (municípios e papéis) |
| `conc/00_harness.sql`, `conc/c1_talao.*`, `conc/c3_ferias.*`, `conc/c4_deadlock.*`, `conc/c5_trava_auditoria.*` | concorrência real (dblink) |
| `srv_v1_rest_direto.*`, `srv_v2_demanda_transferida.*`, `srv_v3_emissao_tamanho.*`, `srv_v4_fk.*` | validação no servidor |
| `vol/carga_volume.sql`, `vol/medir.sh`, `vol/m_fiscal.txt`, `vol/m_coord.txt`, `vol/m_diretor.txt`, `vol/p1_*` (índice), `vol/p2_*`/`p3_*` (planos), `vol/p4_*` (rotinas), `vol/p5_*` (bloqueio do "Meu mapa") | volume, tempos e planos |
| `qa/repo/` | cópia do app e das suítes (portas 8871–8876, banco `dfp_f0_qa_e2e`), ponte que grava as chamadas |
| `qa/rodar_e2e_copia.sh`, `qa/logs/`, `qa/cov/` | rodadas e2e e chamadas registradas |
| `qa/cobertura.py`, `qa/cobertura_rpcs_uniao.tsv`, `qa/cobertura_modulos_uniao.tsv`, `qa/cobertura_sql_rpcs.tsv` | mapa de cobertura |
| `qa/mutacoes.py`, `qa/mutacoes.log`, `qa/mutacoes_resultado.json` | mutações |
| `qa/repo/tests/e2e/sonda_rascunho_sync.py`, `qa/sonda_rascunho_sync.out` | ficha nova × sincronização automática × queda de rede (QA-1) |
| `qa/manutenibilidade.py`, `qa/manutenibilidade.json`, `qa/rpc_sem_tratamento.txt`, `qa/innerhtml_texto_sem_escape.txt` | contagens de manutenibilidade |
| `secoes/` | rascunhos das seções deste relatório |

Bancos criados (prefixo `dfp_f0_srv*` / `dfp_f0_qa*`) foram apagados no fim (ver última linha de `limpeza.log`).
