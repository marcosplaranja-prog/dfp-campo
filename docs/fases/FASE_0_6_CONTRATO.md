# Fase 0.6 — Contrato do banco para o app (assinatura do relatório + trava da ficha assinada)

> Versão **2.14.2**. Migração `supabase/migrations/20261216000100_assinatura_relatorio.sql`; testes `supabase/tests/22_testes_assinatura_relatorio.sql`.
> Plano aprovado pelo cliente: `docs/fases/FASE_0_6.md` (as "Decisões" de lá valem e não mudam aqui).
> Este documento é o que o app precisa saber para chamar o banco. A parte do app (tela, PDF, fila) é de outra equipe.
> Todos os exemplos usam dados fictícios.
> **Revisão de segurança 1 incorporada** (correções A1, A2, M1, M2, M4, B1–B7, I1): o que mudou para o app está resumido no
> §14 ("Mudanças da revisão de segurança 1").

## 1. Natureza

- É uma **assinatura eletrônica interna** do DFP. Prova, dentro do sistema, quem assinou, quando e que o conteúdo não mudou depois.
- **Não** é ICP-Brasil nem gov.br e **não** tem validade pública. A assinatura oficial é a do SEI, e o bloco do PDF diz isso.
- **Só online.** A senha é conferida no servidor. O app nunca guarda a senha de assinatura nem a senha de login, nem para "assinar depois".

## 2. Convenções

- Todas as funções são RPCs do PostgREST: `sb.rpc('nome', { p: {...} })`, ou com o argumento nomeado indicado. Exigem usuário logado (papel `authenticated`). `anon` e o papel de serviço não executam.
- O usuário de testes (sandbox) é recusado em todas, com 42501 e a mensagem "ambiente de testes (sandbox)". O município precisa do módulo `campo_core`.
- **Dois tipos de "não"**:
  - **Recusa com contagem** (senha errada, bloqueio, aguardar): HTTP 200 com `{status:'recusado', codigo, mensagem, ...}`. Não é exceção, porque a contagem de erros precisa ser gravada.
  - **Erro de regra**: exceção do Postgres. O PostgREST devolve `{code, message, details, hint}`.
    - `hint` é o **código estável** (`DFP_...`). A tela decide por ele.
    - `message` começa com `DFP: ` e pode ser mostrada ao usuário, sem o prefixo.
    - `code` `42501` vira HTTP 403; `code` `22023` vira HTTP 400.
- Datas vêm em ISO 8601 com fuso. Onde há `..._local`, o texto já está no fuso do município (`DD/MM/AAAA HH:MI`).
- **Nada** devolve o resumo da senha. Nenhuma tabela da senha é legível pela API.

## 3. Senha de assinatura (6 dígitos, separada da senha de login)

### 3.1 `dfp_assinatura_definir_senha(p jsonb)`: criar ou trocar a minha senha

A mesma RPC **cria** (o servidor não tem senha, ou ela foi zerada) e **troca** (já tem senha). O servidor decide qual é o caso; o app
sabe antes por `dfp_assinatura_minha_senha().criada`.

```json
CRIAR:  p = { "senha_login": "<senha de login>", "nova_senha": "482915", "confirmacao": "482915",
              "contexto": { "dispositivo_id": "...", "user_agent": "..." } }
TROCAR: p = { "senha_atual": "482915", "nova_senha": "736481", "confirmacao": "736481", "contexto": { ... } }
```

- `confirmacao` e `contexto` são opcionais. Do `contexto`, só `dispositivo_id` e `user_agent` vão para a trilha.
- **CRIAR** exige a **senha de login**, conferida no servidor (ver §11). A senha criada nasce **aguardando liberação**: não assina
  até que **outra pessoa** que pode desbloqueá-la (chefia imediata, direção ou administração — §3.7) a **libere**. A criação avisa
  o próprio servidor e quem pode liberar, na caixa de avisos (`dfp_notificacoes`, tipos `ASSINATURA_SENHA_CRIADA` e
  `ASSINATURA_SENHA_LIBERAR`).
- **TROCAR** exige a **senha de assinatura ATUAL** (`senha_atual`, 6 dígitos). A senha de login **não** basta (quem tem a sessão
  pode trocar a de login no Auth). O erro conta como um erro da senha de assinatura: mesmos limites (5 seguidos bloqueiam, por
  minuto, 24 h — §3.6). Trocar mantém a liberação como está. **Esqueceu a senha atual?** A administração zera (§3.4) e o
  servidor cria outra (com a senha de login), que volta a aguardar liberação.
- **Ok:** `{status:'ok', acao:'criada'|'trocada', bloqueada:boolean, aguardando_liberacao:boolean}`.
  - Senha bloqueada não é trocada (recusa `SENHA_BLOQUEADA`): o desbloqueio é com a chefia.
- **Recusas** (HTTP 200):
  - Ao criar: `SENHA_LOGIN_INCORRETA` (com `tentativas_restantes`); `SENHA_LOGIN_INDISPONIVEL` (a conta não tem senha de login em
    bcrypt, por exemplo conta só com código por e-mail — peça para definir ou redefinir a senha de login); `AGUARDE` com
    `aguarde_segundos: 900` (5 erros da senha de login em 15 minutos).
  - Ao trocar: `SENHA_INCORRETA` (com `tentativas_restantes`), `SENHA_BLOQUEADA`, `AGUARDE` (60 ou 3600).
- **Erros:**
  - `DFP_SENHA_FRACA`: fora de 6 dígitos, ou senha trivial. Triviais são: repetição (111111), sequência com volta (123456, 654321, 890123), pares ou trios repetidos (121212, 123123), 112233, 111222, palíndromo (135531), padrões de teclado comuns e trecho da própria matrícula.
  - `DFP_SENHA_CONFIRMACAO`.
  - `DFP_SENHA_ATUAL`: trocar sem `senha_atual` de 6 dígitos (por exemplo, o app antigo mandando só `senha_login`). Não conta erro.
  - `DFP_ENTRADA_INVALIDA`.
- O administrador **não** define a senha de ninguém. A RPC só mexe na senha de quem chama, e qualquer `servidor_id` enviado é ignorado.

### 3.2 `dfp_assinatura_minha_senha()`: situação da minha senha

```json
{ "criada": true, "bloqueada": false, "bloqueada_em": null, "erros_seguidos": 0, "tentativas_restantes": 5,
  "criada_em": "...", "trocada_em": null, "zerada_em": null, "ultimo_uso_em": "...",
  "aguardando_liberacao": false, "liberada_em": "...", "liberada_por_nome": "COORD TESTE",
  "liberadores": null,      // só enquanto aguarda liberação: [{ "id", "nome", "papel" }] — a quem pedir
  "declaracao": "Confirmo que sou FISCAL A, matrícula 1.000.000-3, e assino este relatório.", "matricula_cadastrada": true }
```

`declaracao` é o texto **exato** da marca de confirmação. Mostre-o como veio. Com `aguardando_liberacao: true`, mostre "Sua senha
aguarda a liberação da chefia" e a lista `liberadores`; o botão "Assinar" leva a essa mensagem.

### 3.3 `dfp_assinatura_desbloquear_senha(p jsonb)`: desbloquear a senha de outro

- **Entrada:** `p = { servidor_id, motivo }`. O motivo tem no mínimo 10 caracteres.
- **Quem pode:**
  - a chefia imediata (coordenador da mesma coordenação do fiscal);
  - a direção;
  - a administração, do mesmo município.
