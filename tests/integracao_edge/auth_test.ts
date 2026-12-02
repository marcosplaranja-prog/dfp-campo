// Testes da autenticação dos conectores (supabase/functions/_shared/integracao/auth.ts) com um banco EM MEMÓRIA: ordem das
// verificações (CRITICA E18), replay, janela + medição do relógio, rotação de segredo, 401 sem distinguir conector inexistente,
// 403 por estado/módulo/modo, limite de corpo e resposta assinada. O teste com o banco real está em funcoes_int_test.ts.
import { assert, assertEquals, assertFalse } from "jsr:@std/assert@1";
import { _limparCacheRelogio, autenticarConector, type ClienteRpc, erroDoBanco, responder } from "../../supabase/functions/_shared/integracao/auth.ts";
import { assinarPedido, verificarResposta } from "../../supabase/functions/_shared/integracao/assinatura.ts";

interface ConectorMem {
  existe: boolean;
  ativo: boolean;
  sistema: string;
  modo: string;
  segredo: string | null;
  segredo_anterior: string | null;
  modulo_ativo: boolean;
  janela_s: number;
  tenant_id: string;
  pausado_motivo: string | null;
}
function bancoMem(c: Partial<ConectorMem> = {}) {
  const con: ConectorMem = {
    existe: true, ativo: true, sistema: "ECIDADE", modo: "PULL", segredo: "segredo-atual-ficticio", segredo_anterior: null, modulo_ativo: true,
    janela_s: 300, tenant_id: "municipio-teste", pausado_motivo: null, ...c,
  };
  const nonces = new Set<string>();
  const chamadas: { nome: string; args: Record<string, unknown> }[] = [];
  const admin: ClienteRpc = {
    rpc(nome, args = {}) {
      chamadas.push({ nome, args });
      if (nome === "dfp_srv_integracao_autenticar") {
        return Promise.resolve({ data: con.existe ? { ...con, conector_id: args.p_conector, versao_contrato: 2 } : { existe: false }, error: null });
      }
      if (nome === "dfp_srv_nonce_registrar") {
        const k = String(args.p_nonce);
        const novo = !nonces.has(k);
        nonces.add(k);
        return Promise.resolve({ data: novo, error: null });
      }
      if (nome === "dfp_srv_integracao_relogio") return Promise.resolve({ data: { ok: true }, error: null });
      return Promise.resolve({ data: null, error: { message: "rpc desconhecida " + nome } });
    },
  };
  return { admin, chamadas, con };
}
const URL_FILA = "http://127.0.0.1:8801/functions/v1/integracao-fila/pull";
async function pedido(o: { segredo?: string; corpo?: string; t?: number; nonce?: string; url?: string; metodo?: string; conector?: string; caminhoAssinado?: string } = {}) {
  const corpo = o.corpo ?? '{"limite":5}';
  const url = o.url ?? URL_FILA;
  const cab = await assinarPedido({
    conector: o.conector ?? "con_teste", segredo: o.segredo ?? "segredo-atual-ficticio", metodo: o.metodo ?? "POST",
    caminho: o.caminhoAssinado ?? url, corpo, t: o.t, nonce: o.nonce,
  });
  return new Request(url, { method: o.metodo ?? "POST", headers: { ...cab, "content-type": "application/json" }, body: corpo });
}
const OPC = { corpoMax: 65536, modos: ["PULL" as const] };
async function corpoDe(r: Response) {
  return JSON.parse(await r.text());
}

Deno.test("pedido válido: autentica, registra o nonce (contato) e devolve o contexto; resposta assinada confere no agente", async () => {
  _limparCacheRelogio();
  const b = bancoMem();
  const req = await pedido({ nonce: "Nonce_valido_000001" });
  const r = await autenticarConector(req, b.admin, OPC);
  assert(r.ok);
  if (!r.ok) return;
  assertEquals([r.ctx.conector_id, r.ctx.tenant_id, r.ctx.caminho, r.ctx.corpo, r.ctx.segredo_anterior], ["con_teste", "municipio-teste", "/integracao-fila/pull", '{"limite":5}', false]);
  assert(b.chamadas.some((c) => c.nome === "dfp_srv_nonce_registrar" && c.args.p_nonce === "Nonce_valido_000001"));
  const resp = await responder(r.ctx, 200, { ok: true, eventos: [] });
  const txt = await resp.text();
  const v = await verificarResposta({ segredos: ["segredo-atual-ficticio"], nonce: "Nonce_valido_000001", status: 200, caminho: URL_FILA, corpo: txt, cabecalho: resp.headers.get("X-DFP-Assinatura") });
  assert(v.ok, v.motivo);
  const adulterada = await verificarResposta({ segredos: ["segredo-atual-ficticio"], nonce: "Nonce_valido_000001", status: 200, caminho: URL_FILA, corpo: txt.replace("[]", '[{"x":1}]'), cabecalho: resp.headers.get("X-DFP-Assinatura") });
  assertFalse(adulterada.ok);
});

