# Auditoria de qualidade do app — DFP Campo 2.14.0 (Fase 0, diagnóstico)

Data: 03/12/2026. Só diagnóstico: nada foi alterado em `/home/user/dfp`. Todo dado usado é fictício.

## Como foi feita

- **Pasta de trabalho:** `$A = /tmp/claude-0/-home-user/7dd4fe6b-aed5-5d96-ac70-e25a9d849518/scratchpad/fase0/auditoria-app`.
- **Arnês** (`$A/harness/`):
  - `bridge.py` e `fake-supabase.js` foram copiados sem alteração de `tests/e2e/`;
  - `h.py` monta o banco `dfp_f0_app` (Postgres 16 local, migrações reais e RLS real) com **dois municípios**: `niteroi-rj` e `cidade-teste-sp`, este gerado de `supabase/municipios/_modelo.sql`;
  - `h.py` também cria seis servidores e semeia volume realista (payload de ~3,3 KB por demanda);
  - o app é servido de uma **cópia** (`$A/appc`), com `config.js` de teste e as bibliotecas reais (Tailwind, Leaflet, jsPDF, pdf.js);
  - `srv.py` simula servidor em pane (503) e sinal fraco (resposta lenta) para os testes do service worker.
- **Scripts de reprodução** (`$A/scripts/`):
  - `conf.py <cenário>`: 22 cenários de confiabilidade e de prova de erros;
  - `sw_test.py`;
  - `ux.py` (percurso, capturas e axe-core 4.14.1 instalado em `$A/node`);
  - `perf.py` (desempenho; `rodar_perf.sh` roda as partes em série);
  - `axe_detalhe.py` (violações únicas), `teto5000.py` (teto de 5.000) e `xss_scan.py` (varredura estática);
  - `smoke.py` (conferência do arnês).
- **Saídas:** em `$A/logs/` (`conf_1..8.log`, `sw_test.log`, `ux_*.json`, `axe_detalhe.json`, `perf_*.json`, `teto5000.log`). Capturas em `$A/capturas/`.
- **Bancos:** `dfp_f0_app` e `dfp_f0_app_t` foram apagados no fim. Cada script recria o seu.
- **Reprodução:**
  ```
  export PGHOST=/tmp PGPORT=5433 PGUSER=postgres
  cd $A/scripts && python3 conf.py fotos
  ```