- **Ninguém** desbloqueia a própria senha.
- **Ok:** `{status:'ok', desbloqueada:true}`, ou `{status:'ok', desbloqueada:false, mensagem}` se a senha não estava bloqueada.
- **Erros:** `DFP_SEM_PERMISSAO` (403), `DFP_SERVIDOR_NAO_ENCONTRADO` (inclui servidor de outro município), `DFP_MOTIVO`.

### 3.4 `dfp_assinatura_zerar_senha(p jsonb)`: zerar a senha de outro (só a administração)

- **Entrada:** `p = { servidor_id, motivo }`. O motivo tem no mínimo 10 caracteres.
- Invalida a senha na hora e desfaz a liberação. O próprio servidor cria outra pelo §3.1, com a senha de login, e ela volta a aguardar liberação.
- Zerar **não** desbloqueia. Se a senha estava bloqueada, continua bloqueada.
- O administrador não zera a própria senha: troca pelo §3.1 (com a senha de assinatura atual).
- **Ok:** `{status:'ok', zerada:true}`, ou `{zerada:false, mensagem}` se o servidor não tinha senha.
- **Erros:** `DFP_SEM_PERMISSAO`, `DFP_SERVIDOR_NAO_ENCONTRADO`, `DFP_MOTIVO`.

### 3.5 `dfp_assinatura_senhas_equipe()`: lista para a chefia

- Disponível para coordenador, diretor e admin. Devolve os servidores cuja senha a pessoa pode desbloquear e liberar.
- Formato: `[{servidor_id, nome, matricula, coord, papel, senha_criada, bloqueada, bloqueada_em, erros_seguidos, zerada_em, pode_zerar,
  criada_em, aguardando_liberacao, liberada_em, pode_liberar}]`.
- Os bloqueados vêm primeiro, depois os que aguardam liberação. O fiscal recebe `DFP_SEM_PERMISSAO`.

### 3.6 Regras de força bruta

| Regra | Efeito |
|---|---|
| 5 erros **seguidos** da senha de assinatura | `SENHA_BLOQUEADA` até o desbloqueio pela chefia, direção ou administração |
| Mais de 5 tentativas (certas ou erradas) no mesmo minuto | `AGUARDE` com `aguarde_segundos: 60`. Não conta erro. |
| 15 erros em 24 h (mesmo com desbloqueios no meio) | `AGUARDE` com `aguarde_segundos: 3600` |
| 5 erros da senha de login em 15 min (criar) | `AGUARDE` com `aguarde_segundos: 900` |

- Valem para assinar **e para trocar** a senha (a senha atual errada na troca é um erro da senha de assinatura).
- Um acerto zera os erros seguidos. A data de cada tentativa é a do servidor.
- Senha **aguardando liberação** é recusada com `SENHA_AGUARDANDO_LIBERACAO` **antes** de qualquer conferência: não conta erro nem
  tentativa.
- As tentativas (servidor, tipo, acerto, data) ficam **90 dias** e saem pelo job diário `dfp-assinatura-tentativas-expurgo` (onde há
  pg_cron) e, para o próprio servidor, a cada conferência de senha.

### 3.7 `dfp_assinatura_liberar_senha(p jsonb)`: liberar a senha criada de outro

- **Entrada:** `p = { servidor_id, motivo }`. O motivo (mínimo 10 caracteres) diz como a chefia confirmou com o servidor —
  pessoalmente ou por telefone — que foi ele quem criou a senha.
- **Quem pode:** os mesmos do desbloqueio (§3.3): chefia imediata, direção, administração do mesmo município. **Ninguém** libera a
  própria senha.
- **Ok:** `{status:'ok', liberada:true}` (avisa o servidor: tipo `ASSINATURA_SENHA_LIBERADA`), ou `{status:'ok', liberada:false,
  mensagem}` se o servidor não tem senha criada ou ela já está liberada.
- **Erros:** `DFP_ENTRADA_INVALIDA`, `DFP_SERVIDOR_NAO_ENCONTRADO` (inclui outro município), `DFP_SEM_PERMISSAO` (403), `DFP_MOTIVO`.
- Liberar não desbloqueia (e desbloquear não libera): são atos separados.

## 4. Situação da ficha: `dfp_relatorio_situacao(p_demanda_id text)`

Chame ao abrir a ficha e antes de mostrar "Assinar e gerar relatório". Quem não vê a ficha recebe `DFP_FICHA_NAO_ENCONTRADA`.

```json
{
  "demanda_id": "...", "numero_ficha": "10000003-007", "versao_ficha": 12, "status": "Concluída", "validacao_status": "Pendente",
  "conteudo_sha256": "<64 hex>",           // resumo do conteúdo canônico ATUAL (calculado no servidor)
  "conteudo": { "formato": "dfp-relatorio-1", "ficha_id": "...", "municipio": "...", "conteudo": { ... } },   // §8
  "assinada": true, "travada": true,       // há assinatura válida (iguais nesta versão)
  "aguardando_nova_assinatura": false,     // já teve assinatura, foi destravada (pedido autorizado ou devolução) e falta a nova
  "aguardando_assinatura": false,          // concluída e sem assinatura válida (concluída a partir da 2.14.2, ou destravada)
  "assinatura": { ...assinatura (§5.3)..., "conteudo_confere": true } | null,
  "historico": [ assinatura v3, v2, v1 ... ],          // da mais nova para a mais antiga; inclui as substituídas
  "pedido_pendente": { ...pedido (§6.5)... } | null,
  "pedidos": [ ... todos os pedidos da ficha ... ],
  "eu": {
    "pode_assinar": false, "impedimento": "JA_ASSINADA", "impedimento_mensagem": "O relatório já está assinado.",
    "declaracao": "Confirmo que sou ..., matrícula ..., e assino este relatório.",   // só para o fiscal responsável
    "pode_pedir_alteracao": true, "pode_decidir_pedido": false, "pode_cancelar_pedido": false,
    "pode_validar": true,      // chefia; false se a ficha está no regime de assinatura sem a versão válida (ver §7)
    "senha": { "criada": true, "bloqueada": false, "aguardando_liberacao": false, "tentativas_restantes": 5 }
  }
}
```

Valores de `eu.impedimento`:

| Código | Quando |
|---|---|
| `JA_ASSINADA` | Já existe assinatura válida |
| `SEM_FISCAL` | Ficha sem fiscal designado. A chefia designa o fiscal antes. |
| `NAO_E_O_FISCAL` | Quem chama não é o fiscal responsável |
| `NAO_CONCLUIDA` | A ficha não está concluída |
| `SEM_NUMERO` | Número vazio, `PROV-…` ou `TESTE-…` (falta sincronizar) |
| `DEVOLVIDA` | `Não Validada`: o fiscal corrige e salva, e a ficha volta a `Pendente` |
| `SEM_MATRICULA` | Cadastro do servidor sem matrícula |
| `EVIDENCIA_SEM_RESUMO` | Foto ou documento sem `sha256` de 64 hex (não sincronizado) |

**Quem assina:** só o servidor em `dfp_demandas.fiscal_id`, qualquer que seja o papel.
- A ficha que a chefia criou e designou a um fiscal é assinada por esse fiscal.
- A ficha que a chefia designou a si mesma é assinada pela própria chefia.
- A ficha sem fiscal não é assinada.

## 5. Assinar e gerar relatório

### 5.1 Fluxo do app

1. **Sincronize a ficha**, com fotos e documentos enviados. Cada anexo precisa de `sha256`.
2. Chame `dfp_relatorio_situacao`. Se `eu.pode_assinar` for falso, mostre `eu.impedimento_mensagem`.
3. Mostre o resumo do que será assinado: estabelecimento, constatações, medidas, documentos e fotos.
   - Recomendado: montar o resumo a partir de `situacao.conteudo.conteudo`, que é exatamente o que será assinado.
