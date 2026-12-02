// Testes da assinatura do contrato v2 (supabase/functions/_shared/integracao/assinatura.ts) — vetores conhecidos (RFC 4231 e
// calculados com o openssl), formato do cabeçalho, caminho canônico, janela, rotação e o vínculo da assinatura ao método e à
// rota (CRITICA E18). Sem rede e sem banco.
import { assert, assertEquals, assertFalse } from "jsr:@std/assert@1";
import {
  assinarPedido,
  assinarPush,
  assinarResposta,
  caminhoCanonico,
  conferirHmac,
  dentroDaJanela,
  hmacHex,
  iguaisTempoConstante,
  lerCabecalhoAssinatura,
  mensagemPedido,
  mensagemPush,
  mensagemResposta,
  novoNonce,
  RE_NONCE,
  sha256Hex,
  uuidDeterministico,
  verificarPedido,
  verificarPush,
  verificarResposta,
} from "../../supabase/functions/_shared/integracao/assinatura.ts";

const SEG = "segredo-ficticio-vetor-0001";
const T = 1764633600; // 2025-12-02T00:00:00Z (fixo)
const NONCE = "Nonce_ficticio_0001";

Deno.test("HMAC-SHA256: vetor do RFC 4231 (caso 2)", async () => {
  assertEquals(await hmacHex("Jefe", "what do ya want for nothing?"), "5bdcc146bf60754e6a042426089575c75a003f089d2739839dec58b964ec3843");
});

Deno.test("vetores conhecidos (openssl dgst -sha256 -hmac): pedido, resposta, push e corpo UTF-8", async () => {
  assertEquals(mensagemPedido(T, NONCE, "post", "/integracao-fila/pull", '{"limite":10}'), `${T}.${NONCE}.POST /integracao-fila/pull.{"limite":10}`);
  assertEquals(await hmacHex(SEG, mensagemPedido(T, NONCE, "POST", "/integracao-fila/pull", '{"limite":10}')),
    "c53ccf0d84493c81c5c4dd106eb9116bf9df496b0de4aa0a62589e249b84100d");
  assertEquals(await hmacHex(SEG, mensagemResposta(T, NONCE, 200, "/integracao-fila/pull", '{"ok":true,"eventos":[]}')),
    "aff921a2a5beb9eb62b5a0a07cee435a45ea803c93d27096fa609765197d83b7");
  assertEquals(await hmacHex(SEG, mensagemPush(T, '{"id":1,"evento":"documento.emitido"}')),
    "bbbbad34d35066eaee56079398ddf486f9079ffed4d7bb159390bca8dbe2f66b");
  assertEquals(await hmacHex(SEG, mensagemPedido(T, NONCE, "POST", "/integracao-retorno", '{"versao":2,"dados":{"nome":"Conceição"}}')),
    "3c6c99b0dd7e49132417217463cc769d17280b5504e728b973e8e2a369d6fe72");
});

Deno.test("conferência cruzada com o openssl (corpo aleatório)", async () => {
  const corpo = JSON.stringify({ x: crypto.randomUUID(), acento: "ação ç ã" });
  const msg = mensagemPedido(T, NONCE, "POST", "/integracao-retorno", corpo);
  const p = new Deno.Command("openssl", { args: ["dgst", "-sha256", "-hmac", SEG], stdin: "piped", stdout: "piped" }).spawn();
  const w = p.stdin.getWriter();
  await w.write(new TextEncoder().encode(msg));
  await w.close();
  const saida = new TextDecoder().decode((await p.output()).stdout).trim().split(" ").pop();
  assertEquals(await hmacHex(SEG, msg), saida);
});

