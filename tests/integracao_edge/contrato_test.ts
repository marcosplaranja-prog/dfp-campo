// Testes do contrato v2 (contratos/integracao/v2 + supabase/functions/_shared/integracao/contrato.ts): exemplos válidos,
// cópia embutida em dia, e cada regra importante do contrato com um caso que falharia sem ela (lista fechada do tributário,
// marcador da CDA, cancelamento tipo 1, J3, minimização do SEI, versão do contrato…). Sem rede e sem banco.
import { assert, assertEquals, assertThrows } from "jsr:@std/assert@1";
import {
  chavesProibidas,
  dryRunEfetivo,
  ErroContrato,
  EVENTOS_SAIDA,
  type EnvelopeSaida,
  RETORNOS_CONHECIDOS,
  validarEnvelopeSaida,
  validarEsquema,
  validarRetorno,
} from "../../supabase/functions/_shared/integracao/contrato.ts";
import { ESQUEMAS } from "../../supabase/functions/_shared/integracao/esquemas_gerado.ts";
import { gerarTexto } from "../../contratos/integracao/v2/gerar_ts.ts";

const DIR = new URL("../../contratos/integracao/v2/", import.meta.url);
const EX = new URL("exemplos/", DIR);
// deno-lint-ignore no-explicit-any
type J = Record<string, any>;
const exemplo = async (n: string): Promise<J> => JSON.parse(await Deno.readTextFile(new URL(n + ".json", EX)));
const clone = <T>(x: T): T => structuredClone(x);
const erros = (r: { erros: { caminho: string; mensagem: string }[] }) => r.erros.map((e) => `${e.caminho}: ${e.mensagem}`).join(" | ");

Deno.test("cópia embutida (esquemas_gerado.ts) igual aos arquivos do contrato; $id = nome do arquivo", async () => {
  const atual = await Deno.readTextFile(new URL("../../supabase/functions/_shared/integracao/esquemas_gerado.ts", import.meta.url));
  assertEquals(atual, await gerarTexto(), "rode: deno run --allow-read --allow-write contratos/integracao/v2/gerar_ts.ts");
  const nomes: string[] = [];
  for await (const e of Deno.readDir(DIR)) if (e.name.endsWith(".schema.json")) nomes.push(e.name);
  assertEquals(nomes.sort(), Object.keys(ESQUEMAS).sort());
  for (const n of nomes) assertEquals(ESQUEMAS[n].$id, n);
});

Deno.test("todo esquema compila no validador (palavra-chave desconhecida nunca é ignorada em silêncio)", () => {
  for (const n of Object.keys(ESQUEMAS)) validarEsquema(n, {});
  for (const d of Object.keys((ESQUEMAS["transporte.schema.json"].$defs ?? {}) as object)) validarEsquema(`transporte.schema.json#/$defs/${d}`, {});
  assertThrows(() => validarEsquema("x", {}, { x: { $id: "x", type: "object", palavraNova: 1 } }), Error, "não suportada");
});

Deno.test("todos os exemplos (contratos/integracao/v2/exemplos) são válidos", async () => {
  let n = 0;
  for await (const e of Deno.readDir(EX)) {
    if (!e.name.endsWith(".json")) continue;
    const v = JSON.parse(await Deno.readTextFile(new URL(e.name, EX)));
    if (e.name.startsWith("saida.")) {
      const r = validarEnvelopeSaida(v);
      assert(r.ok, `${e.name}: ${erros(r)}`);
      assertEquals(EVENTOS_SAIDA[v.evento] !== undefined, true, e.name);
    } else if (e.name.startsWith("retorno.ecidade.")) validarRetorno("ECIDADE", v);
    else if (e.name.startsWith("retorno.sei.")) validarRetorno("SEI", v);
    else if (e.name.startsWith("transporte.")) {
      const def = e.name.replace(/^transporte\.|\.json$/g, "");
      const r = validarEsquema(`transporte.schema.json#/$defs/${def}`, v);
      assert(r.ok, `${e.name}: ${erros(r)}`);
    } else throw new Error(`exemplo sem prefixo conhecido: ${e.name}`);
    n++;
  }
  assert(n >= 40, `poucos exemplos: ${n}`);
  // um exemplo para cada evento de saída e cada retorno conhecido (exceto as variantes *_rejeitad[oa] genéricas)
  for (const ev of Object.keys(EVENTOS_SAIDA)) await exemplo("saida." + ev);
  for (const ev of Object.keys(RETORNOS_CONHECIDOS).filter((x) => !/_rejeitad[oa]$/.test(x) || /^(ecidade\.(lancamento|cancelamento))/.test(x))) {
    await exemplo("retorno." + ev);
  }
});