4. O fiscal marca a confirmação com o texto **`eu.declaracao`** e digita a senha de 6 dígitos.
5. Gere **uma** `chave_idempotencia` por abertura da tela de assinatura (por exemplo `crypto.randomUUID()`). Reuse-a em qualquer repetição: toque duplo, nova tentativa depois de falha de rede.
6. Chame `dfp_relatorio_assinar` com `conteudo_sha256` e `versao_ficha` tirados da situação do passo 2, ou calcule o resumo localmente pelo §8.
7. Com `status:'ok'`, gere o PDF com o bloco **`assinatura.bloco_pdf`**, exatamente como veio, e envie-o ao Storage.
   - Caminho: `<municipio>/despachos/<demanda_id>/<arquivo>`. O nome do arquivo usa `[A-Za-z0-9_.-]`, com até 120 caracteres, como o app já faz.
8. Calcule o SHA-256 do arquivo PDF e chame `dfp_relatorio_registrar_pdf`, uma vez. Depois grave `pdfPath` na ficha como hoje (`pdfPath` é livre, §7).
9. **Sem rede**: não assina.
   - O PDF provisório sai com a marca "NÃO ASSINADO — rascunho".
   - A ficha aparece em "Precisa de você" (`dfp_relatorio_pendencias().aguardando_assinatura`) quando a rede voltar.

### 5.2 `dfp_relatorio_assinar(p jsonb)`

```json
p = { "demanda_id": "t22_a", "senha": "482915", "confirmo": true,
      "declaracao": "Confirmo que sou FISCAL A, matrícula 1.000.000-3, e assino este relatório.",
      "conteudo_sha256": "<64 hex>", "versao_ficha": 12,          // pelo menos UM dos dois (ambos recomendados)
      "chave_idempotencia": "8f6c1d1e-...",                         // ^[A-Za-z0-9_.:-]{8,80}$ (opcional, recomendada)
      "contexto": { "dispositivo_id": "...", "user_agent": "..." } }
```

- `declaracao` é comparada com o texto do servidor depois de normalizar espaços. `confirmo` precisa ser `true` (booleano JSON).
- **Ok:** `{status:'ok', repetida:false, assinatura:{...}}`.
- **Repetição:** `{status:'ok', repetida:true, assinatura:{...}}` devolve a mesma assinatura, nunca uma segunda. Acontece em dois casos:
  - mesma `chave_idempotencia` (a senha nem é conferida);
  - nova chamada do mesmo fiscal com a ficha igual à assinada.
  - Três toques simultâneos foram testados com sessões reais.
- **Recusas** (HTTP 200, nada gravado além da contagem):
  - `SENHA_INCORRETA`: vem com `tentativas_restantes`.
  - `SENHA_BLOQUEADA`.
  - `SENHA_NAO_CRIADA`: vem com `zerada:boolean`. Leve o usuário para criar a senha.
  - `SENHA_AGUARDANDO_LIBERACAO`: vem com `criada_em`. A senha foi criada e ainda não foi liberada pela chefia (§3.7). Não conta erro.
  - `AGUARDE`: vem com `aguarde_segundos`.
- **Erros** (exceção; a senha não é gasta). A ordem de conferência é a da lista:

| hint | code | Quando |
|---|---|---|
| `DFP_ENTRADA_INVALIDA` | 22023 | `p` não é objeto, falta `demanda_id` ou a chave está fora do formato |
| `DFP_FICHA_NAO_ENCONTRADA` | 22023 | A ficha não existe, é de outro município ou quem chama não a vê |
| `DFP_CHAVE_REUSADA` | 22023 | Chave já usada em assinatura de outra ficha |
| `DFP_ASSINATURA_SUBSTITUIDA` | 22023 | A `chave_idempotencia` é de uma assinatura que **já foi substituída** (devolução ou alteração autorizada depois dela). `details` traz `{"assinatura_id","versao","codigo","substituida_motivo"}`. Atualize a situação, gere uma chave nova e assine de novo. |
| `DFP_JA_ASSINADA` | 22023 | Já assinada, com conteúdo diferente ou por outro servidor |
| `DFP_SEM_FISCAL`, `DFP_NAO_CONCLUIDA`, `DFP_SEM_NUMERO`, `DFP_DEVOLVIDA`, `DFP_SEM_MATRICULA`, `DFP_EVIDENCIA_SEM_RESUMO` | 22023 | Impedimentos do §4 |
| `DFP_NAO_E_O_FISCAL` | 42501 | Não é o fiscal responsável |
| `DFP_CONFERENCIA_AUSENTE` | 22023 | Não veio nem `conteudo_sha256` nem `versao_ficha` |
| `DFP_FICHA_ALTERADA` | 22023 | O resumo ou a versão enviados diferem da ficha gravada. `details` traz um JSON `{"versao_ficha":N,"conteudo_sha256":"..."}` com os valores do servidor. Sincronize, mostre de novo e peça nova confirmação. |
| `DFP_DECLARACAO` | 22023 | `confirmo` diferente de `true` ou declaração diferente da do servidor |

### 5.3 Objeto `assinatura`

```json
{ "id": "uuid", "demanda_id": "...", "versao": 1, "codigo": "K7QM-3HZP-W9XA", "situacao": "valida" | "substituida",
  "servidor_id": "u_fa", "servidor_nome": "FISCAL A", "servidor_matricula": "1.000.000-3",
  "assinado_em": "2026-12-04T12:05:01.123456+00:00", "assinado_em_local": "04/12/2026 09:05",
  "numero_ficha": "10000003-007", "ficha_versao": 12, "conteudo_sha256": "<64 hex>",
  "pdf_sha256": null, "pdf_path": null, "pdf_registrado_em": null,
  "substituida_em": null, "substituida_motivo": null | "alteracao_autorizada" | "devolucao_chefia",
  "bloco_pdf": "Assinado eletronicamente por FISCAL A, matrícula 1.000.000-3, em 04/12/2026 às 09:05 — código verificador K7QM-3HZP-W9XA (versão 1). Assinatura eletrônica interna do DFP, sem validade pública; a assinatura oficial é a do SEI." }
```

- **Código verificador:**
  - 12 caracteres em 3 grupos (`XXXX-XXXX-XXXX`).
  - O alfabeto tem 32 símbolos, sem 0/O/1/I. São 60 bits aleatórios do servidor, únicos.
  - Não dá para adivinhar e não serve fora do DFP.
- O servidor guarda ainda, sem devolver ao app:
  - a declaração;
  - o conteúdo canônico completo;
  - o resumo do próprio registro (`registro_sha256`);
  - a chave de idempotência.
- O registro é **permanente**. Só pode passar de válida para substituída, uma vez, e receber o PDF, uma vez. Nem o dono do banco o altera numa sessão comum.

### 5.4 `dfp_relatorio_registrar_pdf(p jsonb)`

- **Entrada:** `p = { assinatura_id | codigo, pdf_sha256, pdf_path }`.
  - O `codigo` aceita minúsculas.
  - `pdf_sha256` tem 64 hex.
  - `pdf_path` é **obrigatório**: o caminho do arquivo **já enviado** ao balde `dfp-documentos`, dentro de
    `<municipio>/despachos/<demanda_id>/`, nome com `[A-Za-z0-9_.-]` e até 120 caracteres.
- Só **quem assinou** registra, só para a assinatura **válida** e **uma vez** por assinatura. Repetir com o mesmo resumo é aceito e
  devolve `repetida:true` (mesmo se a assinatura foi substituída depois).
