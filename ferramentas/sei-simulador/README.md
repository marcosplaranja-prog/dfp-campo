# Simulador SOAP do SEI e ferramentas do contrato (DFP Campo 2.14)

Ferramentas do **lote G** (integração com o SEI LESTE / SEI Municípios RJ). Todos os dados são **fictícios**: órgãos NIT
(Niterói) e MAR (Maricá) numa instância regional simulada, unidades, usuários, séries e hipóteses legais inventados.

| Arquivo | Para quê |
|---|---|
| `wsdl/sei-5x-referencia.wsdl` | WSDL público do SEI 5.x (sei.pe.gov.br), **referência** do contrato. A ativação de uma instância real exige o WSDL **dela** verificado (CRITICA S1). |
| `gerar_contrato.ts` | Gera `supabase/functions/_shared/sei/contrato_wsdl.ts` (partes de cada operação **na ordem do WSDL**). `--conferir` só confere. |
| `simulador.ts` | Servidor SOAP 1.1 RPC/encoded fiel ao WSDL, com modo estrito e injeção de falhas (testes, ensaio de homologação). |
| `variantes_wsdl.ts` | WSDL alterado de propósito (ordem trocada, operação ausente, campo obrigatório novo…) para o teste de contrato (S08). |
| `conferir_wsdl.ts` | Teste de contrato de uma instância **real** (homologação H3): arquivo ou URL do WSDL → `contrato_ok`, divergências e a impressão digital que o "Testar e descobrir" gravará. |

## Subir o simulador

```bash
deno run --allow-net --allow-read ferramentas/sei-simulador/simulador.ts --porta 8821
# --frouxo            desliga o modo estrito (não confere nome/ordem/presença das partes)
# --chave <fictícia>   chave de acesso aceita (padrão: chave-ficticia-simulador-nit-0001; ou SEI_SIM_CHAVE)
# --sigla DFP          SiglaSistema aceita
# --estado arq.json    guarda o estado a cada 5 s (precisa de --allow-write)
```

- Execução: `POST http://127.0.0.1:8821/sei/ws/SeiWS.php` (`Content-Type: text/xml`, `SOAPAction: "SeiAction"`).
- WSDL: `GET …/sei/ws/SeiWS.php?wsdl` ou `GET …/sei/controlador_ws.php?servico=sei` (com o `soap:address` do simulador).
- Escuta só em `127.0.0.1`. A administração (`/_sim/*`) é para testes — nunca exponha o simulador.

### Regras do SEI reproduzidas (modo estrito)

- Partes **posicionais**: nome, ordem e presença de todas as partes; campos das estruturas conferidos pelo WSDL servido;
  `arrayType` com a contagem certa. Divergência → Fault `SOAP-ERROR: Encoding: …` (HTTP 500), como o SoapServer do PHP.
- Autenticação: `SiglaSistema` + `IdentificacaoServico` (chave); operação e unidade liberadas por serviço (`/_sim/sistema`).
- `Documento` (sei-ws.md §7.1): externo `R` exige Data, NomeArquivo (extensão permitida), Remetente e **um** entre
  Conteudo e IdArquivo; gerado `G` exige Conteudo **ou** seções; série aplicável (externo E/T, gerado I/T).
- Nível de acesso: restrito/sigiloso exigem hipótese legal compatível; público não leva hipótese; processo sigiloso
  "não encontrado" nas consultas.
- `incluirDocumento`, `enviarProcesso`, `concluirProcesso`: processo **aberto na unidade**.
- Upload em partes: `adicionarArquivo` (Tamanho total + **MD5** do arquivo inteiro + 1ª parte) e
  `adicionarConteudoArquivo`; MD5 conferido ao completar; arquivo sem documento some em 24 h (`/_sim/relogio`).
- Bloco de assinatura (`A`) só aceita documento **gerado**; `listarAndamentos` exige filtro; `lancarAndamento` só tarefa
  65 (com `DESCRICAO`) ou ≥ 1000. Andamentos 1, 2, 13, 5, 6, 28, 29, 32, 48, 65 e 115 com o atributo `DOCUMENTO`.
- Numeração por órgão: `NIT-050133/000001/2026` (preset SEI_LESTE), documentos `0004001`…

### Administração (`/_sim/*`, JSON)

| Rota | Corpo | Efeito |
|---|---|---|
| `POST /_sim/falha` | `{operacao \| "*", tipo, vezes?, atraso_ms?, mensagem?}` | `TIMEOUT_APOS_COMMIT` (executa e demora a responder), `TIMEOUT_ANTES` (não executa), `FAULT_ACESSO`, `FAULT_NEGOCIO`, `FAULT_INFRA`, `HTTP_502`, `HTTP_503`, `TRUNCADA` (executa e corta a resposta), `DUPLICIDADE` (executa duas vezes, como um proxy que repete) |
| `POST /_sim/assinar` | `{documento, sigla, nome?, cargo?, id_usuario?, acao?: ASSINATURA\|AUTENTICACAO}` | assinatura (tarefa 5) ou autenticação (tarefa 115) |
| `POST /_sim/peticionar` | `{protocolo, serie?, usuario?}` | documento incluído por usuário externo (J1) |
| `POST /_sim/processo` | `{unidade?, especificacao?, interessados?, tipo?, nivel?, hipotese?}` | processo pré-existente (importação 1 clique, processo informado) |
| `POST /_sim/charset` | `{modo: utf8 \| latin1}` | como a instância lê o HTML dos documentos gerados (S12) |
| `POST /_sim/wsdl` | `{variante}` | serve uma variante do WSDL (`variantes_wsdl.ts`) |
| `POST /_sim/relogio` | `{avancar_s}` | avança o relógio |
| `POST /_sim/sistema` | `{sigla, chave, servico?, operacoes?, unidades?}` | cadastra/limita um sistema |
| `POST /_sim/reset`, `GET /_sim/estado` | — | estado limpo / estado legível (sem conteúdo binário) |

## Teste de contrato da instância real (H3)

```bash
deno run --allow-read --allow-net ferramentas/sei-simulador/conferir_wsdl.ts "https://<host>/sei/controlador_ws.php?servico=sei"
```

Código de saída 1 = contrato divergente (o conector não libera DIRETO/PULL). A impressão (`wsdl_sha256`) cobre só as
operações usadas pelo DFP e os tipos que elas alcançam: mudar o endereço ou acrescentar operação que o DFP não usa não muda
a impressão; mudar uma parte, a ordem, um campo enviado/lido ou acrescentar campo obrigatório muda (e revoga a homologação).

## Testes

```bash
deno test --allow-env --allow-read --allow-net --allow-run=pdftotext,openssl --allow-write tests/sei/   # S01–S14, contrato, cliente, sei-direto
DENO=deno bash tests/sei/rodar_integracao_banco.sh                                                   # ponta a ponta com o banco (A+B+C)
```

Portas usadas pelos testes: 8821–8829 (8829 fica sem servidor de propósito).
