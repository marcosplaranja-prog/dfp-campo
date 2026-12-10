# Changelog

## 2.14.5 — 2026-12-10 · Importar planilha: botões que não respondiam e modelo do app não reconhecido

> Só app (sem migração).

- **Botões "Conferir" e "Importar" parados (relato da chefia na demonstração):** o Chrome dispara o evento `cancel` no campo de
  arquivo quando a janela de escolha é fechada sem escolher, e esse evento sobe até o diálogo. O diálogo tratava qualquer `cancel`
  como "fechar com Esc" e zerava a tela por dentro: dali em diante, o arquivo escolhido era ignorado (nenhuma aba aparecia) e os
  botões ficavam desabilitados para sempre. Agora só o `cancel` do próprio diálogo conta. Sem arquivo, a tela diz que falta escolher.
- **O modelo do próprio app não era reconhecido:** o cabeçalho do "baixar modelo" usa o rótulo de cada campo ("Razão social / nome",
  "Matrícula do fiscal", "Nº da intimação"…), que não estava entre os nomes aceitos. Com o modelo, a importação de empresas e de
  fichas parava em "falta a coluna". O rótulo passa a valer como nome aceito, nos três tipos.
- **CI:** `node --test tests/importador/` rodava só `test-importador.cjs`; o `test-planilha.cjs` (que já acusava o modelo) ficava de fora.
  A etapa agora roda `tests/importador/test-*.cjs` (52 testes).
- **Testes:** e2e `run_importacao_planilha` (sem arquivo, aviso; seletor fechado sem escolha não trava — falhava na 2.14.4);
  Node: modelo do app reconhecido nos 3 tipos (falhava na 2.14.4). Novidades: aviso também para o fiscal (nada muda para ele).

## 2.14.4 — 2026-12-10 · Nova identidade no app da 2.14.3 e 2ª revisão de segurança da assinatura do relatório

> **Banco e app vão juntos:** aplique `20261218000100_evidencias_gravacao.sql` **antes** de publicar o app (ver `docs/IMPLANTACAO.md`, v2.14.4).
> A 0.6 (`20261216000100`) continua opcional; se for aplicada, use a versão deste pacote.

- **Nova identidade (vinda do master, publicada lá como "2.14.1"):** DFP passa a significar **Diligência e Fiscalização Pública**; o fiscal
  vê **DFP Campo** e a chefia **DFP Gestão**; o departamento sai da tela de login e aparece depois de entrar, no topo e no menu do usuário;
  título da página, manifest, rodapé, README e manual. A 2.14.3 publicada tinha saído de um código anterior a essa mudança e voltava ao
  visual antigo. Textos dos documentos oficiais e andamentos do SEI não mudaram.
- **ci-ajustes:** as duas correções já estavam cobertas (Deno sem `LD_LIBRARY_PATH` no `ci-local.sh`; a barra de baixo do celular da
  2.14.1, que rola de lado com alvo de 44 px, substitui o `min-w-0`).
- **2ª revisão de segurança da Fase 0.6:**
  1. *(médio)* **Evidências conferidas e pasta da ficha fechada.** O app só usa a foto/documento baixado do servidor se o SHA-256 for o
     registrado na ficha (o que não bate é descartado). No banco, `dfp_storage_insert` passa a exigir, em `dfp-evidencias`, que quem
     envia possa gravar a ficha (`app.pode_gravar_evidencia`: mesma regra do UPDATE de `dfp_demandas`; ficha ainda não enviada é aceita;
     id de ficha de outro município, não). Antes, qualquer servidor do município podia ocupar o caminho de uma foto ainda não enviada.
  2. *(médio, processo)* **Liberar senha com dados para confirmar por telefone.** "Assinaturas da equipe" e "Precisa de você" mostram a
     hora da criação, o aparelho (sistema e navegador; final do identificador do app) e se o aparelho já era usado pelo servidor, e desde
     quando (`app.assinatura_criacao_aparelho`, a partir da trilha; nunca coordenada).
  3. *(baixo)* **PDF assinado conferido antes de entregar:** o PDF baixado do storage só é entregue (também o "PDF da versão" do histórico)
     se o SHA-256 for o `pdf_sha256` registrado na assinatura; senão, aviso e nada é entregue.
  4. *(baixo)* **O que mudou desde a versão assinada:** depois de devolução ou alteração autorizada, a ficha e a tela de assinatura mostram
     ao fiscal cada campo alterado (antes → agora) e as fotos/documentos incluídos e retirados (`mudancas_desde_assinada` em
     `dfp_relatorio_situacao`, via `app.relatorio_mudancas`).
  - Para a 2.15 (não mudou aqui): a importação deixa a chefia criar ficha antiga já "Validada" com ela mesma como fiscal, o que conta na
    produtividade.
- **Testes:** SQL `24_testes_evidencias_gravacao.sql` (pasta da ficha por papel, ficha nova, outro município, inativo, `dfp-documentos`
  sem mudança, prova com a regra antiga; aparelho da criação; mudanças desde a versão assinada) e verificação nova no 22 (S5).

## 2.14.3 — 2026-12-10 · Importação de planilhas pela chefia (empresas, fichas antigas, documentos fiscais em papel)

> **Banco e app vão juntos:** aplique `20261217000100_importacao_planilhas.sql` **antes** de publicar o app (ver `docs/IMPLANTACAO.md`, v2.14.3).
> A carga real do relatório de vistorias é feita pela chefia na própria tela; a migração não grava dados de ninguém.

- **Tela** (Empresas › Importar planilha…, só chefia): XLS, XLSX ou CSV (CSV com decodificação UTF-8/Latin-1 e separador `;`/`,`), escolha da aba
  (a maior vem marcada; aba sem cabeçalho fica desabilitada), mapeamento de colunas editável, **Conferir** (simulação completa no
  servidor, sem gravar) e **Importar**, em lotes de 50 (limite de 8 s por comando no Supabase); modelo para baixar; relatório por linha com a linha da planilha.
- **Banco** (`dfp_importar_lote`): tipos `empresas`, `fichas` e `documentos`; só chefia; 500 linhas/3 MB por chamada; trava por município;
  cada linha em subtransação (linha ruim não derruba o lote; a simulação desfaz o trabalho real); idempotente (id da ficha por
  hash do município e da chave); CPF/CNPJ com dígito verificador (inclui CNPJ alfanumérico); fiscal por matrícula ou nome sem acento —
  ambiguidade é erro, sem cair no primeiro fiscal; coordenador só importa para a própria coordenação; data futura ou posterior à vigência
  da assinatura é recusada. Ficha antiga nasce concluída **na data da vistoria**, fora do regime assinar → validar, **Pendente** (ou
  Validada por opção), com número da planilha ou `IMP-…` (não gasta a série oficial). Documentos em papel (notificação/intimação/auto)
  entram no corpo da ficha. Empresas: só preenche campo vazio. Auditoria `IMPORTACAO_PLANILHA` só com contagens.
- **LGPD:** a planilha real tem CPF de feirantes e matrículas; **não vai para o repositório** (público). Todos os testes usam dados fictícios.
- **Revisão antes da produção:** a migração **não depende** da assinatura do relatório (0.6): sem ela não há vigência a respeitar; aplicada
  depois, as fichas já importadas continuam fora do regime (conferido aplicando a 0.6 por cima). "Validada" só com ficha concluída;
  documento com nº de ficha repetido (séries PROV-/TESTE-, fora do índice único) é recusado em vez de cair numa ficha qualquer; o app
  envia 50 linhas por chamada (o Supabase corta o comando em 8 s).
- **Testes:** SQL `23_testes_importacao_planilhas.sql` (83 verificações e 9 mutantes mortos; a suíte inteira passa também num banco sem
  as migrações 20261214/20261216, igual à produção), Node `tests/importador/test-planilha.cjs`
  (11) e e2e `run_importacao_planilha.py` (10 verificações, incluindo celular 390×844 e ausência de dados da planilha no console).
  A leitura de `.xlsx` binário com a biblioteca real não foi exercitada no ambiente de desenvolvimento (CDN bloqueada): o e2e usa a
  biblioteca simulada; confira com um `.xlsx` fictício ao publicar.

## 2.14.2 — 2026-12-04 · Assinar e gerar relatório (Fase 0.6): assinatura eletrônica interna, ficha travada e pedido de alteração

> Recurso do roteiro (`docs/fases/FASE_0_6.md`, contrato `docs/fases/FASE_0_6_CONTRATO.md`). **Banco e app vão juntos:** aplique a
> migração `20261216000100_assinatura_relatorio.sql` **antes** de publicar o app (ver `docs/IMPLANTACAO.md`, v2.14.2). É a assinatura
> **interna** do DFP (quem, quando, resumo do conteúdo e do PDF); a assinatura oficial do processo continua sendo a do SEI.

### Banco (migração `20261216000100_assinatura_relatorio.sql`, equipe do banco)
- Senha de assinatura de 6 dígitos por servidor (`app.assinatura_senhas`: resumo bcrypt com sal e pimenta em `app.segredos`; nunca a
  senha), criada/trocada com a senha de login conferida no servidor; senhas triviais recusadas; limites por minuto/dia, bloqueio em 5
  erros seguidos, desbloqueio pela chefia e "zerar" pela administração, sempre com motivo e auditoria.
- Assinaturas do relatório (`dfp_relatorio_assinaturas`, com versão, código verificador, resumo canônico do conteúdo e do PDF), pedidos
  de alteração (`dfp_relatorio_pedidos`) e as funções `dfp_assinatura_*` e `dfp_relatorio_*` do contrato.
- **Trava no servidor:** ficha com assinatura válida recusa mudança de conteúdo por qualquer caminho (`42501` / `DFP_FICHA_ASSINADA`);
  devolução da chefia destrava.
- **Assinar → validar garantido no banco** (`app.relatorio_exige_assinatura`, trava também no INSERT): ficha concluída a partir da
  vigência não fica "Validada" sem o relatório assinado — validação, ficha nova gravada já validada ou conclusão de ficha já validada
  (`22023` / `DFP_AGUARDANDO_ASSINATURA`), também pelo app 2.14.1 ou por chamada direta. Fichas concluídas antes da vigência e
  validação de ficha ainda não concluída continuam como antes; `eu.pode_validar` espelha a regra.
- **Revisão de segurança 1 (correções no banco; delta para o app em `docs/fases/FASE_0_6_CONTRATO.md` §14):**
  - **Senha de assinatura (A1):** trocar exige a senha de assinatura **atual** (não a de login), com os mesmos limites e bloqueio;
    a senha **criada** (primeira vez ou depois de zerada) nasce **aguardando liberação** e só assina depois que a chefia imediata,
    a direção ou a administração a libera (`dfp_assinatura_liberar_senha`, com motivo e trilha; nunca a própria); a criação avisa
    o servidor e quem libera (`dfp_notificacoes`); recusa própria `SENHA_AGUARDANDO_LIBERACAO` antes do bcrypt, sem contar erro.
  - **Ninguém devolve nem valida a própria ficha** no regime da assinatura (A2, `DFP_PROPRIA_FICHA`); a chefia que é a fiscal da
    ficha devolvida a reenvia como "Pendente" (M4); devolver ficha assinada exige parecer de 15+ (B1, `DFP_PARECER_DEVOLUCAO`) e a
    trilha leva quem devolveu (o servidor da sessão; "sistema" sem sessão — B5) e o papel.
  - **Trava mais fechada:** imagem embutida e arquivo das fotos/documentos (M1), cópias de status/fiscal/número no payload (M2);
    marcas `_…` nunca gravadas (B4); ficha concluída aguardando assinatura não muda de fiscal sem reabrir (I1,
    `DFP_REDISTRIBUICAO_CONCLUIDA`).
  - **PDF registrado** só com o arquivo enviado pelo próprio signatário ao Storage e só para a assinatura válida (B2,
    `DFP_PDF_NAO_ENCONTRADO` / `DFP_ASSINATURA_SUBSTITUIDA`); repetir a chave de assinatura substituída não volta como "ok" (B3).
  - **Leitura REST** das tabelas novas só nas colunas que o app usa (B6: conteúdo, declaração, resumo do registro e chave ficam no
    servidor); tentativas de senha guardadas por 90 dias, com job diário `dfp-assinatura-tentativas-expurgo` onde há pg_cron (B7).

### App
- **"Gerar Despacho" virou "Assinar e gerar relatório"** (`app/index.html`, módulo `AssinaturaRelatorio`): a ficha é enviada antes; a
  tela de assinatura mostra o resumo do conteúdo **do servidor**, a declaração exata e pede a senha; chave de idempotência por abertura e
  botão travado durante o envio (toque duplo = uma assinatura); ficha mudada no servidor (`DFP_FICHA_ALTERADA` ou resumo local diferente)
  é recarregada e mostrada de novo. O PDF leva o bloco `bloco_pdf` **exatamente** como veio, o código no rodapé de todas as páginas e nas
  páginas de anexos; o SHA-256 do PDF é registrado (`dfp_relatorio_registrar_pdf`) e só então o `pdfPath` é gravado na ficha. O despacho
  e o WhatsApp saem do relatório assinado (mensagem com o código).
- **Menu do usuário › "Senha de assinatura"** (criar/trocar com a senha de login; situação; mensagens do contrato para senha fácil,
  login errado, conta sem senha de login, bloqueio e espera). As senhas nunca vão para o armazenamento do aparelho, a telemetria, o
  console ou a fila; campos `one-time-code`/`current-password`, limpos depois de cada envio. A senha de login também deixa de ficar no
  campo escondido da tela de entrada depois de entrar.
- **Sem internet:** nada é assinado e nada que permita assinar fica no aparelho; o PDF sai com faixa e marca-d'água **"NÃO ASSINADO —
  rascunho"** em todas as páginas (e nas páginas de anexos); a ficha fica em **"Precisa de você" → assinatura do relatório** (aba
  Demandas), com **Assinar agora** (um toque) quando o sinal voltar. Rascunhos não vão para o armazenamento.
- **Ficha assinada travada:** só leitura no app para qualquer papel (a validação da chefia continua livre), com o código; painel na ficha
  com **Baixar relatório assinado**, **Pedir para alterar** (justificativa ≥ 15; um pedido pendente; situação e cancelamento),
  **Histórico de versões** (PDF de cada versão). Autorizado ou devolvido, a ficha destrava e é assinada de novo (v2…).
- **Fila:** `DFP_FICHA_ASSINADA` e `DFP_AGUARDANDO_ASSINATURA` são recusas definitivas (sem reenvio automático, sem laço — nem pelo
  autossalvamento da ficha aberta), com o motivo e as ações: **Pedir para alterar** / **Descartar minha alteração (usar a assinada)** /
  **Desfazer a validação (usar a do servidor)**.
- **Chefia:** "Validar" só depois da assinatura (`eu.pode_validar`; fichas concluídas antes da 2.14.2 como antes; o banco não deixa
  ficha concluída na vigência ficar "Validada" sem o relatório assinado — também pelo app 2.14.1 ou por chamada direta; validar
  ficha ainda não concluída continua como antes), com a situação da
  assinatura na ficha e no detalhe; **"Precisa de você — assinaturas da equipe"** na Distribuição; **Menu › Assinaturas da equipe**:
  autorizar/recusar pedidos com motivo, desbloquear senha (zerar: só administração), conferir relatório pelo código (e o PDF recebido).
- "Não, só gerar o despacho" virou "Não, só assinar e gerar o relatório".
- **Revisão de segurança 1 no app** (delta do contrato §14):
  - **Senha de assinatura:** *criar* pede a senha de login e a senha nasce **aguardando a liberação** da chefia (a tela mostra a
    situação e a lista de quem libera; assinar antes dela entrega só o rascunho "NÃO ASSINADO" com a explicação, sem gastar tentativa);
    *trocar* pede a senha de assinatura **atual** (`senha_atual`), nunca a de login, e trata `DFP_SENHA_ATUAL`, `SENHA_INCORRETA`,
    `SENHA_BLOQUEADA` e `AGUARDE`. Os campos certos só aparecem depois de a situação da senha ser consultada.
  - **Chefia:** botão **Liberar senha** (com motivo de 10+ caracteres) em "Assinaturas da equipe" para quem `pode_liberar`, e
    "Precisa de você" lista as senhas aguardando liberação (`senhas_aguardando_liberacao`).
  - **Própria ficha (A2):** a chefia que é a fiscal da ficha, no regime da assinatura, não vê "Validar" nem "Não Validar" (ficha e
    detalhe do repositório), com o aviso para usar "Pedir para alterar"; o banco recusa com `DFP_PROPRIA_FICHA`.
  - **Devolução (B1):** devolver ficha assinada exige parecer de 15+ caracteres (`DFP_PARECER_DEVOLUCAO`); a ficha "Não Validada"
    regravada como "Concluída" pelo próprio fiscal responsável volta a "Pendente" em qualquer papel (M4, `fichaComoGravada`).
  - **Recusas definitivas na fila:** `DFP_PROPRIA_FICHA`, `DFP_PARECER_DEVOLUCAO` e `DFP_REDISTRIBUICAO_CONCLUIDA` não são
    reenviadas sozinhas e explicam o que fazer (I1: para passar a ficha concluída a outro fiscal, reabrir na mesma gravação).
  - **Assinatura substituída (B3) e PDF (B2):** `DFP_ASSINATURA_SUBSTITUIDA` ao assinar recarrega a ficha e abre a assinatura de novo
    **com chave nova** (uma única nova tentativa, sem laço); ao registrar o PDF, `DFP_ASSINATURA_SUBSTITUIDA` e `DFP_PDF_NAO_ENCONTRADO`
    avisam e não repetem. Evidências (M1) já subiam no caminho `<município>/<ficha>/<sha256>.<ext>` e sem imagem embutida: sem mudança.