- O servidor confere que o objeto existe em `storage.objects` (balde `dfp-documentos`, `name = pdf_path`) e que foi enviado pelo
  **próprio usuário da sessão** (dono do objeto). Ordem certa no app: enviar o PDF → registrar.
- **Ok:** `{status:'ok', repetida, assinatura}`.
- **Erros:** `DFP_ASSINATURA_NAO_ENCONTRADA`, `DFP_SEM_PERMISSAO` (403), `DFP_ENTRADA_INVALIDA` (resumo, ou caminho ausente/fora da
  pasta), `DFP_PDF_JA_REGISTRADO`, `DFP_ASSINATURA_SUBSTITUIDA` (a assinatura já foi substituída), `DFP_PDF_NAO_ENCONTRADO` (o
  arquivo não está no armazenamento ou foi enviado por outro usuário — envie e registre de novo).
- A assinatura substituída mantém o PDF antigo no histórico.

## 6. Pedido para alterar ficha assinada

### 6.1 `dfp_relatorio_pedir_alteracao(p jsonb)`

- **Entrada:** `p = { demanda_id, justificativa, contexto? }`. A justificativa tem de **15 a 1000** caracteres, depois de normalizar espaços.
- Só o **fiscal responsável** pede, e só de ficha assinada. Há **um** pedido pendente por ficha.
- **Ok:** `{status:'ok', repetido:false, pedido:{...}, decisores:[{id, nome, papel}]}`.
  - O mesmo pedido repetido devolve `repetido:true`.
- **Erros:** `DFP_FICHA_NAO_ENCONTRADA`, `DFP_NAO_ASSINADA`, `DFP_SEM_PERMISSAO` (403), `DFP_JUSTIFICATIVA`, `DFP_PEDIDO_PENDENTE`.

### 6.2 Quem decide

A **chefia imediata do solicitante**. Na ausência dela, decide o nível seguinte. Ausente significa:
- férias APROVADAS no dia; ou
- status operacional INDISPONIVEL vigente.

| Solicitante | 1º nível | 2º | 3º |
|---|---|---|---|
| Fiscal | Coordenador(es) da coordenação dele | Diretor(es) | Admin |
| Coordenador (ficha dele) | Diretor(es) | Admin | — |
| Diretor | Admin | — | — |
| Admin | Diretor(es) | Outro admin | — |

- Fiscal de coordenação sem coordenador cadastrado vai direto para a direção.
- **Ninguém decide o próprio pedido.**
- Direção e administração **veem** os pedidos da equipe, mas só decidem quando o nível acima delas está ausente.

### 6.3 `dfp_relatorio_decidir_pedido(p jsonb)`

- **Entrada:** `p = { pedido_id, autorizar: true|false, motivo }`. O motivo tem no mínimo 10 caracteres.
- **Autorizado**, o pedido tem estes efeitos:
  - a assinatura atual vira `substituida` (`alteracao_autorizada`, com o PDF antigo no histórico);
  - a ficha **destrava uma vez**, até a próxima assinatura (v2, v3…);
  - se estava `Validada`, volta a `Pendente`, porque a autorização é a reabertura.
- **Recusado:** a ficha continua travada.
- **Ok:** `{status:'ok', pedido, destravada, validacao_reaberta}`.
- **Erros:** `DFP_ENTRADA_INVALIDA`, `DFP_PEDIDO_NAO_ENCONTRADO` (inclui outro município), `DFP_SEM_PERMISSAO` (403), `DFP_MOTIVO`, `DFP_PEDIDO_DECIDIDO`.

### 6.4 `dfp_relatorio_cancelar_pedido(p jsonb)` e `dfp_relatorio_pedidos_pendentes()`

- **`dfp_relatorio_cancelar_pedido`:**
  - Entrada: `p = { pedido_id }`. Só o solicitante cancela o próprio pedido pendente.
  - Erros: `DFP_PEDIDO_NAO_ENCONTRADO`, `DFP_PEDIDO_DECIDIDO`.
- **`dfp_relatorio_pedidos_pendentes()`:**
  - Devolve `[ pedido + {numero_ficha, razao_social, bairro, coordenacao, solicitante_matricula, assinatura, pode_decidir} ]`.
  - Para a chefia, são os pedidos que ela pode decidir. Para direção e administração, são também os demais do município, com `pode_decidir:false`.
  - O fiscal recebe `[]`.

### 6.5 Objeto `pedido`

`{id, demanda_id, assinatura_id, situacao: pendente|autorizado|recusado|cancelado, solicitante_id, solicitante_nome, justificativa, criado_em, decidido_por, decidido_por_nome, decidido_papel, decidido_em, motivo_decisao}`

- `decidido_papel` é `coordenador|diretor|admin`, ou `solicitante` (cancelado), ou `devolucao` (encerrado por devolução da chefia).

## 7. Trava da ficha assinada (no servidor)

**Ficha com assinatura válida recusa qualquer mudança de conteúdo, por qualquer caminho.**
- **Caminhos cobertos:**
  - `dfp_salvar_demanda` (sincronização do app, também a da chefia);
  - REST direto em `dfp_demandas`, do fiscal, da chefia ou do administrador;
  - outras RPCs;
  - papel de serviço;
  - rotina sem sessão.
- **Erro:** `code 42501`, `hint DFP_FICHA_ASSINADA`, com a mensagem: *"esta ficha tem o relatório assinado (versão N, código …) e não pode ser alterada. Para corrigir, toque em "Pedir para alterar" — a chefia imediata autoriza. Nada foi gravado."*
- Ficha com qualquer assinatura, mesmo substituída, também não é excluída.

**O que continua livre** depois da assinatura. Mexer só nisto não esbarra na trava:

| Livre | Por quê |
|---|---|
| Validação da chefia: colunas `validacao_*` e chaves `validacaoStatus`, `validacaoParecer`, `validacaoData`, `validacaoAutor` | A validação continua depois da assinatura (ordem: assinar → validar ou devolver) |
| PDF: `pdf_path`/`pdf_url` e a chave `pdfPath` | O PDF é gerado depois da assinatura |
| Coordenação (`coordenacao` e `coord`) | Renomear coordenação é ato administrativo e regrava as fichas |
| Departamento (`fiscalizacao_tipo_key` e `fiscalizacao`) e `rebalanceamento` | Ajustes do sistema |
| Colunas de sistema e sincronização: `versao`, `updated_at`, `atualizado_por`, `fiscal_email`, `alvo_id`, `campanha_id`, marcos do painel, colunas derivadas | Não são o relatório |
| Em cada foto ou documento: `stored`, `size`, `width`, `height`, `ocrPreview`… (tudo menos `sha256`, `caption`, `name`, `type`, `dataUrl` e `path`) | Armazenamento, não conteúdo |
| `dataUrl` de foto ou documento: **só sair** (a sincronização o tira) | O app mostra e imprime a imagem embutida: nunca entra outra (nem volta a mesma) |
| `path` de foto ou documento: **só de vazio para** `<municipio>/<demanda_id>/<sha256 do item>.<jpg\|png\|webp\|pdf>` | É o arquivo que o app baixa: o envio do que ainda não foi enviado; trocar ou apagar o caminho é recusado |
| `id` | Identidade, conferida à parte |

**Todo o resto é conteúdo e fica travado.** A regra é de negação por padrão: uma chave **nova** que o app passe a gravar nasce travada. Também ficam travados:
- `fiscal_id`: redistribuir ficha assinada é recusado, porque o signatário é o responsável;
- `status`, `numero_ficha`, `razao_social`, `bairro`, `cnpj`, `referencia_sei`, `prazo_limite`;
- as cópias no payload `status`, `fiscalId` e `numeroFicha` (o app as lê): só podem mudar **para o valor da coluna**.