Deno.test("caminho canônico: igual na nuvem, no Kong do servidor próprio e no teste local", () => {
  assertEquals(caminhoCanonico("https://abc.supabase.co/functions/v1/integracao-fila/pull?x=1"), "/integracao-fila/pull");
  assertEquals(caminhoCanonico("http://localhost:8000/functions/v1/integracao-fila/pull/"), "/integracao-fila/pull");
  assertEquals(caminhoCanonico(new URL("http://127.0.0.1:8801/integracao-fila//ack")), "/integracao-fila/ack");
  assertEquals(caminhoCanonico("/integracao-retorno"), "/integracao-retorno");
  assertEquals(caminhoCanonico("integracao-pdf#x"), "/integracao-pdf");
});

Deno.test("cabeçalho: t + até 4 v1; formato errado é recusado (401)", () => {
  assertEquals(lerCabecalhoAssinatura(`t=${T},v1=${"a".repeat(64)}`), { t: T, v1: ["a".repeat(64)] });
  assertEquals(lerCabecalhoAssinatura(`t=${T}, v1=${"A".repeat(64)}, v1=${"b".repeat(64)}, v2=xyz`)?.v1, ["a".repeat(64), "b".repeat(64)]);
  for (const ruim of [null, "", `v1=${"a".repeat(64)}`, `t=${T}`, `t=abc,v1=${"a".repeat(64)}`, `t=${T},v1=${"a".repeat(63)}`,
    `t=${T},t=${T},v1=${"a".repeat(64)}`, `t=${T},` + Array(5).fill(`v1=${"a".repeat(64)}`).join(","), "x".repeat(700)]) {
    assertEquals(lerCabecalhoAssinatura(ruim), null, String(ruim).slice(0, 40));
  }
});

Deno.test("E18: a assinatura cobre método e rota — a de um ack não serve no retorno nem com GET", async () => {
  const corpo = '{"itens":[]}';
  const cab = await assinarPedido({ conector: "con_x", segredo: SEG, metodo: "POST", caminho: "/integracao-fila/ack", corpo, t: T, nonce: NONCE });
  const base = { segredos: [SEG], nonce: NONCE, corpo, cabecalho: cab["X-DFP-Assinatura"], agora: T };
  assert((await verificarPedido({ ...base, metodo: "POST", caminho: "/functions/v1/integracao-fila/ack" })).ok);
  assertEquals((await verificarPedido({ ...base, metodo: "POST", caminho: "/integracao-retorno" })).motivo, "ASSINATURA");
  assertEquals((await verificarPedido({ ...base, metodo: "GET", caminho: "/integracao-fila/ack" })).motivo, "ASSINATURA");
  assertEquals((await verificarPedido({ ...base, metodo: "POST", caminho: "/integracao-fila/ack", corpo: '{"itens":[1]}' })).motivo, "ASSINATURA");
  assertEquals((await verificarPedido({ ...base, metodo: "POST", caminho: "/integracao-fila/ack", nonce: "Outro_nonce_00000001" })).motivo, "ASSINATURA");
});

Deno.test("janela de ±300 s (e configurável); o desvio só é medido com HMAC válido", async () => {
  const corpo = "{}";
  const mk = async (t: number) => (await assinarPedido({ conector: "c", segredo: SEG, metodo: "POST", caminho: "/integracao-pdf", corpo, t, nonce: NONCE }))["X-DFP-Assinatura"];
  const v = (cab: string, agora: number, janelaS?: number, segredos = [SEG]) =>
    verificarPedido({ segredos, nonce: NONCE, metodo: "POST", caminho: "/integracao-pdf", corpo, cabecalho: cab, agora, janelaS });
  assert((await v(await mk(T - 300), T)).ok);
  assert((await v(await mk(T + 300), T)).ok);
  const fora = await v(await mk(T - 301), T);
  assertEquals([fora.ok, fora.motivo, fora.desvio_s], [false, "JANELA", -301]);
  assertEquals((await v(await mk(T + 600), T)).desvio_s, 600);
  assertEquals((await v(await mk(T - 100), T, 60)).motivo, "JANELA");
  const forjada = await v(await mk(T - 9999), T, undefined, ["outro-segredo"]);
  assertEquals([forjada.motivo, forjada.desvio_s], ["ASSINATURA", undefined]);
  assert(dentroDaJanela(T, 300, T + 300) && !dentroDaJanela(T, 300, T + 301));
});

