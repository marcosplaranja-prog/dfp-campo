// Testes de unidade do despachar-webhooks (classificação das respostas — B11 —, espera com Retry-After, endereço permitido e
// a defesa E6: evento de conector que não é PUSH volta à fila intacto, sem envio e sem gastar tentativa). O envio real a um
// receptor HTTPS local, com o banco, está em funcoes_int_test.ts.
import { assert, assertEquals } from "jsr:@std/assert@1";
import { classificar, enderecoPermitido, esperaRetentativa, tratar } from "../../supabase/functions/despachar-webhooks/index.ts";

Deno.test("classificação das respostas: 2xx/409 entregue; 400/422/3xx definitivo; 401/403 acesso; 404/408/425/429/5xx/rede repete", () => {
  const casos: [number, string][] = [[200, "SUCESSO"], [201, "SUCESSO"], [204, "SUCESSO"], [409, "DUPLICADO"], [400, "DEFINITIVO"], [422, "DEFINITIVO"],
    [405, "DEFINITIVO"], [413, "DEFINITIVO"], [301, "DEFINITIVO"], [302, "DEFINITIVO"], [401, "ACESSO"], [403, "ACESSO"], [404, "TRANSITORIO"],
    [408, "TRANSITORIO"], [425, "TRANSITORIO"], [429, "TRANSITORIO"], [500, "TRANSITORIO"], [502, "TRANSITORIO"], [503, "TRANSITORIO"], [0, "TRANSITORIO"]];
  for (const [s, c] of casos) assertEquals(classificar(s), c, String(s));
});

Deno.test("espera: exponencial com variação, Retry-After (segundos ou data) prevalece se maior, limites de 30 s a 24 h", () => {
  const agora = Date.parse("2026-12-01T12:00:00Z");
  assertEquals(esperaRetentativa(1, null, agora, () => 0.5), 2 * 60_000);
  assertEquals(esperaRetentativa(3, null, agora, () => 0.5), 8 * 60_000);
  assertEquals(esperaRetentativa(20, null, agora, () => 0.5), 360 * 60_000);
  const v = [0, 0.25, 0.75, 1].map((x) => esperaRetentativa(2, null, agora, () => x));
  assert(v[0] < v[1] && v[1] < v[2] && v[2] < v[3] && v[0] >= 0.8 * 4 * 60_000 && v[3] <= 1.2 * 4 * 60_000, JSON.stringify(v));
  assertEquals(esperaRetentativa(1, "900", agora, () => 0.5), 900_000);
  assertEquals(esperaRetentativa(1, "10", agora, () => 0.5), 2 * 60_000);
  assertEquals(esperaRetentativa(1, "Tue, 01 Dec 2026 13:00:00 GMT", agora, () => 0.5), 3600_000);
  assertEquals(esperaRetentativa(1, "9999999", agora, () => 0.5), 24 * 3600_000);
  assertEquals(esperaRetentativa(1, "lixo", agora, () => 0.5), 2 * 60_000);
});

Deno.test("endereço: só https, sem credenciais; rede interna/privada só com DFP_WEBHOOK_REDE_INTERNA=sim", () => {
  assert(enderecoPermitido("https://middleware.prefeitura.exemplo.test/dfp", false).ok);
  for (const u of ["http://middleware.exemplo.test/x", "https://user:senha@exemplo.test/x", "https://localhost/x", "https://127.0.0.1:8806/x",
    "https://10.1.2.3/x", "https://192.168.0.10/x", "https://172.20.0.5/x", "https://169.254.169.254/latest", "https://[::1]/x",
    "https://[fd00::1]/x", "https://db.internal/x", "https://servidor.local/x", "https://0.0.0.0/x", "nao-e-url"]) {
    assert(!enderecoPermitido(u, false).ok, u);
  }
  assert(enderecoPermitido("https://10.1.2.3/x", true).ok);
  assert(!enderecoPermitido("http://10.1.2.3/x", true).ok, "https continua obrigatório");
});

// cliente de serviço em memória: a "reserva" devolve um evento de conector PULL (o que o banco já não faz — defesa E6)
function adminMem(conector: Record<string, unknown>, evento: Record<string, unknown>) {
  const atualizacoes: Record<string, unknown>[] = [];
  const rpcs: string[] = [];
  const consulta = (tabela: string) => {
    const q = {
      _upd: null as Record<string, unknown> | null,
      select() {
        return q;
      },
      eq() {
        return q;
      },
      update(l: Record<string, unknown>) {
        q._upd = l;
        return q;
      },
      maybeSingle() {
        return Promise.resolve({ data: tabela === "dfp_conectores" ? conector : { hmac_secret: "segredo-ficticio" }, error: null });
      },
      then(ok: (v: unknown) => unknown) {
        if (q._upd) atualizacoes.push(q._upd);
        return Promise.resolve({ data: null, error: null }).then(ok);
      },
    };
    return q;
  };
  const admin = {
    rpc(nome: string) {
      rpcs.push(nome);
      if (nome === "dfp_fila_reservar_eventos") return Promise.resolve({ data: [evento], error: null });
      if (nome === "dfp_srv_tem_modulo") return Promise.resolve({ data: true, error: null });
      return Promise.resolve({ data: null, error: null });
    },
    from: consulta,
  };
  return { admin, atualizacoes, rpcs };
}

Deno.test("E6: evento de conector PULL (ou pausado) entregue por engano pela reserva volta a PENDENTE, sem envio e sem gastar tentativa", async () => {
  Deno.env.set("DFP_CRON_SECRET", "cron-ficticio-0001");
  const fetchOriginal = globalThis.fetch;
  let enviados = 0;
  globalThis.fetch = (() => {
    enviados++;
    return Promise.resolve(new Response("ok"));
  }) as typeof fetch;
  try {
    for (const con of [
      { id: "c1", endpoint_url: "https://exemplo.test/x", metodo: "POST", ativo: true, sistema: "ECIDADE", modo: "PULL", pausado_motivo: null },
      { id: "c1", endpoint_url: "https://exemplo.test/x", metodo: "POST", ativo: true, sistema: "SEI", modo: "DIRETO", pausado_motivo: null },
      { id: "c1", endpoint_url: "https://exemplo.test/x", metodo: "POST", ativo: true, sistema: "GENERICO", modo: "PUSH", pausado_motivo: "HTTP 401" },
    ]) {
      const m = adminMem(con, { id: 1, conector_id: "c1", tenant_id: "municipio-teste", evento_tipo: "auto.definitivo", versao: 2, tentativas: 0 });
      const r = await tratar(new Request("http://x/despachar-webhooks", { method: "POST", headers: { "x-dfp-cron-secret": "cron-ficticio-0001" } }), m.admin as never);
      const corpo = await r.json();
      assertEquals(corpo.ignorados, 1, JSON.stringify(con));
      assertEquals(m.atualizacoes.length, 1);
      assertEquals(m.atualizacoes[0].status, "PENDENTE");
      assert(!("tentativas" in m.atualizacoes[0]), "não gasta tentativa");
    }
    assertEquals(enviados, 0);
  } finally {
    globalThis.fetch = fetchOriginal;
  }
  const negado = await tratar(new Request("http://x/despachar-webhooks", { method: "POST", headers: { "x-dfp-cron-secret": "errado" } }), {} as never);
  assertEquals(negado.status, 401);
});