**Marcas do aparelho nunca são gravadas.** Um gatilho tira do payload, em **toda** gravação (app, REST, RPC, rotina), as chaves de
nível superior iniciadas por `_` (`_relatorio`, `_pendente`, `_dono`, `_versao`…). O app já não as envia (`lightDemandaPayload`); o
que o app mostra sobre a assinatura vem de `dfp_relatorio_situacao`/`dfp_relatorio_assinaturas`, nunca de `_relatorio` lido do
servidor.

**Ficha concluída aguardando assinatura (regime da 2.14.2, sem assinatura válida) não muda de fiscal continuando concluída:**
22023 `DFP_REDISTRIBUICAO_CONCLUIDA` — o novo fiscal assinaria o relatório escrito pelo outro. Para redistribuir, a chefia
**reabre** a ficha (status diferente de "Concluída") na mesma gravação; o novo fiscal conclui e assina. Designar o **primeiro**
fiscal de ficha sem fiscal continua permitido.

**Consequências para o app:**

- **Regravar a mesma ficha é permitido.** A sincronização reenvia o payload inteiro e não falha se nada de conteúdo mudou.
- Ao receber `DFP_FICHA_ASSINADA` numa sincronização, **não tente de novo em loop**.
  - Tire o item da fila como "recusado pelo servidor: ficha assinada".
  - Mantenha a alteração local como rascunho visível ao fiscal e ofereça "Pedir para alterar".
- `fichaSomenteLeitura` (hoje só para `Validada`) precisa considerar também `situacao.travada`.
- **Validação:**
  - **Uma ficha não fica "Validada" e concluída na vigência sem o relatório assinado** (versão válida). O banco garante isso para toda sessão (app 2.14.2, app 2.14.1 ainda instalado, chamada direta à API, rotina), com 22023 `DFP_AGUARDANDO_ASSINATURA`. São recusadas:
    - a validação de ficha que já teve assinatura e foi destravada (`aguardando_nova_assinatura`);
    - a validação de ficha concluída a partir da vigência e ainda não assinada (`aguardando_assinatura`);
    - a ficha **nova** gravada já concluída e "Validada" (recusada no INSERT);
    - a conclusão de uma ficha que já está "Validada" sem assinatura.
  - Continuam como sempre: ficha concluída **antes** da vigência (antiga, nunca assinada); validação de ficha ainda **não concluída** (não há relatório a assinar); "Não Validada" (devolver).
  - Use `eu.pode_validar`, que espelha a regra. O app 2.14.2 mostra à chefia "relatório não assinado" e oferece "Validar" só depois da assinatura.
- **Devolução** ("Não Validada") de ficha assinada:
  - exige o **parecer** (`validacaoParecer`, mínimo 15 caracteres): 22023 `DFP_PARECER_DEVOLUCAO`;
  - destrava sem pedido;
  - a assinatura vira `substituida` (`devolucao_chefia`), com `substituida_por` = o servidor da **sessão** que devolveu (nulo sem
    sessão — rotina — e a trilha diz "sistema"); a trilha leva também o papel e o parecer;
  - o pedido pendente é encerrado.
  - O fiscal corrige e salva, a ficha volta a `Pendente`, e ele assina de novo.
- **Ficha "Não Validada" regravada como "Concluída" pelo PRÓPRIO fiscal responsável** volta a `Pendente` qualquer que seja o papel
  (inclusive a chefia que é a fiscal da ficha). O banco faz isso num gatilho; o app pode mostrar `Pendente` depois de salvar.
- **Ninguém devolve nem valida a PRÓPRIA ficha** no regime da assinatura (a ficha tem ou já teve assinatura, ou foi concluída a
  partir da vigência): quem é o `fiscal_id` da ficha — mesmo coordenador, diretor ou admin — recebe 42501 `DFP_PROPRIA_FICHA` ao
  gravar "Não Validada" ou "Validada". Para corrigir o relatório assinado, use "Pedir para alterar"; quem valida ou devolve é a
  chefia dele (§6.2). Fichas fora do regime (antigas ou não concluídas) continuam como sempre.

## 8. Conteúdo canônico e resumo (o que a assinatura cobre)

```
conteudo_canonico(ficha) = {
  "formato": "dfp-relatorio-1", "ficha_id": <id>, "municipio": <tenant_id>,
  "conteudo": payload
      − chaves livres: id, validacaoStatus, validacaoParecer, validacaoData, validacaoAutor, pdfPath, coord, fiscalizacao, rebalanceamento
      − chaves que começam com "_"
      − chaves de nível superior com valor null ou ""
      + fotos, docsFiscais: sempre lista; cada item objeto reduzido a {sha256, caption, name, type} (sem null/"")
      + numeroFicha (coluna numero_ficha sem espaços; vazia → a do payload), status (coluna; vazia → payload),
        fiscalId (coluna fiscal_id; vazia → payload) — só se não vazios
}
resumo = SHA-256 (hex minúsculo) do texto UTF-8 de json_canonico(conteudo_canonico)
```

**`json_canonico`:**
- objetos com as chaves em ordem de **ponto de código** Unicode (igual à ordem dos bytes UTF-8 e à do Postgres com `collate "C"`);
- sem espaços;
- listas na ordem;
- texto e chaves escapados como `JSON.stringify`;
- números como o JavaScript os escreve (`1.50` vira `1.5`, `10.0` vira `10`, `-0` vira `0`);
- `true`, `false` e `null`.

**Limite:** números fora de 1e-6 a 1e21, que o JavaScript escreveria com expoente, não ocorrem na ficha. Não use números assim em chaves de conteúdo.

Referência em JavaScript, conferida contra o servidor: vetor de teste do S11 e 15 fichas reais e sintéticas com o mesmo resumo.

```js
function compararCodigo(a, b) {               // ordem de ponto de código (= bytes UTF-8 = collate "C")
  const x = Array.from(a), y = Array.from(b);
  for (let i = 0; i < Math.min(x.length, y.length); i++) {
    const d = x[i].codePointAt(0) - y[i].codePointAt(0);
    if (d) return d;
  }
  return x.length - y.length;
}
function jsonCanonico(v) {
  if (v === null || v === undefined) return 'null';
  if (Array.isArray(v)) return '[' + v.map(jsonCanonico).join(',') + ']';
  if (typeof v === 'object') {
    return '{' + Object.keys(v).filter(k => v[k] !== undefined).sort(compararCodigo)
      .map(k => JSON.stringify(k) + ':' + jsonCanonico(v[k])).join(',') + '}';
  }
  return JSON.stringify(v);                    // texto, número, true/false
}
async function sha256Hex(texto) {
  const b = await crypto.subtle.digest('SHA-256', new TextEncoder().encode(texto));
  return Array.from(new Uint8Array(b), x => x.toString(16).padStart(2, '0')).join('');
}
const CHAVES_LIVRES = ['id', 'validacaoStatus', 'validacaoParecer', 'validacaoData', 'validacaoAutor', 'pdfPath', 'coord', 'fiscalizacao', 'rebalanceamento'];
const vazio = v => v === null || v === undefined || v === '';
function anexos(lista) {
  if (!Array.isArray(lista)) return [];
  return lista.map(x => {
    if (x === null || typeof x !== 'object' || Array.isArray(x)) return x;
    const o = {};
    for (const k of ['sha256', 'caption', 'name', 'type']) if (k in x && !vazio(x[k])) o[k] = x[k];
    return o;
  });
}
// ficha = { id, tenant_id, numero_ficha, status, fiscal_id, payload } — colunas como a API devolve
function relatorioConteudo(ficha) {
  const p = ficha.payload && typeof ficha.payload === 'object' && !Array.isArray(ficha.payload) ? ficha.payload : {};
  const c = {};
  for (const [k, v] of Object.entries(p)) {
    if (CHAVES_LIVRES.includes(k) || k.startsWith('_') || ['fotos', 'docsFiscais', 'numeroFicha', 'status', 'fiscalId'].includes(k)) continue;
    if (vazio(v)) continue;
    c[k] = v;
  }
  c.fotos = anexos(p.fotos);
  c.docsFiscais = anexos(p.docsFiscais);
  const num = (ficha.numero_ficha || '').trim() || (vazio(p.numeroFicha) ? null : p.numeroFicha);
  if (!vazio(num)) c.numeroFicha = num;
  const st = !vazio(ficha.status) ? ficha.status : (vazio(p.status) ? null : p.status);
  if (!vazio(st)) c.status = st;
  const fi = !vazio(ficha.fiscal_id) ? ficha.fiscal_id : (vazio(p.fiscalId) ? null : p.fiscalId);
  if (!vazio(fi)) c.fiscalId = fi;
  return { formato: 'dfp-relatorio-1', ficha_id: ficha.id, municipio: ficha.tenant_id, conteudo: c };
}
const relatorioConteudoSha256 = ficha => sha256Hex(jsonCanonico(relatorioConteudo(ficha)));
```