- **Ambiente:** Chromium 158 sem interface (`/opt/pw-browsers/chromium`). A máquina tem **4 vCPU, compartilhada com outras 3 equipes**: os tempos absolutos têm ruído, mas contagens e proporções são estáveis.
- **Limite do arnês:** a ponte não é o PostgREST real. A latência do servidor real não foi medida, e o cliente Supabase é o simulado da suíte e2e. Esse cliente devolve erro de rede como objeto, igual ao real; a sessão dele não expira.
- **Já conhecido:** não repeti os achados de `$S/v214/revisao-app/ACHADOS.md` (#1–#22) nem os do parecer `$S/qualidade/parecer/…ML.md` (§5). Quando um deles reaparece, cito pelo número.

## Resumo

1. **41 achados novos** (9 críticos, 13 altos, 15 médios, 4 baixos), todos reproduzidos com script e log ou medidos; base sólida: 0 erro de JavaScript, 0 XSS, PDF em 0,5 s, fila de documentos cifrada e idempotente.
2. **Perda/corrupção de dado só por causa do sistema:** ficha pendente de um usuário aparece ao próximo e é **gravada no banco de outro município** (CONF-1); ficha feita sem sinal **some em silêncio** acima de ~1.500 demandas no histórico (cota do `localStorage`) ou com duas abas (CONF-2); **fotos perdidas** (1 de 4 gravada em aparelho intermediário; foto removida volta, CONF-5); sincronização lenta **reverte a ficha** e cria conflito "com outro aparelho" que é o próprio fiscal (CONF-4); número do talão perdido (CONF-11).
3. **App inutilizável em condição comum de campo:** com "sinal sem internet" desloga e não entra no modo campo (CONF-7); depois de um 503 do servidor, sem sinal abre a página de erro (CONF-6); gestão com 5.000 demandas leva **5–13 s por aba e 8 s por tecla** (PERF-3).
4. **Documento errado:** CNPJ com dígito inválido e data futura saem com número oficial; o PDF recusado abre na tela como válido (ERR-1); emoji colado deixa ilegível o nome do autuado no PDF oficial (ERR-10).
5. **Presos para sempre no celular:** a fila só abre por botão escondido abaixo de 640 px (CONF-3); suspensão temporária do contrato vira recusa definitiva (CONF-9); redistribuição pela chefia trava a ficha com mensagem crua do banco (CONF-10).
6. **Usabilidade:** 75–90 % dos alvos < 44 px e ~90 % do texto < 14 px nas telas do fiscal; axe com 216 violações únicas (105 críticas); ficha de 37 campos em ~6 telas; "Emitir" ~2.000 px abaixo no modal.
7. **Desempenho:** entrada 3,3 s a frio e 0,64 s a quente; **"Entrar" 7,2 s**; sincronização inicial 12–58 s conforme o histórico; 25 s para abrir o app instalado com sinal fraco.
8. **Causas comuns:** "banco local" num JSON único no `localStorage`, sem partição por usuário/município e regravado inteiro a cada toque; fila sem tela no celular; regras do servidor ausentes no aparelho; listas que desenham tudo.
9. **Ordem sugerida:** antes da Fase 1, correções pequenas e urgentes (CONF-3, 5, 6, 7, 8; ERR-1, 2, 5, 6, 10); na Fase 1, camada local em IndexedDB particionada com fila e sincronização reescritas (CONF-1, 2, 4, 9, 11; PERF-1, 3, 4); na Fase 6, acessibilidade (UX-2).
10. **Orçamentos propostos:** entrada ≤ 2,5 s a frio e ≤ 1 s a quente; "Entrar" ≤ 3 s; resposta visual ≤ 100 ms; tela pronta ≤ 1 s; nenhuma tarefa longa > 200 ms em uso normal (tabela no §4).

## Pontos fortes a preservar (medidos)

- **Nenhum erro de JavaScript** em nenhum dos 22 cenários, nem no percurso de 3 perfis em 2 tamanhos de tela (`erros JS: []` em todos os logs).
- **Escape de HTML consistente.** A carga `"><img onerror><svg onload>` foi posta nos 16 campos de texto da ficha, e depois percorri todas as abas como fiscal e como coordenadora. Resultado: **0 execuções** (`conf.py xss`, `conf_3.log`). A varredura estática de 275 interpolações não achou nenhum ponto de inserção de HTML sem `escapeHtml` com dado digitado (`logs/xss_scan_index.txt`).
- **Documento emitido não se perde por falha de rede.** Ele entra na fila cifrada antes de qualquer envio (AES-GCM 256, chave não exportável; `index.html:14311`). O servidor é idempotente pelo id (`ja_emitido`, `artigos_plural.sql:40-48`) e confere o hash do PDF já guardado (`index.html:11998-12009`). Exemplo: com a emissão online presa por 60 s, o termo já estava na fila (`conf.py pendurado`).
- **Talão digital:** a emissão sem sinal sai com o número definitivo, e o registro chega depois com o mesmo número (coberto pelo e2e).
- **Controle de versão otimista na ficha** (`p_versao_esperada`) e serialização das gravações por ficha (`upsertChains`, `index.html:4687`).
- **"Hoje" no fuso do município** (`agoraMunicipio`, `index.html:5031`).
- **Botão Emitir desabilitado durante a emissão.** A Nova Demanda limpa o formulário antes do 2º toque: 2 envios seguidos gravam 1 demanda (`conf.py duplo` [2]).
- **Acessibilidade de base:**
  - zoom não bloqueado (`width=device-width, initial-scale=1.0`);
  - foco visível de 3 px;
  - link "pular para o conteúdo";
  - avisos em `aria-live`;
  - `prefers-reduced-motion` respeitado;
  - menu com "texto maior" e "alto contraste".
- **Telas Documentos e Legislação:** 0 violações do axe nas duas larguras.

---

## 1. Confiabilidade em campo

Convenção: **Sistema** = depende só do app/servidor; **Rede/terceiros/pessoas** = disparado por condição externa, mas o defeito é do sistema quando ele não se protege.

### APP-CONF-1 — CRÍTICO — Ficha pendente de um usuário aparece para o próximo e é gravada no banco de OUTRO município (Sistema)
- **Evidência:**
  - Cenário (`conf.py vazamento`, `logs/conf_1.log`):
    1. Fiscal de Niterói cria ficha de ofício sem sinal ("Padaria Sigilosa Ficticia Ltda", CNPJ) e sai, confirmando o aviso do logout.
    2. O `localStorage` continua com a ficha **em claro**.
    3. O coordenador de **cidade-teste-sp** entra no mesmo aparelho: a ficha aparece na Distribuição (captura `capturas/conf_vazamento_coord_outro_municipio.png`).
    4. Na sincronização seguinte ela é **gravada no banco**: `cidade-teste-sp|u_fiscal|Padaria Sigilosa Ficticia Ltda`.
    5. Auditoria: `cidade-teste-sp|DEMANDA_CRIADA|u_t2_coord`.
  - Mesmo município (`conf.py mesmo_municipio`): a coordenadora que entra depois grava a ficha do fiscal com **autoria trocada** (`fiscal_id|atualizado_por = u_fiscal|u_coord`).
  - Documentos do talão (`conf.py vazamento_doc`, `conf_7.log`): o coordenador do outro município abre a fila do aparelho e vê `TERMO DE ORIENTAÇÃO TO-2026-0001 — Bar Sigiloso Documento Ltda` e a ficha desse fiscal.
  - Código:
    - `logout()` mantém as fichas pendentes e sobrescreve só `users` (`index.html:8053-8057`);
    - `syncDemandasFromCloud` junta as pendentes locais à lista do novo usuário (`:8167`);
    - `flushOfflineQueue` envia ficha de outro servidor se quem entrou é chefia (`:9764`);
    - `renderSyncModalList` lista todos os itens da fila, de qualquer dono (`:15214-15218`);
    - `dfp_salvar_demanda` insere com o `tenant_id` de quem chama e aceita `fiscalId` de outro município (`dfp_base.sql:739-791`).
- **Impacto:**
  - vazamento de dado de fiscalização (contribuinte e CNPJ) entre municípios;
  - registro criado no município errado, com fiscal de outro município;
  - trilha de auditoria com autor errado.
- **Correção:**
  - (a) Particionar todo armazenamento local por `tenant_id + servidor_id`: chave do estado, fila, talão, evidências e índice de documentos.
  - (b) Carimbar dono e município em cada registro local. `syncDemandasFromCloud`, `flushOfflineQueue` e `renderSyncModalList` passam a ignorar o que não é do usuário atual.
  - (c) No logout com pendências, oferecer só "Sair e manter para quando EU voltar" ou "Enviar agora".
  - (d) No servidor (`dfp_salvar_demanda`), recusar `fiscalId` e coordenação que não sejam do município de quem chama. Esta parte é retaguarda.
- **Esforço:** M (app) + P (servidor).
- **Teste:** `conf.py vazamento`, `mesmo_municipio` e `vazamento_doc` viram e2e. Critério: o 2º usuário não vê nem grava nada do 1º, e o banco não recebe linha de outro município.
- **Fase:** 1 (infra/armazenamento). A parte do servidor cabe na 2.1 (isolamento). Recomendo antecipar como correção urgente.

### APP-CONF-2 — CRÍTICO — Banco local é um único JSON no `localStorage`: com histórico grande nada é salvo, e a ficha feita sem sinal some em silêncio (Sistema)
- **Evidência:**
  - Cota (`conf.py cota`, `conf_7.log`):
    1. Fiscal com 2.500 demandas próprias (~8 MB de JSON). Depois de entrar, o `localStorage` guarda **0 demandas**: `saveState` estourou a cota. Só aparece o aviso passageiro de 3,8 s; com o admin e 6.000 demandas, o mesmo (`teto5000.log`).
    2. Sem sinal, ele cria uma ficha: 4 avisos "armazenamento local cheio. Sincronize com a internet para liberar espaço". O id vai para a fila, mas **a ficha não está no armazenamento**.
    3. Reabre o app: a ficha não existe.
    4. Ao sincronizar, a fila é esvaziada (`fila = []`) e o servidor tem **0**: a ficha sumiu sem nenhum aviso.
  - Duas abas (`conf.py duas_abas`, `conf_4.log`): sem sinal, a aba 1 cria uma ficha e a aba 2 cria outra. A última gravação reescreve o estado inteiro e a ficha da aba 1 desaparece (`fichas guardadas = ['Ficha Da Aba Dois Ltda']`, embora a fila tenha os 2 ids).
  - Código:
    - `saveState` grava o estado inteiro a cada mudança, e a falha vira só um aviso (`index.html:4959-4970`);
    - `switchTab` e o autossalvamento chamam `saveState` (`:5354`, `:6050`);
    - `flushOfflineQueue` descarta o id cuja ficha não existe (`:9762`);
    - não há evento `storage` nem `BroadcastChannel` (grep).
- **Impacto:**
  - perda de ficha de campo sem aviso;
  - o fiscal mais produtivo, com mais histórico, é o primeiro atingido;
  - o aviso manda "sincronizar para liberar espaço", o que não libera nada.
- **Correção:**
  - Fichas em IndexedDB, um registro por ficha, particionado por usuário (APP-CONF-1).
  - No aparelho só o conjunto de trabalho: pendentes, não concluídas e últimos 90 dias. O resto é consultado no servidor sob demanda.
  - Gravação incremental da ficha alterada; trava entre abas (`navigator.locks` ou `BroadcastChannel`).
  - Nunca remover da fila um id sem conferir antes; se a ficha sumiu, alertar.
- **Esforço:** G.
- **Teste:** `conf.py cota` (2.500 e 10.000 demandas) e `duas_abas`. A ficha criada sem sinal tem de chegar ao servidor.
- **Fase:** 1 (é a extração de `infra/` "armazenamento IndexedDB, fila offline" prevista no roteiro).

### APP-CONF-3 — CRÍTICO — No celular não há como ver nem resolver a fila: conflitos e recusas ficam presos para sempre (Sistema)
- **Evidência:**
  - O único acesso ao painel da fila (`#modalSyncQueue`: "Manter a minha", "Usar a do servidor", "Descartar") é o botão `#syncStatusPill`, que está dentro de `<div class="hidden sm:block">` (`index.html:216-221`) e por isso não existe abaixo de 640 px. `grep modalSyncQueue` mostra uma única abertura (`:15309`).
  - O Playwright recusou o toque em 412 px com "element is not visible" (`conf_2.log`, cenários `cnpj_invalido` e `ficha_grande`).
  - `flushOfflineQueue` pula fichas com `_conflito` (`:9763`) e `processQueue` pula itens `conflict` (`:15165`): sem decisão humana, nunca sobem.
- **Impacto:** ficha em conflito e documento recusado ficam no aparelho até alguém abrir o app num computador com o mesmo usuário. O fiscal não sabe que o trabalho não chegou.
- **Correção:**
  - Indicador de pendências sempre visível no celular, no cabeçalho ou na barra inferior, com contador.
  - Tela "Pendências deste aparelho" com as mesmas ações.
  - Aviso persistente (não toast) quando houver conflito ou recusa.
- **Esforço:** P.
- **Teste:** e2e em 360×740: provocar conflito e recusa e resolver só com toques visíveis.
- **Fase:** 1 (ui/infra). Correção urgente: é pequena.

### APP-CONF-4 — CRÍTICO — Sincronização com resposta lenta devolve a ficha a uma versão antiga e cria conflito "com outro aparelho" que é o próprio fiscal (Sistema; a lentidão é da rede)
- **Evidência:**
  - Cenário (`conf.py corrida_sync`, `conf_4.log`):
    1. A lista de demandas foi lida no servidor e chegou ao aparelho 3 s depois.
    2. Nesse intervalo o autossalvamento gravou a edição (servidor `versao 3`).
    3. Ao chegar a lista antiga, o aparelho voltou para `_versao = 2` com o texto antigo.
    4. Na edição seguinte: "A ficha … foi alterada em outro aparelho. Resolva na fila", e o servidor parou na versão 3. Somado ao APP-CONF-3, nada mais sobe a partir do celular.
  - Código: a mescla só protege ids que estão na fila ou em conflito (`index.html:8152`). A ficha salva com sucesso durante o download é sobrescrita pela cópia do servidor anterior ao salvamento.
- **Impacto:** edição perdida no aparelho e ficha travada. Isso acontece com sinal fraco, que é a condição normal de campo.
- **Correção:** na mescla, manter a cópia local quando `l._versao >= r._versao` ou quando houve gravação local depois do início do download (carimbo `alteradaEm`). Melhor ainda: sincronização incremental por `updated_at`/versão.
- **Esforço:** P/M.
- **Teste:** `conf.py corrida_sync` sem conflito, com a 2ª edição no servidor (versão 4).
- **Fase:** 1.

### APP-CONF-5 — CRÍTICO — Fotos anexadas se perdem; foto removida volta (Sistema; piora em aparelho intermediário)
- **Evidência:**
  - `conf.py fotos` (`conf_3.log`): 4 fotos 4000×3000 escolhidas de uma vez, CPU 4× mais lenta (aparelho intermediário). A compressão levou 5,2 s; aparecem 4 na tela e **1 foi gravada** (no aparelho e no servidor). Ao reabrir o app: **1 foto**.
  - Controle (`fotos_1x`): sem lentidão, 3 fotos em 0,9 s → 3 gravadas. A perda depende do tempo de compressão passar de 1,2 s.
  - `conf.py remover_foto`: foto removida na tela continua gravada (1), no aparelho e no servidor.
  - Código:
    - `handleFotosInput` adiciona as fotos depois de `await compressImageFile` e não pede gravação (`index.html:8879-8892`);
    - o autossalvamento dispara 1,2 s depois do evento `change` (`:9898-9909`), com a lista ainda incompleta;
    - o botão de remover foto não chama `scheduleAutoSave` (`:5959-5964`), ao contrário do de documento (`:5934`);
    - `EvidenceStore.store` falha em silêncio (`catch (err) {}`, `:8887`).
- **Impacto:** perde-se a prova da vistoria (foto), e o fiscal vê as fotos na tela. Foto removida por engano de pessoa (LGPD) volta e vai ao servidor.
- **Correção:**
  - `scheduleAutoSave()` (ou gravação imediata) depois de cada foto guardada e ao remover.
  - Registro da foto ligado à ficha no IndexedDB no momento da captura.
  - Aviso se `EvidenceStore.store` falhar.
- **Esforço:** P.
- **Teste:** `conf.py fotos` com CPU 4×: 4/4 depois de reabrir; `remover_foto`: 0.
- **Fase:** 1. Correção urgente: é pequena.

### APP-CONF-6 — CRÍTICO — Uma resposta de erro do servidor (503) vira "o app" guardado: sem sinal, ele não abre (Rede dispara; defeito do Sistema)
- **Evidência:**
  - `sw_test.py` (`logs/sw_test.log`):
    1. App instalado e funcionando sem sinal (abre em 0,4 s do cache).
    2. Uma única abertura com o servidor respondendo 503 (implantação, CDN ou proxy em pane).
    3. Depois disso, **sem sinal**, o que abre é a página "503 Service Unavailable" (captura `capturas/sw_503_guardado_offline.png`). Só volta quando houver sinal.
  - Código: `sw.js:76-85` grava a resposta da navegação em `./index.html` **sem conferir `res.ok`**.
- **Impacto:** app inutilizável em campo sem sinal, depois de um soluço do servidor.
- **Correção:** só gravar `res.ok && res.type === 'basic'` com `content-type` HTML; nunca sobrescrever o shell com erro.
- **Esforço:** P.
- **Teste:** `sw_test.py` [4] deve abrir o app.
- **Fase:** 1 (revisão do SW prevista).

### APP-CONF-7 — CRÍTICO — Com "sinal" mas sem servidor (sinal fraco, Wi-Fi sem internet), o app desloga e não entra no modo campo (Sistema; condição de rede comum)
- **Evidência:**
  - `conf.py liefi` (`conf_1.log`): o aparelho se diz online, mas as requisições falham.
    1. Reabrir o app com a sessão salva: **tela de login**, "Sem conexão com o servidor." A sessão local é apagada (`signOut`).
    2. Login com a senha certa e perfil offline válido: recusado com a mesma mensagem.
    3. Só entra em **modo avião** ("o mesmo login … entrou? True").
  - Código:
    - `bootstrap` chama `startAuthenticatedSession` quando `navigator.onLine` (`index.html:16868`);
    - qualquer falha em `dfp_meu_perfil` faz `signOut` (`:7856-7858`);
    - o formulário só tenta o modo campo se `!navigator.onLine` (`:7950-7955`).
  - Relacionado (desempenho): o app instalado espera a rede para abrir, 25,5 s com resposta lenta e tudo em cache (`sw_test.log` [2]; ver APP-PERF-2).
- **Impacto:** em área de sinal fraco o fiscal fica sem o app, a menos que conheça o truque do modo avião. O deslogar ainda apaga a sessão, que exigirá a senha.
- **Correção:**
  - Distinguir "servidor recusou" (401/42501) de "rede falhou ou demorou".
  - Em falha de rede: manter a sessão e cair no modo campo.
  - No formulário: tentar o modo campo quando o login online falhar por rede.
  - Tempo-limite de 6–8 s (APP-CONF-8).
- **Esforço:** P.
- **Teste:** `conf.py liefi` deve entrar nos passos [1] e [2] sem modo avião.
- **Fase:** 1 (auth/).

### APP-CONF-8 — ALTO — Nenhuma chamada tem tempo-limite: a emissão online fica "Aguardando emissão" indefinidamente (Sistema)
- **Evidência:**
  - `conf.py pendurado` (`conf_2.log`): com o servidor aceitando a conexão e não respondendo, a amostra a 5, 15, 30 e 60 s mostra `PDF aberto=False, botão Emitir desabilitado=True, "Aguardando emissão"` (captura `conf_emissao_pendurada_60s.png`). O documento **já estava na fila** e o número já consumido.
  - `grep AbortController|AbortSignal` não acha nada em `index.html` e `integracoes.js`.
- **Impacto:** o fiscal fica diante do contribuinte sem conseguir mostrar nem imprimir o ato, que já está a salvo. A tendência é tentar de novo (reemissão).
- **Correção:**
  - `fetch` do cliente Supabase com `AbortSignal.timeout` (opção `global.fetch` do `createClient`).
  - Na emissão online, `Promise.race` de 8 s: se estourar, segue o caminho do talão ("Emitido (fila)") e abre o PDF.
- **Esforço:** P.
- **Teste:** `conf.py pendurado`: PDF na tela em ≤ 10 s e selo "Emitido (fila)".
- **Fase:** 1 (infra/cliente).

### APP-CONF-9 — ALTO — Fila de documentos: recusa temporária vira definitiva, e erro sem código é repetido para sempre (Sistema)
- **Evidência:**
  - `conf.py contrato` (`conf_7.log`): documento do talão emitido sem sinal; o município fica com contrato suspenso por um momento. Na sincronização, o 42501 "município sem contrato ativo" vira `conflict`.
  - Reativado o contrato e forçada a sincronização: continua `conflict`, **0 no banco**, e a única ação oferecida é "Descartar (registrar na auditoria)".
  - Código:
    - `processQueue` trata 42501, 22023 e 23505 como definitivos e tira o documento da consulta do aparelho (`index.html:15185-15192`);
    - os demais erros (P0001 sem código, ex.: "documento a retificar não encontrado", `artigos_plural.sql:161,165`) são tentados a cada ciclo, sem limite, sem espera crescente e sem aviso (`:15184-15194`).
- **Impacto:**
  - ato entregue em papel ao contribuinte que nunca será registrado;
  - fila que tenta para sempre;
  - "Descartar" com o aviso "o número reservado ficará sem uso" leva a inutilizar número de ato real.
- **Correção:**
  - Códigos de erro próprios no servidor para "temporário" (contrato, manutenção) e "definitivo" (dado inválido).
  - Botão "Tentar de novo" em todo item recusado.
  - Espera crescente e alerta depois de N tentativas.
  - Para recusa por dado, fluxo "gerar ato substituto".
- **Esforço:** M.
- **Teste:** `conf.py contrato`: depois de reativar, o documento é registrado com o mesmo número.
- **Fase:** 1 (fila) + 3 (classes de erro das integrações).

### APP-CONF-10 — ALTO — Conflito chefia × fiscal: redistribuição com a ficha aberta trava a ficha do fiscal, com mensagem crua do banco (Sistema)
- **Evidência:** `conf.py transferencia` (`conf_7.log`):
  1. A coordenadora transfere `vol_3` para outro fiscal (`dfp_rebalancear_demandas`: `movidas: 1`).
  2. O fiscal, que estava na ficha, continua digitando. Aviso: **`Não sincronizado: duplicate key value violates unique constraint "dfp_demandas_pkey"`**.
  3. A ficha fica na fila, e o aviso se repete a cada sincronização (2 de 2).
  4. O que ele digitou nunca chega ao novo responsável.
  - Causa: o fiscal deixou de enxergar a linha (RLS), então `dfp_salvar_demanda` tenta **inserir** (`dfp_base.sql:712-713, 784`). O app mostra a mensagem do Postgres (`friendlyDbError`, `index.html:4674-4678`).
- **Impacto:** trabalho de campo perdido e mensagem incompreensível. A demanda continua na lista do fiscal antigo.
- **Correção:**
  - Servidor: responder "demanda redistribuída para X em <data>" (código próprio) em vez de tentar inserir.
  - App: tirar a demanda da lista e oferecer "enviar minhas anotações à chefia" (vira observação na demanda).
  - `friendlyDbError` nunca mostra mensagem sem prefixo `DFP:`.
- **Esforço:** M.
- **Teste:** `conf.py transferencia`: mensagem em português, ficha fora da fila, anotações preservadas.
- **Fase:** 1 (app) + 5.3 (fluxo de redistribuição).

### APP-CONF-11 — ALTO — Número do talão consumido antes de o documento existir; virada do ano sem sinal bloqueia a emissão (Sistema)
- **Evidência:**
  - `conf.py numero_perdido` (`conf_4.log`): aparelho lento e app fechado durante a geração do PDF. O talão vai de 5 para 4 números (`TO-2026-0001` saiu), e na fila segura **não há documento**. Lacuna de numeração sem registro nem inutilização.
  - Código: `TalaoDigital.obter → consumir` grava a retirada (`index.html:11939-11949`, chamada em `:14182`) antes do PDF, do hash, da cifra e do `enqueue` (`:14311`).
  - `conf.py virada_ano` (`conf_3.log`): talão reservado em 31/12 às 18h. Em 01/01 às 08h, sem sinal: "Sem internet e sem números reservados neste aparelho". Os 5 números de 2026 ficam inutilizáveis porque o filtro é por `new Date().getFullYear()` (`:11927`, `:11942`).
- **Impacto:** lacunas na numeração oficial (precisam de justificativa) e fiscal sem poder autuar no 1º dia útil do ano em área sem sinal.
- **Correção:**
  - Reservar, gravar o número como "em uso pelo doc X" e confirmar na **mesma** transação do IndexedDB que guarda o item da fila. Ao abrir o app, reconciliar "em uso" sem documento: voltar ao estoque ou inutilizar com registro.
  - Em dezembro, reservar também o lote do ano seguinte.
- **Relação com o parecer:** a hora do ato pelo relógio do aparelho é o item 9 do §5 do parecer. Aqui fica só o efeito do ano no talão.
- **Esforço:** M.
- **Teste:** `conf.py numero_perdido` sem número perdido; `virada_ano` emite com número de 2027.
- **Fase:** 1 (talão/numeração, testes Vitest previstos).

### APP-CONF-12 — MÉDIO — Armazenamento sem pedido de persistência e evidências que nunca saem do aparelho (Sistema)
- **Evidência:**
  - `grep navigator.storage` não acha nada: não há `persist()` nem `estimate()`. O navegador pode limpar IndexedDB, Cache e localStorage sob pressão de espaço, levando a fila cifrada junto.
  - `EvidenceStore` não tem nenhuma remoção (`index.html:4809-4910`): toda foto fica para sempre (~180 KB cada), inclusive depois do logout de outro usuário.
  - O `logout()` não limpa evidências nem a fila de outros (`:8037-8061`).
- **Impacto:**
  - crescimento sem limite (~225–300 MB por ano: 5 fotos por dia × 250 dias × 180–240 KB em base64), o que aumenta a chance de o sistema apagar tudo;
  - fotos de terceiros no aparelho compartilhado (LGPD).
- **Correção:**
  - `navigator.storage.persist()` no 1º login; `estimate()` com aviso a 80 %.
  - Apagar a evidência depois de `path` confirmado e N dias.
  - Partição por usuário (APP-CONF-1).
- **Esforço:** P/M.
- **Teste:** unidade da limpeza; e2e confere `persisted() === true` depois do login.
- **Fase:** 1.

### APP-CONF-13 — MÉDIO — A chefia carrega no máximo 5.000 demandas, sem aviso; listas e estatísticas ficam incompletas (Sistema)
- **Evidência:**
  - `loadDemandas` pagina até `from < 5000` (`index.html:4695`), em série e com `payload` inteiro.
  - Estatísticas, Contribuintes e KPIs são calculados no aparelho sobre essa lista (`renderEstatisticas`, `:6983`).
  - Medição em `perf.py volume 6000`: ver APP-PERF-3.
- **Impacto:** números errados para a gestão, sem aviso (cidade média passa de 5.000 demandas por ano).
- **Correção:** indicadores por RPC agregada no servidor (como já faz `dfp_painel_indicadores`); listas paginadas no servidor com busca; aviso "mostrando as 5.000 mais recentes".
- **Esforço:** M.
- **Teste:** volume 6.000: total = 6.000 em Distribuição e Estatísticas.
- **Fase:** 1 (gerencial/) + 5.3.

### APP-CONF-14 — MÉDIO — O estado da sincronização mente: "Sincronizando N registro(s)… com o Supabase" sem nada sendo enviado (Sistema)
- **Evidência:**
  - `updateOfflineBanner` mostra "Sincronizando…" sempre que há ids na fila e o app está "online" (`index.html:9742-9755`). Isso vale também para ficha recusada, em conflito, de outro usuário (APP-CONF-1) ou sem sessão.
  - Em `conf.py ficha_grande` o banner continuou com "Sincronizando 1 registro(s)" depois de 3 recusas.
  - "Supabase" é jargão: aparece no banner, no subtítulo do Repositório (`dfp_demandas`, bucket) e no rodapé.
- **Correção:** estados honestos: "Enviando", "Aguardando sinal", "Precisa de você (2)" com toque para as pendências (APP-CONF-3), "Entre de novo para enviar".
- **Esforço:** P.
- **Teste:** e2e por estado.
- **Fase:** 1.

### APP-CONF-15 — MÉDIO — Falhas silenciosas: nenhum tratador global de erro e 226 `catch` vazios (Sistema)
- **Evidência:**
  - `grep onerror|unhandledrejection` não acha nada.
  - `index.html` tem 208 `catch (e) {}` vazios e 18 `.catch(() => {})`.
  - Exemplos com efeito no usuário:
    - `EvidenceStore.store` (`:8838`, `:8887`): foto não guardada sem aviso;
    - `DocsFiscais.guardarEmitido` (`:14355`);
    - sincronização inicial (`:7890`, só `console.warn`).
- **Situação:** é o item 18 do parecer (§5). Esta auditoria acrescenta as contagens e os pontos com efeito no usuário.
- **Correção:** tratador global com registro (sem dado pessoal), conforme o parecer; revisar os 226 `catch` e classificar (ignorável, avisar ou registrar).
- **Esforço:** M.
- **Fase:** 4 (observabilidade); a revisão dos `catch` cabe na 1.

### APP-CONF-16 — MÉDIO — Modo campo vale só 12 h depois do último acesso online (Sistema; a política depende do município)
- **Evidência:** `OFFLINE_PROFILE_HOURS = 12` (`index.html:7745`); `readOfflineProfile` expira (`:7821-7826`). Uma jornada de 2 dias sem sinal, ou o aparelho reiniciado na manhã seguinte sem sinal, deixa o fiscal sem o app e sem as pendências.
- **Correção:** prazo configurável por município (ex.: 72 h), com PIN local e bloqueio depois de N tentativas, registrando o uso offline.
- **Esforço:** P.
- **Fase:** 6 (política de segurança) com decisão do município.

### APP-CONF-17 — BAIXO — Brasão do município anterior fica na tela depois de trocar de usuário (Sistema)
- **Evidência:** na captura `conf_vazamento_coord_outro_municipio.png`, o coordenador de "Cidade Teste" trabalha sob o brasão de Niterói. `carregarBrasao` não repõe o ícone padrão quando o novo município não tem brasão ou ele falha (`index.html:14840-14853`).
- **Correção:** repor o ícone padrão antes de carregar.
- **Esforço:** P.
- **Fase:** 2.

## 2. Prova de erros

### APP-ERR-1 — CRÍTICO — Regras que só o servidor confere deixam sair ato inválido com número oficial; o PDF recusado abre na tela como se valesse (Sistema)
- **Evidência:**
  - CNPJ com dígito errado (`conf.py cnpj_invalido`, `conf_2.log`). Na ficha, o CNPJ errado só gera um aviso passageiro.
    - **Online:** o servidor recusa. Mesmo assim, o PDF do `TERMO DE ORIENTAÇÃO TO-2026-0001`, com QR e o botão "Salvar no aparelho", **abre na tela** (captura `capturas/conf_cnpj_invalido_online.png`). O número foi consumido e nada existe no banco.
    - **Sem sinal:** o ato é emitido e aberto para entregar. Ao voltar a rede, fica `conflict` para sempre ("CNPJ/CPF com dígito verificador inválido").
  - Data do fato no futuro, sem sinal (`conf.py validacao`, `conf_6.log`): "Emitido (fila)", PDF aberto, depois recusa definitiva ("data do fato no futuro").
  - Código:
    - `validateLegalDocumentBeforeEmission` (`index.html:16741-16772`) não confere dígito do CPF/CNPJ, data futura ou anterior a 5 anos, prazo máximo (o servidor exige 1–365, `artigos_plural.sql:83`), nem a regra de natureza;
    - o servidor confere (`artigos_plural.sql:51-57, 83`);
    - `PdfViewer.abrir` é chamado também quando `recusado = true` (`index.html:14359`).
- **Impacto:** ato com sujeito passivo errado ou data impossível entregue ao contribuinte, que nunca será registrado; número oficial queimado. Este é o erro que o cliente quer evitar: depende só do sistema.
- **Correção:**
  - Validador único no aparelho, espelho das regras do servidor: dígito CPF/CNPJ (já existe `validarDocumentoFiscal`), data ≤ hoje e ≥ hoje−5 anos, prazo dentro da faixa do município, hipótese A/B. Roda **antes** de reservar o número, com a mensagem no campo.
  - Nunca abrir o visualizador de um ato recusado; mostrar "Recusado: corrija X" e voltar ao campo.
  - Teste de paridade: as mesmas tabelas de casos rodam no SQL e no JS.
- **Esforço:** P/M.
- **Teste:** `conf.py cnpj_invalido` e `validacao`: bloqueio no aparelho, número intacto, nenhum PDF.
- **Fase:** 1 (o roteiro já prevê Vitest para "validações").

### APP-ERR-2 — ALTO — A tela deixa o fiscal editar ficha já validada, e o resultado é recusa eterna com aviso a cada 2 minutos (Sistema)
- **Evidência:**
  - `conf.py transferencia`, 1ª rodada (`conf_6.log`): ficha validada aberta pelo botão "Ver / Editar Ficha". Ao digitar: "Não sincronizado: ficha já validada pela chefia — solicite a reabertura". A ficha fica na fila e o aviso se repete em cada sincronização.
  - O mesmo aviso apareceu no percurso de usabilidade normal (captura `ux_360_fiscal_lavrar_modal.png`).
  - O servidor proíbe (`dfp_base.sql:625-627`), mas a tela não sabe disso. Lista: botão `data-start-ficha` em `index.html:5559-5562`.
- **Correção:**
  - Ficha validada (e redistribuída, APP-CONF-10) abre **somente leitura**, com "Pedir reabertura à chefia".
  - O mesmo vale para status que o servidor recusa.
  - Aviso repetido vira pendência única (APP-CONF-3).
- **Esforço:** P.
- **Teste:** e2e: ficha validada não tem campos editáveis, e nenhuma recusa aparece.
- **Fase:** 1.

### APP-ERR-3 — ALTO — Mensagens cruas ou que mandam fazer a coisa errada (Sistema)
- **Evidência:**
  - Mensagem crua do Postgres: `duplicate key value violates unique constraint "dfp_demandas_pkey"` (`conf_7.log`, transferência). `friendlyDbError` devolve qualquer mensagem sem `DFP:` como veio (`index.html:4674-4678`).
  - "Armazenamento local cheio. **Sincronize com a internet para liberar espaço**" (`:4968`). Sincronizar não libera nada (APP-CONF-2).
  - "Ficha excede 600 KB — **anexos devem ir para o armazenamento**" para um **texto** colado (`conf_2.log`, `ficha_grande`).
  - "Sincronizando N registro(s) salvo(s) offline **com o Supabase**…" sem nada sendo enviado (APP-CONF-14).
  - "Erro ao montar o PDF. Verifique os arquivos anexados." para qualquer falha (`:6762`).
- **Situação:** é complemento do achado #13 da revisão, que tratou só da falha de rede.
- **Correção:**
  - Catálogo de mensagens por código (como `mensagemErro` de `integracoes.js`), com "o que aconteceu + o que fazer".
  - Mensagem sem código vira "Não foi possível salvar (código X). Seus dados continuam no aparelho." e vai para o registro de erros.
- **Esforço:** P.
- **Teste:** varredura que injeta cada código de erro e confere que nenhum texto em inglês ou de banco chega à tela.
- **Fase:** 1.

### APP-ERR-10 — ALTO — Emoji ou letra fora do Latin-1 (colados do WhatsApp/Colab) corrompem o PDF oficial (Sistema)
- **Evidência:** `conf.py emoji` (`logs/conf_8.log`, captura `capturas/conf_emoji_pdf.png`). Razão social "Bar do Zé 🍺 Ltda" e orientação com 🙏 ✅, aspas tipográficas e "ŝ, ğ, 中文". O ato foi **emitido e registrado** (`TO-2026-0001`, banco com "Bar do Zé 🍺 Ltda"), mas o PDF sai assim:
  - o nome aparece como **"B a r  d o  Z é  Ø<ß:  L t d a"** (letras espaçadas e lixo no lugar do emoji);
  - o texto da orientação fica espaçado e com "Ø=ÞO";
  - os caracteres CJK e "ŝ" desaparecem.
- **Causa:** o jsPDF usa só a fonte padrão Helvetica, sem fonte Unicode embutida (81 `setFont('helvetica')`, nenhum `addFont`; `buildTalaoPdfBlob`, `index.html:12169`). Nenhum campo limita os caracteres aceitos.
- **Impacto:** ato oficial com o nome do sujeito passivo ilegível (risco de nulidade). O hash do conteúdo registra o texto com emoji, e o PDF mostra outra coisa.
- **Correção:**
  - Normalizar a entrada antes de emitir: tirar emoji e símbolos fora do Latin-1, trocar aspas e travessões, e mostrar o resultado ao fiscal antes de gerar.
  - Ou embutir uma fonte Unicode (ex.: Noto Sans) só no gerador do ato.
  - Mesma regra no servidor (`dfp_emitir_documento`), recusando o que não sai no PDF.
- **Esforço:** P.
- **Teste:** `conf.py emoji`: o nome sai legível ou a emissão é bloqueada com mensagem no campo. Teste unitário do normalizador.
- **Fase:** 1 (`documentos/`).

### APP-ERR-4 — MÉDIO — "Atualizar agora", recarregar ou o botão Voltar do Android apagam a lavratura em andamento (Sistema)
- **Evidência:**
  - `conf.py recarregar` (`conf_5.log`): com o modal do auto aberto e o relato digitado, aparece o aviso "Nova versão disponível — **o rascunho da ficha fica salvo** — Atualizar agora". Depois de tocar: relato e infringência voltam aos valores sugeridos e o texto digitado se perde.
  - O modal de emissão não guarda rascunho (`:9701-9716` salva só a ficha).
  - Não há `pushState`/`popstate` (grep): no app instalado, "Voltar" fecha o app em vez de fechar o modal.
- **Correção:**
  - Rascunho da emissão por ficha (IndexedDB) e aviso de atualização adiado enquanto um modal de emissão estiver aberto.
  - Entradas de histórico para modais, para que Voltar feche o modal.
  - `visibilitychange: hidden` grava o que estiver pendente.
- **Esforço:** M.
- **Teste:** `conf.py recarregar`: o relato volta.
- **Fase:** 1 (ui/).

### APP-ERR-5 — MÉDIO — Toque duplo em "Gerar Despacho" grava dois despachos (Sistema)
- **Evidência:** `conf.py duplo` [1] (`conf_5.log`): 2 envios seguidos do formulário geram **2 PDFs** em `…/despachos/`. `handleGerarDespacho` não desabilita o botão (`index.html:6724-6764`).
- **Correção:** `comBotao`/trava enquanto gera, como na emissão.
- **Esforço:** P.
- **Teste:** `conf.py duplo` = 1 PDF.
- **Fase:** 1.

### APP-ERR-6 — MÉDIO — Campo inválido numa seção recolhida faz "Gerar Despacho" não fazer nada, sem mensagem (Sistema)
- **Evidência:** `conf.py validacao` [1]: e-mail `contato@` com a seção 2 recolhida. O toque não gera despacho nem aviso; só o console registra "An invalid form control with name='' is not focusable". O formulário usa validação nativa (sem `novalidate`), e as seções se recolhem com `hidden` (`index.html:9936-9945`).
- **Correção:** `novalidate` + validação própria que abre a seção, rola até o campo e diz o que corrigir.
- **Esforço:** P.
- **Teste:** cenário [1] mostra a mensagem no campo.
- **Fase:** 1.

### APP-ERR-7 — MÉDIO — Sem limite de tamanho nos textos: 700 mil caracteres colados fazem a ficha ser recusada e ficar presa (Sistema)
- **Evidência:**
  - `conf.py ficha_grande` (`conf_2.log`): `maxLength = -1` no campo de irregularidades. O servidor recusa (54000), a ficha fica na fila e o aviso se repete a cada ciclo (3/3).
  - Há 34 `maxlength` para ~400 campos.
- **Correção:** `maxlength` coerente com o servidor em todo `textarea`/`input`, contador visível perto do limite e corte avisado na colagem.
- **Esforço:** P.
- **Teste:** colagem de 700 mil caracteres vira texto cortado com aviso, e a ficha sincroniza.
- **Fase:** 1.

### APP-ERR-8 — MÉDIO — Ações irreversíveis sem confirmação nem desfazer (Sistema)
- **Evidência:**
  - "Usar a do servidor" descarta a versão local da ficha **sem confirmar** (`index.html:15253-15263`). "Manter a minha" sobrescreve a do servidor sem mostrar a diferença.
  - Remover foto ou documento é imediato, sem confirmação nem desfazer (`:5930-5935`, `:5959-5964`); a remoção da foto nem é gravada (APP-CONF-5).
  - Há 13 `confirm()` no app inteiro.
- **Correção:**
  - Diálogo com o que muda (diferença campo a campo) antes de "Usar a do servidor" ou "Manter a minha".
  - "Desfazer" de 5 s ao remover anexos.
- **Esforço:** P/M.
- **Teste:** e2e das três ações.
- **Fase:** 1.

### APP-ERR-9 — BAIXO — Entradas sem ajuda de teclado ou formato (agrupado) (Sistema)
- CNPJ/CPF sem máscara nem formatação ao sair do campo. É `type=text`, o que é correto para o CNPJ alfanumérico, mas falta formatar.
- Valor da multa (`edMulta`, `fvAutuadoValor`) em texto livre, sem conferir vírgula ou ponto nem número negativo.
- 12 `inputmode` no app; não há em matrícula, inscrição e número do processo.
- **Correção:** máscaras leves com `inputmode`; parse de valor monetário "1.234,56" com mensagem.
- **Esforço:** P.
- **Fase:** 1.

**Sem achado (conferido):**
- XSS por dado digitado: 0 em 16 campos × todas as abas (ver "Pontos fortes").
- Atualizar o SW não apaga a fila nem as fichas: IndexedDB e `localStorage` ficam, e só os caches de outra versão são removidos (`sw.js:36-41`, leitura).
- Documento emitido no servidor sem resposta ao app: o reenvio da fila devolve `ja_emitido` com o mesmo número (`artigos_plural.sql:40-48`, leitura + e2e existente). Não gera duplicata.
- Duplo envio da Nova Demanda: 1 registro.
- Botão Emitir travado durante a emissão.
- Colagem dentro de campo: já corrigida na 2.14 (revisão #5).

## 3. Usabilidade e acessibilidade

### Como foi medido

`ux.py` percorre 29 telas, em 360×740 e em 412×915:
- **Fiscal:** entrar, minhas demandas, ficha (topo, fotos, medidas, finalizar), lavrar, PDF na tela, passo assinar/ciência, documentos, legislação, férias, sem sinal, menu, ajuda.
- **Chefia:** distribuição, nova demanda, painel por fiscal, repositório, documentos, férias, estatísticas, pós-campo, contribuintes.
- **Admin:** equipe, município, integrações, leis, segurança.

Em cada tela o script tira captura e mede:
- axe-core 4.14.1 (WCAG 2.0, 2.1 e 2.2, níveis A e AA);
- alvos de toque menores que 44 px (meta do cliente e das plataformas) e menores que 24 px (WCAG 2.2 AA);
- textos abaixo de 14 px e de 12 px;
- comprimento da tela em alturas de viewport;
- posição das ações principais.

Os números estão em `logs/ux_360x740.json` e `logs/ux_412x915.json`; as capturas, em `capturas/ux_<largura>_<tela>.png`. As violações únicas (regra + elemento) estão em `logs/axe_detalhe.json` (`axe_detalhe.py`).

| Tela (412×915) | Alvos < 44 px | Texto < 14 px (< 12 px) | Alturas de tela | Campos | axe (nós, soma) |
|---|---|---|---|---|---|
| Entrar | 15/17 | 10/16 (2) | 1,0 | 8 | 4 críticos, 3 sérios |
| Minhas demandas (25) | 37/51 | 316/349 (135) | 8,9 | 1 | 26 sérios |
| Ficha de vistoria | 62/80 | 104/126 (39) | 5,9 (7,6 em 360) | 37 | 3 críticos, 7 sérios |
| Lavrar (modal) | 85/113 | 156/180 (83) | 5,9 | ~21 no modal | 9 críticos, 7 sérios |
| Assinar/ciência | 78/99 | 145/168 (77) | 5,9 | — | 6 críticos, 7 sérios |
| Repositório (chefia) | 67/69 | 282/286 (142) | 3,2 | 5 | 4 críticos, 1 sério |
| Contribuintes | 42/45 | 377/382 (324) | 4,6 | 7 | 6 críticos, 25 sérios |
| Férias (fiscal) | 4/44 (36/44 em 360) | 37/45 | 1,0 | 0 | 39 críticos |
| Admin › Município | 28/81 | 94/103 (33) | 5,6 | 61 | 5 críticos, 3 sérios |
| Documentos / Legislação | 4/18 · 22/30 | 26/37 · 102/107 | 1,0 · 1,3 | — | 0 |

**axe, soma das 29 telas (o mesmo elemento conta em cada tela em que aparece):**
- 360 px: 162 nós críticos e 238 sérios;
- 412 px: 162 críticos e 236 sérios.

Por regra:
- `color-contrast` (sério): 227;
- `aria-required-parent` (crítico, calendário de férias): 76;
- `select-name` (crítico): 40;
- `label` (crítico): 39;
- `aria-prohibited-attr`: 6;
- `aria-required-children` (crítico): 4;
- `button-name` (crítico): 3;
- `scrollable-region-focusable`: 3;
- `target-size` (sério): 1.

**Violações únicas** (regra + elemento, 17 telas em 412 px, `axe_detalhe.py`): **216**, sendo **105 críticas** e **111 sérias**.

| Regra | Únicas | Exemplo |
|---|---|---|
| `color-contrast` (sério) | 105 | `text-slate-400` sobre `#f8fafc`: **2,45:1** a 9–11 px (Repositório, Segurança); subtítulo laranja da entrada: 3,71:1; "Acesso exclusivo…" 10 px: 2,56:1 |
| `aria-required-parent` (crítico) | 45 | calendário de férias: `role=columnheader`/`gridcell` sem `row` |
| `select-name` (crítico) | 29 | filtros `#distFilterCoord`, `#distFilterStatus`… |
| `label` (crítico) | 28 | `#fvData`, `#fvHorario` (ficha); `#edNumero`, `#edPrazo` (lavrar) |
| `scrollable-region-focusable` | 3 | tabelas das Estatísticas, trilha de auditoria |
| `aria-required-children`, `aria-prohibited-attr` | 2 + 2 | `#fdCalendario`; barra "Envelhecimento" |
| `button-name` (crítico) | 1 | `#btnFecharEmitirDoc` (o "X" do lavrar) |
| `target-size` (sério) | 1 | `#btnToggleSenha` |

Na tela de entrada o axe também encontra os filtros da Distribuição: o app inteiro está no DOM, coberto pela tela de entrada mas não escondido. Com o teclado ou o leitor de tela é possível chegar a controles do app antes de entrar.

### APP-UX-1 — ALTO — Letra pequena e alvos pequenos onde o fiscal trabalha (de pé, no sol, com uma mão) (Sistema)
- **Evidência:**
  - Em "Minhas demandas", 90 % dos textos têm menos de 14 px e 39 % menos de 12 px.
  - Em Contribuintes e Repositório, 98 % dos textos têm menos de 14 px.
  - O código usa `text-[10px]` 133 vezes, `text-[11px]` 356 vezes e `text-[9px]` 7 vezes.
  - Alvos menores que 44 px:
    - 78 % na ficha (62/80);
    - 75 % no lavrar (85/113);
    - "Iniciar Vistoria" tem ~32 px de altura (`px-3.5 py-2 text-xs`, `index.html:5559`);
    - o "X" do modal de emissão tem ~28 px e nenhum nome acessível (`#btnFecharEmitirDoc`, axe `button-name`);
    - a barra inferior tem 8 abas para a chefia e 9 para o admin, com rótulo de 10 px e rolagem horizontal; em 360 px "Documentos" aparece cortado (captura `ux_360_admin_equipe.png`).
  - O menu "texto maior" existe, mas vem desligado e a ficha continua com 10–11 px nos rótulos.
- **Correção:**
  - Piso de 14 px para texto lido em campo e 12 px só para metadados.
  - Alvos de 44 px, com `min-h-[44px]` já usado em várias telas.
  - Barra inferior com no máximo 5 destinos, o resto num "Mais".
  - Um teste automático que falha com alvo < 44 px ou texto < 12 px nas telas do fiscal.
- **Esforço:** M (CSS e componentes).
- **Teste:** `ux.py` com metas de 0 alvos < 44 px nas ações primárias e ≤ 10 % de texto < 14 px nas telas do fiscal.
- **Fase:** 1 (`ui/`) e 6 (eMAG/WCAG).

### APP-UX-2 — ALTO — Acessibilidade WCAG AA: rótulos, contraste, calendário e botões sem nome (Sistema)
- **Evidência (axe, ver tabela):**
  - **28 campos sem rótulo associado** (únicos; ex.: `#fvData`, `#fvHorario`, `#edPrazo`). Há 326 `<label>` e só 33 com `for=` (grep).
  - **29 `select` sem nome** (únicos; filtros da Distribuição e do Repositório).
  - **105 textos com contraste abaixo de 4,5:1**. O pior é `text-slate-400` sobre `#f8fafc` = 2,45:1, em texto de 9–11 px; o subtítulo laranja da entrada tem 3,71:1. A lista está em `logs/axe_detalhe.json`.
  - **Calendário de férias** com `role=gridcell`/`columnheader` sem `row` (`index.html:4479-4497`): 45 críticos únicos.
  - **Modais:** 10, dos quais 5 têm `role=dialog` e 3 `aria-modal` (grep).
  - **Tela de entrada:** os controles do app ficam alcançáveis atrás dela (ver acima).
- **Situação:** o roteiro pede axe nos e2e na Fase 6. Esta é a linha de base para essa fase.
- **Correção:**
  - `for`/`id` em todo rótulo e `aria-label` nos filtros.
  - Paleta com contraste conferido (`text-slate-500` no mínimo sobre branco).
  - Calendário com `role=grid` e linhas `role=row`.
  - Modais com `<dialog>` ou `role=dialog` + `aria-modal` + foco preso.
- **Esforço:** M.
- **Teste:** axe no e2e com 0 críticos e 0 sérios nas 29 telas.
- **Fase:** 6 (com início na 1, ao extrair `ui/`).

### APP-UX-3 — ALTO — O caminho até lavrar é longo e as ações principais ficam longe da mão (Sistema)
- **Evidência (`ux.py`, 412 px):**
  - A ficha tem **37 campos** e **5,9 alturas de tela** (7,6 em 360 px).
  - "Emitir documento" na seção Medidas fica a ~3.800 px do topo; há um atalho no topo (`#btnAtalhoEmitir`).
  - No modal de lavrar, o botão **"Emitir" fica a ~2.000 px abaixo** do início, depois de ~21 campos (`#btnEdGerarPdf` a 5.804 px na página, `#edTipo` a 3.802 px).
  - O tipo vem pré-marcado como **INTIMAÇÃO**, e para lavrar um termo é preciso trocar.
  - Do toque em "Iniciar Vistoria" ao PDF na tela são, no caminho mínimo (`ux.py`, contador de toques), 5 toques de navegação (iniciar, emitir documento, tipo, texto, emitir) mais o preenchimento de pelo menos 3 campos e ~5 telas de rolagem.
  - Depois vêm assinatura e ciência, que exigem **sair do app** (baixar o PDF, abrir o assinador gov.br, voltar e enviar o PDF assinado). Captura `ux_360_fiscal_passo_assinar_ciencia.png`.
- **Correção:**
  - Lavratura em etapas curtas (tipo → sujeito → fato → base legal → conferir) com o botão principal fixo no rodapé.
  - Tipo sugerido pela ficha (desfecho), não fixo.
  - Ficha em modo "essencial" com os 10 campos que mais se usam abertos, o resto recolhido.
- **Esforço:** G (redesenho de fluxo).
- **Teste:** teste de tarefa cronometrado com fiscais (≤ 2 min da ficha aberta ao PDF) e contagem de toques no e2e.
- **Fase:** 1 (com a extração de `fiscalizacao/` e `documentos/`).

### APP-UX-4 — MÉDIO — Jargão técnico e textos que assustam ou confundem (Sistema)
- **Evidência:**
  - "Documento Imutável (Integridade SHA-256 Travada)", "PDF SHA-256: … | Manifesto: …" e um botão amarelo grande **"Emitir Ato Retificador"** logo depois de emitir, acima do passo seguinte (captura `ux_360_fiscal_passo_assinar_ciencia.png`). A ação rara e arriscada aparece antes da comum.
  - "snapshot imutável" no lavrar.
  - "Base central … (Supabase `dfp_demandas` + bucket `dfp_despachos`)" no Repositório (captura `ux_360_chefia_repositorio.png`).
  - "Sincronizando … com o Supabase", "Modo Local", "PROD", "CSV (BOM)".
  - Contagem: "Supabase" em 25 linhas e "SHA-256" em 21.
- **Correção:**
  - Glossário de interface: "conferência de autenticidade" em vez de "SHA-256", "salvo no servidor" em vez de "Supabase".
  - "Retificar" num menu "Mais ações".
- **Esforço:** P.
- **Fase:** 1.

### APP-UX-5 — MÉDIO — Tabelas largas e telas de gestão pensadas para computador (Sistema)
- **Evidência:**
  - Repositório em 360 px: tabela de 7 colunas com rolagem horizontal escondida (captura `ux_360_chefia_repositorio.png`).
  - Estatísticas: a tabela de pontos corta "Notificações In…" sem indicar rolagem (`ux_360_chefia_estatisticas.png`; axe `scrollable-region-focusable`).
  - Contribuintes: 324 textos com menos de 12 px.
- **Correção:** cartões no celular em vez de tabela; rolagem visível e focável.
- **Esforço:** M.
- **Fase:** 1 (`gerencial/`).

### APP-UX-6 — MÉDIO — Retorno que esconde a ação e estados que não orientam (Sistema)
- **Evidência:**
  - Os avisos (toasts) aparecem sobre os botões principais: "Abrir assinador gov.br" na captura do passo assinar e "Iniciar Vistoria" na lista. Somem em 3,8 s (`index.html:4983-4986`).
  - Erros importantes (recusa, conflito) só aparecem como toast, que some (APP-CONF-3).
  - O status de sincronização some no celular (APP-CONF-3) e mente no banner (APP-CONF-14).
- **Correção:**
  - Toasts acima da barra de ações ou no topo.
  - Avisos que pedem ação ficam numa caixa persistente até a ação.
- **Esforço:** P.
- **Fase:** 1.

### APP-UX-7 — BAIXO — Polimento (agrupado) (Sistema)
- O botão Voltar do Android fecha o app em vez de fechar o modal (APP-ERR-4).
- Sem ajuda contextual na ficha e no lavrar. A Ajuda é uma FAQ geral, com 653 textos menores que 14 px.
- O primeiro uso não tem roteiro guiado. As "Novidades da versão" cumprem parte disso.
- Data no seletor nativo segue o idioma do aparelho, não o do app.
- O aviso de ciência do admin (vermelho, no topo de Administração) é bom exemplo de orientação; replicar o padrão nas telas do fiscal.

## 4. Desempenho

### Como foi medido

Script `perf.py` (resultados em `logs/perf_*.json`).

**Configuração:**
- Chromium 158 sem interface, 412×915, emulação de celular.
- **CPU 4× mais lenta** (`Emulation.setCPUThrottlingRate`).
- **4G lenta** do Lighthouse: 562,5 ms de latência por requisição, 1.474,56 kbit/s de descida e 675 kbit/s de subida (`Network.emulateNetworkConditions`).
- **3 repetições, mediana.**
- O servidor estático (`harness/srv.py`) comprime em gzip e responde 304 na revalidação, como a publicação.
- A máquina estava **compartilhada** (carga média entre 1,5 e 4,1 durante as medições).

**O que cada parte mede:**
- **Tela útil:** momento em que a tela de entrada fica visível (MutationObserver).
- **Interativo:** DOMContentLoaded mais as tarefas longas (`PerformanceObserver longtask`).
- **Volume:** demandas semeadas no banco (payload ~3,3 KB), descarregadas pelo app.
- **Resposta visual:** maior duração de evento da Event Timing API, que mede do toque à pintura.

### Tabela de linha de base e metas propostas

Todas as medidas com CPU 4× e, quando há rede, 4G lenta; mediana de 3.

| # | Métrica | Método | Linha de base 2.14.0 | **Meta proposta (orçamento)** |
|---|---|---|---|---|
| 1 | Tela de entrada útil, **a frio** (sem cache) | `perf.py carga` | **3,34 s** (3,33 / 3,34 / 3,37); FCP 2,05 s; TTFB 0,57 s | **≤ 2,5 s**; FCP ≤ 1,5 s |
| 2 | Tela de entrada útil, **a quente** (app instalado, SW) | idem | **0,64 s** (0,57 / 0,64 / 0,64); FCP 0,23 s | ≤ 1,0 s (manter) |
| 3 | Abertura do app instalado com **sinal fraco** (servidor responde em 25 s) | `sw_test.py` | **25,5 s** (sem sinal: 0,4 s) | **≤ 1,5 s** em qualquer rede |
| 4 | Bytes transferidos na abertura (gzip) | carga a frio | 508 KB (+27 KB com o `supabase.js` real; o arnês usa o simulado) | **≤ 250 KB** até a tela de entrada |
| 5 | JS/CSS/HTML decodificados na abertura | idem | 1,92 MB | ≤ 600 KB |
| 6 | Tarefas longas na abertura | `longtask` | 4 tarefas, 621 ms no total, maior 237 ms | maior ≤ 200 ms; total ≤ 300 ms |
| 7 | Nós de DOM na tela de entrada | CDP `Performance.getMetrics` | 10.506 | ≤ 1.500 |
| 8 | "Entrar" → sair da tela de entrada (0 demandas) | `perf.py login 0` | **7,2 s** (fiscal e admin) | **≤ 3 s** |
| 9 | Entrar → sincronização inicial completa | `perf.py login 0/2000` | fiscal 12,2 s (0) / **34,7 s (1.000)**; admin 13,1 s (0) / **57,9 s (2.000)** | **≤ 5 s**, independente do histórico (sincronização incremental) |
| 10 | Chamadas ao servidor na entrada | ponte + `request` | 18–24; no máximo 4–5 em paralelo; 5 reservas de talão em série; 4 chamadas duplicadas; `payload` inteiro em páginas de 500 | ≤ 8; nenhuma duplicada; colunas de lista; reservas numa chamada |
| 11 | Maior tarefa longa durante a sincronização | `longtask` | fiscal 1.000: **1,06 s** (777–1.192); admin 2.000: **1,92 s** | ≤ 200 ms |
| 12 | Troca de aba com 5.000 demandas (bloqueio) | `perf.py volume 6000` | Distribuição **5,4 s**; Repositório **8,6 s**; Contribuintes **12,9 s**; Estatísticas 3,5 s; Documentos 1,8 s | **resposta visual ≤ 100 ms; tela pronta ≤ 1 s** |
| 13 | Busca no Repositório, por tecla (Event Timing) | idem | **8,1 s** por tecla; 14 s para 3 letras | ≤ 100 ms (INP) |
| 14 | Abrir o detalhe de uma ficha (5.000) | idem | 3,3 s | ≤ 500 ms |
| 15 | Nós de DOM depois de percorrer as abas (5.000) | CDP | **1.143.203** | ≤ 5.000 (paginação/virtualização) |
| 16 | Estado no `localStorage` | `conf.py cota`, `teto5000.py` | estoura a cota com ~1.500–2.000 demandas (fiscal 1.000 = 3,2 MB; admin 2.000 = falha) | dado de trabalho fora do `localStorage` (IndexedDB) |
| 17 | Demandas visíveis para a chefia | `teto5000.py` | **5.000 de 6.000** (teto silencioso) | 100 % (paginação no servidor) |
| 18 | Lavrar sem rede → PDF desenhado na tela | `perf.py emissao` | **0,50 s**; maior tarefa longa 183 ms | ≤ 1 s (manter) |
| 19 | Compressão de foto 12 MP | `conf.py fotos` | 1,3 s por foto no fio principal (4 fotos = 5,2 s) | ≤ 300 ms de fio principal por foto (Worker) |
| 20 | Memória em 5 min trocando de aba (admin, 412 trocas, base vazia) | `perf.py memoria` | heap 5,9 → 8,1 MB (30 s) → **8,7 MB** (5 min); nós 12.685 e 578 ouvintes **estáveis** | crescimento ≤ 1 MB em 5 min (atendido) |
| 21 | Download a cada versão nova (SW, `cache: 'reload'`) | `sw.js` + tamanhos | 20 arquivos: shell 2,14 MB (571 KB gzip) + opcionais 2,18 MB (642 KB gzip), mesmo sem mudança | ≤ 300 KB por atualização típica (nomes com hash) |
| 22 | Resposta da emissão online com o servidor mudo | `conf.py pendurado` | **> 60 s** "Aguardando emissão" | ≤ 10 s, depois cai na fila com o PDF na tela |

Não deu para medir a abertura a quente **só com o cache HTTP** (sem SW): o Playwright desliga o cache HTTP quando há interceptação de rede, e as 3 amostras repetiram a carga a frio (`perf_carga.json`, `quente_http`). O caso real do app instalado é o nº 2.

### APP-PERF-1 — ALTO — Entrar demora 7 s, e com histórico a sincronização inicial leva até 1 min, com o app travando (Sistema)
- **Evidência** (`perf.py login`, `logs/perf_login.json` e `perf_login_2000.json`):
  - **7,0–7,3 s do toque em "Entrar" à saída da tela de entrada**, mesmo com 0 demandas. A cadeia é em série: auth → `dfp_meu_perfil` → `get_my_entitlements` → base jurídica (638 KB, 168 KB gzip, pedida com `cache: 'no-cache'` a cada entrada, `index.html:10465`) → PBKDF2 → `dfp_servidores` (`:7848-7877`).
  - Sincronização inicial completa:
    - 0 demandas: 12,2 s (fiscal) e 13,1 s (admin), com 18–20 chamadas e no máximo 4–5 em paralelo;
    - **1.000 demandas (fiscal): 34,7 s**;
    - **2.000 demandas (admin): 57,9 s**, com 9–13 tarefas longas somando 2,5–3,0 s; a maior tem **1,7–1,9 s**, com a tela travada.
  - Excessos:
    - `select payload` inteiro de todas as demandas, em páginas de 500 **em série** (`:4690-4700`);
    - **5 `dfp_reservar_talao` em série** também para o admin, que não lavra (`garantirEstoque`, `:11961-11968`);
    - `dfp_produtividade`, `dfp_painel_fiscais`, `dfp_painel_indicadores` e `dfp_ferias_calendario` são chamados **2×** (desenho inicial + redesenho depois da sincronização).
- **Impacto:** a cada entrada o fiscal espera, e o app trava por até 2 s. O pacote de dados cresce com o histórico. Junto com APP-CONF-2, o admin com 2.000 demandas já não consegue gravar o estado (`bytes_estado_localStorage = 1466`, ou seja, o estado não foi salvo).
- **Correção:**
  - Paralelizar perfil, direitos e servidores.
  - Base jurídica por versão (ETag, cache do SW, sem `no-cache`).
  - Sincronização incremental (`updated_at > último`) com colunas da lista em vez do `payload` inteiro; o detalhe é baixado ao abrir.
  - Talão só para quem lavra, com as 5 séries numa chamada.
  - Remover as chamadas duplicadas.
- **Esforço:** M.
- **Teste:** `perf.py login 2000`, com as metas da tabela.
- **Fase:** 1 (`infra/` e `auth/`).

### APP-PERF-2 — ALTO — O app instalado espera a rede para abrir: 25 s com sinal fraco, mesmo com tudo guardado (Rede dispara; defeito do Sistema)
- **Evidência:**
  - `sw_test.py` [1]–[2]: sem sinal abre em 0,4 s (cache); com o servidor demorando 25 s, abre em **25,5 s**.
  - A navegação é "rede primeiro" sem tempo-limite (`sw.js:76-85`).
  - A quente pelo SW, a tela de entrada aparece em 0,64 s (tabela); o gargalo é só a espera da rede.
- **Correção:** navegação "cache primeiro" com revalidação em segundo plano e aviso "nova versão", que já existe; ou `navigationPreload` + `Promise.race` de 2 s.
- **Esforço:** P.
- **Teste:** `sw_test.py` [2] ≤ 1,5 s.
- **Fase:** 1 (SW).

### APP-PERF-3 — CRÍTICO — Com volume real a gestão fica inutilizável: 5–13 s por troca de aba e 8 s por tecla na busca (Sistema)
- **Evidência** (`perf.py volume 6000`, `logs/perf_volume_6000.json`): admin com 6.000 demandas no banco (5.000 carregadas, APP-CONF-13), CPU 4×, mediana de 3 repetições.
  - Duração do bloqueio da tela (tarefa longa) ao abrir cada aba:

    | Aba | Bloqueio (mediana) |
    |---|---|
    | Distribuição | **5,4 s** |
    | Repositório | **8,6 s** |
    | Contribuintes | **12,9 s** |
    | Estatísticas | 3,5 s |
    | Documentos | 1,8 s |

  - **Busca do Repositório:** **8,1 s de resposta por tecla**, pela Event Timing API, e 14 s de tela presa para digitar 3 letras.
  - Abrir o detalhe de uma ficha: 3,3 s.
  - **1.143.203 nós de DOM** depois de 3 voltas pelas abas. O tempo do Repositório e de Contribuintes cresce entre as voltas (5,9 → 9,8 s; 7,0 → 13,3 s).
  - Código:
    - as listas desenham **todas** as linhas com `innerHTML`, sem paginação nem virtualização, e com 2 ouvintes por linha (`renderRepositorio`, `index.html:6818-6848`; `renderDistribuicao`, `:5432`; `renderContribuintes`, `:7352`);
    - a busca redesenha a cada tecla, sem espera (`:8947-8950`);
    - `switchTab` regrava o estado inteiro (`saveState`, `:5354`) e redesenha o cabeçalho a cada troca;
    - `lucide.createIcons()` varre o DOM inteiro, 25 chamadas.
- **Impacto:** o app parece travado. Num celular intermediário a chefia não consegue usar Repositório nem Contribuintes num município médio.
- **Correção:**
  - Paginação ou virtualização no servidor (RPC com filtros e `range`), 50 por página.
  - Espera de 250 ms na busca.
  - Contagens por RPC agregada.
  - Não regravar o estado ao trocar de aba.
  - Ícones só no trecho novo (`createIcons({root})`).
- **Esforço:** M/G.
- **Teste:** `perf.py volume 6000`, com as metas da tabela.
- **Fase:** 1 (`gerencial/`), com a paginação no servidor.

### APP-PERF-4 — ALTO — Lista do fiscal e autossalvamento custam proporcionalmente ao histórico inteiro (Sistema)
- **Evidência:**
  - "Minhas demandas" desenha todas as demandas do fiscal, inclusive as concluídas (`renderMinhasDemandas`, `index.html:5479-5563`, desenho em `:5537`). Com 25 demandas já são 8,9 alturas de tela (`ux.py`).
  - Login com 1.000 demandas do fiscal: tarefas longas de até **1,2 s** (`perf_login_2000.json`, fiscal).
  - Cada autossalvamento (1,2 s depois de cada pausa na digitação) faz `JSON.stringify` do estado inteiro e regrava o `localStorage` (`:4959-4966`, `:6050`). Com 1.000 demandas são 3,2 MB por gravação; acima disso a gravação falha (APP-CONF-2).
- **Correção:**
  - Lista "a fazer" (não concluídas + últimos 30 dias) com "ver mais".
  - Gravação só da ficha alterada, em IndexedDB (APP-CONF-2).
- **Esforço:** M.
- **Fase:** 1.

### APP-PERF-5 — MÉDIO — A primeira abertura carrega o app inteiro (1,9 MB decodificados, 10,5 mil nós de DOM) (Sistema)
- **Evidência:**
  - `perf.py carga` (frio, 4G lenta, CPU 4×): FCP 2,05 s, **tela útil 3,34 s**, 508 KB transferidos (1,92 MB decodificados), 4 tarefas longas (621 ms; maior 237 ms) e **10.506 nós** de DOM já na tela de entrada.
  - Causas:
    - `index.html` com todas as telas (1,25 MB);
    - `leaflet.js`, `lucide-dfp.js` e `supabase.js` síncronos no `<head>` (`index.html:24-26`);
    - jsPDF (115 KB gzip) e qrcode baixados na abertura, ainda que com `defer`.
  - Os bytes da abertura já constam do achado #18 da revisão. Aqui entram os tempos e o DOM.
- **Correção:** é o objetivo da Fase 1 (Vite, divisão de código por tela). Leaflet, jsPDF e qrcode só quando usados; telas montadas sob demanda.
- **Esforço:** G (já planejado).
- **Teste:** `perf.py carga`, com as metas da tabela.
- **Fase:** 1.

### APP-PERF-6 — MÉDIO — Foto e PDF no fio principal (Sistema)
- **Evidência:**
  - Fotos: 4 fotos de 12 MP levam **5,2 s** de compressão com CPU 4× (`conf.py fotos`). `compressImageFile` decodifica a imagem inteira (48 MB RGBA por foto) e codifica com `canvas.toDataURL` no fio principal (`index.html:5836-5866`).
  - Se a foto não decodificar (ex.: HEIC), o original inteiro é guardado e enviado (`img.onerror → resolve(reader.result)`, `:5842`).
  - PDF: gerar um termo sem rede leva **0,5 s** até a página desenhada na tela (CPU 4×; maior tarefa longa 183 ms; `perf_emissao.json`). É bom e deve ser preservado; o risco está nas fotos.
- **Correção:**
  - `createImageBitmap(file, {resizeWidth})` + `OffscreenCanvas` num Worker.
  - Recusar ou converter o formato que não decodifica, com aviso.
  - PDF num Worker.
- **Esforço:** M.
- **Fase:** 1 (`fiscalizacao/` e `documentos/`).

### APP-PERF-7 — BAIXO — Memória: sem vazamento com base vazia; o problema é o desenho de tudo (Sistema)
- **Evidência:** `perf.py memoria` (`logs/perf_memoria.json`):
  - em 5 min e 412 trocas de aba, o heap estabiliza (8,1 → 8,7 MB) e nós e ouvintes ficam constantes;
  - com 5.000 demandas o DOM chega a 1,14 milhão de nós (APP-PERF-3), o que num aparelho de 3 GB leva a matar a aba.
- **Correção:** a de APP-PERF-3.
- **Fase:** 1.

## O que depende só do sistema × de rede, terceiros ou pessoas

| Origem | Achados |
|---|---|
| **Só do sistema**: o app ou o servidor erram mesmo com rede e pessoas perfeitas | CONF-1, 2, 3, 5, 11, 12, 13, 14, 15, 17; ERR-1 a 10; UX-1 a 7; PERF-1, 3, 4, 5, 6, 7 |
| **Disparado pela rede**: o defeito é o sistema não se proteger | CONF-4 (resposta lenta), CONF-6 (503 de servidor ou CDN), CONF-7 (sinal sem internet), CONF-8 (sem resposta), PERF-2 (abrir com sinal fraco) |
| **Disparado por terceiros** | Assinatura e ciência dependem do assinador gov.br/ICP fora do app (UX-3). Limpeza de armazenamento pelo navegador (CONF-12). Aparelho lento (CONF-5, que também acontece em aparelho rápido com mais fotos) |
| **Disparado por pessoas ou política** | Aparelho compartilhado (CONF-1). Chefia redistribui durante a vistoria (CONF-10). Contrato suspenso (CONF-9). Prazo do modo campo (CONF-16, decisão do município) |

## Não coberto

- **iPhone/Safari (WebKit)** não foi testado: só o Chromium está instalado. Ficaram de fora a limpeza de armazenamento em 7 dias do Safari, o Web Share Target e o comportamento do SW no iOS.
- **Supabase real:**
  - latência e limites do PostgREST/GoTrue/Storage;
  - **expiração e renovação do token**: o cliente simulado não expira sessão; "token expirado offline" foi avaliado só pelo código (`refreshCloudSession`, `onAuthStateChange`, `index.html:4665-4672, 16846-16860`), ver CONF-14;
  - `select` com `payload` em PostgREST de verdade.

  Os tempos de servidor medidos incluem a ponte de teste (um `psql` por chamada).
- **Aparelho real:**
  - a CPU 4× mais lenta aproxima um Android intermediário;
  - não medi memória de foto em aparelho com 3–4 GB, câmera real (`capture`), GPS, nem economia de bateria (Android congelando a aba em segundo plano).
- **Leitor de tela** (TalkBack/VoiceOver), zoom de 200 % e reflow a 320 px: não feitos à mão. Só o axe automático.
- **Teste com pessoas** (hesitação, tempo de tarefa): os números de toques e de alturas de tela são proxies automáticos.
- **Fluxos não percorridos de ponta a ponta:**
  - entrega/ciência completa (AR, edital, QSA);
  - contencioso e cobrança (Pós-Campo);
  - importador 1 clique e integrações e-Cidade/SEI (revisados em `$S/v214/revisao-app`);
  - emissão de CI de férias;
  - IA de enquadramento (Edge Function respondendo 503 no arnês).
- **Carga no servidor** (muitos usuários ao mesmo tempo): é a Fase 6.
- **Vazamento de memória:** só 5 min, no Chromium de mesa.