Deno.test("envelope: lista de eventos do esquema = catálogo do contrato (contrato.ts)", () => {
  const en = (ESQUEMAS["envelope.schema.json"].properties as J).evento.enum as string[];
  assertEquals([...en].sort(), Object.keys(EVENTOS_SAIDA).sort());
});

// -------------------------------------------------------------------------------- regras do auto.definitivo (§2.6)
Deno.test("L-01/L-08: dado proibido em QUALQUER nível do lançamento é recusado (telefone, e-mail, relato, geo…)", async () => {
  const base = await exemplo("saida.auto.definitivo");
  for (const [caminho, chave] of [["dados", "telefone"], ["dados.sujeito_passivo", "email"], ["dados.sujeito_passivo.domicilio", "geo"],
    ["dados.valor.memoria", "relato"], ["dados.ecidade.cgm", "whatsapp"], ["dados.processo", "recebedor"]]) {
    const e = clone(base);
    let alvo: J = e;
    for (const p of caminho.split(".")) alvo = alvo[p];
    alvo[chave] = "x";
    const r = validarEnvelopeSaida(e);
    assert(!r.ok && erros(r).includes(chave), `${caminho}.${chave}: ${erros(r)}`);
  }
  assertEquals(chavesProibidas({ a: [{ b: { Telefone: 1 } }], lat: 1 }), ["/a/0/b/Telefone", "/lat"]);
});

Deno.test("E7/E16: texto de origem da CDA com no máximo 150 caracteres Latin-1 e o marcador [DFP:…] por último", async () => {
  const base = await exemplo("saida.auto.definitivo");
  const casos: [string, string][] = [
    ["sem marcador", "AI nº 2026-0001 - Lei fictícia"],
    ["marcador no meio", "[DFP:doc-exemplo-0001] AI nº 2026-0001"],
    ["barra invertida", "AI nº 2026\\' - x [DFP:doc-exemplo-0001]"],
    ["aspas", 'AI "2026" [DFP:doc-exemplo-0001]'],
    ["fora do Latin-1", "AI — 2026 [DFP:doc-exemplo-0001]"],
    ["longo", "A".repeat(140) + " [DFP:doc-exemplo-0001]"],
  ];
  for (const [nome, txt] of casos) {
    const e = clone(base);
    e.dados.ecidade.texto_obs = txt;
    assert(!validarEnvelopeSaida(e).ok, nome);
  }
  const ok = clone(base);
  ok.dados.ecidade.texto_obs = "AI nº 2026-0001 · Proc. SEI NIT-050133/000334/2026 · Lei 1/2026 art. 3º [DFP:doc-exemplo-0001]";
  assert(validarEnvelopeSaida(ok).ok, erros(validarEnvelopeSaida(ok)));
});