**Vetor de teste.** O objeto abaixo:

```json
{"b":[1,2.5,true,null,"x\"y\n\t\u0001/é\\"],"a":{"z":"","Z":-0.25,"n":1000},"ç":"ã","�":"r","😀":"e","A b":[],"o":{}}
```

tem esta forma canônica:

```
{"A b":[],"a":{"Z":-0.25,"n":1000,"z":""},"b":[1,2.5,true,null,"x\"y\n\t\u0001/é\\"],"o":{},"ç":"ã","�":"r","😀":"e"}
```

Nela, `�` aparece como o caractere literal. O SHA-256 é `20b43cd29d329464b6a429da97b96d1855fcda632c0e446fe1d0839d2f46e868`.
- O `�` (U+FFFD) vem antes do emoji (U+1F600). Um `sort()` padrão do JavaScript, que ordena por UTF-16, erraria aqui.

**Recomendação:** o caminho mais simples e seguro é mandar de volta o `conteudo_sha256` e a `versao_ficha` que vieram de `dfp_relatorio_situacao`, junto com o resumo mostrado a partir de `situacao.conteudo`. O cálculo local serve para conferir que a ficha do aparelho é a mesma do servidor antes de pedir a senha.

## 9. Consultas

### `dfp_relatorio_pendencias()`: "Precisa de você"

```json
{ "aguardando_assinatura": [{ "demanda_id", "numero_ficha", "razao_social", "concluida_em", "motivo": "nao_assinada"|"alteracao_autorizada"|"devolucao_chefia" }],
  "meus_pedidos": [ pedido ... ],                 // pendentes e decididos nos últimos 7 dias
  "pedidos_para_decidir": [ pedido ... ],         // chefia
  "senhas_bloqueadas": [{ "servidor_id", "nome", "matricula", "bloqueada_em" }],    // chefia: só quem ela pode desbloquear
  "senhas_aguardando_liberacao": [{ "servidor_id", "nome", "matricula", "criada_em" }] }   // chefia: só quem ela pode liberar
```

- "Aguardando assinatura" inclui as fichas minhas concluídas **a partir da instalação da 2.14.2** e sem assinatura válida, mais as destravadas.
- A data de corte fica em `app.assinatura_parametros.vigencia_desde`. Fichas antigas não entram, mas podem ser assinadas se o fiscal abrir.

### `dfp_relatorio_verificar(p_codigo text, p_pdf_sha256 text default null)`: verificação **interna**

- Não é validador público: exige login. Quem vê a ficha (ou é o signatário) recebe:
  - `{encontrada:true, assinatura, ficha:{demanda_id, numero_ficha, razao_social, versao_ficha}, conteudo_atual_confere, pdf_confere}`;
  - `pdf_confere` é `null` sem `p_pdf_sha256` ou sem PDF registrado.
- Código inexistente, de outro município ou de ficha que a pessoa não vê recebe **sempre** `{encontrada:false}`. Assim a resposta não revela nada.
- O código aceita minúsculas e com ou sem hífen.

### Leitura direta (REST, somente leitura)

- `dfp_relatorio_assinaturas` e `dfp_relatorio_pedidos` podem ser lidas por `select`, **só nas colunas abaixo** (privilégio por
  coluna; `select=*` dá erro de permissão — liste as colunas):
  - `dfp_relatorio_assinaturas`: `id, demanda_id, versao, codigo, situacao, servidor_id, servidor_nome, servidor_matricula,
    assinado_em, pdf_path, pdf_sha256` (as de `carregarValidas`). **Não** saem pela REST: `conteudo`, `declaracao`,
    `registro_sha256`, `chave_idempotencia`, `conteudo_sha256`, `tenant_id`, `ficha_versao`, `numero_ficha`, `substituida_*`,
    `pdf_registrado_em` — use `dfp_relatorio_situacao` (histórico) ou `dfp_relatorio_verificar`.
  - `dfp_relatorio_pedidos`: `id, demanda_id, assinatura_id, solicitante_id, situacao, criado_em, decidido_em`. Justificativa,
    motivo e decisor vêm pelas RPCs (`situacao.pedidos`, `dfp_relatorio_pedidos_pendentes`, `dfp_relatorio_pendencias`).
  - A RLS libera o que a pessoa vê da ficha: o fiscal, as fichas dele; a chefia, as da equipe; a direção e a administração, as do município.
  - O signatário e o solicitante sempre leem os seus registros.
- Ninguém insere, altera ou apaga pela API.

## 10. Códigos de erro (`hint`) e de recusa (`codigo`)