Deno.test("replay: o mesmo pedido (mesmo nonce) de novo → 401 NONCE_REPETIDO", async () => {
  const b = bancoMem();
  const t = Math.floor(Date.now() / 1000);
  const r1 = await autenticarConector(await pedido({ t, nonce: "Nonce_replay_000001" }), b.admin, OPC);
  assert(r1.ok);
  const r2 = await autenticarConector(await pedido({ t, nonce: "Nonce_replay_000001" }), b.admin, OPC);
  assertFalse(r2.ok);
  if (!r2.ok) {
    assertEquals(r2.resposta.status, 401);
    assertEquals((await corpoDe(r2.resposta)).codigo, "NONCE_REPETIDO");
  }
});

Deno.test("E18: assinatura inválida → 401 sem tocar na tabela de nonces; conector inexistente responde IGUAL", async () => {
  const b = bancoMem();
  const r = await autenticarConector(await pedido({ segredo: "segredo-errado" }), b.admin, OPC);
  assertFalse(r.ok);
  const b2 = bancoMem({ existe: false });
  const r2 = await autenticarConector(await pedido({ conector: "con_inexistente" }), b2.admin, OPC);
  assertFalse(r2.ok);
  if (!r.ok && !r2.ok) {
    assertEquals([r.resposta.status, r2.resposta.status], [401, 401]);
    const [c1, c2] = [await corpoDe(r.resposta), await corpoDe(r2.resposta)];
    assertEquals([c1.codigo, c1.erro], [c2.codigo, c2.erro]);
    assertEquals(c1.codigo, "ASSINATURA_INVALIDA");
    assertEquals(r.resposta.headers.get("X-DFP-Assinatura"), null);
  }
  assertFalse(b.chamadas.some((c) => c.nome === "dfp_srv_nonce_registrar"));
  assertFalse(b2.chamadas.some((c) => c.nome === "dfp_srv_nonce_registrar"));
});

Deno.test("E18: fora da janela (relógio do agente 10 min adiantado) → 401 FORA_DA_JANELA com agora_servidor e desvio gravado", async () => {
  _limparCacheRelogio();
  const b = bancoMem();
  const agora = Math.floor(Date.now() / 1000);
  const r = await autenticarConector(await pedido({ t: agora + 600 }), b.admin, OPC);
  assertFalse(r.ok);
  if (!r.ok) {
    const c = await corpoDe(r.resposta);
    assertEquals([r.resposta.status, c.codigo], [401, "FORA_DA_JANELA"]);
    assert(Math.abs(c.agora_servidor - agora) <= 2 && c.desvio_s >= 598 && c.desvio_s <= 600, JSON.stringify(c));
  }
  const rel = b.chamadas.find((x) => x.nome === "dfp_srv_integracao_relogio");
  assert(rel && Number(rel.args.p_desvio_s) >= 598);
  assertFalse(b.chamadas.some((x) => x.nome === "dfp_srv_nonce_registrar"), "nonce não é gravado fora da janela");
  // assinatura forjada fora da janela: nada é medido
  const b2 = bancoMem();
  const r2 = await autenticarConector(await pedido({ t: agora - 9999, segredo: "forjado" }), b2.admin, OPC);
  assertFalse(r2.ok);
  assertFalse(b2.chamadas.some((x) => x.nome === "dfp_srv_integracao_relogio"));
  // janela configurada no conector (60 s)
  const b3 = bancoMem({ janela_s: 60 });
  assertFalse((await autenticarConector(await pedido({ t: agora - 120 }), b3.admin, OPC)).ok);
});

Deno.test("rotação: o segredo anterior vale (resposta assinada com ele); sem anterior (expirado) → 401", async () => {
  const b = bancoMem({ segredo: "segredo-novo", segredo_anterior: "segredo-antigo" });
  const r = await autenticarConector(await pedido({ segredo: "segredo-antigo" }), b.admin, OPC);
  assert(r.ok);
  if (r.ok) {
    assert(r.ctx.segredo_anterior);
    const resp = await responder(r.ctx, 200, { ok: true });
    assert((await verificarResposta({ segredos: ["segredo-antigo"], nonce: r.ctx.nonce, status: 200, caminho: URL_FILA, corpo: await resp.text(), cabecalho: resp.headers.get("X-DFP-Assinatura") })).ok);
  }
  const b2 = bancoMem({ segredo: "segredo-novo", segredo_anterior: null });
  assertFalse((await autenticarConector(await pedido({ segredo: "segredo-antigo" }), b2.admin, OPC)).ok);
  assert((await autenticarConector(await pedido({ segredo: "segredo-novo" }), b2.admin, OPC)).ok);
});

