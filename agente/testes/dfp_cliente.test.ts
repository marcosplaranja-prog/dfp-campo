// Cliente HTTP do agente (CRITICA E18): HMAC com método e rota, nonce novo a cada pedido, resposta assinada obrigatória,
// relógio, sem redirecionamento, https obrigatório.
import { assert, assertEquals, assertRejects, assertThrows } from "@std/assert";
import { verificarPedido } from "../../supabase/functions/_shared/integracao/assinatura.ts";
import { ClienteDfp, ErroDfp } from "../src/dfp_cliente.ts";
import { CONECTOR, DfpFalso, SEGREDO } from "./_dubles.test.ts";

function cliente(dfp: DfpFalso, o: Partial<ConstructorParameters<typeof ClienteDfp>[0]> = {}) {
  return new ClienteDfp({ url: dfp.url, conector: CONECTOR, segredo: () => SEGREDO, permitirHttp: true, tempoLimiteMs: 5000, ...o });
}

Deno.test("pedido assinado sobre método + rota + corpo; a assinatura de um ack não serve num retorno; nonce novo a cada pedido", async () => {
  const dfp = new DfpFalso().iniciar();
  const capt: { cab: Headers; corpo: string; caminho: string }[] = [];
  const c = cliente(dfp, {
    fetch: async (u, init) => {
      capt.push({ cab: new Headers(init!.headers), corpo: String(init!.body), caminho: new URL(String(u)).pathname });
      return await fetch(u, init);
    },
  });
  try {
    await c.ack([{ evento_uuid: crypto.randomUUID(), tentativa: 1, status: "ENTREGUE" }]);
    await c.pull(5, { versao: "1.0.0" });
    const [ack] = capt;
    const ok = await verificarPedido({
      segredos: [SEGREDO],
      nonce: ack.cab.get("X-DFP-Nonce")!,
      metodo: "POST",
      caminho: ack.caminho,
      corpo: ack.corpo,
      cabecalho: ack.cab.get("X-DFP-Assinatura"),
    });
    assertEquals(ok.ok, true);
    const outraRota = await verificarPedido({
      segredos: [SEGREDO],
      nonce: ack.cab.get("X-DFP-Nonce")!,
      metodo: "POST",
      caminho: "/integracao-retorno",
      corpo: ack.corpo,
      cabecalho: ack.cab.get("X-DFP-Assinatura"),
    });
    assertEquals(outraRota.ok, false, "assinatura presa à rota (E18)");
    const nonces = capt.map((x) => x.cab.get("X-DFP-Nonce"));
    assertEquals(new Set(nonces).size, nonces.length);
    assertEquals(capt[0].cab.get("X-DFP-Versao"), "2");
  } finally {
    await dfp.parar();
  }
});

Deno.test("resposta 2xx sem assinatura ou adulterada é DESCARTADA (proxy TLS intermediário); assinada vale e mede o relógio", async () => {
  const dfp = new DfpFalso().iniciar();
  const c = cliente(dfp);
  try {
    dfp.fila.push({ evento_uuid: crypto.randomUUID(), evento: "auto.simular" });
    dfp.falhas.push({ rota: "/integracao-fila/pull", vezes: 1, semAssinatura: true });
    const e1 = await assertRejects(() => c.pull(5, { versao: "1" }), ErroDfp);
    assertEquals(e1.codigo, "RESPOSTA_NAO_ASSINADA");
    dfp.falhas.push({
      rota: "/integracao-fila/pull",
      vezes: 1,
      adulterar: (j) => ({ ...j, eventos: [{ evento_uuid: crypto.randomUUID(), evento: "auto.definitivo", forjado: true }] }),
    });
    const e2 = await assertRejects(() => c.pull(5, { versao: "1" }), ErroDfp);
    assertEquals(e2.codigo, "RESPOSTA_NAO_ASSINADA");
    assertEquals(c.contadores.respostas_rejeitadas, 2);
    const r = await c.pull(5, { versao: "1" });
    assertEquals(r.ok, true);
    assert(c.desvio && c.desvio.autenticado && Math.abs(c.desvio.s) <= 2, JSON.stringify(c.desvio));
  } finally {
    await dfp.parar();
  }
});

