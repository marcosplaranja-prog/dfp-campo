// Edge Function sei-direto (modo DIRETO) com um dublê do cliente de serviço do Supabase (as RPCs do lote A/C) e o simulador
// do SEI. Prova a ordem segura (ack ENTREGUE ANTES de gravar no SEI; leitura sem ack), a parada no acesso negado, o
// orçamento, a trava do WSDL alterado (S1), a recusa de envelope inválido e a autenticação. Porta 8823.
import { assert, assertEquals } from "jsr:@std/assert@1";
import { REFERENCIA_USADO_SHA256 } from "../../supabase/functions/_shared/sei/mod.ts";
import { type AdminSei, processarConector, tratar } from "../../supabase/functions/sei-direto/index.ts";
import { CHAVE, comSimulador, dadosRegistrar, env, pdfFicticio, sha256 } from "./_apoio.ts";

const P = 8823;
const SEGREDO = "segredo-cron-ficticio-de-teste-0001";

interface Dubles {
  admin: AdminSei;
  linha: string[];
  acks: Record<string, unknown>[];
  retornos: Record<string, unknown>[];
  fila: Map<string, unknown[]>;
}

function dubleAdmin(conectores: Record<string, unknown>[], o: { chave?: string | null; pdfs?: Map<string, Uint8Array>; falharRetornoUmaVez?: boolean } = {}): Dubles {
  const linha: string[] = [];
  const acks: Record<string, unknown>[] = [];
  const retornos: Record<string, unknown>[] = [];
  const fila = new Map<string, unknown[]>();
  let falhou = false;
  const admin: AdminSei = {
    rpc(nome, args) {
      linha.push(`rpc:${nome}`);
      const ok = (data: unknown) => Promise.resolve({ data, error: null });
      switch (nome) {
        case "dfp_srv_sei_chave":
          return o.chave === null ? Promise.resolve({ data: null, error: { message: "DFP: chave do SEI só para conector SEI ativo no modo direto" } }) : ok(o.chave ?? CHAVE);
        case "dfp_srv_fila_pull": {
          const l = fila.get(String(args.p_conector)) ?? [];
          fila.set(String(args.p_conector), []);
          return ok(l);
        }
        case "dfp_srv_fila_ack":
          for (const it of args.p_itens as Record<string, unknown>[]) {
            acks.push(it);
            linha.push(`ack:${it.status}:${it.evento_uuid}`);
          }
          return ok({ aplicados: (args.p_itens as unknown[]).length });
        case "dfp_srv_integracao_retorno": {
          if (o.falharRetornoUmaVez && !falhou) {
            falhou = true;
            return Promise.resolve({ data: null, error: { message: "conexão com o banco interrompida" } });
          }
          const env = args.p_envelope as Record<string, unknown>;
          retornos.push(env);
          linha.push(`ret:${env.evento}`);
          return ok({ resultado: "APLICADO" });
        }
        case "dfp_srv_integracao_pdf":
          return ok({ bucket: "dfp-documentos", path: `niteroi-rj/${args.p_documento_id}.pdf`, sha256: "", nome: `${args.p_documento_id}.pdf` });
        case "dfp_srv_conector_pausar":
          linha.push(`pausar:${args.p_conector}:${String(args.p_motivo).slice(0, 60)}`);
          return ok({ pausado: true });
      }
      return Promise.resolve({ data: null, error: { message: `rpc desconhecida ${nome}` } });
    },
    from(_t) {
      const filtros: [string, unknown][] = [];
      const q = {
        eq(c: string, v: unknown) {
          filtros.push([c, v]);
          return q;
        },
        then(ok: (r: { data: unknown; error: null }) => unknown) {
          return Promise.resolve(ok({ data: conectores.filter((c) => filtros.every(([k, v]) => c[k] === v)), error: null }));
        },
      };
      return { select: () => q };
    },
    storage: {
      from: () => ({
        download: (path: string) => {
          const id = path.replace(/^.*\//, "").replace(/\.pdf$/, "");
          const b = o.pdfs?.get(id);
          return Promise.resolve(b ? { data: new Blob([b as BlobPart]), error: null } : { data: null, error: { message: "objeto não encontrado" } });
        },
      }),
    },
  };
  return { admin, linha, acks, retornos, fila };
}

/** fetch que registra na mesma linha do tempo as chamadas ao SEI (operação SOAP ou WSDL) */
function fetchRegistrado(linha: string[]): typeof fetch {
  return async (u, init) => {
    const corpo = typeof init?.body === "string" ? init.body : "";
    const op = /<sei:([A-Za-z]+)[ >]/.exec(corpo)?.[1];
    linha.push(op ? `sei:${op}` : `sei:GET ${new URL(String(u)).search}`);
    return await fetch(u, init);
  };
}

function conector(url: string, extra: Record<string, unknown> = {}) {
  return {
    id: "con_sei_direto", tenant_id: "niteroi-rj", sistema: "SEI", modo: "DIRETO", ativo: true, pausado_motivo: null,
    config: { url_ws: `${url}/sei/ws/SeiWS.php`, sigla_sistema: "DFP", orgao: { sigla: "NIT", id_orgao: "11" }, unidade_geradora: { id: "110000001" },
      contrato_wsdl_sha256: REFERENCIA_USADO_SHA256 },
    ...extra,
  };
}

function pedido(corpo = "", segredo: string | null = SEGREDO, metodo = "POST") {
  const h: Record<string, string> = {};
  if (segredo !== null) h["x-dfp-cron-secret"] = segredo;
  return new Request("http://localhost/sei-direto", { method: metodo, headers: h, body: metodo === "POST" ? corpo : undefined });
}

Deno.env.set("DFP_CRON_SECRET", SEGREDO);

Deno.test("sei-direto: sem o segredo do agendamento → 401; GET → 405", async () => {
  const d = dubleAdmin([]);
  assertEquals((await tratar(pedido("", null), d.admin)).status, 401);
  assertEquals((await tratar(pedido("", "outro"), d.admin)).status, 401);
  const r = await tratar(pedido("", SEGREDO, "GET"), d.admin);
  assertEquals(r.status, 405);
  await r.body?.cancel();
});

Deno.test("sei-direto: escrita confirmada (ack ENTREGUE) ANTES de gravar no SEI; retornos na ordem; leitura sem ack", async () => {
  await comSimulador(P, async (a) => {
    const pdf = pdfFicticio(1500, 31);
    const d = dubleAdmin([conector(a.url)], { pdfs: new Map([["doc_d1", pdf]]) });
    const reg = env("sei.documento_registrar", dadosRegistrar({ documentoId: "doc_d1", sha256: await sha256(pdf) }), "doc_d1");
    const { protocolo } = a.sim.criarProcesso({});
    const ver = env("sei.processo_verificar", { schema: "dfp.sei.processo_verificar/2", motivo: "INFORMADO", protocolo, documento_id: "doc_x", id_unidade: "110000001", sigla_sistema: "DFP" }, null);
    d.fila.set("con_sei_direto", [ver, reg]);
    const r = await tratar(pedido(), d.admin, { fetch: fetchRegistrado(d.linha), permitirHttp: true, esperaReconciliacaoMs: 0, log: () => {} });
    const j = await r.json();
    assertEquals(r.status, 200);
    assertEquals(j.resumos[0].executados, 2);
    const iAck = d.linha.indexOf(`ack:ENTREGUE:${reg.evento_uuid}`), iSei = d.linha.indexOf("sei:gerarProcedimento");
    assert(iAck >= 0 && iSei > iAck, `ack ENTREGUE antes da gravação: ${d.linha.join(" | ")}`);
    assert(!d.linha.includes(`ack:ENTREGUE:${ver.evento_uuid}`), "leitura não precisa de ack ENTREGUE (se cair, a reserva expira e repete sem risco)");
    assertEquals(d.retornos.map((x) => x.evento), ["sei.processo_verificado", "sei.processo_registrado", "sei.documento_registrado"]);
    assertEquals(d.retornos[2].em_resposta_a, reg.evento_uuid);
    assert(d.linha.indexOf("sei:GET ?wsdl") < iSei, "o WSDL da instância é conferido antes de gravar (S1)");
    assert(!JSON.stringify(d.retornos).includes(CHAVE));
  });
});

Deno.test("sei-direto: acesso negado no 1º evento → o resto do lote volta à fila (ADIAR), sem chamar o SEI de novo", async () => {
  await comSimulador(P, async (a) => {
    const pdf = pdfFicticio(900, 32);
    const d = dubleAdmin([conector(a.url)], { chave: "chave-ficticia-errada", pdfs: new Map([["doc_a1", pdf], ["doc_a2", pdf]]) });
    const h = await sha256(pdf);
    const e1 = env("sei.documento_registrar", dadosRegistrar({ documentoId: "doc_a1", sha256: h }), "doc_a1");
    const e2 = env("sei.documento_registrar", dadosRegistrar({ documentoId: "doc_a2", sha256: h }), "doc_a2");
    d.fila.set("con_sei_direto", [e1, e2]);
    await (await tratar(pedido(), d.admin, { fetch: fetchRegistrado(d.linha), permitirHttp: true, esperaReconciliacaoMs: 0, log: () => {} })).json();
    assertEquals(d.retornos.map((x) => [x.evento, (x.dados as Record<string, unknown>).classe]), [["sei.operacao_rejeitada", "ACESSO"]]);
    assertEquals(d.acks.filter((x) => x.evento_uuid === e2.evento_uuid).map((x) => x.status), ["ADIAR"]);
    assertEquals(d.linha.filter((x) => x === "sei:gerarProcedimento").length, 1);
  });
});

Deno.test("sei-direto: orçamento esgotado → tudo volta à fila (ADIAR, sem gastar entrega) e nada vai ao SEI", async () => {
  await comSimulador(P, async (a) => {
    const d = dubleAdmin([conector(a.url)]);
    const e1 = env("sei.processo_verificar", { schema: "dfp.sei.processo_verificar/2", motivo: "POLLING", protocolo: "NIT-050133/000001/2026", id_unidade: "110000001" }, null);
    const e2 = env("sei.andamento_lancar", { schema: "dfp.sei.andamento_lancar/2", protocolo: "NIT-050133/000001/2026", id_unidade: "110000001", id_tarefa: "65", texto: "DFP Campo: teste.", atributos: [{ nome: "DESCRICAO", valor: "DFP Campo: teste." }] }, "doc_o");
    d.fila.set("con_sei_direto", [e1, e2]);
    const r = await processarConector(d.admin, conector(a.url) as never, { fetch: fetchRegistrado(d.linha), permitirHttp: true, log: () => {} }, Date.now() - 1);
    assertEquals([r.puxados, r.executados, r.adiados], [2, 0, 2]);
    assertEquals(d.acks.map((x) => [x.status, x.codigo]), [["ADIAR", "ORCAMENTO"], ["ADIAR", "ORCAMENTO"]]);
    assert(!d.linha.some((x) => x.startsWith("sei:") && !x.startsWith("sei:GET")), "nenhuma operação no SEI");
    const j = await (await tratar(pedido(), d.admin, { fetch: fetchRegistrado(d.linha), permitirHttp: true, orcamentoMs: -1, log: () => {} })).json();
    assertEquals(j.conectores, 0, "nem começa um conector fora do orçamento");
  });
});

Deno.test("sei-direto: WSDL da instância mudou depois da verificação (S1) → escrita ADIADA, sem ack ENTREGUE nem gravação; aviso ao DFP", async () => {
  await comSimulador(P, async (a) => {
    a.sim.definirVariante("campo_opcional_novo");
    const pdf = pdfFicticio(900, 33);
    const d = dubleAdmin([conector(a.url)], { pdfs: new Map([["doc_w1", pdf]]) });
    const e1 = env("sei.documento_registrar", dadosRegistrar({ documentoId: "doc_w1", sha256: await sha256(pdf) }), "doc_w1");
    d.fila.set("con_sei_direto", [e1]);
    await (await tratar(pedido(), d.admin, { fetch: fetchRegistrado(d.linha), permitirHttp: true, log: () => {} })).json();
    assertEquals(d.acks.map((x) => [x.status, x.codigo]), [["ADIAR", "SEI_CONTRATO_DIVERGENTE"]]);
    assertEquals(d.retornos.map((x) => [x.evento, (x.dados as Record<string, unknown>).nao_solicitada]), [["sei.descoberta", true]]);
    assert(!d.linha.some((x) => /^sei:(gerarProcedimento|incluirDocumento)/.test(x)));
  });
});

Deno.test("sei-direto: envelope inválido → ack REJEITADO sem chamar o SEI; retorno que falha é reenviado (mesmo UUID)", async () => {
  await comSimulador(P, async (a) => {
    const d = dubleAdmin([conector(a.url)], { falharRetornoUmaVez: true });
    const ruim = { ...env("sei.processo_verificar", { motivo: "POLLING" }, null), versao: 3 };
    const { protocolo } = a.sim.criarProcesso({});
    const bom = env("sei.processo_verificar", { schema: "dfp.sei.processo_verificar/2", motivo: "POLLING", protocolo, documento_id: "doc_r", id_unidade: "110000001" }, null);
    const semSchema = env("sei.processo_verificar", { motivo: "POLLING", protocolo, documento_id: "doc_r", id_unidade: "110000001" }, null);
    d.fila.set("con_sei_direto", [ruim, semSchema, bom]);
    await (await tratar(pedido(), d.admin, { fetch: fetchRegistrado(d.linha), permitirHttp: true, log: () => {} })).json();
    assertEquals(d.acks.map((x) => [x.status, x.codigo]), [["REJEITADO", "CONTRATO_VERSAO_NAO_SUPORTADA"], ["REJEITADO", "ESQUEMA_INVALIDO"]],
      "versão desconhecida e envelope fora do JSON Schema v2 (o mesmo do agente) recusados");
    assertEquals(d.retornos.map((x) => x.evento), ["sei.processo_verificado"], "a 2ª tentativa do retorno entrou");
    assertEquals(d.linha.filter((x) => x === "rpc:dfp_srv_integracao_retorno").length, 2);
  });
});

Deno.test("sei-direto: conector pausado, de outro modo ou sem chave → nada puxado; filtro por conector no corpo", async () => {
  await comSimulador(P, async (a) => {
    const c1 = conector(a.url, { id: "con_pausado", pausado_motivo: "SEI recusou o acesso" });
    const c2 = conector(a.url, { id: "con_pull", modo: "PULL" });
    const c3 = conector(a.url, { id: "con_ok" });
    const d = dubleAdmin([c1, c2, c3], { chave: null });
    d.fila.set("con_pausado", [env("sei.processo_verificar", { schema: "dfp.sei.processo_verificar/2", motivo: "POLLING", protocolo: "NIT-050133/000009/2026" }, null)]);
    const j = await (await tratar(pedido(JSON.stringify({ conector: "con_ok" })), d.admin, { permitirHttp: true, log: () => {} })).json();
    assertEquals(j.resumos.map((x: Record<string, unknown>) => x.conector), ["con_ok"]);
    assertEquals(j.resumos[0].erros.length, 1, "sem chave: erro registrado e nada puxado");
    assert(!d.linha.includes("rpc:dfp_srv_fila_pull"));
    const j2 = await (await tratar(pedido(), d.admin, { permitirHttp: true, log: () => {} })).json();
    assertEquals(j2.resumos.map((x: Record<string, unknown>) => [x.conector, x.puxados]), [["con_pausado", 0], ["con_ok", 0]]);
  });
});

// ------------------------------------------------------------------------------------------------ revisão da 2.14
Deno.test("sei-direto (SSRF): url_ws/url_wsdl em endereço local, privado ou de metadados → conector PAUSADO com o motivo; nada é puxado, nem a chave é lida, nem o destino é chamado", async () => {
  for (const [campo, url] of [["url_ws", "https://169.254.169.254/sei/ws/SeiWS.php"], ["url_ws", "https://10.0.0.5/sei/ws/SeiWS.php"], ["url_ws", "https://localhost/sei/ws/SeiWS.php"],
    ["url_wsdl", "https://192.168.0.7/sei/controlador_ws.php?servico=sei"]] as const) {
    const c = conector("https://sei.exemplo.test");
    (c.config as Record<string, unknown>)[campo] = url;
    const d = dubleAdmin([c]);
    d.fila.set("con_sei_direto", [env("sei.processo_verificar", { schema: "dfp.sei.processo_verificar/2", motivo: "POLLING", protocolo: "NIT-050133/000009/2026", documento_id: "doc_x", id_unidade: "110000001" }, null)]);
    let chamou = false;
    const f: typeof fetch = () => {
      chamou = true;
      return Promise.reject(new Error("não deveria chamar o destino"));
    };
    const j = await (await tratar(pedido(), d.admin, { fetch: f, log: () => {} })).json();
    assertEquals(chamou, false, url);
    assert(/recusada no modo direto/.test(j.resumos[0].erros[0]), JSON.stringify(j.resumos[0]));
    assertEquals(d.linha.filter((x) => x.startsWith("rpc:")), ["rpc:dfp_srv_conector_pausar"], "só a pausa: nem chave, nem fila");
    assert(d.linha.some((x) => x.startsWith("pausar:con_sei_direto:") && x.includes(campo)), d.linha.join(" | "));
    assertEquals((d.fila.get("con_sei_direto") ?? []).length, 1, "o evento continua na fila do DFP");
  }
});

Deno.test("sei-direto (S1): escrita sem impressão do WSDL homologado (nem no envelope, nem na config) → ADIADA; com a do envelope (vigente no pull), executa", async () => {
  await comSimulador(P, async (a) => {
    const pdf = pdfFicticio(900, 34);
    const c = conector(a.url);
    delete (c.config as Record<string, unknown>).contrato_wsdl_sha256;
    const d = dubleAdmin([c], { pdfs: new Map([["doc_s1", pdf]]) });
    const e1 = env("sei.documento_registrar", dadosRegistrar({ documentoId: "doc_s1", sha256: await sha256(pdf) }), "doc_s1");
    d.fila.set("con_sei_direto", [e1]);
    await (await tratar(pedido(), d.admin, { fetch: fetchRegistrado(d.linha), permitirHttp: true, log: () => {} })).json();
    assertEquals(d.acks.map((x) => [x.status, x.codigo]), [["ADIAR", "SEI_CONTRATO_DIVERGENTE"]], "sem saber qual WSDL foi homologado, nada é gravado");
    assert(!d.linha.some((x) => /^sei:(gerarProcedimento|incluirDocumento)/.test(x)));
    // o DFP informa a impressão vigente no envelope: a escrita sai (ack ENTREGUE antes de gravar)
    const d2 = dubleAdmin([c], { pdfs: new Map([["doc_s1", pdf]]) });
    d2.fila.set("con_sei_direto", [{ ...e1, contrato_wsdl_sha256: REFERENCIA_USADO_SHA256 }]);
    await (await tratar(pedido(), d2.admin, { fetch: fetchRegistrado(d2.linha), permitirHttp: true, log: () => {} })).json();
    assertEquals(d2.acks.map((x) => x.status), ["ENTREGUE"]);
    assert(d2.linha.some((x) => /^sei:(gerarProcedimento|incluirDocumento)/.test(x)), d2.linha.join(" | "));
    // impressão do envelope diferente da instância: bloqueia (prevalece sobre a da config)
    const c3 = conector(a.url);
    const d3 = dubleAdmin([c3], { pdfs: new Map([["doc_s1", pdf]]) });
    d3.fila.set("con_sei_direto", [{ ...e1, contrato_wsdl_sha256: "0".repeat(64) }]);
    await (await tratar(pedido(), d3.admin, { fetch: fetchRegistrado(d3.linha), permitirHttp: true, log: () => {} })).json();
    assertEquals(d3.acks.map((x) => [x.status, x.codigo]), [["ADIAR", "SEI_CONTRATO_DIVERGENTE"]]);
  });
});