Deno.test("403: conector inativo, módulo fora do plano, modo/sistema não aceitos pela rota (só depois do HMAC)", async () => {
  for (const [c, codigo] of [[{ ativo: false }, "CONECTOR_INATIVO"], [{ modulo_ativo: false }, "MODULO_INATIVO"], [{ modo: "DIRETO" }, "MODO_NAO_PERMITIDO"],
    [{ modo: "MANUAL" }, "MODO_NAO_PERMITIDO"], [{ sistema: "GENERICO", modo: "PUSH" }, "MODO_NAO_PERMITIDO"]] as [Partial<ConectorMem>, string][]) {
    const b = bancoMem(c);
    const r = await autenticarConector(await pedido(), b.admin, OPC);
    assertFalse(r.ok);
    if (!r.ok) assertEquals([r.resposta.status, (await corpoDe(r.resposta)).codigo], [403, codigo], JSON.stringify(c));
    assertFalse(b.chamadas.some((x) => x.nome === "dfp_srv_nonce_registrar"), "não marca contato de conector recusado");
  }
  // com HMAC errado, o estado do conector não vaza (401, não 403)
  const b = bancoMem({ ativo: false });
  const r = await autenticarConector(await pedido({ segredo: "errado" }), b.admin, OPC);
  if (!r.ok) assertEquals(r.resposta.status, 401);
});

Deno.test("formato: sem cabeçalhos → 401 NAO_AUTENTICADO; GET → 405; corpo grande → 413 (antes de consultar o banco)", async () => {
  const b = bancoMem();
  const semCab = await autenticarConector(new Request(URL_FILA, { method: "POST", body: "{}" }), b.admin, OPC);
  if (!semCab.ok) assertEquals([semCab.resposta.status, (await corpoDe(semCab.resposta)).codigo], [401, "NAO_AUTENTICADO"]);
  const nonceRuim = await autenticarConector(await pedido({ nonce: "curto" }), b.admin, OPC);
  if (!nonceRuim.ok) assertEquals(nonceRuim.resposta.status, 401);
  const get = await autenticarConector(new Request(URL_FILA, { method: "GET" }), b.admin, OPC);
  if (!get.ok) assertEquals(get.resposta.status, 405);
  const grande = await autenticarConector(await pedido({ corpo: JSON.stringify({ x: "a".repeat(70000) }) }), b.admin, OPC);
  if (!grande.ok) assertEquals([grande.resposta.status, (await corpoDe(grande.resposta)).codigo], [413, "CORPO_GRANDE_DEMAIS"]);
  assertEquals(b.chamadas.length, 0);
});

Deno.test("E18: assinatura feita para outra rota (ack) não autentica no retorno", async () => {
  const b = bancoMem();
  const req = await pedido({ url: "http://x/functions/v1/integracao-retorno", caminhoAssinado: "/integracao-fila/ack", corpo: "{}" });
  const r = await autenticarConector(req, b.admin, { corpoMax: 262144, modos: ["PULL", "PUSH"] });
  assertFalse(r.ok);
  if (!r.ok) assertEquals(r.resposta.status, 401);
});

Deno.test("erros do banco → HTTP com o código padronizado (§2.12)", () => {
  assertEquals(erroDoBanco({ message: "DFP: ESQUEMA_INVALIDO: evento_uuid", code: "22023" }), { status: 400, codigo: "ESQUEMA_INVALIDO", mensagem: "evento_uuid" });
  assertEquals(erroDoBanco({ message: "DFP: CONTRATO_VERSAO_NAO_SUPORTADA: o DFP aceita a versão 2", code: "22023" }).codigo, "CONTRATO_VERSAO_NAO_SUPORTADA");
  assertEquals(erroDoBanco({ message: "DFP: documento não pertence ao município do conector", code: "42501" }).status, 403);
  assertEquals(erroDoBanco({ message: "DFP: x", code: "42501" }, "PDF_INDISPONIVEL").codigo, "PDF_INDISPONIVEL");
  assertEquals(erroDoBanco({ message: "connection reset" }).status, 503);
});