Deno.test("relógio 10 min adiantado: 401 FORA_DA_JANELA, desvio calculado pelo agora_servidor (não autenticado); NONCE_REPETIDO repete uma vez com nonce novo", async () => {
  const dfp = new DfpFalso().iniciar();
  try {
    const c = cliente(dfp, { agora: () => Date.now() + 600_000 });
    const e = await assertRejects(() => c.pull(1, { versao: "1" }), ErroDfp);
    assertEquals([e.status, e.codigo, e.repetir], [401, "FORA_DA_JANELA", true]);
    assert(Math.abs((e.extra.desvio_s ?? 0) - 600) <= 2 && c.desvio?.autenticado === false, JSON.stringify(c.desvio));
    // NONCE_REPETIDO: o cliente tenta de novo com outro nonce
    const ok = cliente(dfp);
    dfp.falhas.push({ rota: "/integracao-fila/ack", vezes: 1, status: 401, corpo: { ok: false, codigo: "NONCE_REPETIDO", erro: "x" } });
    const antes = dfp.pedidos.length;
    const r = await ok.ack([{ evento_uuid: crypto.randomUUID(), tentativa: 1, status: "ENTREGUE" }]);
    assertEquals(r.itens[0].resultado, "NAO_ENCONTRADO");
    const dois = dfp.pedidos.slice(antes);
    assertEquals(dois.length, 2);
    assert(dois[0].nonce !== dois[1].nonce);
  } finally {
    await dfp.parar();
  }
});

Deno.test("erros: 503 repete, 400 não; redirecionamento não é seguido; http só com permitir_http; download com limite e https", async () => {
  const dfp = new DfpFalso().iniciar();
  try {
    const c = cliente(dfp);
    dfp.falhas.push({ rota: "/integracao-retorno", vezes: 1, status: 503 });
    const e = await assertRejects(() => c.retorno({ versao: 2 }), ErroDfp);
    assertEquals([e.status, e.repetir], [503, true]);
    dfp.falhas.push({
      rota: "/integracao-retorno",
      vezes: 1,
      status: 400,
      corpo: { ok: false, codigo: "ESQUEMA_INVALIDO", erro: "x", detalhes: [{ caminho: "/dados", mensagem: "m" }] },
    });
    const e4 = await assertRejects(() => c.retorno({ versao: 2 }), ErroDfp);
    assertEquals([e4.status, e4.codigo, e4.repetir], [400, "ESQUEMA_INVALIDO", false]);
    let seguiu = false;
    const red = cliente(dfp, {
      fetch: (u, init) => {
        if (String(u).includes("outro")) seguiu = true;
        assertEquals(init?.redirect, "manual");
        return Promise.resolve(new Response(null, { status: 302, headers: { location: "https://outro.exemplo.test/" } }));
      },
    });
    const er = await assertRejects(() => red.pull(1, { versao: "1" }), ErroDfp);
    assertEquals(er.codigo, "REDIRECIONAMENTO");
    assertEquals(seguiu, false);
    assertThrows(() => new ClienteDfp({ url: "http://dfp.exemplo.test/functions/v1", conector: CONECTOR, segredo: () => SEGREDO }));
    const semHttp = new ClienteDfp({ url: "https://dfp.exemplo.test/functions/v1", conector: CONECTOR, segredo: () => SEGREDO });
    await assertRejects(() => semHttp.baixar("http://arquivos.exemplo.test/x.pdf", 10), ErroDfp, "não é https");
    const grande = cliente(dfp, { fetch: () => Promise.resolve(new Response(new Uint8Array(2048), { status: 200 })) });
    const eg = await assertRejects(() => grande.baixar("http://127.0.0.1/x.pdf", 1024), ErroDfp);
    assertEquals(eg.codigo, "ARQUIVO_GRANDE_DEMAIS");
  } finally {
    await dfp.parar();
  }
});