Deno.test("J3: domicílio do local da infração (ATO) nunca cria CGM; E4: origem fora da lista recusada; contatos nunca", async () => {
  const base = await exemplo("saida.auto.definitivo");
  const e = clone(base);
  e.dados.sujeito_passivo.domicilio.origem = "ATO";
  e.dados.ecidade.cgm.criar_se_ausente = true;
  assert(!validarEnvelopeSaida(e).ok);
  e.dados.sujeito_passivo.domicilio.origem = "CADASTRO_MOBILIARIO";
  assert(validarEnvelopeSaida(e).ok, erros(validarEnvelopeSaida(e)));
  const o = clone(base);
  o.dados.ecidade.origem_preferida = "INSCRICAO";
  assert(!validarEnvelopeSaida(o).ok);
  const c = clone(base);
  c.dados.ecidade.cgm.enviar_contatos = true;
  assert(!validarEnvelopeSaida(c).ok);
});

Deno.test("auto.definitivo: nome saneado, CPF/CNPJ só dígitos, valor > 0 com 2 casas, sequência obrigatória, dry_run no envelope", async () => {
  const base = await exemplo("saida.auto.definitivo");
  const muda: [string, (e: J) => void][] = [
    ["nome com barra invertida", (e) => (e.dados.sujeito_passivo.nome = "Bar \\ Ltda")],
    ["CNPJ com máscara", (e) => (e.dados.sujeito_passivo.cpf_cnpj = "11.222.333/0001-81")],
    ["valor zero", (e) => (e.dados.valor.definitivo = 0)],
    ["valor com 3 casas", (e) => (e.dados.valor.definitivo = 10.123)],
    ["moeda", (e) => (e.dados.valor.moeda = "USD")],
    ["sem sequência", (e) => (e.sequencia_entidade = null)],
    ["sem dry_run do pull", (e) => delete e.dry_run],
    ["sem entidade", (e) => (e.entidade = null)],
    ["documento dos dados ≠ entidade", (e) => (e.dados.auto.documento_id = "outro-doc")],
    ["chave de outro município", (e) => (e.chave_idempotencia = "outro-municipio:" + e.entidade.id + ":auto.definitivo:v1")],
    ["schema /3", (e) => (e.dados.schema = "dfp.auto.definitivo/3")],
    ["fundamento da constituição desconhecido", (e) => (e.dados.processo.fundamento_constituicao = "OUTRO")],
    ["data sem fuso", (e) => (e.dados.auto.emitido_em = "2026-11-03T10:12:00")],
    ["município IBGE curto", (e) => (e.dados.sujeito_passivo.domicilio.municipio_ibge = "330330")],
    ["campo novo fora da lista", (e) => (e.dados.auto.observacao_livre = "x")],
  ];
  for (const [nome, f] of muda) {
    const e = clone(base);
    f(e);
    assert(!validarEnvelopeSaida(e).ok, nome);
  }
  // valor grande com centavos (ponto flutuante) continua aceito
  const g = clone(base);
  g.dados.valor.definitivo = 123456789.01;
  g.dados.valor.originario = 2286.32;
  assert(validarEnvelopeSaida(g).ok, erros(validarEnvelopeSaida(g)));
});

Deno.test("E3: simulação efetiva = a mais restritiva (auto.simular, dry_run do pull ou do payload; ausente em escrita = simula)", async () => {
  const def = await exemplo("saida.auto.definitivo") as EnvelopeSaida;
  assertEquals(dryRunEfetivo(def), false);
  assertEquals(dryRunEfetivo({ ...def, dry_run: true }), true);
  const p = clone(def) as J;
  p.dados.ecidade.dry_run = true;
  assertEquals(dryRunEfetivo(p as EnvelopeSaida), true);
  assertEquals(dryRunEfetivo({ ...def, dry_run: undefined }), true);
  assertEquals(dryRunEfetivo({ evento: "contribuinte.verificar", dry_run: true, dados: {} }), true, "o dry_run do pull vale para qualquer evento");
  assertEquals(dryRunEfetivo({ evento: "contribuinte.verificar", dry_run: false, dados: {} }), false);
  assertEquals(dryRunEfetivo({ ...(await exemplo("saida.auto.simular")) as EnvelopeSaida, dry_run: false }), true);
  const sim = await exemplo("saida.auto.simular");
  sim.sequencia_entidade = 3;
  assert(!validarEnvelopeSaida(sim).ok, "auto.simular fica fora da ordem do documento");
});