| hint | code | Mensagem (sem o prefixo "DFP: ") |
|---|---|---|
| `DFP_ENTRADA_INVALIDA` | 22023 | dados inválidos (...) |
| `DFP_FICHA_NAO_ENCONTRADA` | 22023 | ficha não encontrada |
| `DFP_SEM_FISCAL` | 22023 | ficha sem fiscal designado — a chefia designa o fiscal responsável antes da assinatura do relatório. |
| `DFP_NAO_E_O_FISCAL` | 42501 | só o fiscal responsável pela ficha assina o relatório. |
| `DFP_NAO_CONCLUIDA` | 22023 | conclua a ficha antes de assinar o relatório. |
| `DFP_SEM_NUMERO` | 22023 | a ficha ainda não tem o número definitivo — sincronize a ficha e assine de novo. |
| `DFP_DEVOLVIDA` | 22023 | ficha devolvida pela chefia: corrija, conclua e então assine o relatório. |
| `DFP_SEM_MATRICULA` | 22023 | seu cadastro está sem matrícula — peça à administração para completá-lo antes de assinar. |
| `DFP_EVIDENCIA_SEM_RESUMO` | 22023 | há foto ou documento da ficha ainda não enviado ao servidor — sincronize a ficha (com as fotos) e assine de novo. |
| `DFP_JA_ASSINADA` | 22023 | o relatório desta ficha já está assinado (versão N, código ...). |
| `DFP_CONFERENCIA_AUSENTE` | 22023 | informe o resumo do conteúdo ou a versão da ficha que você conferiu |
| `DFP_FICHA_ALTERADA` | 22023 | a ficha gravada no servidor está diferente da que você conferiu — sincronize, confira o resumo de novo e assine. (`details` = JSON do servidor) |
| `DFP_DECLARACAO` | 22023 | marque a confirmação "Confirmo que sou ..." para assinar |
| `DFP_CHAVE_REUSADA` | 22023 | chave de idempotência já usada em outra assinatura |
| `DFP_ASSINATURA_NAO_ENCONTRADA` | 22023 | assinatura não encontrada |
| `DFP_PDF_JA_REGISTRADO` | 22023 | o PDF desta assinatura já foi registrado (o registro é feito uma única vez) |
| `DFP_NAO_ASSINADA` | 22023 | esta ficha não tem relatório assinado — ela não está travada |
| `DFP_JUSTIFICATIVA` | 22023 | escreva a justificativa do pedido (mínimo 15 caracteres) / longa demais |
| `DFP_PEDIDO_PENDENTE` | 22023 | já existe um pedido de alteração pendente para esta ficha |
| `DFP_PEDIDO_NAO_ENCONTRADO` | 22023 | pedido não encontrado |
| `DFP_PEDIDO_DECIDIDO` | 22023 | este pedido já foi encerrado (...) |
| `DFP_MOTIVO` | 22023 | informe o motivo (mínimo 10 caracteres) |
| `DFP_SEM_PERMISSAO` | 42501 | varia por RPC (quem pode fazer a ação) |
| `DFP_SERVIDOR_NAO_ENCONTRADO` | 22023 | servidor não encontrado |
| `DFP_SENHA_FRACA` | 22023 | a senha de assinatura tem exatamente 6 dígitos / fácil demais |
| `DFP_SENHA_CONFIRMACAO` | 22023 | as duas senhas de assinatura digitadas não conferem. |
| `DFP_SENHA_ATUAL` | 22023 | para trocar a senha de assinatura, digite a senha de assinatura ATUAL (6 dígitos). Se você a esqueceu, peça à administração para zerá-la e crie outra. |
| `DFP_ASSINATURA_SUBSTITUIDA` | 22023 | esta assinatura (versão N, código ...) já foi substituída — ... (assinar com a chave dela; registrar PDF) |
| `DFP_PDF_NAO_ENCONTRADO` | 22023 | o PDF não foi encontrado no armazenamento (ou foi enviado por outro usuário) — envie o arquivo e registre de novo. |
| `DFP_PROPRIA_FICHA` | 42501 | (gatilho) você é o fiscal responsável por esta ficha — não pode devolvê-la nem validá-la. Para corrigir o relatório assinado, toque em "Pedir para alterar"; quem valida (ou devolve) é a sua chefia. |
| `DFP_PARECER_DEVOLUCAO` | 22023 | (gatilho) para devolver uma ficha com o relatório assinado, escreva o parecer (mínimo 15 caracteres) — a devolução destrava o relatório. |
| `DFP_REDISTRIBUICAO_CONCLUIDA` | 22023 | (gatilho) esta ficha está concluída e o relatório aguarda a assinatura do fiscal responsável — para passá-la a outro fiscal, reabra a ficha. |
| `DFP_FICHA_ASSINADA` | 42501 | (gatilho) ficha assinada não pode ser alterada / excluída; também imagem/arquivo das evidências e status/fiscal/número no payload |
| `DFP_AGUARDANDO_ASSINATURA` | 22023 | (gatilho) o relatório foi destravado e aguarda a nova assinatura do fiscal — valide depois |

| Recusa (`codigo`, HTTP 200) | Extra |
|---|---|
| `SENHA_INCORRETA` | `tentativas_restantes` |
| `SENHA_BLOQUEADA` | — |
| `SENHA_NAO_CRIADA` | `zerada` |
| `SENHA_AGUARDANDO_LIBERACAO` | `criada_em` |
| `AGUARDE` | `aguarde_segundos` (60, 900 ou 3600) |
| `SENHA_LOGIN_INCORRETA` | `tentativas_restantes` |
| `SENHA_LOGIN_INDISPONIVEL` | — |

## 11. Senha de login para CRIAR a senha de assinatura; senha atual para TROCAR; liberação por terceiro

**Premissa corrigida (revisão de segurança 1, A1).** A versão anterior deste contrato tratava a senha de login como prova de que
quem cria ou troca a senha de assinatura é o próprio servidor. Não é: quem tem a **sessão** (aparelho destravado, token roubado)
troca a senha de login no Auth sem saber a atual (o GoTrue só pede reautenticação se o projeto exigir) e, com ela, trocaria a
senha de assinatura. Por isso:
- **trocar** exige a senha de **assinatura** atual (não a de login), com os mesmos limites e bloqueio da assinatura;
- **criar** (primeira vez ou depois de zerada) ainda usa a senha de login, mas a senha nasce **aguardando liberação**: só assina
  depois que **outra pessoa** (chefia imediata, direção ou administração; nunca a própria) a libera, com motivo e trilha, depois de
  confirmar com o servidor. A criação avisa o servidor (se não foi ele, ele procura a chefia) e quem pode liberar;
- **esqueceu a senha de assinatura**: a administração zera; o servidor cria outra, que volta a aguardar liberação.
- Recomendação de implantação (não obrigatória, `docs/IMPLANTACAO.md`): exigir reautenticação para trocar a senha de login no Auth
  ("Secure password change" no Supabase hospedado; `GOTRUE_SECURITY_UPDATE_PASSWORD_REQUIRE_REAUTHENTICATION` no servidor
  próprio). Ainda não é ligada por padrão porque o app não trata o fluxo do código (nonce) dessa reautenticação.

**Mecanismo da conferência da senha de login.** A função SECURITY DEFINER confere a senha digitada com `crypt()` contra `auth.users.encrypted_password`, que é o resumo bcrypt gravado pelo GoTrue.
- Funciona igual no Supabase hospedado e no kit do servidor próprio, porque os dois usam o GoTrue.
- Resumo que não é bcrypt (`$2a$`/`$2b$`/`$2y$`) dá **falha fechada**: `SENHA_LOGIN_INDISPONIVEL`.
- Só o usuário da própria sessão (`auth.uid()`) é conferido.

**Alternativa descartada:** "reautenticação recente" pelo JWT (`iat`/`amr`). Foi descartada por dois motivos:
- Um token roubado (XSS, aparelho destravado) bastaria nos minutos seguintes ao login, e o refresh do token renova `iat`.
- Ela depende do formato das declarações do GoTrue, que muda entre versões.

**Riscos:**
- **A senha de login (ao criar) e a senha de assinatura (ao assinar e trocar) trafegam até o banco dentro da chamada da RPC.**
  - Só por HTTPS.
  - Não ligue `log_statement = 'all'` nem registro de parâmetros no Postgres (`log_min_duration_statement` e `auto_explain` com
    parâmetros também gravam a chamada; ver `docs/IMPLANTACAO.md`).
  - Não registre a chamada no cliente (telemetria e erros do cliente já mascaram, mas não envie esse corpo).
- **Contas só com código por e-mail** (primeiro acesso) precisam definir a senha de login antes. O app já força isso.
- Se um dia o GoTrue gravar outro algoritmo, ou houver contas importadas, a criação da senha de assinatura falha fechada até o usuário redefinir a senha de login.
- **bcrypt custo 12** na senha de assinatura leva cerca de 0,25 s por conferência no servidor de teste. A limitação por minuto vem **antes** do bcrypt, então não dá para usá-la para esgotar a CPU.
- A pimenta (`app.segredos` → `dfp_assinatura_pepper`) fica fora da tabela da senha.
  - Com o resumo vazado, mas sem a pimenta, não dá para testar as 10⁶ senhas. Mas a pimenta está **no mesmo banco** (e no mesmo
    backup): quem leva o banco inteiro leva os dois — proteja o backup (cifrado; ver checklist LGPD).
  - Restaurar um backup **sem** `app.segredos` invalida todas as senhas de assinatura. Os fiscais criam outras com a senha de login (e a chefia libera), e as assinaturas já feitas continuam válidas.