### Testes
- `run_assinatura_relatorio`: novo cenário `liberacao_troca` (criar aguardando liberação, assinar antes dela, liberação pela chefia, trocar com a
  senha atual) e parecer curto na devolução; as senhas criadas pela suíte agora são liberadas pela chefia.
- Nova suíte `tests/e2e/run_assinatura_relatorio.py` (celular 390x844 e 360x740, banco real): fluxo completo, fila sem laço, sem rede,
  bloqueio/desbloqueio/zerar, devolução, verificação por código, PDF assinado real, nada de senha guardada, layout. No `ci-local.sh` e no CI
  (16 suítes). Mutações M9–M12 em `tests/e2e/mutacoes.py` (toque duplo, ficha travada, laço da fila, rascunho sem marca).
- Suítes antigas que geravam o despacho agora assinam pela tela (`correcoes_comum.criar_senha_assinatura` / `assinar_relatorio`); a
  semente "Validada" de `run_correcoes_campo` é uma ficha antiga (concluída antes da vigência), como manda a regra assinar → validar.
- Teste SQL 22 (banco da assinatura, com mutações M1–M52 — M39–M52 das correções da revisão de segurança 1 —, concorrência real de
  três toques simultâneos e migração reaplicada 2x, com o job do pg_cron simulado). As suítes 02–21 rodam no regime de antes da
  assinatura (o `rodar_testes.sh` põe a vigência no futuro; o 22 a traz para agora). A suíte SQL tem 1.779 verificações.

## 2.14.1 — 2026-12-03 · Correções urgentes (Fase 0.5): nada se perde no aparelho, nada vaza para outro usuário, nenhum documento errado

> Versão de correção do roteiro (`docs/fases/FASE_0_5.md`), sem funcionalidade nova. As reproduções das auditorias da Fase 0 viraram
> suítes automáticas que **falham na 2.14.0 e passam agora**. **Banco e app vão juntos:** a migração `20261215000100_correcoes_urgentes.sql`
> (recusas novas em `dfp_salvar_demanda`, telemetria, índice do painel do gestor, trava da auditoria no commit) é da equipe do banco.

### Dados no aparelho (perda e vazamento)
- **Armazenamento separado por município + servidor (APP-CONF-1):** estado das fichas, fila de envio, talão digital e fotos ficam na
  partição de quem entrou; cada ficha leva o dono carimbado; sincronização, reenvio e a tela da fila ignoram o que não é do usuário. Sair
  com pendências pergunta **"Enviar agora"** ou **"Sair e manter para quando EU voltar"**.