Deno.test("E12: cancelamento só tipo 1 (Normal), descrição ≤ 50 Latin-1, numpre obrigatório", async () => {
  const base = await exemplo("saida.auto.cancelamento_solicitado");
  const muda: [string, (e: J) => void][] = [
    ["renúncia (tipo 2)", (e) => (e.dados.ecidade.cancdebitostipo = 2)],
    ["descrição longa", (e) => (e.dados.descricao_curta = "D".repeat(51))],
    ["descrição com travessão", (e) => (e.dados.descricao_curta = "DFP — recurso")],
    ["sem numpre", (e) => delete e.dados.vinculo.numpre],
    ["motivo desconhecido", (e) => (e.dados.motivo = "PERDAO")],
  ];
  for (const [nome, f] of muda) {
    const e = clone(base);
    f(e);
    assert(!validarEnvelopeSaida(e).ok, nome);
  }
});

Deno.test("contribuinte.verificar: só identificação (sem domicílio, sem contatos)", async () => {
  const base = await exemplo("saida.contribuinte.verificar");
  const e = clone(base);
  e.dados.sujeito_passivo.domicilio = { logradouro: "Rua" };
  assert(!validarEnvelopeSaida(e).ok);
  const t = clone(base);
  t.dados.email = "x@exemplo.test";
  assert(!validarEnvelopeSaida(t).ok);
});

// -------------------------------------------------------------------------------- SEI (§7.5/§7.6, CRITICA S3)
Deno.test("SEI: restrito exige hipótese legal; sigiloso nunca; especificação e andamento sem CPF; interessado só nome/CNPJ", async () => {
  const base = await exemplo("saida.sei.documento_registrar");
  const muda: [string, (e: J) => void][] = [
    ["restrito sem hipótese", (e) => delete e.dados.sei.id_hipotese_legal],
    ["sigiloso", (e) => (e.dados.sei.nivel_acesso = "2")],
    ["abertura restrita sem hipótese", (e) => delete e.dados.processo.abrir.id_hipotese_legal],
    ["CPF na especificação", (e) => (e.dados.processo.abrir.especificacao = "Auto de José, CPF 111.444.777-35")],
    ["CPF só dígitos na descrição", (e) => (e.dados.sei.descricao = "Auto 11144477735")],
    ["CPF do interessado", (e) => (e.dados.processo.abrir.interessados = [{ nome: "Fulano", cpf: "11144477735" }])],
    ["domicílio no documento", (e) => (e.dados.documento.domicilio = { logradouro: "Rua" })],
    ["PDF sem sha256", (e) => delete e.dados.arquivo.sha256],
    ["externo sem arquivo", (e) => delete e.dados.arquivo],
    ["marcador de outro município", (e) => (e.dados.marcador = "[DFP tenant=outro-municipio doc=" + e.entidade.id + "]")],
    ["documento ≠ entidade", (e) => (e.dados.documento.documento_id = "outro")],
    ["sem processo nem abertura", (e) => (e.dados.processo = {})],
  ];
  for (const [nome, f] of muda) {
    const e = clone(base);
    f(e);
    assert(!validarEnvelopeSaida(e).ok, nome);
  }
  const and = await exemplo("saida.sei.andamento_lancar");
  and.dados.atributos[0].valor = "Ciência de João, CPF 111.444.777-35";
  assert(!validarEnvelopeSaida(and).ok, "CPF no andamento");
  const ger = await exemplo("saida.sei.documento_registrar.gerado");
  delete ger.dados.bloco;
  assert(!validarEnvelopeSaida(ger).ok, "gerado (G) sem bloco de assinatura");
  const ver = await exemplo("saida.sei.processo_verificar");
  ver.entidade = { tipo: "documento", id: "doc" };
  assert(!validarEnvelopeSaida(ver).ok, "verificação vai sem entidade (não fica atrás de escrita INCERTO)");
});