## 12. Trilha de auditoria (`dfp_auditoria`, nunca com a senha)

| Ação | Entidade |
|---|---|
| `ASSINATURA_SENHA_CRIADA`, `ASSINATURA_SENHA_TROCADA` | `assinatura_senha` / servidor. Contexto do aparelho; `confirmacao` (`senha_login` ou `senha_assinatura_atual`), `aguardando_liberacao` e, na criação, `liberadores`. |
| `ASSINATURA_SENHA_LOGIN_ERRO`, `ASSINATURA_SENHA_ERRO`, `ASSINATURA_SENHA_BLOQUEADA` | `assinatura_senha` / servidor. Os dois últimos com `finalidade` (`assinatura` ou `troca`). |
| `ASSINATURA_SENHA_DESBLOQUEADA`, `ASSINATURA_SENHA_ZERADA`, `ASSINATURA_SENHA_LIBERADA` | `assinatura_senha` / servidor-alvo. Com motivo, autor e papel. |
| `RELATORIO_ASSINADO` | `demanda`. Com código, versão, resumos e contexto do aparelho. |
| `RELATORIO_PDF_REGISTRADO` | `demanda`. Com resumo e caminho do PDF. |
| `RELATORIO_ALTERACAO_PEDIDA` / `_AUTORIZADA` / `_RECUSADA` / `_CANCELADA`, `RELATORIO_DESTRAVADO` | `demanda`. Com justificativa, decisores, motivo e papel. |
| `RELATORIO_DESTRAVADO_DEVOLUCAO` | `demanda`. Com o parecer, quem devolveu (`por`: o servidor da sessão, ou `sistema`) e o `papel`. |

## 13. O que o app precisa mudar (checklist)

1. **Perfil, senha de assinatura:**
   - criar (§3.1) pedindo a senha de login; depois de criar, mostrar "aguarda a liberação da chefia" e a lista `liberadores`;
   - trocar (§3.1) pedindo a senha de **assinatura atual** (`senha_atual`), não a de login; tratar `DFP_SENHA_ATUAL`,
     `SENHA_INCORRETA`, `SENHA_BLOQUEADA`; "esqueci" = pedir à administração para zerar;
   - mostrar a situação (§3.2), inclusive `aguardando_liberacao`;
   - tratar `SENHA_LOGIN_INDISPONIVEL`.
2. **Chefia e administração, senhas da equipe** (§3.5): **liberar** a senha criada (§3.7) com motivo; desbloquear com motivo; zerar só para admin.
3. **"Gerar Despacho" vira "Assinar e gerar relatório"**, seguindo o fluxo do §5.1:
   - chave de idempotência por abertura da tela;
   - botão desabilitado durante a chamada;
   - tratar `DFP_FICHA_ALTERADA` sincronizando e mostrando de novo.
4. **PDF:** bloco `bloco_pdf` exato; sem rede, rascunho "NÃO ASSINADO"; registrar o SHA-256 do PDF (§5.4) e então gravar `pdfPath`.
5. **Ficha travada:**
   - somente leitura quando `situacao.travada`;
   - botão "Pedir para alterar" com justificativa de 15 ou mais caracteres e a lista de decisores;
   - histórico de versões com PDFs antigos.
6. **Fila de sincronização:** `DFP_FICHA_ASSINADA` e `DFP_AGUARDANDO_ASSINATURA` são recusas definitivas e não entram em nova tentativa automática.
7. **Validação:** mostrar "relatório não assinado" e usar `eu.pode_validar`. A devolução continua igual e destrava sozinha.
8. **"Precisa de você"** (§9):
   - aguardando assinatura, com um toque para assinar quando a rede voltar;
   - pedidos para decidir;
   - senhas bloqueadas da equipe.
9. **Verificação interna por código** (§9), opcional, para a chefia conferir um PDF recebido.

## 14. Mudanças da revisão de segurança 1 (delta para o app)

| Item | O que mudou no banco | O que o app muda |
|---|---|---|
| A1 troca | `dfp_assinatura_definir_senha` troca com `senha_atual` (senha de assinatura), não com `senha_login`; erro conta e pode bloquear; bloqueada não troca | Tela "Trocar senha": campo "senha de assinatura atual"; tratar `DFP_SENHA_ATUAL`, `SENHA_INCORRETA`, `SENHA_BLOQUEADA`, `AGUARDE` |
| A1 criação | Senha criada nasce aguardando liberação; nova RPC `dfp_assinatura_liberar_senha`; recusa `SENHA_AGUARDANDO_LIBERACAO` ao assinar; avisos `ASSINATURA_SENHA_CRIADA/LIBERAR/LIBERADA`; zerar desfaz a liberação | Perfil e "Assinar": mensagem e lista `liberadores`; "Senhas da equipe": botão Liberar (com motivo) para `pode_liberar`; "Precisa de você": `senhas_aguardando_liberacao` |
| A2 | Quem é o `fiscal_id` não devolve nem valida a própria ficha no regime: `DFP_PROPRIA_FICHA` | Esconder Validar/Devolver na própria ficha (chefia que é a fiscal); mostrar "Pedir para alterar" |
| M1 | `dataUrl` (só sai) e `path` (só de vazio para `<mun>/<ficha>/<sha256>.<ext>`) travados na ficha assinada | Não regravar outro `path`/`dataUrl` em ficha assinada; enviar evidência pendente no caminho do `EvidenceStore` |
| M2 | `payload.status`, `fiscalId`, `numeroFicha` da ficha assinada só mudam para o valor da coluna | Nada, se o app grava pelo `dfp_salvar_demanda` |
| M4 | "Não Validada" regravada "Concluída" pelo próprio `fiscal_id` volta a `Pendente`, qualquer papel | `fichaComoGravada`: aplicar a regra para qualquer papel quando quem salva é o fiscal da ficha (hoje só papel fiscal) |
| B1 | Devolver ficha assinada exige `validacaoParecer` ≥ 15: `DFP_PARECER_DEVOLUCAO`; trilha com o papel | Exigir o parecer na tela de devolução de ficha assinada |
| B2 | `dfp_relatorio_registrar_pdf` exige `pdf_path`, assinatura válida e o objeto no Storage enviado pelo próprio usuário: `DFP_PDF_NAO_ENCONTRADO`, `DFP_ASSINATURA_SUBSTITUIDA` | Manter a ordem enviar → registrar (o app já faz); tratar os dois códigos (não repetir em loop) |
| B3 | Repetir a chave de assinatura substituída: `DFP_ASSINATURA_SUBSTITUIDA` (antes devolvia "ok") | Ao receber, recarregar a situação e abrir nova assinatura com chave nova |
| B4 | Chaves `_…` do payload nunca são gravadas (gatilho) | Não ler `_relatorio` do servidor (já não deveria) |
| B5 | Devolução sem sessão: `substituida_por` nulo, trilha "sistema" | Mostrar "sistema" quando vier nulo |
| B6 | REST lê só as colunas listadas no §9 (`select=*` falha) | Conferir que `carregarValidas` lista as colunas (já lista); não usar `select=*` nessas tabelas |
| B7 | Tentativas de senha ficam 90 dias (job diário + expurgo na conferência) | Nada |
| I1 | Ficha concluída aguardando assinatura não muda de fiscal sem reabrir: `DFP_REDISTRIBUICAO_CONCLUIDA` | Redistribuir concluída: reabrir (status "Em atendimento") na mesma gravação, ou avisar a chefia |