Deno.test("rotação: segredo atual ou anterior conferem (índice informa qual); ausente nunca confere", async () => {
  const msg = "m";
  const hAnt = await hmacHex("anterior", msg);
  assertEquals(await conferirHmac(["atual", "anterior"], msg, [hAnt]), 1);
  assertEquals(await conferirHmac(["atual", null], msg, [hAnt]), -1);
  assertEquals(await conferirHmac(["atual", "anterior"], msg, [await hmacHex("atual", msg)]), 0);
  assertEquals(await conferirHmac([null, null], msg, [await hmacHex("dfp-sem-segredo-configurado-0000000000000000", msg)]), -1);
  assertEquals(await conferirHmac(["", undefined], msg, [await hmacHex("dfp-sem-segredo-configurado-0000000000000000", msg)]), -1);
});

Deno.test("resposta assinada: o agente detecta corpo, status, rota ou nonce alterados (proxy TLS na prefeitura)", async () => {
  const corpo = '{"ok":true,"eventos":[]}';
  const cab = await assinarResposta({ segredo: SEG, nonce: NONCE, status: 200, caminho: "/integracao-fila/pull", corpo, t: T });
  const base = { segredos: [SEG], nonce: NONCE, status: 200, caminho: "https://x.supabase.co/functions/v1/integracao-fila/pull", corpo, cabecalho: cab, agora: T };
  assert((await verificarResposta(base)).ok);
  assertFalse((await verificarResposta({ ...base, corpo: '{"ok":true,"eventos":[{}]}' })).ok);
  assertFalse((await verificarResposta({ ...base, status: 201 })).ok);
  assertFalse((await verificarResposta({ ...base, caminho: "/integracao-fila/ack" })).ok);
  assertFalse((await verificarResposta({ ...base, nonce: "Outro_nonce_00000001" })).ok);
  assertFalse((await verificarResposta({ ...base, cabecalho: null })).ok);
  assertFalse((await verificarResposta({ ...base, agora: T + 301 })).ok);
});

Deno.test("push (formato da 2.13, compatível com hash_equals(hash_hmac('sha256', \"$t.$corpo\", $s), $v1) em PHP)", async () => {
  const corpo = '{"id":1,"evento":"documento.emitido"}';
  const cab = await assinarPush(SEG, corpo, T);
  assertEquals(cab, `t=${T},v1=bbbbad34d35066eaee56079398ddf486f9079ffed4d7bb159390bca8dbe2f66b`);
  assert(await verificarPush(SEG, cab, corpo, 300, T + 10));
  assertFalse(await verificarPush(SEG, cab, corpo, 300, T + 301));
  assertFalse(await verificarPush("outro", cab, corpo, 300, T));
});

Deno.test("nonce: aleatório, no formato aceito pelo banco; comparação em tempo constante", () => {
  const vistos = new Set<string>();
  for (let i = 0; i < 200; i++) {
    const n = novoNonce();
    assert(RE_NONCE.test(n) && !vistos.has(n));
    vistos.add(n);
  }
  assert(iguaisTempoConstante("abc", "abc"));
  assertFalse(iguaisTempoConstante("abc", "abd"));
  assertFalse(iguaisTempoConstante("abc", "abcd"));
  assertFalse(iguaisTempoConstante("", "a"));
});

Deno.test("uuid determinístico (sei-retorno legado): estável, formato RFC 4122, muda com o conteúdo", async () => {
  const a = await uuidDeterministico("x|1");
  assertEquals(a, await uuidDeterministico("x|1"));
  assert(/^[0-9a-f]{8}-[0-9a-f]{4}-5[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/.test(a), a);
  assert(a !== await uuidDeterministico("x|2"));
  assertEquals(await sha256Hex("abc"), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad");
});