// -------------------------------------------------------------------------------- retornos (§2.9/§2.11)
Deno.test("retorno: versão ≠ 2 → CONTRATO_VERSAO_NAO_SUPORTADA; esquema inválido → ESQUEMA_INVALIDO (§2.12)", async () => {
  const base = await exemplo("retorno.ecidade.debito_lancado");
  const v1 = { ...clone(base), versao: 1 };
  const e1 = assertThrows(() => validarRetorno("ECIDADE", v1), ErroContrato);
  assertEquals(e1.codigo, "CONTRATO_VERSAO_NAO_SUPORTADA");
  const casos: [string, (e: J) => void][] = [
    ["sem numpre", (e) => delete e.dados.numpre],
    ["numpre texto", (e) => (e.dados.numpre = "900001")],
    ["uuid inválido", (e) => (e.evento_uuid = "123")],
    ["em_resposta_a inválido", (e) => (e.em_resposta_a = "abc")],
    ["evento de outro sistema", (e) => (e.evento = "sei.documento_registrado")],
    ["campo desconhecido no envelope", (e) => (e.municipio = "outro")],
    ["entidade de outro tipo", (e) => (e.entidade = { tipo: "demanda", id: "x" })],
    ["dados não objeto", (e) => (e.dados = [1])],
    ["versao_externa negativa", (e) => (e.versao_externa = -1)],
  ];
  for (const [nome, f] of casos) {
    const e = clone(base);
    f(e);
    const x = assertThrows(() => validarRetorno("ECIDADE", e), ErroContrato, undefined, nome);
    assertEquals(x.codigo, "ESQUEMA_INVALIDO", nome);
  }
  assertEquals(assertThrows(() => validarRetorno("ECIDADE", [1]), ErroContrato).codigo, "ESQUEMA_INVALIDO");
  assertEquals(assertThrows(() => validarRetorno("GENERICO", base), ErroContrato).codigo, "ESQUEMA_INVALIDO");
});

Deno.test("retorno: evento desconhecido do próprio sistema passa (o banco guarda como REJEITADO, reaplicável); campos novos em dados também", async () => {
  const base = await exemplo("retorno.ecidade.debito_lancado");
  validarRetorno("ECIDADE", { ...clone(base), evento: "ecidade.evento_futuro", dados: { qualquer: 1 } });
  validarRetorno("ECIDADE", { ...clone(base), dados: { ...base.dados, campo_novo_opcional: { x: 1 } } });
  const sei = await exemplo("retorno.sei.documento_assinado");
  validarRetorno("SEI", { ...clone(sei), evento: "sei.bloco_concluido", dados: {} });
});

Deno.test("retornos do SEI: assinatura exige ação conhecida; descoberta exige o resultado do teste de contrato (S1)", async () => {
  const a = await exemplo("retorno.sei.documento_assinado");
  a.dados.acao = "VISTO";
  assertThrows(() => validarRetorno("SEI", a), ErroContrato);
  const d = await exemplo("retorno.sei.descoberta");
  delete d.dados.contrato_ok;
  assertThrows(() => validarRetorno("SEI", d), ErroContrato);
  const d2 = await exemplo("retorno.sei.descoberta");
  d2.dados.wsdl_sha256 = "nao-hex";
  assertThrows(() => validarRetorno("SEI", d2), ErroContrato);
  const r = await exemplo("retorno.sei.operacao_rejeitada");
  r.dados.classe = "OUTRA";
  assertThrows(() => validarRetorno("SEI", r), ErroContrato);
  // legado do middleware (sem id_documento, data em ISO) continua aceito
  validarRetorno("SEI", {
    versao: 2, evento_uuid: crypto.randomUUID(), evento: "sei.documento_assinado", entidade: { tipo: "documento", id: "doc-1" },
    dados: { documento_formatado: "0012345", acao: "ASSINATURA", legado: true, assinaturas: [{ nome: "Fiscal", data_hora: "2026-12-01T10:00:00-03:00" }] },
  });
});