- **Migração do formato antigo** na primeira entrada: as fichas de cada dono vão para a partição dele; as pendentes de **outro** servidor
  ficam isoladas até ele entrar (nunca aparecem a terceiros); cópias já sincronizadas de outra sessão não passam a ninguém; o talão antigo
  muda de chave. Nada não enviado é apagado. (Dono = quem fez a pendência no aparelho, não o fiscal designado: ver "Correções da revisão de
  segurança".)
- **Ficha nova não some mais (QA-1):** registro prévio — a ficha entra na fila **antes** do envio e só sai com a resposta confirmada; a
  mesclagem com o servidor nunca descarta ficha sem versão do servidor nem com envio em andamento; "Rascunho salvo!" só com a ficha
  guardada (senão, erro visível); id órfão na fila gera aviso e registro.
- **Fotos (APP-CONF-5):** aviso de sucesso só com a gravação confirmada; anexos seguidos em fila, sem corrida; foto removida gravada na hora.
- **Ficha recusada pelo servidor** não é mais reenviada a cada ciclo: fica em "Precisa de você", com "Abrir e corrigir", "Tentar de novo" e
  (se nunca foi aceita) "Descartar", registrado na auditoria.
- **Importação por planilha:** coordenação/setor conferido antes de enviar (sem diferença de maiúsculas, acentos e espaços) contra o que o
  servidor aceita (coordenações cadastradas no município e as dos servidores dele — nunca a lista padrão que o app mostra a município sem
  coordenação cadastrada) e gravado com o nome cadastrado; linha com setor não cadastrado aparece na prévia, com o que fazer, e não entra (o
  servidor agora recusa coordenação de fora do município).

### App em campo
- **Fila visível em qualquer largura (APP-CONF-3):** o selo da fila fica no topo também no celular; faixa fixa "Precisa de você" que abre a
  fila; a tela lista também as fichas aguardando envio, com o motivo; "Sincronizar agora" envia fichas e documentos. A lista só é
  redesenhada quando algo muda (antes, as atualizações seguidas da fila trocavam os botões debaixo do dedo e o toque se perdia).
- **Service worker (APP-CONF-6):** resposta de erro (503, 404, página de proxy, redirecionamento) nunca é guardada como o app; com o servidor
  em pane, abre o app guardado. Abrir o app com a rede "pendurada" espera no máximo 8 s e abre o app guardado (a resposta que chegar depois
  ainda atualiza o guardado).
- **Sinal sem internet (APP-CONF-7):** falha de rede, tempo esgotado ou servidor fora do ar não desloga — entra no modo campo com o último
  acesso válido (também pelo formulário de entrada, com a senha conferida no aparelho); só a recusa do servidor (acesso negado, contrato,
  token inválido) encerra a sessão. O perfil tem 8 s para chegar ao abrir o app. O tempo esgotado do cliente real do Supabase (que chega com
  `code` "23") não é mais confundido com sessão inválida. O envio retoma sozinho quando o servidor volta.
- **Tempo-limite (APP-CONF-8):** toda chamada ao servidor tem tempo-limite (15 s; envio de arquivos 60 s; funções 45 s), inclusive as feitas
  fora do cliente do Supabase (validador público, confirmação de recebimento, funções com a sessão, base jurídica, brasão, FAQ e novidades) e
  os serviços de terceiros (consulta de CNPJ e mapa do despacho, 8 s: o fiscal é avisado e o despacho sai sem o mapa); na emissão online a
  tela é liberada em 8 s, mas o ato só abre com a decisão do servidor (ver "Correções da revisão de segurança"). **Downloads** (PDF, fotos,
  base jurídica, brasão) não têm limite total: falham só depois de **30 s sem chegar nenhum dado** — um PDF grande em 3G que continua
  chegando não é mais cortado (ver "Reconferência de segurança").
- **Barra de abas do celular:** as abas encolhem com fonte mais larga ou texto maior (antes as últimas ficavam fora da tela, sem como tocar).

### Documento certo
- **Regras do servidor no aparelho (APP-ERR-1):** dígito de CPF/CNPJ, data do fato futura ou além de 5 anos, prazo da intimação (mínimo do
  município a 365) e natureza do ato conferidos **antes** de numerar; o ato recusado pelo servidor nunca abre como PDF válido.
- **Ficha validada só leitura (APP-ERR-2)**, com o motivo; o despacho pode ser baixado.
- **"Gerar despacho" (APP-ERR-5):** trava durante a geração e reaproveita o PDF se nada mudou (toque duplo = um despacho).
- **Campo inválido em seção recolhida (APP-ERR-6):** a seção abre, a tela rola até o campo e a mensagem aparece.
- **Emoji e letras fora do Latin-1 (APP-ERR-10):** normalizados para o PDF (aspas e travessões simples, letra base, emoji fora); o fiscal vê o
  ajuste antes de emitir e o texto original fica no registro (`textos_originais`).

### Uso em campo (o que o cliente encontrou testando no celular)
- **"Não aparece a opção de gerar Auto / Intimação / Notificação":** na seção **6. Medidas** a emissão virou a ação principal — quadro
  "Emitir documento oficial pelo app (sai com número do talão)" com **quatro botões grandes** (Termo de Orientação, Notificação, Intimação,
  Auto de Infração; alvo ≥ 44 px), cada um abrindo o **mesmo** modal de emissão já no tipo escolhido (o mesmo evento de troca de tipo do
  modal). As caixas Notificado / Intimado / Autuado, que serviam para registrar o documento lavrado **em papel** e eram confundidas com
  "gerar documento", ficaram abaixo, recolhidas no quadro **"Lavrei o documento em papel (só registrar o número)"**, junto com o anexo da foto
  ou PDF do papel — marcar, numerar, ler o papel, o bloqueio da emissão com papel fotografado e o prazo de retorno seguem iguais. O que já
  está registrado na ficha (emitido ou de papel) aparece fora do quadro recolhido. Regras, numeração, validação e o fluxo de emissão não
  mudaram; os ids `btnEmitirDocFicha` (agora o botão da Intimação), `fvEmitirBox` e `btnAtalhoEmitir` continuam.
- **Pílula da barra da ficha** passou a **"Emitir Auto / Intimação / Notificação"** e leva aos quatro botões (abre a seção 6 se estiver
  recolhida e destaca o quadro), de qualquer ponto da ficha.
- **"Gerar Despacho" numa ficha com irregularidade (seção 4) e sem documento** — nem emitido pelo app nem registrado em papel — pergunta
  antes: **"Foi constatada irregularidade. Emitir documento agora?"**, com os quatro tipos e **"Não, só gerar o despacho"**. Não bloqueia;
  respondido "não", a ficha não pergunta de novo. Não pergunta em ficha só para leitura, com papel fotografado, com "Resultado sem documento"
  escolhido nem quando a seção 4 diz que não houve irregularidade.
- **"Ao clicar em qualquer parte da ficha da demanda ela deveria abrir":** o **cartão inteiro** abre a ficha em **Minhas Demandas** (só
  abre: a situação passa a "Em atendimento" no primeiro trabalho de verdade na ficha ou com o botão **Iniciar Vistoria** — ver
  "Reconferência de segurança") e na **Distribuição** da chefia (o mesmo que "Abrir Ficha"); botões, links e campos de dentro do
  cartão (ex.: **Criar Retorno**) mantêm o próprio comportamento. O cartão é focável e abre com **Enter/Espaço** (`role="link"`,
  `aria-label` "Abrir ficha: …", cursor de clique); arrasto/rolagem não abre. O painel "Demandas por fiscal" (linhas com caixa de seleção
  para transferir), a fila do aparelho e as listas de documentos ficaram como estavam: lá o toque na linha seleciona ou age sobre o
  documento, não sobre a ficha.
- **Layout do celular nas telas principais** (entrada; 1ª tela do fiscal, do coordenador e do admin; Minhas Demandas; topo da ficha com as
  pílulas; barra de baixo; Documentos fiscais e Pós-Campo), medido em 360x740 e 390x844: **todo botão/link com alvo ≥ 44 px** (cabeçalho,
  filtros, pílulas da ficha, "Voltar", "Nova Fisc. de Ofício", "Nova Demanda", "Importar XLSX", mostrar senha, abas de baixo — antes de
  21 a 42 px); a **barra de baixo** não espreme mais as abas (chegavam a 27 px, com o rótulo cortado "Docum…"): todas com o rótulo inteiro
  e, com muitas abas (chefia/admin), a faixa rola de lado com esmaecido na borda e a aba atual sempre à vista ("Legislação" do fiscal virou
  "Leis", como na chefia); as **pílulas da ficha ficam presas no alto ao rolar** (nada "grudava": o `overflow-x: hidden` do html/body/main
  desligava o `sticky` — agora `clip`, com o `hidden` de antes para navegador antigo; no celular o cabeçalho rola junto, para sobrar tela);
  respeito às **faixas do aparelho** (`viewport-fit=cover` + `env(safe-area-inset-*)` na entrada, no cabeçalho e na barra de baixo); o fim das
  listas nunca fica embaixo da barra de baixo; a ficha aberta pela lista começa no topo. Sem rolagem lateral em nenhuma dessas telas.
- **Testes:** `tests/e2e/run_correcoes_campo.py` ganhou `emissao_na_secao6`, `pergunta_no_despacho`, `cartao_abre_ficha` e `layout_celular`
  (este com `tests/e2e/layout_comum.py`: falha com sobra horizontal, alvo < 44 px, botão coberto — `document.elementFromPoint` no centro de
  cada botão — ou rótulo cortado, nas telas acima, nos dois tamanhos; `DFP_LAYOUT_SO_MEDIR=1` só mede, para comparar versões). Os quatro
  falham na 2.14.1 anterior. `run_menu_usuario` passou a exigir, para cada aba de baixo, que ela fique inteira na tela, tocável e com o
  rótulo inteiro; os dois cenários que geravam o despacho de ficha com irregularidade (ERR-5, CONF-8) usam ficha sem irregularidade.

### Correções da revisão de segurança (regra 3 do roteiro, antes de encerrar a fase)
> Revisão independente da Fase 0.5 (achados A1, M2, M4, B1, B5–B8 na parte do app; M1, M3, B2–B4 são da equipe do banco). Cada correção
> tem cenário de tela que **falha antes e passa agora**. O cliente Supabase simulado dos testes (`tests/e2e/fake-supabase.js`) passou a
> fazer o que a biblioteca real faz — lê a sessão guardada a cada chamada, o `signOut` sem rede devolve erro e **mantém** a sessão, os
> eventos de sessão vão para as outras abas — e foi isso que escondia o A1.

- **Sair sem sinal encerra a sessão de verdade (A1, alto).** A biblioteca do Supabase, quando o `/logout` do servidor falha (sem rede, sinal
  fraco, tempo esgotado), devolve erro e mantém a sessão guardada — o app mostrava a tela de entrada e **quem abrisse depois, com internet,
  entrava como o usuário anterior** (inclusive depois de "Sair e manter para quando EU voltar"). Agora a saída pelo servidor (escopo
  `local`) é tentada por no máximo 3 s e, com qualquer resultado, as chaves da sessão (`dfp_campo_auth_v2`, `-code-verifier`, `-user`) são
  apagadas do aparelho; a revogação no servidor é refeita quando a rede volta (`auth.admin.signOut(token, 'local')`; o token fica só na
  memória da página). Vale também para a recusa do servidor ao abrir a sessão e para "Cancelar" na troca de senha.
- **Emissão com servidor lento (M2, médio).** Um envio por ato: a fila segura (ao voltar ao app, reconectar, a cada 2 min, "Sincronizar
  agora") não reenvia o ato cuja emissão ainda espera a resposta. "O número já foi utilizado" (23505) faz o app perguntar de novo ao
  servidor, que é idempotente pelo id: se for o **mesmo** ato (mesmo id, número e código verificador → `ja_emitido`), é sucesso — nunca
  "recusado", nunca fora da consulta; se for outro ato, a recusa vale. E o ato **não abre como emitido antes da decisão do servidor**: aos 8 s
  a tela avisa "Aguardando o servidor" e fica livre (pode fechar e continuar); o PDF abre com a confirmação; recusa que chega depois nunca
  abre como válido; sem resposta nenhuma o ato segue como emissão sem sinal ("Emitido (fila)", mesmo número) quando a chamada desiste —
  **não "até 15 s"**, como dizia o texto anterior: cerca de **15 s** se só o registro do ato não responde, cerca de **60 s** se o envio do
  PDF trava e, no pior caso (envio do PDF + registro + nova pergunta depois de "número já utilizado"), **mais de 90 s**. Enquanto o servidor
  não confirmar, a tela avisa para **não entregar** e o PDF baixado ou compartilhado sai marcado (ver "Reconferência de segurança").
- **Dono das pendências antigas (M4, médio, e B1).** Na migração do formato até a 2.14.0 o dono era o fiscal designado: a ficha que a
  coordenadora criou para o fiscal X sumia do aparelho dela e, se X entrasse ali, era gravada **com a autoria de X**. Agora o dono é quem
  fez a pendência no aparelho (autor local registrado, ou o último usuário do formato antigo quando ele pode ser o autor: é o fiscal da
  ficha, ela não tem fiscal, ou ele é da chefia); sem como saber, a pendência fica isolada como **"pendência antiga sem dono
  identificado"** e aparece só para a chefia/administração do município dela, na fila do aparelho, com **Entregar ao fiscal designado**,
  **Assumir e enviar como minha** ou **Descartar** (cada decisão na auditoria). Ficha **nunca confirmada** pelo servidor que estava fora da
  fila antiga não é mais apagada (B1); no logout, ficha não confirmada fora da fila volta para a fila em vez de sumir.
- **Telemetria sem dono (B5).** Erro capturado sem ninguém conectado não vai mais com a sessão do próximo usuário (era carimbado com o
  município e o servidor dele): o erro depois de um logout é de quem acabou de sair (só vai com a sessão dele); sem dono identificável, é
  descartado.
- **Dono da sessão em todo envio (B6).** A partição fica vinculada ao usuário do Auth da sessão; fichas, fotos, despacho, documentos da
  fila segura, trilha pendente, telemetria e reserva do talão conferem **na hora de cada envio** que a sessão guardada ainda é a do dono —
  logout no meio do envio das fotos ou outra aba entrando com outra conta param o resto (o que ficou vai com o dono quando ele voltar). A
  aba em que a sessão do aparelho muda (outra aba entrou com outro usuário ou saiu) para tudo, guarda a ficha aberta na partição do dono e
  é reaberta com a sessão atual. A lista lida do servidor só entra na partição de quem a pediu.
- **Tempo-limite até o fim da resposta (B7).** O limite parava na chegada dos cabeçalhos: resposta que chegava pela metade e travava
  prendia a gravação para sempre. Agora o corpo também está dentro do limite. E a gravação abortada que o servidor **gravou** não vira
  falso "alterada em outro aparelho": a gravação sem resposta fica anotada e, na resposta de conflito seguinte, o app compara a versão do
  servidor com o que enviou — se é a sua, adota a versão (ou reenvia sobre ela o que mudou depois). Duas sincronizações seguidas não
  reenviam a mesma ficha em dobro.
- **Coordenação renomeada com edição pendente (B8).** "Manter a minha" era recusado (o nome antigo não existe mais) e a edição só saía
  descartando. Agora o conflito mostra a coordenação do servidor e uma lista das válidas (a atual sugerida): "Manter a minha" grava a edição
  com a coordenação escolhida; a ficha recusada por coordenação não cadastrada ganha "Gravar com esta coordenação".
- **Testes:** `run_correcoes_urgentes` ganhou `sair_sem_sinal`, `migracao_pendencia_da_chefia`, `sessao_outra_aba`,
  `sessao_trocada_no_meio_do_envio` e `coordenacao_renomeada`, e `vazamento_outro_municipio`, `migracao_formato_antigo` e `telemetria_dono`
  foram refeitos para as regras novas; `run_correcoes_campo` ganhou `emissao_lenta_um_envio`, `numero_ja_utilizado_mesmo_ato`,
  `recusa_lenta_nao_abre`, `resposta_pela_metade` e `gravado_mas_abortado`, e `emissao_pendurada` foi refeito. A ponte de teste registra o
  `/logout` do Auth; `correcoes_comum.contexto(tempo_limite=…)` encurta os tempos-limite de um cenário.

### Reconferência de segurança (2ª revisão independente) — parte do app
> Achados novos ou parciais da reconferência (N1–N7 e as condições de aprovação 3.1–3.3). Cada correção tem cenário de tela que **falha
> no app anterior e passa agora**. O banco desta rodada (formato do id, coordenação só pela chefia) é da equipe do banco; o app se
> protege também com **dado antigo** gravado antes dessas regras.

- **Nada vindo do servidor vira código na tela (N1, alto).** Um fiscal conseguia gravar pela API uma ficha com id do tipo
  `d_1"><img src=x onerror=…>` e o script rodava na Distribuição do administrador. Todo identificador e dado do servidor ou do aparelho que
  vai para atributo ou HTML (`data-*`, `value`, `href`, `aria-label`, `id`, textos de listas e painéis) passa pelo escape — varredura
  completa de `app/index.html`, `app/integracoes.js` e `app/importador.js`; links externos vindos do servidor só com `http(s)`; datas e
  números do servidor convertidos antes de entrar na tela. A ficha antiga com id fora do padrão que o servidor recusa fica na fila com o
  motivo e o que fazer ("avise a administração"). Número da ficha e referência vão sempre numa linha só, sem caracteres de controle nem de
  direção do texto e no tamanho que o banco aceita (formulário, Nova Demanda e importação por planilha); os ids que o app gera já estão no
  formato.
- **A decisão da chefia não é mais regravada em silêncio (N2, médio).** A conferência da gravação sem resposta (B7) tratava como "minha" a
  versão do servidor que só diferia em campos da chefia. Agora só é "minha" a versão **exatamente** igual à enviada (a ficha inteira:
  coordenação, fiscal, situação, validação); qualquer diferença vira conflito visível. Vale também para a ficha **nova** cuja inclusão ficou
  sem resposta: o envio seguinte vai com a versão da inclusão (antes ia sem versão e passava por cima de tudo).
- **Coordenação: só a chefia escolhe (N3).** No conflito (e na recusa por coordenação não cadastrada), o fiscal vê só a coordenação atual do
  servidor ("definida pela chefia"); a lista completa é da chefia; nem manipulando a tela o app grava outra. Se a recusa do banco ("só a
  chefia muda a coordenação") chegar mesmo assim (cópia antiga da ficha), a edição é reenviada uma vez com a coordenação do servidor, com
  aviso — nunca fica parada na fila sem explicação.
- **Tocar no cartão só abre a ficha (N4).** A situação passa a "Em atendimento" no primeiro trabalho na ficha (digitar, salvar, anexar) ou
  com **Iniciar Vistoria** — conferir uma demanda não muda mais o painel da chefia.
- **Telemetria (N5):** o dono do erro é fixado na hora da captura; ao enviar, o erro de outro usuário (que não o conectado) é descartado —
  nunca vai com a sessão de quem entrou depois. Erro da gravação que termina depois do logout é do dono da ficha.
- **Pendência antiga sem dono (N6):** aparece só para a chefia da coordenação do fiscal designado (ou para direção/administração), não para
  o coordenador de outra coordenação.
- **Downloads por inatividade (N7):** PDF, fotos, base jurídica e brasão falham só com 30 s sem chegar dado; as chamadas da API (JSON)
  mantêm o limite total.
- **Sair de todos os aparelhos (aval 3.1).** Novo item no menu do usuário: encerra a sessão em todos os aparelhos (precisa de internet;
  sem rede, explica e nada muda). O manual e a Ajuda trazem o procedimento para **celular perdido ou roubado**: sair de todos de outro
  aparelho, a administração desativa o servidor (bloqueia o acesso ao servidor) e troca de senha — e dizem claramente que o **modo campo sem
  internet** do aparelho perdido ainda abre por até 12 h depois do último acesso online, com o que estava guardado nele.
- **Emissão sem resposta: não entregar (aval 3.2).** Tempos corrigidos acima (15 s / 60 s / mais de 90 s). Enquanto o servidor não confirma
  o ato, a tela da emissão mostra **"Aguardando a confirmação do servidor — não entregue ainda"** e o PDF que sai do visualizador (baixar,
  compartilhar, abrir no navegador) leva faixas e marca d'água **"AGUARDANDO CONFIRMAÇÃO DO SERVIDOR — NÃO ENTREGAR"** e o nome
  `…-AGUARDANDO-CONFIRMACAO.pdf`; com a confirmação o aviso some e a via oficial (a registrada) sai sem marca.
- **Vínculo pendente na custódia (aval 3.3).** No Pós-Campo › Apreensões e lacres, a chefia vê os registros cuja ficha/documento ainda não
  existe no município ("Vínculo pendente: ficha …"), com a orientação: o vínculo é feito sozinho quando a ficha chega; se continuar,
  conferir o número com o fiscal; nunca liga a ficha de outro município.
- **Testes:** `run_correcoes_urgentes` ganhou `xss_id_ficha` (ficha e lacre com texto malicioso gravados como dado antigo; admin, fiscal e
  coordenador, console sem erro), `pendencia_sem_dono_outra_coordenacao`, `telemetria_erro_tardio` e `sair_de_todos_os_aparelhos`, e
  `telemetria_dono` foi refeito (descarte); `run_correcoes_campo` ganhou `chefia_muda_coordenacao`, `seletor_coordenacao_fiscal`,
  `inclusao_sem_resposta_e_chefia`, `coordenacao_recusada_reenvia`, `emissao_sem_resposta_marcada` e `download_por_inatividade`, e
  `cartao_abre_ficha` foi refeito (tocar só abre).

### Reconferência de segurança (2ª revisão independente) — parte do banco e da instalação
- **Formato dos identificadores (N1, segunda barreira).** Gatilhos `dfp_demandas_formato` e `dfp_documentos_formato` (`app.registros_formato`):
  - **Formato:** toda gravação **nova**, inclusive a direta pela API, exige id de ficha e de documento em `^[A-Za-z0-9_.:-]{1,120}$`.
  - **Número da ficha e referência:** até 60 e 200 caracteres, sem caracteres de controle nem de direção do texto.
  - **Recusa:** mensagem do DFP (22023).
  - **Por que gatilho e não `CHECK … NOT VALID`:** o registro antigo fora do padrão continua editável, porque o CHECK seria conferido em todo UPDATE da linha.
  - **Conferência de dados antigos:** a migração avisa quantos há; a consulta está na seção 1a.
  - **Lacre e apreensão:** referência pendente fora do formato também é recusada.
- **Coordenação só pela chefia (N3).** No gatilho `dfp_demandas_municipio_ref`, que vale para a RPC e para a API direta:
  - o fiscal que tenta outra coordenação numa ficha existente recebe a recusa 42501, com a coordenação a manter;
  - coordenação vazia ou ausente mantém a do servidor;
  - a ficha nova do fiscal recebe a coordenação dele;
  - continuam valendo: redistribuição pela chefia, rotinas sem sessão, migração da v1 e departamento do fiscal (2.13.1).
- **Expurgo diário da telemetria em toda instalação.** O job `dfp-erros-cliente-expurgo` roda às 03:17 e cada lugar que o agenda troca o de mesmo nome, então nunca duplica:
  - **pela migração**, onde há `pg_cron`;
  - **na nuvem**, também em `supabase/nuvem/agendar-eletronico-sem-confirmacao.sql`, `supabase/sql/agendar_webhooks.sql` e `agendar_integracao.sql`;
  - **no servidor próprio**, por `deploy/instalar.sh` e `deploy/atualizar.sh`, com o novo `bash deploy/agendar-webhooks.sh basico`. Ele instala a linha no crontab, troca a anterior e não instala se o `pg_cron` já tem o job.
  - **Guia:** `docs/IMPLANTACAO.md` (seção v2.14.1) e `docs/INSTALACAO-SERVIDOR-PROPRIO.md` §9.
- **Testes:** o teste SQL 21 ganhou 42 verificações (formato, coordenação, expurgo com `pg_cron` simulado e migração aplicada 2 vezes, e o `basico` com crontab simulado), que falham no banco anterior. A suíte SQL tem 1.436 verificações, e 1.183 sem a migração da 2.15.

### Reconferência de segurança (3ª revisão independente)
> Achados da 3ª revisão (A1, M1, B1, B2, I1, I2, I4, I5, I6). Cada correção tem teste que **falha no código anterior e passa agora**; os
> scripts do revisor (varredura, fuzz da ficha, roubo de sessão, retorno de ficha antiga, campanha, bordas do `basico`) rodaram em cópias.

- **Coordenada nunca vira código na tela (A1, alto).** Uma ficha gravada pela API com `lat`/`lng` em texto (`"><img src=x onerror=…>`)
  executava script na sessão do administrador e do coordenador (Validar / Ver, mapa, relatórios). Corrigido em duas barreiras:
  - **App:** toda coordenada passa por `coordenadasDe()`: só número finito dentro da faixa (−90…90 / −180…180) entra na tela, no mapa, no
    link do mapa, no PDF e nas cópias da ficha; texto vira "Não informado". A varredura do revisor (`varrer.mjs`) foi refeita no app todo:
    os pontos que restam são constantes do próprio código ou números (justificados um a um).
  - **Banco** (`app.registros_formato`, mesma migração): `payload.lat`/`lng` só como número JSON ou texto numérico com ponto (`"-22.9"`),
    dentro da faixa; conferido só quando o valor muda (ficha antiga continua editável); recusa 22023 com mensagem do DFP. Todos os pontos do
    app que gravam coordenada já gravam número.
- **Teste 21 sem depender de pasta fora do repositório (M1).** O teste do `basico` (`supabase/tests/21_agendar_basico.sh`) monta a própria
  instalação simulada numa pasta temporária; a suíte SQL passa numa cópia limpa (`git archive`), sem `deploy/supabase`.
- **`agendar-webhooks.sh basico` não perde o crontab (B1):**
  - para (código 3) sem mexer quando `crontab -l` falha por outro motivo que não "no crontab for";
  - guarda antes uma cópia do crontab em `deploy/backups/crontab-<data>.txt` (permissão 600); sem a cópia, não altera;
  - a linha do DFP leva o marcador `# dfp:expurgo-erros`; reconhece a linha da versão anterior pelo comando, nunca linha de terceiros que só
    cite "expurgo-erros"; linha comentada não é tocada;
  - caminho da instalação entre aspas (pasta com espaço funciona); caminho com `" $ \` \ %` é recusado (código 4) com a linha para colar à mão.
- **Ficha antiga e texto colado não prendem mais a ficha na fila (B2, I2).** "Criar Retorno" de ficha antiga leva a referência numa linha
  só e só coordenada válida (o número da ficha não é copiado: o retorno recebe número novo); o nome da campanha também vai numa linha só (antes a chefia via a recusa do banco e o retorno ficava parado na fila). O
  aviso da migração conta também **número da ficha** e **referência** antigos fora do padrão (`select app.registros_fora_do_padrao();`).
- **Mensagem da coordenação (I4).** A recusa diz exatamente a regra: "o fiscal não muda a coordenação de uma ficha … (levar a ficha para outra
  coordenação é com a direção ou a administração)"; o coordenador continua redistribuindo entre os fiscais. O app reconhece a mensagem nova e a
  antiga.
- **Sair de todos os aparelhos (I5).** A trilha `SAIR_TODOS_APARELHOS` só é gravada depois da confirmação do servidor; recusa ou falta de
  resposta grava `SAIR_TODOS_APARELHOS_NAO_CONFIRMADO` com o motivo. Se a confirmação chega **depois** dos 10 s, o app encerra a sessão
  neste aparelho, avisa e grava a trilha com `confirmacao_tardia`; o aviso dos 10 s não diz mais "nada mudou".
- **Vínculo pendente na custódia (I6).** O painel pede ao servidor só os registros com vínculo pendente (antes lia os 5.000 primeiros e
  filtrava no aparelho — o pendente além deles não aparecia).
- **Teste 08 em qualquer dia (I1).** O prazo esperado usa `dfp_calcular_vencimento(10, <1º dia útil seguinte> − 1)`; antes falhava na
  sexta, no sábado e na véspera de feriado (conferido com relógio simulado: quinta, sexta, sábado e 24/12).
- **Testes:** `run_correcoes_urgentes` — `xss_id_ficha` cobre coordenada maliciosa antiga (admin e coordenador abrindo Validar / Ver),
  `retorno_ficha_antiga` (novo), `sair_de_todos_os_aparelhos` (recusa, confirmação tardia e envio da trilha) e `custodia_vinculo_pendente`
  (pendente depois de 5.000 registros) refeitos; `run_fase5` — campanha com TAB e caractere de direção no nome; teste SQL 21 — coordenada
  (número, texto numérico, faixa, texto malicioso, ficha antiga editável), aviso com número e referência, mensagem da coordenação e o
  `basico` com 15 verificações (casos A–I do revisor, cópia 600, falha da cópia, caminho com espaço e com `%`). A suíte SQL tem
  1.460 verificações, e 1.207 sem a migração da 2.15 (as duas numa cópia limpa do repositório).

### Ajustes da 4ª conferência
> Itens B3, I9, I10, I12, I14 e I16 da 4ª revisão independente. Cada ajuste tem teste que **falha no código anterior e passa agora**; os
> casos M, N e O do revisor (`bordas_basico4.sh`) rodaram numa cópia.

- **Duas instalações no mesmo crontab (B3).** O marcador da linha do expurgo leva a pasta da instalação (`# dfp:expurgo-erros /opt/dfp`), e
  o `basico` só troca ou remove a linha **desta** instalação. A linha do formato anterior (marcador sem pasta, ou sem marcador) só conta
  como desta se o comando aponta para esta pasta. A linha de **outra** instalação do DFP fica, com o aviso "há outra instalação do DFP neste
  crontab: <pasta> — mantida". Cada instalação tem a sua trava (`/tmp/dfp-erros-expurgo-<número>.lock`): antes, com a mesma trava e
  `flock -n`, uma das duas ficaria sem o expurgo.
- **Aviso do agendamento (I10).** A linha "agende à mão" do código 4 e as linhas impressas pelo `agendar-webhooks.sh` sem argumento escapam
  o `%` (`\%`, que o cron lê como `%`): coladas no crontab, funcionam. Se o `basico` falha dentro do `instalar.sh` ou do `atualizar.sh`, o
  AVISO é repetido no fim da saída (a instalação continua).
- **`.dockerignore` na raiz (I12).** O contexto do `docker compose build app` não leva mais `.env`, `deploy/supabase/`, `deploy/backups/`,
  `*.CONFIDENCIAL.*`, `build/`, `node_modules/` nem `.git/`. Tudo o que o `deploy/app/Dockerfile` copia continua no contexto (conferido
  sem Docker por `supabase/tests/21_dockerignore.py`, chamado pelo teste SQL 21, e com o Docker numa cópia).
- **Coordenada antiga com vírgula (I9).** `"-22,9035"` (planilha de antes da 2.14.1) vale como o número −22,9035, como no importador: a
  tela mostra a coordenada e salvar a ficha antiga a grava como **número** (antes ia null e a coordenada se perdia). Texto que não é número
  continua "Não informado".
- **Saída normal depois de "Sair de todos os aparelhos" sem resposta (I14).** Toda saída deste aparelho zera o pedido global pendente. Se
  a confirmação tardia apaga a sessão de quem entrou depois, o app trata o `SIGNED_OUT` (volta à tela de entrada) em vez de ignorá-lo.
- **Coordenador levando a ficha para outra coordenação (I16).** Em vez do erro cru da RLS ("new row violates row-level security policy"),
  a fila diz que "levar a ficha para outra coordenação é com a direção ou a administração", mostra a coordenação atual da ficha primeiro e
  grava com ela.
- **Testes:** `21_agendar_basico.sh` com 22 verificações (casos M, N e O, com e sem `pg_cron`, link simbólico, formatos anteriores);
  `21_dockerignore.py` (5); `run_correcoes_urgentes` — `coordenador_outra_coordenacao` e `coordenada_virgula_ficha_antiga` (novos) e a
  fase I14 em `sair_de_todos_os_aparelhos`. A suíte SQL tem 1.461 verificações, e 1.208 sem a migração da 2.15 (numa cópia limpa do repositório).
- **5ª conferência (última):** apta para homologação. Único ajuste: a pasta da instalação que termina em espaço ou TAB passa a ser recusada pelo agendamento básico (código 4, crontab intocado) — antes cada execução acrescentava uma linha igual; teste Q em `supabase/tests/21_agendar_basico.sh`. O guia do servidor próprio esclarece que duas pilhas completas no mesmo Docker exigem ajustes que o instalador não faz.

### Rede de proteção
- **Telemetria de erros do cliente** (`dfp_registrar_erro_cliente`): erros não tratados, promessas rejeitadas e pontos críticos (fila,
  gravação local, sincronização, migração, emissão), com CPF/CNPJ, e-mail, telefone, números longos, parâmetros de URL e trechos de dado
  entre aspas mascarados, nunca conteúdo de ficha nem argumentos de chamada; fila local de 30 itens e no máximo 20 envios por hora. O erro
  de um usuário só é enviado com a sessão dele; erro sem dono identificável, ou de outro usuário que não o conectado no aparelho, é
  descartado (ver "Correções da revisão de segurança" e "Reconferência de segurança").
  Painel **Administração › Segurança › Saúde do app**.
- **Suítes novas:** `tests/e2e/run_correcoes_urgentes.py` e `run_correcoes_campo.py` (QA-1, CONF-1 em 3 cenários + migração, CONF-3, -5, -6,
  -7, -8, ERR-1, -2, -5, -6, -10, telemetria, planilha); `run_fase6` (Indeferir) e `run_entrega_ciencia` (data do AR) reforçadas;
  `run_menu_usuario` confere as abas dentro da tela com outras fontes. **Mutações do QA-2:** `tests/e2e/mutacoes.py`, 8/8 mortas (com
  controle: os mesmos cenários passam com o app sem mutação).
- **Banco e portas das suítes de tela por variável** (`DFP_E2E_DB`, `DFP_E2E_PORTA_*`, `DFP_E2E_APP`; padrões de sempre);
  `scripts/ci-local.sh` e o CI com as 15 suítes; etapa Deno sem `LD_LIBRARY_PATH` (o runner do GitHub exporta e o Deno recusava subprocesso);
  suíte de tela que falha e passa na repetição deixa no log do CI onde a 1ª tentativa parou.

## Roteiro de evolução — Fase 0 (diagnóstico e base de segurança) · 2026-12-03

> Primeira fase do roteiro `docs/ROTEIRO_EVOLUCAO.md` (plano: `docs/fases/FASE_0.md`). **Nenhum comportamento do sistema mudou**: não houve
> alteração no app, no banco, nas Edge Functions, no agente nem na publicação.

- **Diagnóstico** (`docs/DIAGNOSTICO.md`) com o mapa do front-end (cerca de 60 módulos internos do `index.html` com faixa de linhas), o banco
  (102 tabelas, todas com RLS, 223 políticas, 526 funções `SECURITY DEFINER` com `search_path` fixo; catálogo gerado em
  `docs/diagnostico/BANCO-CATALOGO.md` por `scripts/diagnostico/catalogo-banco.sh`), as 15 Edge Functions, o agente, as dependências
  externas, as dívidas técnicas e a **análise de lacunas** das Fases 1–6.
- **Auditorias de qualidade** do app e da retaguarda/testes (`docs/diagnostico/auditoria-*`, com os roteiros de reprodução): 10 defeitos
  críticos de dado e uso em campo (ex.: ficha de um usuário gravada no município de outro pelo mesmo aparelho; ficha nova que some se a
  sincronização cruza a primeira gravação), 20 altos; isolamento do servidor sem nenhum vazamento em 191 RPCs sondadas.
- **Linha de base** (`docs/fases/FASE_0_LINHA_DE_BASE.md`): SQL 1.242; Deno 176; importador 40; agente 45; 13 suítes de tela com
  191 verificações; ponta a ponta 8/51. Corrigida a soma das suítes de tela, que vinha registrada como 200.
- **Integração contínua:** `.github/workflows/ci.yml` (lint, banco em Postgres 16, Deno, Node, agente, novidades, telas no Chrome sem
  interface, incluindo o PWA offline) e `scripts/ci-local.sh` com as mesmas etapas (`--com-integracao` roda também o ponta a ponta com o
  e-Cidade). O CI passa a rodar quando o repositório no GitHub for criado.
- **Qualidade de código:**
  - ESLint (0 erros; 12 avisos listados em `docs/fases/FASE_0_LINT_PENDENCIAS.md`).
  - Prettier só para arquivos novos (`package.json` com dependências de desenvolvimento, fora do pacote publicado).
  - `deno.json` ganhou `"nodeModulesDir": "none"`, para os testes Deno não procurarem pacotes `npm:` em `node_modules`.
- **ADRs:** `docs/adr/0000-modelo.md` e `docs/adr/ADR-001-pilha-atual.md`.

## 2.14.0 — 2026-12-02 · Integração com o e-Cidade (lançamento da multa) e com o SEI LESTE; cobrança só de auto definitivo; importação de demandas em 1 clique

> O auto de infração que se torna **definitivo** passa a ser **lançado no e-Cidade** por um agente instalado na rede da prefeitura, e a situação da cobrança (pago, parcelado, dívida ativa, CDA, execução) volta sozinha ao DFP. Os atos assinados entram no **SEI LESTE** (SEI Municípios RJ, Leste Fluminense; Niterói = órgão `NIT`) — no modo **manual** desde o primeiro dia, e no automático depois do teste de contrato do WSDL da instância e da homologação. **Banco, funções, agente e app da 2.14 vão juntos:** o app 2.13.1 com o banco novo não registra dívida ativa à mão. Guias: `docs/INTEGRACAO-ECIDADE.md`, `docs/INTEGRACAO-SEI.md` e `docs/integracao/`.

### Base da integração (`20261213000100_integracao_base.sql`)
- **Dois módulos de plano novos** (Enterprise, liberáveis por personalização): **Integração e-Cidade** e **Integração SEI**. O catálogo passa de **12 para 14 módulos** (12 de plano + 2 add-ons). O fluxo do SEI deixa de depender do módulo API e Webhooks.
- **Conectores v2:** sistema (`GENERICO`, `ECIDADE`, `SEI`), modo (`PUSH`, `PULL`, `DIRETO`, `MANUAL`), configuração validada **sem segredos** (o banco recusa chave com cara de segredo), um conector ativo por sistema e município, pausa, relógio, homologação com ata e impressões digitais aprovadas. Conector SEI da tela antiga (`PROCESSO_SEI`) passa ao sistema SEI.
- **Segredo HMAC por conector** com rotação (o anterior vale 24 h), mostrado uma vez; chave de acesso do SEI no **Vault** do Supabase.
- **Fila v2:** UUID, chave de idempotência por intenção de negócio, **um evento por documento por vez, na ordem**, ack, conclusão, SHA-256 do payload (mantido no expurgo LGPD), "Regerar e reenviar" com os dados atuais. A reserva do push pega **só** conector PUSH não pausado. Evento entregue sem retorno em 26 h volta à fila (e-Cidade) ou vira **incerto** (SEI). Evento de escrita **não sai** enquanto o conector não está liberado.
- **Caixa de entrada** só de acréscimo (retorno repetido = ignorado), **vínculos externos**, **pendências humanas** com catálogo de tipos (título, orientação e ações: reenviar, descartar, marcar resolvida, informar CGM, confirmar valor, confirmar sujeito, informar protocolo SEI) e de **códigos de erro**, nonces, reconciliações e diagnósticos.
- **Rotina a cada 15 min** (`dfp_srv_integracao_rotina`): reservas presas, eventos sem retorno, pendências (DEAD_LETTER, agente sem contato há 2 h, relógio fora de hora), expurgo e as rotinas da cobrança e do SEI.

### Cobrança do auto (`20261213000200_integracao_cobranca.sql`)
- **Situação processual do auto:** ciência, defesa com **tempestividade** e juízo de conhecimento (intempestiva não suspende), decisão por instância com **valor resultante** obrigatório na parcial, **ciência da decisão** e prazo de recurso pelo motor de prazos, reexame, agravamento só com ciência prévia, termo de revelia (se a lei exigir), impedimentos (suspensão judicial, óbito) e **carência de protocolo** de 10 dias úteis depois do prazo (defesa postada no prazo ainda pode chegar).
- **Constituição definitiva gravada uma vez** por versão: revelia, sem recurso ou decisão final; valor definitivo; vencimento (modo A ou B, **sem prazo mínimo inventado**); data-base; exercício.
- **Valor numérico e sujeito estruturado** do auto (domicílio com código IBGE). Valor que só existe no texto do auto exige confirmação da chefia. Na primeira aplicação, os autos já emitidos são estruturados.
- **Lançamento:** automático pela rotina (com `lancamento_automatico` e janela) ou pela chefia ("Lançar no tributário"); **real só com o conector homologado**, fora da simulação e com a **lei dos encargos** cadastrada; antes disso, só simulação (`auto.simular`, chave própria — nunca consome a do real).
- **Máquina de estados da cobrança** (aguardando → enviado → lançado → pago, parcelado, cobrança administrativa, dívida ativa, protestado, execução fiscal, extinto; suspensão judicial): **lançado, dívida ativa e pago só com retorno do e-Cidade**; dívida ativa exige número e data da inscrição; execução e protesto, a CDA; parcelamento rompido volta à situação anterior.
- **Cancelamento, redução e retificação depois da constituição:** descarta o que não saiu; pede o cancelamento ao e-Cidade (tipo 1, texto curto saneado); redução = cancelamento + nova versão; pago → restituição; parcelado, inscrito ou ajuizado → pendência para a Procuradoria com o texto do ofício.
- **De-para por infração** (procedência e o que se espera dela, com vigência), cache do contribuinte, regra de CGM (padrão **CGM do autuado**; inscrição ou matrícula só com parecer; **o endereço do local da infração nunca cria cadastro**).
- **Parâmetros jurídicos** em `tenants.settings.cobranca` (fundamentos, prazos, autoridades, valores mínimos, data-base, LGPD), lidos pela chefia e gravados pelo administrador.
- **Painel do contencioso v3:** "PRESCRITO" só com lei municipal de prescrição intercorrente; sem lei, alerta de razoável duração (STJ, Tema 1.294). **Retenção LGPD** do auto em cobrança suspensa até pago ou extinto, depois 5 anos.
- **Registro manual da cobrança v3:** só auto definitivo; com o e-Cidade integrado, à mão só protesto e suspensão judicial, e "lançado com numpre" vira pedido de vínculo conferido pelo agente.

### Pacote do e-Cidade e agente do município
- **Pacote SQL `dfp_integracao` 1.0.0** (`agente/sql/`), instalado pelo DBA: lançamento por **Diversos** com a mesma sequência da tela oficial e as funções oficiais (`fc_geraarrecad`), conferência do que foi gravado; modo Auto Fiscal legado opcional; leitura de situação (pago, parcelado com reparcelamento e anulação, cobrança administrativa, dívida ativa, CDA, execução, suspensão, valor atualizado sem "R$ 0,00" em erro de cálculo); cancelamento com trilha oficial; verificação de contribuinte; varredura; reconciliação; vínculo de lançamento manual; diagnóstico.
- **Segurança do pacote:** dono **não superusuário**, `search_path` fixo, nada executável por `PUBLIC`, papel `dfp_agente` só com `EXECUTE` em 9 funções (3 conexões, senha anual), **fronteira de confiança** gravada pelo DBA (`fc_configurar`: instituição, usuário, departamento, procedências, origens, teto, trava de lançamento real), textos saneados por lista fechada, trilha de consultas com limite por hora.
- **Agente `dfp-agente`** (Deno, binário único, systemd ou Docker): ciclo pull → diário local cifrado → ack → execução → retorno, só conexões de saída; segredos fora do arquivo de configuração; logs sem dados pessoais; resposta do DFP conferida pela assinatura; diagnóstico diário; varredura de situação a cada hora; executor do SEI no modo PULL.
- **Três travas de simulação:** DFP (simulação/homologação), agente (`dry_run`) e DBA (`lancamento_real_habilitado`, que vale também para o cancelamento).

### SEI LESTE (`20261213000300_integracao_sei.sql`, `_shared/sei`, `sei-direto`, simulador)
- **Presets de numeração:** `SEI_LESTE` com a sigla do órgão por município (Niterói `NIT`), SEI Municípios RJ, SEI-RJ estadual, NUP, São Gonçalo, Itaboraí e e-CIGA de Niterói (legado, só referência). Niterói já vem com o preset no arquivo do município.
- **Modos:** **MANUAL** completo (pacote para protocolar no SEI, número informado e validado, checklist dos andamentos), **PULL** (agente) e **DIRETO** (função `sei-direto`, a cada 5 min). Escrita **só** com o WSDL da instância verificado pelo teste de contrato, hipótese legal de pessoa física, decisão de acesso de pessoa jurídica, sigla do órgão, unidades do órgão conferidas e homologação.
- **Granularidade do processo** (padrão: anexa ao processo da demanda; senão abre um por documento), estratégia de assinatura (padrão: PDF assinado com gov.br/ICP como documento externo; opcional: documento gerado e assinado no SEI), andamentos de ciência, contencioso, cancelamento e cobrança, envio às unidades de julgamento e conclusão.
- **Minimização:** Especificação e Observação sem nome nem CPF; Interessados só a razão social da PJ; PF restrito com "Informação Pessoal"; nunca sigiloso.
- **Operação incerta** nunca repetida sozinha; inclusão incerta reconciliada por série, número e data; cópia em duplicidade vira pendência. **Retorno de assinatura** só para documento gerado pelo DFP, com a sigla SEI do fiscal; autenticação não é autoria.
- **Consulta de processo** pelo número (importação 1 clique), resultado minimizado; **feriados** do órgão importáveis para o calendário de prazos; **petição no SEI** perto do fim do prazo segura a revelia até a chefia conferir.
- **Cliente SOAP RPC/encoded** sem dependências e leitor de XML sem DTD; **simulador fiel ao WSDL** com injeção de falhas e `conferir_wsdl.ts` para a homologação.

### Contrato v2 e Edge Functions
- **Contrato** em `contratos/integracao/v2/` (10 esquemas JSON de lista fechada, 43 exemplos fictícios, README), conferido pelo DFP antes de entregar e antes de gravar, e pelo agente.
- **Funções novas:** `integracao-fila` (pull e ack), `integracao-retorno`, `integracao-pdf` (URL de 5 min, só para o conector do SEI e só do documento em envio) e `sei-direto`. **Alteradas:** `despachar-webhooks` (só PUSH; 2xx/409 entregue, 400/422 dead letter, 401/403 pausa o conector, 404/408/425/429/5xx nova tentativa) e `sei-retorno` (contrato v2 por conector; legado desligado por padrão, no máximo 30 dias com `DFP_SEI_LEGADO_ATE`).
- **Assinatura** `HMAC-SHA256(segredo do conector, "<t>.<nonce>.<MÉTODO> <caminho>.<corpo>")`, janela de ±300 s, nonce único, **resposta assinada**; município sempre do conector.
- **Proteção contra SSRF** (`_shared/integracao/rede.ts`): destinos configurados pelo município conferidos pelo texto e pelo DNS; rede interna só com `DFP_WEBHOOK_REDE_INTERNA=sim`.

### Implantação
- **Migrações** 0100, 0200 e 0300 (depois das da 2.13.1). **Variáveis novas:** `DFP_WEBHOOK_REDE_INTERNA` (padrão `nao`; vale para webhooks e SEI DIRETO), `DFP_SEI_LEGADO_ATE` e `DFP_SEI_SEGREDO` (transição do `sei-retorno`).
- **Agendamentos:** `supabase/sql/agendar_integracao.sql` (nuvem: rotina a cada 15 min e `sei-direto` a cada 5 min) e `deploy/agendar-integracao.sh` (servidor próprio). **`deploy/agendar-webhooks.sh` mudou:** o segredo do agendador não fica mais no crontab nem na lista de processos — quem instalou com as linhas antigas deve trocá-las.
- `deploy/instalar.sh` e `deploy/atualizar.sh` copiam **todas** as funções (antes, lista fixa); cópia do kit ressincronizada; `docker-compose.dfp.yml` e `.env.exemplo` com as variáveis novas.
- **Conectores do tributário da 2.13.1** continuam reconhecidos, mas sem retorno nem cancelamento: cadastre o conector **e-Cidade** no lugar.
- Passo a passo: `docs/IMPLANTACAO.md`, seção v2.14.0.

### App
- **Módulo novo `app/integracoes.js`**, baixado só quando usado (a abertura do app não cresce). As telas só existem com o módulo contratado (Integração e-Cidade e/ou Integração SEI); sem o do SEI, some tudo o que é do SEI.
- **Administração › Integrações** (só administrador), com as abas **Painel**, **Conectores**, **De-para e-Cidade**, **Guia (manual)**, **Parâmetros da cobrança** e **SEI: descoberta e feriados**:
  - **Conectores:** **+ Conector e-Cidade (tributário)** e **+ Conector SEI (processo eletrônico)**; modo (agente na rede da prefeitura, manual ou direto), simulação ligada por padrão, configuração avançada em JSON validada. O **segredo é mostrado uma vez** ("Segredo do conector — copie agora", nunca guardado no aparelho), com **Gerar o segredo** / **Trocar o segredo**; **Chave do SEI**; **Testar** / **Testar e descobrir**; **Registrar homologação** (ata obrigatória) e **Revogar homologação**; **Aprovar impressões digitais**; **Retomar** conector pausado. O cartão mostra o último contato do agente, o último teste e o que falta para operar de verdade.
  - **Painel:** totais e cartões dos conectores; abas **Pendências** (título, orientação e só as ações que servem: **Reenviar**, **Descartar**, **Marcar como resolvida**, **Informar o CGM**, **Confirmar o valor**, **Confirmar autuado e domicílio**, **Informar o processo no SEI**), **Envios com problema** (reenviar, regerar e descartar com motivo e confirmação), **Retornos** (reaplicar) e **SEI a fazer**.
  - **De-para e-Cidade** (procedência obrigatória, desativar com motivo), **Parâmetros da cobrança** (faixas conferidas no campo; lei dos encargos), **Guia (manual)** (**Copiar os dados** e **Abrir o auto (informar o numpre)**) e **SEI: descoberta e feriados** (unidades só do órgão; **Importar os feriados marcados** para o calendário de prazos).
- **Pós-Campo › Integrações (e-Cidade e SEI)** para a chefia: o mesmo painel, sem as ações de administrador nos envios.
- **Equipe:** coluna **Sigla SEI** (só administrador, com o módulo do SEI), usada para conferir quem assinou no SEI.
- **Detalhe do auto:** quadro **Situação do auto** (situação processual, prazos, valor, autuado e domicílio, cobrança, bloqueios e impedimentos), com **Ações da chefia sobre o auto** (**Confirmar o valor**, **Confirmar autuado e domicílio**, termo de revelia, impedimento, **Revisar de ofício** e **Atualizar a situação no e-Cidade**).
- **Contencioso v3** (Pós-Campo e quadro **Contencioso e lançamento** no detalhe do auto): defesa e recurso com protocolo, data e postagem; juízo de conhecimento fora do prazo; decisão com valor resultante exigido na parcial; ciência da decisão (abre o prazo de recurso); agravamento; reexame; **Lançar no tributário** com confirmação e mensagem para cada resultado (enviado, simulação, manual, já enviado).
- **Cobrança do auto v3** (quadro **Processo de cobrança** → **Registrar cobrança**): **Nº da inscrição em dívida** e **Data da inscrição** (obrigatórios para dívida ativa), **Motivo da extinção**, **Data do pagamento** (obrigatória para pago), **Numpre no e-Cidade** e CDA. O formulário confere **antes de enviar** e mostra o erro embaixo do campo. A recusa "só auto definitivo tem cobrança" vem com a situação processual.
- **SEI no documento:** processo e documentos (reconciliado, cópias, aviso do bloco), andamentos com **Marcar como feito**, **Pacote para protocolar no SEI** (passo a passo numerado, **Copiar os passos**, **Já protocolei: informar**), **Informar o processo** / **Corrigir o processo** e **Pedir assinatura no SEI**. As recusas do servidor (42501) viram orientação: "confirmar a inclusão do documento é da chefia" e "há uma operação deste documento no SEI sem confirmação".
- **Emissão do auto:** sujeito estruturado com domicílio de origem **ATO** (local da infração; nunca cria cadastro) ou **DECLARADO_AUTUADO**, pelo quadro novo **"O autuado declarou outro domicílio? (opcional)"** (logradouro, CEP com 8 dígitos, UF com 2 letras, UF obrigatória para outro município; vai também pela fila do talão sem internet). O app **não envia o valor da multa**: o servidor extrai do texto e a chefia confirma.
- **Nova demanda em 1 clique** (`app/importador.js`, no pacote básico do app, funciona sem sinal): **Colar e preencher**, **Ctrl+V** em qualquer lugar do cartão, **arrastar e soltar**, **Compartilhar › DFP Campo** no Android, favorito **Enviar ao DFP** (com **Copiar o código do favorito** e **Atalho 1-Clique SEI** na Administração) e **Buscar no SEI** pelo número (progresso e **Parar**; só quando o SEI permite a consulta). Lê SEI, Colab, e-CIGA, MP e Defensoria. Prévia **Confira antes de aplicar** com a origem e a confiança de cada campo; "Você já digitou… Marque para substituir"; aviso de duplicidade; **Aplicar selecionados** / **Descartar**. Só chefia e administração importam. LGPD: quem denunciou nunca vira razão social; nome, CPF, telefone e endereço dele ficam fora e aparecem em **Não importado para proteger o cidadão**; o texto colado não é guardado; o importador não escolhe o departamento.
- **Erros na linguagem do usuário** (nunca o erro cru do banco); todo texto do servidor é escapado; botões travam durante o envio; confirmação antes do irreversível.
- **Novidades da versão 2.14.0** (12 destaques). Campo novo e opcional **`modulos`** no `app/novidades.json`: o destaque só aparece no município que contratou um dos módulos; `scripts/conferir-novidades.mjs` confere as chaves. Versões antigas do app ignoram o campo.
- **Publicação:** versão 2.14.0 (`scripts/nova-versao.sh`); `scripts/preparar-publicacao.sh` roda também os testes do agente (`cd agente && deno task testar`; exige Deno 2); 108 ícones conferidos.

### Documentação
- Novos: `docs/INTEGRACAO-ECIDADE.md`, `docs/INTEGRACAO-SEI.md`, `docs/integracao/HOMOLOGACAO-ECIDADE.md`, `docs/integracao/HOMOLOGACAO-SEI-NITEROI.md`, `docs/integracao/OFICIO-TI-DBSELLER.md`, `docs/integracao/OFICIO-PRODERJ.md` e `docs/integracao/PARECER-PROCURADORIA-QUESITOS.md` (quesitos da cobrança, do SEI e do parecer técnico de assinatura e ciência, inclusive o **urgente** sobre a base legal do meio eletrônico de ciência em Niterói).
- Atualizados: `docs/IMPLANTACAO.md` (v2.14.0), `docs/INSTALACAO-SERVIDOR-PROPRIO.md` (cron e agente), `docs/ARQUITETURA.md` (integração v2), `docs/CHECKLIST-JURIDICO-LGPD.md` (seção E), `docs/PARAMETROS-JURIDICOS.md` (seção 9) e `docs/MANUAL-COMPLETO.md` (capítulo de integrações, nova demanda em 1 clique e domicílio declarado pelo autuado). Telas e botões citados conferidos no código do app 2.14.0.

### Testes (rodada final de 02/12/2026, a partir do repositório)
- **Banco:** suíte completa recriada do zero, arquivos 01 a 19 — **972 verificações**; migrações 0100/0200/0300 reaplicadas duas vezes num banco com dados e testes 17 (166), 18 (202) e 19 (175) de novo — 543 verificações, 0 erros.
- **Deno do repositório:** 175 aprovados (2 ignorados, executados à parte com banco real): assinatura 57, e-mail 4, férias 3, leis 3, integração 46, SEI 64.
- **Edge Functions com banco real:** 46 (19 etapas). **SEI DIRETO ponta a ponta** (banco + `sei-direto` + simulador): 1 (12 etapas).
- **Agente** (unidade + integração com o DFP local, cópia real do e-Cidade e simulador do SEI): 44 (31 etapas).
- **Pacote do e-Cidade** em cópias descartáveis do dump oficial: variante 2022 **367** e variante 2024 **367** verificações (a bateria agora remove ao fim os papéis que criou).
- **Telas (app 2.14.0):** **191 verificações em 13 suítes** (rodada final de 03/12), todas verdes e sem erro de JavaScript (run_e2e 55, run_entrega_ciencia 23, run_documentos 11, run_fase3 9, run_fase4 8, run_fase5 12, run_fase6 8, run_menu_usuario 6, run_sw 3, run_consulta_campo 13, run_novidades 14, **run_integracoes 20** e **run_importacao 9**, novas). `run_integracoes` roda em 360×740 e 412×915. `run_documentos` voltou ao cenário de dívida ativa com inscrição e confere o banco; `run_fase3` confere o domicílio ATO e o declarado (CEP inválido recusado no aparelho); `run_e2e`, o domicílio pela fila do talão sem internet; `run_novidades` espera a confirmação real do servidor (antes, 12 s fixos) e confere que o município sem os módulos de integração não vê os destaques do e-Cidade e do SEI.
- **Importador:** `node --test tests/importador/` — **34 testes** (26 casos de texto, com dados fictícios: SEI, Colab, e-CIGA, MP, Defensoria, LGPD, bairro por apelido, número de outro órgão…; 8 de contrato: departamento nunca escolhido, origem, HTML, quando interceptar a colagem, favorito sem chamada ao SEI).
- **Agente na preparação da publicação:** `(cd agente && deno task testar)`, o que a preparação agora exige — 42 aprovados, 2 ignorados.
- **Ponta a ponta (`tests/integracao/`, `bash tests/integracao/rodar.sh`):** DFP (banco com as migrações da 2.14 e Edge Functions reais por HTTP) + agente do município + **cópia real do e-Cidade** (variante 2024, com o pacote) + simulador do SEI + middleware PHP do push, juntos, com dados fictícios. **8 testes, 48 etapas, exit 0** (duas rodadas). Cenários: fluxo jurídico completo até lançado, pago, dívida ativa, execução fiscal, parcelado e cancelado (com o SEI no mesmo processo); idempotência com retornos perdidos e agente reinstalado (mesmo numpre, operação do SEI nunca repetida); modo manual do e-Cidade e do SEI e passagem ao agente sem lançar de novo; agente desligado 25 h com 50 autos; queda antes e depois do COMMIT; troca do segredo no meio de um lote; replay, rota trocada e relógio fora da janela recusados; isolamento entre municípios; concorrência real entre sessões (dois agentes no mesmo conector: nenhum débito duplicado); assinatura no SEI (`gerado_bloco_sei`); HMAC do push conferido em PHP (17 verificações) e push real. Privacidade conferida em 69 envelopes, 83 retornos, 62 pedidos SOAP e 214 linhas de log.
- **Defeitos achados pelo ponta a ponta (corrigidos):**
  - **DEFEITO-J-3 (P2)** — o ack do agente não era amarrado à entrega: com dois agentes do mesmo conector e uma reserva vencida, um ack atrasado valia para a entrega do outro e a escrita no SEI podia se repetir (dois processos para o mesmo ato).
  - **DEFEITO-J-1 (P3)** — a pendência de operação incerta do SEI aberta pela rotina (evento sem retorno em 26 h) não trazia o marcador `[DFP tenant=… doc=…]` usado para achar o processo no SEI.
  - **DEFEITO-J-2 (P3)** — a pendência de possível débito lançado à mão ficava aberta (e o envio, como problema) depois de a chefia informar o numpre e o agente confirmar o vínculo.
- **Mutação:** 31 de 31 quebras deliberadas das correções derrubaram o teste correspondente.

### Revisão independente (13 achados; todos procedem e todos foram corrigidos com teste)
- **P1 — suíte do banco vermelha no repositório** (testes 06, 10 e 15 desatualizados): ajustes aplicados.
- **P1 — escrita repetível no SEI:** a conexão TLS fechada **depois** do envio era tratada como falha "antes do envio", e a operação podia ser repetida (documento em duplicidade). Agora só falha ao **conectar** é "antes"; o resto é incerto (teste com servidor TLS real que cai depois de receber o pedido).
- **P2 — cancelamento sem a trava do DBA:** o cancelamento gravava com `lancamento_real_habilitado` desligado; o `dry_run` do payload e do envelope era ignorado, e `dry_run` não booleano virava erro do banco. A trava vale para o cancelamento (depois da conferência de idempotência), o `dry_run` efetivo é o mais restritivo e o valor inválido é recusado com código padronizado.
- **P2 — fiscal concluía operação incerta do SEI** ao informar o processo: agora quem não é chefia não toca em operação incerta e, no envio automático, não confirma inclusão.
- **P2 — diagnóstico do agente sem falhas fechava pendências de rejeição de evento:** fecha só as do próprio diagnóstico.
- **P2 — origem do domicílio escrita pelo aparelho liberava a criação de cadastro (CGM):** da emissão só valem o local do ato e o domicílio declarado pelo autuado; o resto fica como informação e só a chefia confirma.
- **P2 — `integracao-pdf` entregava o auto e o comprovante de ciência ao conector do e-Cidade** e por qualquer evento do documento: agora só ao conector do SEI, só o arquivo do envio em andamento e do mesmo papel; envio incerto não libera.
- **P2 — o agente desistia do retorno diante de 400/403/413 sem assinatura** (resposta de proxy): só uma recusa **assinada** pelo DFP encerra o reenvio.
- **P3 — SSRF no modo DIRETO** (`url_ws`/`url_wsdl`): conferência do destino pelo texto e pelo DNS no despachante, no cliente do SEI, no download do WSDL e na `sei-direto` (que pausa o conector com o motivo); o banco recusa máquina local e link-local.
- **P3 — download do WSDL lia o corpo inteiro** antes de comparar com o limite: leitura em fluxo com corte no limite.
- **P3 — agente reinstalado não conferia o WSDL homologado:** o envelope do SEI leva a impressão digital vigente no pull, guardada no diário; sem impressão conhecida, a escrita é adiada.
- **P3 — segredo do agendador na linha de comando do `curl`** (visível no `ps`): vai pela entrada padrão em `agendar-integracao.sh` e `agendar-webhooks.sh` (este deixa de imprimir o segredo no crontab).
- **P3 — kit de implantação incoerente** e `instalar.sh` com lista fixa de funções: cópia ressincronizada e instalação de todas as funções.

### Limites conhecidos
- Instância real do SEI LESTE ainda não conhecida (endereço, versão, WSDL, rede): só o modo manual é utilizável até a resposta da SETD/PRODERJ e a homologação.
- O aceite do pacote do e-Cidade é a homologação numa **cópia de produção do município**; protesto automático e o módulo Fiscalização novo ficam para a próxima fase.
- Pareceres pendentes: encargos, postagem × recebimento, origem por inscrição, acesso de PJ no SEI, prescrição intercorrente e, **com urgência**, a base legal do meio eletrônico de ciência em Niterói.
- Binário e imagem do agente não gerados neste ambiente; Vault e Storage reais não exercitados (o ponta a ponta usa um dublê do cliente de serviço). A concorrência entre sessões reais passou a ser testada no ponta a ponta.
- Pontos do app que dependem do banco, para a próxima versão: `dfp_documento_detalhe` sem o fiscal e a cobrança (o app faz uma chamada a mais); mensagens de algumas pendências montadas pelo servidor com o nome técnico do evento; o município do domicílio declarado não é copiado para o sujeito do auto; integridade (SRI) só das bibliotecas de `app/vendor/`, não dos módulos novos do app.
- `deno test tests/` na raiz do repositório também pega `tests/integracao/` (que tem `deno.json` próprio) e falha na checagem de tipos: rode a suíte ponta a ponta por `bash tests/integracao/rodar.sh` e as demais com `--ignore=tests/integracao`.

## 2.13.1 — 2026-12-01 · Consulta dos documentos pelo fiscal em campo, departamento do fiscal, novidades da versão e correção do auto "definitivo antes da hora"

> Entrega rápida antes da 2.14 (integrações e-Cidade e SEI). Pedidos do usuário: "não achei campo para o fiscal em campo consultar seus documentos fiscais emitidos, podendo filtrar por CNPJ, razão social ou data", "as demandas devem ser só do departamento vinculado ao fiscal; o fiscal não escolhe departamento" e "sempre que atualizar, mostrar o que mudou".

### Consulta de documentos pelo fiscal em campo
- **Causa do problema relatado:** a aba Documentos ficava escondida no **ambiente de testes** (o usuário de testes da demonstração é fiscal sandbox) e o documento emitido na simulação não ficava guardado; no modo de campo a consulta estava atrás da aba e o filtro "sujeito" não dizia "CNPJ ou razão social".
- **Busca rápida no início do modo de campo** (Minhas Demandas, logo abaixo do cartão "próxima ação"): um campo só — **"CNPJ, CPF, razão social ou nº do documento"** — e os chips de período **Hoje · 7 dias · 30 dias · Este ano · Escolher datas**. Um toque abre **Documentos › Consultar** já filtrado (o app reconhece se o texto é número de documento — "INT-2026-0012", "AI 12", "0971" — ou CNPJ/CPF/nome) e rola até o resultado.
- **Atalho "Meus documentos"** no menu do usuário (nome no alto da tela).
- **Consultar com rótulos explícitos:** "CNPJ/CPF ou razão social" (sem acento, palavras em qualquer ordem; também inscrição e endereço), "Nº do documento", "Tipo", "Situação" e **"Data de emissão: de / até"** com os mesmos chips; data do fato, origem (app/papel) e fiscal (chefia) ficam em "Mais filtros". Mais recente primeiro. **Cartões grandes:** tocar no cartão abre o detalhe; Ver PDF e Entrega logo abaixo. Para o fiscal, a aba abre direto em **Consultar** quando não há pendências.
- **Sem sinal:** o app guarda no aparelho o **índice dos documentos do próprio fiscal** — os emitidos neste aparelho (inclusive os que estão na fila segura) e os vindos das consultas online (ao abrir o app com sinal, os 100 mais recentes, no máximo a cada 30 min); até 500 itens, **sem PDF**, CPF mascarado como na lista do servidor. Fica **cifrado** com a mesma chave da fila segura (AES-GCM 256, não exportável), separado por município e usuário, e é apagado ao **sair da conta**. Sem internet a consulta pesquisa nele, com os mesmos filtros, e avisa **"mostrando o que está guardado neste aparelho"**; as pendências e as estatísticas (do servidor) avisam que precisam de internet.
- **Ambiente de testes:** a aba **Documentos** aparece; os documentos simulados ficam guardados **só no aparelho** (metadados + PDF, os 50 mais recentes, cifrados) com a marca **"Simulação"**; a consulta, o detalhe e o "Ver PDF" funcionam sobre eles com os mesmos filtros; pendências e estatísticas ficam ocultas. **Nada vai ao banco** (nenhuma gravação nem consulta de documentos ao servidor). "Resetar Simulação" apaga também esses documentos.

### Departamento do fiscal
- **Banco** (`20261213000040_departamento_fiscal.sql`): `dfp_servidores.fiscalizacao_tipo_key` — o departamento (fiscalização ativa do município) de cada servidor, alterado só pela chefia (`dfp_servidor_definir_departamento`, coordenador só para a própria equipe) ou no cadastro do admin (`dfp_admin_salvar_servidor`, campo `fiscalizacao`), sempre auditado (`SERVIDOR_DEPARTAMENTO_ALTERADO`; as demandas em aberto do fiscal acompanham, sem mudar a versão da ficha). A demanda com fiscal designado fica no **departamento do fiscal** (o valor enviado pelo app é ignorado; redistribuir muda o departamento — `DEMANDA_DEPARTAMENTO_ALTERADO`); a concluída guarda o departamento da época. O fiscal **só enxerga as demandas dele** — as em aberto estão sempre no departamento dele; as próprias concluídas de outro departamento continuam visíveis — e, no histórico do contribuinte e no dossiê, só as do seu departamento (documento de outro departamento aparece no dossiê só com tipo, número, data e situação); a chefia vê todos. Município com uma só fiscalização: nada muda.
- **App:** o fiscal **não vê** os chips de fiscalização nem seletor (o menu e a saudação mostram o departamento dele, ex.: "Fiscal — Obras"). **Nova Demanda sem seletor de fiscalização:** a lista de fiscais mostra o departamento de cada um, o chip de contexto da chefia filtra a lista e o quadro informa "Departamento: Obras — a demanda segue o departamento do fiscal designado". **Transferir (Demandas por Fiscal):** cada fiscal com o departamento, sugestão do fiscal livre do mesmo departamento e confirmação antes de mudar a demanda de departamento. **Equipe (administração):** coluna e campo **"Departamento (fiscalização)"** só com as fiscalizações ativas. A **ficha** mostra o departamento da demanda (somente leitura). As demandas lidas do servidor usam o departamento gravado pelo banco. Banco ainda sem a coluna: o app lê sem ela e nada muda na tela.

### Novidades da versão
- Depois de cada atualização aparece **uma vez** o painel **"Novidades da versão 2.13.1"**, em linguagem do usuário e **filtrado pelo papel** (fiscal, chefia, administração), com **"Experimentar"** (leva direto ao recurso) e **"Ver todas as versões"**. Instalação nova não vê (a versão é gravada na primeira abertura). Como o recurso é novo, o aparelho que **já tinha dados do app** e nenhuma versão gravada é tratado como vindo da **2.13.0** e vê o painel.
- Menu do usuário → **"Novidades da versão"** reabre o painel a qualquer momento (também sem sinal: `novidades.json` fica no cache do service worker).
- O aviso de versão nova virou **"Nova versão disponível — Atualizar agora"**: um toque grava o rascunho da ficha aberta e recarrega; as novidades aparecem em seguida. Com o app aberto por dias, ele procura versão nova ao voltar para a tela (no máximo 1x por hora).
- Arquivo `app/novidades.json` (mais recente primeiro: versão, data, título e destaques com ícone, texto de até 160 caracteres, papéis e ação). **`scripts/conferir-novidades.mjs`**, chamado por `scripts/preparar-publicacao.sh`, **recusa publicar** se a versão do service worker / do código / do config não tiver entrada em `novidades.json` (ou se as três não baterem, um ícone não existir, um texto passar de 160 caracteres, a ação apontar para aba inexistente ou o service worker não guardar o arquivo).

### Correção: auto "definitivo" antes da hora (hotfix da revisão da integração)
- **Banco** (`20261213000050_correcao_definitivo.sql`): auto com decisão **desfavorável** na defesa ou no recurso (improcedente ou parcial) só fica **definitivo** depois da **ciência da decisão** e do prazo recursal — até a 2.14 trazer esses registros, a situação é **"Decidido — aguarda ciência da decisão"** e o auto **não é lançado** (revelia continua definitiva). "Lançar multa no sistema tributário" **recusa** quando nenhum conector do tributário recebe a multa (antes ficava "Lançado" sem ter ido a lugar nenhum) e a multa definitiva, com CNPJ/CPF e razão social, **não vai mais a conectores genéricos** (os eventos já na fila — à espera ou em envio — saem sem os dados do autuado; o auto que só tinha ido ao genérico volta a "Definitivo"). Conta como tributário o conector **"Sistema tributário (multa definitiva)"** (novo na tela de Integrações) e o "Cadastro BIC / REGIN / e-Cidade" que assine a multa. Um critério só de "lançado" (`app.auto_lancado`) na situação do auto, na renovação da ciência e no relatório da chefia.
- **App:** a situação nova aparece no contencioso (Pós-Campo) como **"Decidido — aguarda ciência da decisão"** (sem o botão de lançar); "Aguardando ciência do auto" e "Ciência a renovar" ganharam rótulo.

### Versão, leveza e testes
- Versão **2.13.1** (`app/sw.js` `dfp-campo-v2.13.1`, `VERSAO_APP` e `versao` padrão do config no código; `app/config.js`, `app/config.exemplo.js` e os arquivos de implantação recebem o número com `bash scripts/nova-versao.sh 2.13.1` — `scripts/conferir-novidades.mjs` recusa publicar se algum deles ficar para trás). Ícones novos pelo gerador (102), CSS recompilado, `app/vendor/SHA384SUMS` atualizado.
- Testes novos: `tests/e2e/run_consulta_campo.py` (fiscal emite e acha por CNPJ, parte da razão social sem acento, CPF, número e período com os chips; "Meus documentos"; sem sinal pelo índice cifrado do aparelho; ambiente de testes sem nada no banco; chefia mantém consulta e estatísticas) e `tests/e2e/run_novidades.py` (painel uma vez, não na instalação nova, sim para quem vem da 2.13.0, filtrado por papel, "Experimentar", menu, service worker com "Atualizar agora" e rascunho salvo; departamento: fiscal sem chips/seletor, nova demanda segue o fiscal, Equipe edita o departamento com auditoria). Banco: `supabase/tests/16_testes_departamento_definitivo.sql`.

### Revisão independente antes da publicação (19 achados: 17 corrigidos com teste; 2 dependem de testes de outros lotes)
- **Banco — departamento:** a política restritiva por departamento escondia do fiscal as **próprias** concluídas de outro departamento — inclusive as devolvidas como "Não Validada", que esperam correção dele; a correção caía em "chave duplicada" e a ficha ficava presa na fila do aparelho. A política saiu (a política-base já limita o fiscal às próprias demandas) e o histórico do contribuinte e o dossiê contam as próprias de qualquer departamento. **Validar** (ou corrigir) uma concluída de fiscal remanejado movia o histórico para o departamento novo; agora a concluída guarda o da época. Remanejar o fiscal (e a carga inicial) mudava a **versão** de todas as fichas em aberto dele e cada edição feita sem sinal voltava como "conflito"; o ajuste do departamento agora não muda versão, data nem autor da última edição. Servidor de uma fiscalização **desativada** não podia mais ser editado na Equipe (e-mail, perfil, coordenação): só a troca de departamento exige fiscalização ativa — e o app só manda o departamento quando ele muda. No **dossiê**, documento de outro departamento aparece só com tipo, número, data, situação e o departamento (sem o texto da exigência/relato) e a intimação vencida de outro departamento não oferece "Lavrar Auto (hipótese A)"; o indicador de reincidência continua considerando todos.
- **Banco — correção do definitivo:** auto lançado na 2.13 só para conector genérico ficava "Lançado" depois de o evento ser cancelado — agora recebe `MULTA_LANCAMENTO_RETIRADO`, volta a "Definitivo" e aparece no aviso da migração; eventos **em envio** (despacho interrompido, que voltaria à fila em 5 min) também saem sem os dados do autuado. O e-Cidade cadastrado pela tela ("Cadastro BIC / REGIN / e-Cidade") com a multa assinada era recusado, e a mensagem mandava criar um tipo que a tela não oferecia: a tela ganhou "Sistema tributário (multa definitiva)" e a mensagem explica o caminho (e, até lá, registrar o lançamento no Processo de cobrança). A renovação da ciência recusava ("auto já lançado") e o relatório listava como lançado o auto com 0 conectores que o painel mostrava "Definitivo" — um critério só (`app.auto_lancado`); o aviso ao fiscal da renovação não falha mais em registro antigo sem ciência registrada.
- **App:** "Atualizar agora" **perdia o rascunho** com sinal fraco (a gravação não terminava antes de recarregar e a cópia antiga do servidor prevalecia; ficha nova sumia): a ficha entra antes na fila do aparelho e o app espera a gravação por até 4 s. Documento **recusado** pelo servidor entrava na consulta do aparelho como "na fila" e o número ficava anotado na ficha: agora fica só na fila segura, com o motivo (e o selo "Recusado pelo servidor"); descartado da fila, sai também do índice; o sincronizado deixa de aparecer "na fila". **Transferir** ignorava o departamento (sugeria o fiscal livre de qualquer departamento e mudava a demanda de departamento sem aviso). A busca rápida tratava 7 ou 8 dígitos (raiz do CNPJ sem pontuação) como nº do documento. O painel de novidades não prendia o foco (o Tab ia para as abas atrás dele). Equipe: seletor de departamento com 40 px (agora 44) e o campo "Departamento" vinha depois do "Incluir". "Meus documentos" aparecia para a chefia (abria o município inteiro): agora é só do fiscal.
- **Publicação:** `scripts/conferir-novidades.mjs` confere também a versão de `app/config.js`, `app/config.exemplo.js`, `deploy/app/gerar-config.sh` e da imagem em `deploy/docker-compose.dfp.yml` (antes aprovava com o config ainda em 2.13.0).
- **Fora deste pacote (pedido aos donos):** `supabase/tests/10_testes_fase5.sql` e `tests/e2e/run_fase5.py` ainda exigem lançar a multa logo depois da decisão improcedente e os chips de fiscalização para o fiscal — os ajustes (coerentes com a correção do definitivo e com o departamento do fiscal) estão prontos para aplicar; e `bash scripts/nova-versao.sh 2.13.1` para os arquivos de configuração e implantação.
- Testes novos: 16 (devolvida "Não Validada" corrigida pelo fiscal remanejado, versão sem mudar no remanejamento e no alinhamento, validação que não move a concluída, servidor de fiscalização desativada editável, dossiê com documento de outro departamento, e-Cidade com a multa assinada, retirada de eventos à espera e em envio com o auto voltando a definitivo e sendo lançado no tributário, renovação/relatório com o mesmo critério); e2e `run_novidades.py` (foco no painel, "Atualizar agora" com a gravação a 8 s, Transferir por departamento, Equipe, conector do tributário) e `run_consulta_campo.py` (raiz do CNPJ, documento recusado, "Meus documentos" só do fiscal).

## 2.13.0 — 2026-12-01 · Controle de documentos fiscais: pendências com um toque, aviso de reincidência, recursos, cobrança e estatísticas; app mais leve

> Publicada junto com a 2.12.0 (abaixo), que não chegou a ir para a demonstração separadamente.

### Aba "Documentos fiscais" (separada das fichas de vistoria)
- **Nova aba própria** para o controle dos atos lavrados (autos, intimações, notificações e termos). O **fiscal** vê só os documentos que **ele** lavrou; a **chefia**, todos do município. A consulta que estava no Pós-Campo (2.12) mudou para cá.
- **Pendências (fiscal) — fila puxada pelo gargalo do processo.** O prazo só corre depois da **ciência**, então a lista põe na frente o que destrava o processo (Teoria das Restrições): **prazo vencido → assinar → entregar → aguardando ciência**, com filtros por ação. Tudo com **um toque**:
  - **Assinar agora / Entregar agora / Ver situação** abrem direto o passo certo do documento.
  - **Lavrar Auto (hipótese A)** abre o Auto já vinculado à intimação vencida, com contribuinte, endereço, CNPJ, relato ("Descumprimento da Intimação nº …, cujo prazo venceu em …") e infringência preenchidos.
  - **Cumprida** registra a revistoria e tira a intimação da fila.
  - **Assinatura em lote:** vários PDFs assinados de uma vez; cada arquivo vai para o seu documento pelo **número no nome** ou, sem número, pelo **conteúdo** (o assinado contém o emitido). O servidor confere cada assinatura, como no envio individual.
- **Próxima ação no início:** em Minhas Demandas, o cartão **"N documentos esperam você — 1 prazo vencido · 2 para assinar…"** (vermelho quando há prazo vencido) leva às Pendências com um toque, e a aba **Documentos** mostra o número de pendências.
- **Consultar:** número, sujeito passivo (sem acento, palavras em qualquer ordem, CPF/CNPJ, inscrição, endereço), tipo, situação, período (emissão ou fato), **origem** (app ou **talão de papel**) e fiscal (chefia). Cada resultado mostra prazo vencido, **defesa/recurso e resultado** e situação da **cobrança**, com **Detalhes**, **Ver PDF** e **Entrega**.
- **Detalhes do documento:** linha do tempo (emissão, assinatura, entregas, ciência, prazo), documentos vinculados (intimação ↔ auto da hipótese A, retificações), **defesas e recursos com o resultado** (com o módulo de contencioso, a chefia registra o protocolo e a decisão ali mesmo) e, no auto, a multa e o **processo de cobrança**.
- **Processo de cobrança do auto (chefia):** situação (aguardando lançamento, lançado, cobrança administrativa, **dívida ativa**, execução fiscal, parcelado, pago, extinto), nº do processo (obrigatório a partir da cobrança administrativa), CDA, valor (sugerido o da multa), data e observação; histórico na auditoria (`COBRANCA_ATUALIZADA`). Aparece na consulta e nas estatísticas.
- **Estatísticas gerenciais (chefia):** indicadores (documentos, com ciência e % em até 7 dias, dias até a ciência, falta assinar, prazo vencido, multas), gráfico **por mês e tipo**, situação, ciência por meio, defesas e recursos, cobrança, bairros, **mapa de calor por tipo de documento** (escala sequencial amarelo → vermelho, uma camada por vez; documentos sem localização contados à parte) e **Resumo por fiscal** (total e por tipo, falta assinar, sem ciência, cientes, dias até a ciência, prazo vencido, cancelados, **autos anulados** em defesa/recurso, multas e último documento; um clique filtra o painel pelo fiscal).

### Aviso ao lavrar (poka-yoke contra ato duplicado e para enxergar a reincidência)
- Ao abrir a emissão (ou ao digitar), o app procura no **município** documentos já lavrados para a **mesma empresa/pessoa** (CPF/CNPJ, inscrição, nome sem "Ltda/ME/Bar…") ou o **mesmo endereço** (logradouro + número, ignorando bairro, complemento e abreviações como "R."/"Av."/"nº") e mostra a lista com situação e motivo. Documento de **outro fiscal** aparece só com tipo, número, data, situação e nome do fiscal (sem dados do contribuinte nem acesso ao PDF). Havendo intimação com prazo vencido, **um toque** troca para o Auto vinculado.

### Modo de campo e visual
- **Emitir documento** na barra fixa de atalhos da ficha (um toque de qualquer ponto da ficha; some quando a ficha tem documento de papel com foto).
- **Corrigido (demonstração no celular):** a faixa "AMBIENTE DE DEMONSTRAÇÃO" cobria os nomes das abas da barra inferior; agora fica numa linha, logo acima da barra. Os avisos (toasts) sobem para não cobrir a faixa.
- O resumo do quadro "documento de papel" mostra também o que foi marcado (ex.: "1 foto(s)/PDF de papel · Intimação nº 123").

### Mais leve e mais rápido (rede)
- **Ícones:** pacote só com os 97 ícones usados (**21 KB em vez de 348 KB**, −94%), com saída SVG idêntica à do Lucide (conferido ícone a ícone). Novo `scripts/gerar-icones.mjs` (a publicação recusa ícones desatualizados).
- **Bibliotecas que não bloqueiam a abertura:** gerador de PDF e QR Code com `defer`; **gráficos (Chart.js, 205 KB) só quando a chefia abre um painel**. No total, **~530 KB a menos para baixar na abertura** e **~950 KB a menos de JavaScript bloqueando a primeira tela** (de ~1,24 MB para ~0,28 MB).
- **Conexão antecipada com o servidor do município:** `preconnect`/`dns-prefetch` logo no início da página e cabeçalho `Link: rel=preconnect` (na Cloudflare vira **103 Early Hints**): DNS + TCP + TLS saem do caminho crítico do login. `dns-prefetch` para o servidor do mapa.
- Service worker: instala sempre a versão nova dos arquivos (`cache: 'reload'`); gráficos e mapa de calor ficam guardados como opcionais.
- Relatório do método (Teoria das Restrições + Lean aplicados ao fluxo dos documentos) e da avaliação de rede, com recomendações de infraestrutura: `docs/LEVEZA-REDE-E-METODO.md`.

### Revisão independente antes da publicação (18 achados confirmados, todos corrigidos com teste)
- **Banco:** o aviso ao lavrar comparava endereço por prefixo — dava para reconstruir o endereço de documento de outro fiscal digitando aos poucos e casava "Rua X, 2" com "Rua X, 20"; agora só o endereço inteiro (logradouro + número). Tabela de cobrança sem TRUNCATE para o app e com as políticas de módulo e de ambiente de testes. Valor da cobrança "2286.32" virava 228.632 e a multa "R$ 2286,32" virava 286,32 (corrigidos). Auto em rascunho não recebe cobrança; auditoria grava todos os campos já normalizados e recusa texto longo demais. Limite de tamanho antes das expressões regulares (sem travar o banco com texto gigante). A fila de pendências conta tudo e mostra primeiro o mais urgente. Estatísticas pelo índice de data; mapa só com coordenadas do próprio município.
- **App:** lavrar o Auto pela aba Documentos com uma ficha aberta gravava o número na ficha errada (e levava as fotos dela); o lote reconhecia "TO-2026-0012" dentro de "NOT-2026-0012"; um lote por vez; filtros e nomes de fiscais não passam de um usuário para outro no mesmo aparelho; respostas fora de ordem nas estatísticas e no detalhe são descartadas; botão de registrar no detalhe não envia duas vezes; faixa de demonstração reposicionada quando a barra muda de tamanho.

### Banco
- Migração `20261212000300_controle_documentos.sql`: tabela `dfp_auto_cobranca` (leitura pela política de documentos; escrita só pela função), `dfp_cobranca_registrar`, `dfp_documentos_mesmo_alvo`, `dfp_documento_detalhe`, `dfp_documentos_estatisticas` (chefia) e `dfp_documentos_proximas_acoes`; utilitários `app.razao_norm`, `app.endereco_chave`, `app.doc_norm`, `app.valor_multa`, `app.doc_visivel`; índices de expressão para o aviso e a fila. Medido com 20 mil documentos fictícios: aviso ao lavrar de ~750 ms para ~10 ms, fila de pendências de ~1,2 s para ~6 ms, estatísticas ~0,3 s. Idempotente.
- Testes: `15_testes_controle_documentos.sql` (aviso por CPF/CNPJ, inscrição, endereço com outro bairro/abreviação, nome; documento de outro fiscal só com o mínimo; detalhe e alcance; cobrança só da chefia, só em auto, processo obrigatório, auditoria; estatísticas com mapa e resumo por fiscal; fila de próximas ações) e `tests/e2e/run_documentos.py` (10 verificações de tela: próxima ação, pendências e filtros, entregar e auto com um toque, lote, aviso, detalhe, cumprida, cobrança, estatísticas e mapa).

## 2.12.0 — 2026-12-01 · Intimação preenchida a partir do que o app já sabe; o PDF emitido abre na tela

- **Sugestões na intimação, em qualquer ordem.** A partir do fato (vindo da ficha) e dos dados do município, o app sugere a exigência, o dispositivo infringido, o prazo, as marcações do talão e — novo — a **penalidade se descumprir**, tirada do catálogo de infrações (artigo, lei, referência da multa e valor vigente na data do fato). Outras penalidades possíveis aparecem abaixo do campo para tocar e trocar (ex.: as faixas de multa por dB(A) no som).
  - Mudar o fato ou as marcações ajusta os campos que o fiscal ainda não editou; o que ele escreveu nunca é apagado. **Sugerir de novo** refaz tudo.
  - Num fato com vários problemas, a penalidade de cada regra é escolhida pelas palavras que a acionaram (ex.: "letreiro" → publicidade, não toldo).
  - Fato que menciona intimação anterior ou reincidência mostra o aviso de que o ato cabível pode ser o **Auto de Infração (hipótese A)**, com botão para trocar.
  - Dados do município: novo campo opcional `sancao_ids` em `regras_exigencia` (ligado ao `penalty_catalog`); Niterói já preenchido (som/PTA, mesas e passeio, alvará, publicidade/toldo, terreno/passeio/ar-condicionado e a residual do Art. 443). Ver `docs/NOVO-MUNICIPIO.md`.
- **Corrigido: o dispositivo na forma plural era recusado.** "Arts. 191, 196, II e 201" ou "artigos 113 e 121" não passavam — nem no app nem no banco —, inclusive o texto que o próprio app sugeria. Migração `20261212000100_artigos_plural.sql` (só muda a expressão da função de emissão).
- Dispositivo e penalidade agora em caixas de várias linhas (o texto sugerido aparece inteiro no celular).
- **Consultar documentos fiscais** (Pós-Campo; na 2.13 passou para a aba **Documentos fiscais**): autos, intimações, notificações e termos por **número**, **sujeito passivo** (nome sem acento, CPF/CNPJ, inscrição ou endereço), **tipo**, **situação** (falta assinar, sem ciência, ciente, prazo vencido, cancelado), **período** (emissão ou fato, no fuso do município) e **fiscal** (chefia). Fiscal vê os próprios; chefia, o município. CPF mascarado na lista. **Ver PDF** na tela e **Abrir** (assinatura e entrega). Nova função `dfp_documentos_consulta` (migração `20261212000200_consulta_documentos.sql`; "%" e "_" do texto não viram curinga).
- **Ficha — documentos de papel recolhidos:** a parte de documento lavrado em papel (talão manual: marcar, nº e foto) fica num quadro recolhível com resumo no título. Com foto ou PDF de papel anexado, a **emissão pelo app some da ficha** (botão, IA e "Auto hipótese A"), para não duplicar o ato; removendo as fotos, volta.
- Corrigido: remover um anexo de papel enquanto outro ainda era lido pela IA/OCR podia gravar a leitura no anexo errado.

### O PDF emitido abre na tela

- **O documento emitido abre na tela, em vez de baixar.** Visualizador do próprio app (PDF.js, desenhado na página — funciona igual no iPhone, onde o navegador não mostra PDF dentro da página, no Android e no computador), com **+/−** para ampliar, **Salvar / compartilhar** (folha de compartilhamento do celular: salvar em Arquivos, WhatsApp, e-mail, imprimir; sem ela, baixa) e **Baixar PDF**. Fecha com ✕ ou Esc e devolve o foco ao botão de origem.
- **Novo botão "Ver PDF" no passo 2:** reabre o PDF a qualquer momento (o emitido ou, depois de conferida, a versão assinada). Documento aberto pelo Pós-Campo busca o PDF no servidor (versão assinada registrada, se houver).
- O **comprovante de ciência** do fiscal também abre na tela (o validador público continua baixando).
- **Corrigido (existia desde a 2.0): o PDF.js nunca carregava em produção.** O caminho `vendor/pdfjs/…` não é aceito pelo `import()` do navegador; agora vira endereço absoluto. Isso também conserta a leitura do texto de **leis enviadas em PDF** e de documentos em PDF.
- A biblioteca de visualização é guardada no aparelho quando a janela de emissão abre com internet, para funcionar depois sem sinal. Sem ela (1º uso offline) ou com PDF ilegível, o visualizador avisa e mantém Salvar / Baixar / Abrir no navegador.
- Testes: a emissão não baixa mais sozinha (verificado em todas as emissões dos testes de tela); "Ver PDF" busca do servidor e **desenha** um PDF real de 2 páginas, com ampliar e Esc; comprovante na tela. Os testes passam a usar a cópia do PDF.js que vai para produção (`app/vendor/pdfjs`).

## 2.11.1 — 2026-11-30 · Envio do PDF assinado sempre responde

- **Corrigido: "Enviar PDF assinado" parecia não fazer nada.** Os avisos (toasts) ficavam atrás das janelas abertas; agora ficam por cima de tudo, e todo resultado do envio também aparece no quadro do Passo 2.
- **Leitura do PDF no aparelho antes de enviar:** arquivo que não é PDF, o PDF emitido ainda sem assinatura e PDF sem assinatura digital são barrados na hora, com a explicação. Quem confere a assinatura de verdade continua sendo o servidor.
- **Celulares:** o PDF escolhido no iPhone/Android é aceito mesmo quando o aparelho não informa o tipo (ou informa "octet-stream"); vale o conteúdo do arquivo.
- **Ambiente de testes:** o PDF assinado é conferido de forma **simulada no aparelho** (assinante, se a assinatura cobre o arquivo e se é o documento emitido) — nada é enviado ao servidor, como manda a regra do ambiente de testes.
- Cada envio grava o PDF assinado num caminho novo (gravação única): um envio interrompido nunca é conferido no lugar do arquivo novo. Se o documento já estiver assinado, o app avisa e não envia.
- Os avisos ficam por cima das janelas mas **não engolem o toque** no botão que estiver embaixo deles.
- **Segurança (função `verificar-assinatura`, republicar):** só confere um arquivo com o nome **exato** do PDF assinado daquele documento (`<município>/<pasta>/<número>_<id>_assinado_govbr[_<sufixo>].pdf`, com número e id do registro carregado, sem trecho livre). Antes, qualquer caminho do município servia — inclusive o **PDF original emitido**, que a recusa apagava do armazenamento. O arquivo de uma tentativa não aceita é apagado em **qualquer** saída (antes ficava em erros como "já assinado" ou documento cancelado), mas só depois de reler o banco: um caminho usado por algum documento (original ou versão assinada registrada, inclusive por pedido simultâneo ou registro cuja resposta se perdeu) nunca é apagado.
- Um envio de PDF assinado por vez (o botão fica bloqueado enquanto o servidor confere).
- **Corrigido: emissão recusada à noite ("data do fato no futuro").** A data do fato vinha preenchida com a data UTC, que das 21h à meia-noite no Brasil já é o dia seguinte. O "hoje" do app agora segue o fuso do município — o mesmo que o servidor usa —, a data do fato é renovada a cada novo documento (o app fica aberto por dias) e não aceita data futura, e a data e a hora de um mesmo registro (ficha, despacho, lavratura no PDF) vêm do mesmo fuso.
- Testes: 5 verificações novas em `tests/e2e/run_e2e.py` (aviso por cima sem engolir o toque, barreiras locais, recusa e aceitação pelo servidor, "já assinado", simulação no ambiente de testes com selo coerente, data do fato às 23h30), `tests/assinatura/caminho_assinado_test.ts` (inclui o id que é o fim do id de outro documento) e 5 verificações de integração (original protegido, documento errado, tentativa apagada, pedido repetido não apaga o registrado, id-cauda não alcança o arquivo de outro documento). Duas revisões adversariais independentes; todos os achados confirmados corrigidos. Testes do banco e de tela que usavam a data UTC passaram a usar a data do município.

## 2.11.0 — 2026-11-30 · Nível mínimo de ciência do recebedor; menu do usuário; troca de senha com código por e-mail

- **Publicação conferida na nuvem** (24 verificações reais, 0 divergências) e corrigido o bucket de documentos, que recusava as fotos das provas (agora JPEG, PNG, WebP e PDF na pasta de ciência).
- **Revisão adversarial antes da publicação** (jurídica, segurança/LGPD e correção; 27 falhas confirmadas e corrigidas, cada uma com teste): edital por "endereço incerto" só com AR devolvido por endereço e diligências que **não** localizaram o sujeito (e nova tentativa obrigatória se alguma localizar); publicação do edital reconfere os pressupostos e exige autorização posterior a qualquer fato novo, com despacho assinado ou protocolo SEI; representante de PJ só com QSA de **administrador** ou ato constitutivo (cartão CNPJ não prova poderes) e, a distância, com prova do QSA gravada pelo servidor para o CPF do certificado; AR "titular" só com o nome do destinatário e um único resultado por postagem; ato sem CPF/CNPJ exige informar PF ou PJ, e titular sem CPF precisa de nome completo idêntico (sem confirmação simples a distância); arquivos de prova ligados ao próprio documento e a quem enviou; Termo de Ciência assinado ligado ao termo gerado para o link; prazo de defesa do Auto congelado e gravado; feriados nacionais automáticos e prorrogação para dia útil obrigatória; ciência só em ato assinado e não cancelado; renovação bloqueada enquanto houver Auto da hipótese A; validador sem "ciência eletrônica" por clique (agora "link acessado — não é ciência").
- **Ciência só pelos meios do Código de Posturas:** pessoal, AR, edital no Diário Oficial (só a chefia) e meio eletrônico **com confirmação** identificada. Comparecimento espontâneo também vale; domicílio eletrônico só com lei.
  - **O envio por e-mail ou WhatsApp nunca é ciência**, nem a abertura do link ou o aviso de entrega do provedor. A **ciência tácita** e o "WhatsApp enviado = ciência" foram **extintos** (as chaves de configuração são recusadas).
- **Nível mínimo do recebedor** (Lei 14.063/2020): **S1** (confirmação no celular do recebedor com o CPF), **N2** (via impressa assinada à mão — M2 — ou Termo de Ciência assinado com gov.br — A2) e **Q3** (ICP-Brasil).
  - Piso legal: S1 só no **Termo de Orientação** e na **Notificação meramente informativa** (nova marca na emissão, com aviso no PDF); N2 na Notificação, na Intimação e no Auto. O município sobe, nunca desce.
  - A regra fica **congelada no ato** (versão) e sai no PDF: **Formas de ciência** e bloco **Recibo de entrega e ciência**. Natureza do sujeito pelo CNPJ: sem CNPJ, vale a regra de pessoa física.
  - **Decreto do nível mínimo:** sem ele, em produção, não há S1 nem gov.br do recebedor e, depois de **30 dias de transição**, o gov.br e o SEI do fiscal são recusados (só ICP-Brasil). Ao fim da transição, sem a lei e o artigo do Código de Posturas cadastrados, a entrega é bloqueada. Minuta: `docs/MODELO-DECRETO-NIVEL-MINIMO.md`.
- **Quem pode receber (PF/PJ):** pessoa física só pelo titular, representante legal ou procurador (colaborador não); pessoa jurídica pelo representante legal (**conferência do QSA** por dados abertos, nova função `conferir-qsa`, ou cartão CNPJ/ato constitutivo), procurador (sem firma reconhecida; poderes específicos no Auto), gerente ou encarregado e colaborador (no Auto, só com o gerente ausente). Nome completo, CPF, documento conferido e maioridade; estrangeiro sem CPF só na via assinada.
- **Novo passo "Entregar":** régua com o mínimo do ato; **Pessoalmente** (confirmação no celular do recebedor, Termo de Ciência gov.br/ICP ou via assinada com checklist de 7 itens, foto, data do recibo e arquivo da via física), **Recusou-se a receber** (não é ciência; AR por padrão), **Ninguém atendeu** (foto da fachada), **E-mail** e **WhatsApp** (origem do canal obrigatória; e-mail da prefeitura ou de servidor recusado; canal compartilhado e WhatsApp exigem sempre gov.br/ICP; 5 dias úteis para confirmar, depois "eletrônico sem confirmação").
- **Página de confirmação do recebedor** reescrita: veja o documento → quem é você → declaração (S1) ou Termo de Ciência assinado (N2/Q3) → comprovante. Recusa no aparelho ou na sessão do fiscal, vínculo do navegador, 5 CPFs errados bloqueiam o link, aviso de privacidade.
- **Pós-Campo:** AR com Mão Própria no Auto de pessoa física, data mais tardia entre AR e rastreamento ("sem data não se presume"), devolução com imagem, diligências de endereço, **edital só pela chefia** com pressupostos e publicação + 15 dias, comparecimento, decisão da chefia (AR "falecido"), **ciência a renovar** e via física a arquivar. Painel da chefia **Ciências a renovar**.
- **Prazo começa no 1º dia útil seguinte à ciência** (configurável), também na defesa do Auto.
- **Comprovante de Ciência e Entrega** (`<nº>/CC`), gerado no servidor uma única vez com SHA-256; o **validador** mostra nível × mínimo, iniciais e qualidade do recebedor, início e vencimento do prazo e o comprovante.
- **Transição:** ciências da v2.10 por meio não vigente (tácita, WhatsApp-envio, `LEGADO_*`, clique ou CPF simples em Intimação, Auto e Notificação) passam a **ciência a renovar** — nada é apagado; o Auto não fica definitivo e não serve à hipótese A até a nova entrega. Links pendentes da v2.10 expiram. Agendamento: `supabase/nuvem/agendar-eletronico-sem-confirmacao.sql` substitui `agendar-ciencia-tacita.sql`.
- **LGPD:** CPF, telefone e e-mail do recebedor só **cifrados** (`dfp_entrega_pii`), HMAC com segredo gerado no próprio banco (`app.segredos`), leitura direta da trilha revogada, leitura do dado completo só pela chefia com motivo (`PII_LIDA`), IP truncado e localização arredondada no comprovante, retenção de 8 anos com anonimização mensal e **âncora diária** dos registros.
- **Preferências → Ciência:** fundamento legal (lei e artigo do Código de Posturas, decreto do nível mínimo, lei de processo local, lei do domicílio eletrônico, edital após recusa), grade de nível mínimo, colaborador no Auto, Mão Própria, poderes do procurador, edital, prazos do eletrônico e retenção; faixa vermelha enquanto faltar o fundamento.
- **Menu do usuário** (círculo com as iniciais, no topo): **Aparência** (texto A / A+ / A++, alto contraste para sol forte, reduzir animações), **Alterar senha** e **Encerrar sessão**; itens com pelo menos 44 px.
- **Alterar senha com confirmação por código enviado ao e-mail institucional** (ou com a senha atual): o código só vai para a conta da sessão (e-mail mascarado, reenvio após 60 s), a senha só muda depois que o servidor confere o código, opção de encerrar as outras sessões e auditoria `SENHA_ALTERADA` com o meio usado.
- Documentação: `docs/PARAMETROS-JURIDICOS.md` (reescrito), `docs/MODELO-DECRETO-NIVEL-MINIMO.md` (novo), `docs/IMPLANTACAO.md` (v2.11), `docs/CHECKLIST-JURIDICO-LGPD.md` (seção D), manuais e FAQ 2.11.0.
- Testes: `13_testes_nivel_ciencia.sql` (28 verificações) e `tests/e2e/run_menu_usuario.py`.

## 2.10.0 — 2026-12-08 · Entrega e ciência depois da emissão; assinatura juridicamente válida; intimação rígida

- **A ciência não é mais marcada na emissão.** O fluxo é **1. Emitir → 2. Assinar → 3. Entregar**, e a ciência é registrada na entrega:
  - **pessoal:** recebedor identificado com **nome, CPF e responsável legal ou colaborador** (com função); ele confirma no próprio celular pelo QR Code com o CPF, assina com **gov.br/ICP-Brasil** (o CPF do certificado precisa conferir) ou assina a via impressa (foto + SHA-256);
  - **recusa:** **não é ciência** — obriga escolher **AR** ou **edital no Diário Oficial**;
  - **e-mail/WhatsApp** informados pelo contribuinte, com link de confirmação; ciência tácita só com o canal autorizado (padrão 15 dias);
  - **AR** (postagem, recebimento com imagem, devolução) e **edital** (só após recusa, AR frustrado ou endereço incerto declarado pela chefia), em **Pós-Campo → Entregas pendentes**, agora em todos os planos.
- **Assinatura desenhada na tela abolida** (emissão e ficha), por não ter validade jurídica. O fiscal assina com **gov.br**, **ICP-Brasil** ou **SEI**; sem assinatura válida, o documento não é entregue.
  - SEI preparado: conector do tipo SEI, evento `documento.assinatura_sei_solicitada` e Edge Function `sei-retorno` (HMAC).
  - No município de demonstração há uma assinatura simulada.
- **Intimação com requisitos rígidos**, conferidos no servidor:
  - intimado identificado por CPF/CNPJ ou inscrição; fato com circunstâncias; exigência determinada;
  - artigo infringido e **artigo da penalidade**;
  - **prazo contado da ciência**, nunca da emissão: o vencimento e a revistoria só nascem com a ciência;
  - defesa com prazo contado da ciência (CF, art. 5º, LV).
  - O **auto pela hipótese A** só vale para intimação **com ciência** e vencida.
- **PDF revisado:** prazo por extenso a partir da ciência, consequência com dispositivo, seção de defesa, forma de registro da ciência e aviso de assinatura eletrônica (Lei 14.063/2020). Saíram as caixas de ciência pré-marcadas e a linha de assinatura manual.
- **Preferências do município:** nível mínimo de assinatura do recebedor, dias do edital e da ciência tácita, prazo mínimo da intimação e WhatsApp como ciência (só com lei municipal). O fluxo de assinatura passa a ser gov.br/ICP ou SEI.
- **Validador público:** mostra a ciência (data, meio e vencimento) e avisa quando o documento ainda não tem assinatura válida.
- **Talão:** faixas inutilizadas pela chefia (aparelho trocado ou perdido) deixam de contar no limite de 6 reservas a cada 24 h.
- Documentação: `docs/PARAMETROS-JURIDICOS.md`. Conferência real: `tests/nuvem/checklist_entrega.py`.
- Testes: `12_testes_entrega.sql` (21 verificações), `tests/assinatura/cpf_certificado_test.ts` e e2e atualizados.

## 2.9.1 — 2026-12-07 · Fase 7: checklist ponta a ponta

- **Barra de fiscalização** abaixo do menu, com rótulos curtos (Posturas, Obras, Meio Ambiente…) e nome completo no título.
- Retirados os últimos restos de texto do antigo "Modo Teste" (comentários e FAQ).
- **Roteiros de conferência na nuvem** (`tests/nuvem/`): planos x banco/Edge Functions/tela, legislação por fiscalização com fila de revisão, sandbox sem gravação e telas 390x844/1440x900.
- Relatório: `docs/RELATORIO-FASE7.md`.

## 2.9.0 — 2026-12-06 · Fase 6: férias com CI de dupla assinatura

- **Pedido pelo servidor** em calendário visual (bloqueios, lotação da equipe e as próprias férias) → **CI numerada** com assinatura eletrônica do solicitante (SHA-256), pendente de confirmação.
- **Roteamento por cargo:** fiscal → coordenador; coordenador → diretor (obrigatório); diretor → administração. Indeferimento só com justificativa, com aviso ao servidor.
- **Dupla assinatura + PDF + e-mail:** a confirmação registra a 2ª assinatura e o código verificador; a Edge Function **`ferias`** gera o PDF oficial no servidor (pdf-lib), guarda no armazenamento e envia por e-mail ao servidor, com registro do disparo.
- **Bloqueio de datas** por alta demanda e **trava de lotação** (máximo absoluto ou % da equipe), com quebra formal justificada.
- **Notificações** no app (sino, `dfp_notificacoes` com deduplicação) e **avisos D-1** do início e do término para o servidor e a chefia (agendamento diário + simulação sem envio).
- **Destaques** em Demandas por Fiscal (Férias a Iniciar, Em Férias, Férias a Terminar; intensificados na véspera) e alerta ao distribuir para quem está de férias.
- Testes: `11_testes_fase6.sql`, `tests/e2e/run_fase6.py` (8), `tests/ferias/ci_pdf_test.ts` (3).

## 2.8.0 — 2026-12-05 · Fase 5: módulos estratégicos

Cada módulo respeita a sua `feature_key` (RLS restritiva por módulo + função que confere o plano no servidor):
- **Dossiê do Alvo & Reincidência** (`dossie_reincidencia`): `dfp_alvos` por município (CNPJ/CPF, inscrição, endereço normalizado), linha do tempo única entre fiscalizações, alerta de reincidência e de intimação vencida com **Auto pela Hipótese A em 1 toque**.
- **Ciência, Prazos & Revistoria** (`ciencia_revistoria`): ciência presencial, recusa com testemunha, leitura digital, domicílio eletrônico, AR e Diário Oficial (gravação única com SHA-256); prazo da intimação recontado da ciência; extrato para edital.
- **Portal de Autorregularização** (`portal_autorregularizacao`): QR "Regularize pelo celular" no PDF (token guardado só como SHA-256), página pública sem login, envio de comprovantes/fotos e pedido de prorrogação; **fila de vistoria remota** com deferimento.
- **Cadeia de Custódia** (`apreensao_deposito`): apreensão numerada com inventário, depósito, prazo de guarda, lacres numerados e termos de devolução/doação/descarte com hash encadeado.
- **Contencioso** (`contencioso`): defesa e recurso com suspensão da exigibilidade, decisão fundamentada, prescrição intercorrente e lançamento da multa definitiva no tributário (webhook `multa.definitiva`).
- **Roteirização & Campanhas** (`roteirizacao_campanhas`): "Perto de mim", rota do dia otimizada (Google Maps/Waze) e campanhas preventivas em lote.
- **Multi-Fiscalizações** (`multi_fiscalizacoes`): seletor de contexto no topo; Tributos como "Em breve / A desenvolver".
- Testes: `10_testes_fase5.sql` (RLS por módulo), `tests/e2e/run_fase5.py` (11), portal no `run_fase3.py`.

## 2.7.0 — 2026-12-04 · Fase 4: Demandas por Fiscal e Painel do Gestor

- **Demandas por Fiscal** abre em Pendentes por fiscal, com chips (Pendentes, Resolvidas, Todas, Revistorias vencidas, Em validação) e filtros (fiscalização, período, bairro, origem, prioridade) calculados no servidor (`dfp_painel_fiscais`).
- **Resumo por fiscal:** 1ª vistoria x revistoria, semáforo de aging (0–5 / 6–15 / > 15 dias ou prazo crítico MP/Ouvidoria/Defensoria), **carga ponderada** por complexidade com alerta de sobrecarga e **status operacional** (Em Campo, Atendimento, Indisponível; férias só com o módulo `escalas_ferias`).
- **Rebalanceamento em lote** (`dfp_rebalancear_demandas`) para outro fiscal ou para a fila geral, com motivo auditado; o coordenador só transfere dentro da coordenação.
- **Indicadores no topo** (`dfp_painel_indicadores`): lead time fatiado (triagem → campo → validação), taxa de devolução, desfechos e radar de endereços crônicos; alerta de reincidência na demanda (CNPJ, endereço ou raio de 30 m em 12 meses).
- Triagem na nova demanda (complexidade, prazo crítico, fiscalização) e resultado sem documento na ficha (regularizado/improcedente).
- Desempenho: 20 mil demandas → painel em ~0,2 s (índices por situação, CNPJ, endereço normalizado e coordenadas; radar só nas 500 mais urgentes).
- Testes: `09_testes_fase4.sql` (15), `tests/e2e/run_fase4.py` (computador e celular, 8).

## 2.6.0 — 2026-12-03 · Fase 3: documentos com regras jurídicas nativas e campo mais simples

- **Termo de Orientação** e **Notificação** (informativa: sem obrigação, sem prazo, sem revistoria) com numeração própria (TO/NOT) e PDF que declara a natureza do ato.
- **Intimação:** prazo pelo **motor de prazos do município** (corridos/úteis, feriados, prorrogação para dia útil — `tenants.settings.prazos`), advertência de sanção e **revistoria agendada** (`dfp_revistorias`).
- **Auto de Infração só nas hipóteses A/B**, validadas no servidor: A vincula em 1 toque a intimação vencida do mesmo contribuinte (revistoria fica *descumprida*); B exige o dispositivo que dispensa a intimação prévia (recusa dispositivo que a admite). Campos de gravação única.
- **IA de enquadramento** conhece a natureza de cada documento e devolve hipótese e dispositivo da autuação direta.
- **Campo:** herança total da ficha para o documento (inclui quem recebeu), dados secundários recolhidos, botão único **Assinar e Emitir**, recusa/contingência discreta; **despacho em 1 toque** pelo modelo do município + complemento técnico.
- **Produtividade automática** (`dfp_produtividade`) com pesos do município; lançamento manual só de atividade externa, validada pela chefia.
- **Preferências de campo** do município (prazos, feriados, fluxo de assinatura, modelo do despacho, pesos) em Administração → Município.
- Core sem RH: nada de férias/CI no núcleo (fica para o módulo `escalas_ferias`).
- Testes: `08_testes_fase3.sql`, `tests/e2e/run_fase3.py` (celular 390×844, 8 verificações), e2e 41.

## 2.5.0 — 2026-12-02 · Fase 2: fim do Modo Teste e usuário de testes (sandbox) com dupla blindagem

- **Modo Teste removido** (botão, banner, seletor de fiscal simulado, cópias de teste e "Limpar Testes").
- **Usuário de testes** por município (`supabase/nuvem/usuario-sandbox.sql`): login curto **mplaranja** (o app completa o domínio), papel fiscal, `is_sandbox = true`; senha só no servidor (hash).
- **Trava no banco:** gatilho em todas as tabelas do esquema public recusa INSERT/UPDATE/DELETE do sandbox; políticas restritivas escondem fichas, documentos, comunicações, auditoria, servidores e arquivos; `app.exigir_servidor` recusa as funções operacionais (o login/perfil continua). Edge Functions recusam o sandbox.
- **Ambiente de testes no aparelho:** faixa *AMBIENTE DE TESTES — <município>* com **Resetar Simulação**; demandas fictícias (revistoria vencida e reincidência); fichas, intimações e autos com numeração **TESTE** e selo *SIMULAÇÃO — SEM VALOR LEGAL*; nada vai para a fila de sincronização nem para a trilha oficial.
- **Senha provisória:** contas criadas com `trocar_senha` exigem senha nova no 1º acesso (sem "Agora não").
- Testes: `07_testes_sandbox.sql` (fotografia do banco antes/depois = zero alterações), e2e +6 (40); correção de um teste que falhava entre 0h e 4h UTC (data do município).

## 2.4.0 — 2026-12-01 · SaaS Fase 1: planos, módulos, multi-fiscalizações e Central de Legislação

### Comercial (multi-município)
- Camada comercial `tenants` (uuid) ligada 1:1 a `dfp_tenants`; planos **Essencial**, **Gestão**, **Enterprise** e **Personalizado (Sem Cobrança)**; 12 módulos (10 de plano + 2 add-ons; **14 a partir da 2.14.0**, com Integração e-Cidade e Integração SEI no Enterprise); personalização por município com justificativa, validade e autor.
- Precedência *fail-closed* (situação → personalização vigente → plano → desligado) aplicada no banco (RPCs de campo, políticas RLS restritivas por módulo) e nas Edge Functions; o app só mostra o que o município contratou.
- Município suspenso, cancelado ou com avaliação vencida não opera (aviso claro no login).
- **Niterói** no Personalizado (Sem Cobrança) com todos os módulos, definido no arquivo do município (não no código).
- Trilha comercial imutável (`feature_audit_log`, hash encadeado).

### Painel da Plataforma (novo assunto na Administração, só para `platform_admins`)
- Cartões de municípios com plano, situação, selo **SEM COBRANÇA**, usuários × limite e itens de lei a aprovar; contrato (plano, situação, avaliação, IBGE); matriz de módulos com origem *Plano/Personalizado*; fiscalizações; trilha.

### Multi-fiscalizações
- Posturas (padrão), Obras, Meio Ambiente, Vigilância Sanitária e Tributos (*a desenvolver*); mais de uma ativa exige o módulo Multi-Fiscalizações.

### Central de Legislação
- Área permanente de leis gerais + uma área por fiscalização (aberta sozinha); envio de PDF (texto lido no aparelho, arquivo guardado em `dfp-leis/<município>/`) e **busca automática por IA** nas fontes oficiais (`leis-ia`, sem duplicadas, só URLs realmente consultadas); classificação de cada artigo (fiscalização, intimação prévia, prazo, penalidade); **fila de aprovação com um toque**; leis aprovadas entram na consulta da equipe (também offline).
- `scripts/importar-base-juridica.py` / `montar-sql.sh leis <id>`: leva o pacote do município para as tabelas normativas.

### Zero dado municipal no código
- Base jurídica de Niterói movida para `app/municipios/niteroi-rj/`; canais de denúncia e exemplo do nº do processo vêm do cadastro (`tenants.settings`); exemplos e comentários neutros; categoria "Som / FIPO" removida.

### Testes
- Banco: nova bateria `06_testes_saas_fase1.sql` (42 verificações) + importação das leis; e2e: 7 verificações novas (Central, fila, Plataforma, módulos, fiscalizações, aba por plano); `deno test tests/leis/`.

## 2.3.0 — 2026-11-30 · Assinaturas conferidas, e-mail com aviso de entrega, ficha mais direta

### Assinatura digital
- **Verificação no servidor** (`verificar-assinatura`, PAdES/CMS): integridade, cobertura do arquivo, vínculo byte a byte com o PDF emitido, validade do certificado na data, cadeia até raiz confiável (ICP-Brasil / gov.br, `scripts/instalar-raizes.sh`) e assinante = fiscal. PDF que não confere é recusado e apagado.
- O hash do PDF assinado passa a ser calculado **no servidor** (antes vinha do aparelho) e o antigo `dfp_anexar_pdf_assinado` deixou de ser acessível pelo app.
- Registro de cada verificação (`dfp_verificacoes_assinatura`, só acrescenta) + auditoria; validador público mostra "Assinatura digital VÁLIDA", assinante e data; conferência do arquivo recebido distingue original e versão assinada.

### E-mail oficial
- **Aviso de entrega** assinado pelo provedor (`email-eventos`, Svix/Resend): aceito, entregue, atrasado, devolvido, reclamação, falha — em `dfp_comunicacoes_eventos` (só acrescenta, com hash, sem duplicar).
- **Confirmação de recebimento** pelo contribuinte (`confirmar-recebimento` + página `?confirmar=`): token de uso único, só registra com o toque no botão; data, hora, IP e navegador gravados; aparece no validador.
- Endurecimento: destinatário único validado, sem injeção de cabeçalho, anexo conferido com o hash, SHA-256 no corpo, aviso anti-golpe, `reply_to`, pedido de confirmação de leitura, idempotência, limites por documento/destinatário.
- **Situação do envio** na tela de emissão e na Administração → Segurança.

### Ficha
- Nova ordem: Origem → Local → Licenças → Irregularidades → **Fotos** → **Medidas (com Emitir Intimação/Auto)** → Despacho → **Finalizar** (assinatura + PDF).
- Removidos: botão "Enviar por WhatsApp" duplicado (vira "compartilhar" depois de gerar), botão flutuante "Despacho PDF", segundo botão de legendas, campo manual de situação; nome do fiscal só leitura no topo; "quem acompanhou" junto dos contatos; ditado por IA só aparece se habilitado (`iaAudio`).
- O número emitido volta sozinho para a ficha (e o prazo de retorno da intimação).

### Leis
- Sugestões de pesquisa **por município** (`dfp_tenants.sugestoes_legislacao`, editáveis em Administração → Leis). Normas de Niterói saíram do código e foram para `municipios/niteroi-rj.sql`.

### Suporte
- **Manual completo** (`docs/MANUAL-COMPLETO.md`, 14 capítulos, por perfil e por tela, com solução de problemas e glossário).
- **Chatbot de suporte por município**: base gerada por `scripts/gerar-base-chatbot.py` (manual + legislação do município); botão **Falar com o suporte** na Ajuda e na tela de login, com o endereço do chat cadastrado por município.

### Correção
- O app chamava as funções de IA/e-mail com a chave pública no lugar da sessão do usuário (recusado pelo servidor). Corrigido.

### Testes
- Banco: +15 verificações (05). Assinaturas: 9 cenários com PDFs assinados de teste (CA fictícia). E-mail: 4 grupos (assinatura de aviso com vetor independente, endereço, anti-injeção, token). E2E: 26 verificações.

## 2.2.0 — 2026-11-29 · IA Claude, intimação completa, um toque, leis monitoradas

### IA
- Novo provedor **Claude (Anthropic)**: `DFP_IA_PROVEDOR=anthropic` + `ANTHROPIC_API_KEY` (segredo das Edge Functions). Lê fotos e PDFs, saída em JSON Schema validado, recusa tratada com mensagem clara. Gemini e simulado continuam disponíveis; sem `DFP_IA_PROVEDOR`, usa o que tiver chave.
- Ditado por áudio: com o Claude, usa o Gemini se houver `GEMINI_API_KEY`; senão orienta a usar o ditado do teclado.

### Intimação e auto
- Intimação em 5 blocos: **fato constatado**, **exigência** (com **data de vencimento** calculada), **fundamento legal**, **onde e como cumprir** (endereço, horário, protocolo digital), **consequências e defesa**.
- **Ciência obrigatória** por botão (assinou / recusou / preposto / eletrônica) com nome de quem recebeu; recusa certificada no PDF.
- Prazos de defesa, pagamento e recurso **por município** (Administração → Município). Quebra de página automática para textos longos.
- Prazos prontos 5/10/15/30 com um toque.

### Uso
- **LGPD sempre ativo** (sem botão de desligar): dados pessoais borrados; toque mostra por 8 s e registra na auditoria.
- **Fim do botão "Sincronizar Nuvem"**: sincronização automática em segundo plano (abrir, voltar ao app, reconectar e a cada 2 min), sem atrapalhar quem está digitando.
- **Administração em 5 assuntos** (Equipe, Município, Leis, Segurança, Integrações), um por vez.
- **Ajuda = FAQ única** (`app/data/faq.json`, 41 perguntas) por perfil e com busca; substitui o "Guia Rápido". O mesmo arquivo gera o **manual** (`docs/MANUAL-DO-APP.md`, `scripts/gerar-manual.py`) e fica disponível offline.

### Legislação
- **Monitoramento das fontes oficiais** (`dfp_leis_monitoradas` + Edge `monitorar-leis`, diária): avisa "Mudou — revisar" quando a página oficial muda. Nunca altera a base sozinho. Só https público, sem IP/host interno, limites de tempo e tamanho.

### Testes
- Banco: +6 verificações (monitoramento: isolamento, papéis, estado só do servidor). E2E: 22 verificações (intimação nova, ciência, menu admin, LGPD, FAQ). Service Worker: FAQ no cache offline.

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