Deno.test("retorno acima de 256 KB é recusado (ESQUEMA_INVALIDO)", async () => {
  const d = await exemplo("retorno.sei.descoberta");
  d.dados.unidades = Array.from({ length: 4000 }, (_, i) => ({ id: String(100000 + i), sigla: "NIT/UNIDADE/" + i, descricao: "x".repeat(60) }));
  assertEquals(assertThrows(() => validarRetorno("SEI", d), ErroContrato).codigo, "ESQUEMA_INVALIDO");
});

Deno.test("transporte: pull/ack/pdf validados (limite, status, código, papel)", () => {
  const ack = (it: J) => validarEsquema("transporte.schema.json#/$defs/pedido_ack", { itens: [it] }).ok;
  assert(ack({ evento_uuid: crypto.randomUUID(), status: "ENTREGUE" }));
  assert(!ack({ evento_uuid: crypto.randomUUID(), status: "CONCLUIDO" }));
  assert(!ack({ evento_uuid: crypto.randomUUID(), status: "ADIAR", adiar_segundos: 5 }));
  assert(!ack({ evento_uuid: "x", status: "ENTREGUE" }));
  // DEFEITO-J-3: tentativa do envelope no ack — opcional na leitura (executor anterior), inteira quando vem
  assert(ack({ evento_uuid: crypto.randomUUID(), tentativa: 2, status: "ENTREGUE" }));
  assert(ack({ evento_uuid: crypto.randomUUID(), tentativa: 1001, status: "ADIAR", adiar_segundos: 30 }), "tentativa só cresce: pode passar de 1000");
  assert(!ack({ evento_uuid: crypto.randomUUID(), tentativa: "2", status: "ENTREGUE" }));
  assert(!ack({ evento_uuid: crypto.randomUUID(), tentativa: -1, status: "ENTREGUE" }));
  assert(!ack({ evento_uuid: crypto.randomUUID(), tentativa: 1.5, status: "ENTREGUE" }));
  assert(validarEsquema("transporte.schema.json#/$defs/resposta_ack", { ok: true, aplicados: 0, itens: [{ evento_uuid: crypto.randomUUID(), resultado: "IGNORADO", codigo: "ENTREGA_VENCIDA" }] }).ok);
  assert(!validarEsquema("transporte.schema.json#/$defs/pedido_ack", { itens: [] }).ok);
  assert(!validarEsquema("transporte.schema.json#/$defs/pedido_ack", { itens: Array(101).fill({ evento_uuid: crypto.randomUUID(), status: "ENTREGUE" }) }).ok);
  assert(!validarEsquema("transporte.schema.json#/$defs/pedido_pull", { limite: 101 }).ok);
  assert(!validarEsquema("transporte.schema.json#/$defs/pedido_pull", { limite: 0 }).ok);
  assert(validarEsquema("transporte.schema.json#/$defs/pedido_pull", {}).ok);
  assert(!validarEsquema("transporte.schema.json#/$defs/pedido_pdf", { documento_id: "x", papel: "DEFESA" }).ok);
  assert(!validarEsquema("transporte.schema.json#/$defs/pedido_pdf", { papel: "ATO" }).ok);
});

Deno.test("envelope: a tentativa é o número da entrega e só cresce (cada ADIAR/reserva vencida é outra entrega): passa de 1000 sem sair do contrato", async () => {
  const e = await exemplo("saida.auto.definitivo");
  e.tentativa = 5000;
  assert(validarEnvelopeSaida(e).ok, erros(validarEnvelopeSaida(e)));
  e.tentativa = -1;
  assert(!validarEnvelopeSaida(e).ok);
  e.tentativa = "3";
  assert(!validarEnvelopeSaida(e).ok);
});
