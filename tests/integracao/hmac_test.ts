// PONTA A PONTA — verificação do HMAC do PUSH por um middleware PHP (tests/integracao/verificar_hmac.php):
//   (1) o vetor de referência da RETAGUARDA §6.7 e os casos negativos, no PHP instalado (/usr/bin/php);
//   (2) conferência cruzada: corpos aleatórios (UTF-8) assinados pelo código das Edge Functions (assinarPush) são aceitos pelo
//       PHP; um byte trocado, o segredo errado ou o carimbo fora da janela são recusados;
//   (3) push REAL: banco do DFP + Edge Function despachar-webhooks (real) → HTTPS (127.0.0.1:8836) → middleware PHP
//       (php -S 127.0.0.1:8837 verificar_hmac.php): aceito (200), replay do mesmo X-DFP-Evento-Id → 409 (o DFP trata como
//       entregue, sem duplicar), segredo trocado no município → 401 (o DFP pausa o conector, nada some).
import { assert, assertEquals, assertMatch } from "@std/assert";
import { assinarPush } from "../../supabase/functions/_shared/integracao/assinatura.ts";
import { tratar as despachar } from "../../supabase/functions/despachar-webhooks/index.ts";
import { admin as adminEdge } from "../integracao_edge/_banco.ts";
import { clonarDfp, droparDfp, LIGADO, linha, PORTAS, sqlAssinar } from "./_ambiente.ts";

const PHP = Deno.env.get("DFP_INT_J_PHP") ?? "php";
const SCRIPT = new URL("./verificar_hmac.php", import.meta.url).pathname;
const SEGREDO_PUSH = "segredo-ficticio-push-php-0000000000000000000000000000000000001";

async function php(args: string[], env: Record<string, string> = {}, stdin?: string): Promise<{ code: number; out: string }> {
  const p = new Deno.Command(PHP, { args: [SCRIPT, ...args], env, stdin: stdin === undefined ? "null" : "piped", stdout: "piped", stderr: "piped" }).spawn();
  if (stdin !== undefined) {
    const w = p.stdin.getWriter();
    await w.write(new TextEncoder().encode(stdin));
    await w.close();
  }
  const r = await p.output();
  return { code: r.code, out: new TextDecoder().decode(r.stdout) + new TextDecoder().decode(r.stderr) };
}

Deno.test("HMAC do push no PHP: vetor de referência (§6.7) e casos negativos", async () => {
  const r = await php(["--vetor"]);
  assertEquals(r.code, 0, r.out);
  assertMatch(r.out, /ok - HMAC-SHA256 do vetor = bbbbad34d35066eaee56079398ddf486f9079ffed4d7bb159390bca8dbe2f66b/);
  assertMatch(r.out, /APROVADO: \d+ verificações/);
  // o mesmo cabeçalho sai do código do DFP (Edge Functions)
  assertEquals(
    await assinarPush("segredo-ficticio-vetor-0001", '{"id":1,"evento":"documento.emitido"}', 1764633600),
    "t=1764633600,v1=bbbbad34d35066eaee56079398ddf486f9079ffed4d7bb159390bca8dbe2f66b",
  );
  linha(r.out.trim().split("\n").pop()!);
});

Deno.test("HMAC do push: conferência cruzada DFP (TypeScript) × PHP com corpos aleatórios em UTF-8", async () => {
  const agora = Math.floor(Date.now() / 1000);
  for (let i = 0; i < 6; i++) {
    const seg = `segredo-${crypto.randomUUID()}`;
    const corpo = JSON.stringify({ id: i, evento: "documento.assinado", nome: "Conceição & Açaí — ç ã õ 😀", uuid: crypto.randomUUID() });
    const cab = await assinarPush(seg, corpo, agora);
    const ok = await php(["--verificar"], { DFP_PUSH_SEGREDO: seg, DFP_PUSH_CABECALHO: cab, DFP_PUSH_AGORA: String(agora) }, corpo);
    assertEquals(ok.code, 0, ok.out);
    const ruim = await php(["--verificar"], { DFP_PUSH_SEGREDO: seg, DFP_PUSH_CABECALHO: cab, DFP_PUSH_AGORA: String(agora) }, corpo.replace("ç", "c"));
    assertEquals([ruim.code, JSON.parse(ruim.out).motivo], [1, "ASSINATURA"]);
    const outro = await php(["--verificar"], { DFP_PUSH_SEGREDO: seg + "x", DFP_PUSH_CABECALHO: cab, DFP_PUSH_AGORA: String(agora) }, corpo);
    assertEquals(JSON.parse(outro.out).motivo, "ASSINATURA");
    const tarde = await php(["--verificar"], { DFP_PUSH_SEGREDO: seg, DFP_PUSH_CABECALHO: cab, DFP_PUSH_AGORA: String(agora + 301) }, corpo);
    assertEquals(JSON.parse(tarde.out).motivo, "JANELA");
  }
});

Deno.test({
  name:
    "push REAL: despachar-webhooks (DFP) → HTTPS → middleware PHP confere a assinatura; replay = 409 (entregue, sem duplicar); segredo trocado = 401 (conector pausado)",
  ignore: !LIGADO || !Deno.env.get("DFP_INT_EDGE_DB"),
  sanitizeOps: false,
  sanitizeResources: false,
  async fn(t) {
    const db = Deno.env.get("DFP_INT_EDGE_DB")!;
    const b = await clonarDfp(db);
    const tmp = await Deno.makeTempDir({ prefix: "dfp-j-push-" });
    const registro = `${tmp}/registro.jsonl`;
    let srvPhp: Deno.ChildProcess | null = null;
    const ac = new AbortController();
    let tls: Deno.HttpServer | null = null;
    const envAntes = { cron: Deno.env.get("DFP_CRON_SECRET"), rede: Deno.env.get("DFP_WEBHOOK_REDE_INTERNA") };
    const subirPhp = async (segredo: string) => {
      if (srvPhp) {
        srvPhp.kill("SIGTERM");
        await srvPhp.status;
      }
      srvPhp = new Deno.Command(PHP, {
        args: ["-S", `127.0.0.1:${PORTAS.php}`, SCRIPT],
        env: { DFP_PUSH_SEGREDO: segredo, DFP_PUSH_REGISTRO: registro },
        stdout: "null",
        stderr: "null",
      }).spawn();
      for (let i = 0; i < 50; i++) {
        try {
          const r = await fetch(`http://127.0.0.1:${PORTAS.php}/`, { method: "GET" });
          await r.body?.cancel();
          return;
        } catch {
          await new Promise((x) => setTimeout(x, 100));
        }
      }
      throw new Error("php -S não subiu");
    };
    const rodarDespacho = async () => {
      const r = await despachar(
        new Request("http://127.0.0.1/functions/v1/despachar-webhooks", { method: "POST", headers: { "x-dfp-cron-secret": "cron-ficticio-j-0001" } }),
        adminEdge as never,
      );
      return await r.json();
    };
    const ev = (id: string) =>
      b.json<Record<string, unknown>>(
        `select to_jsonb(e) - 'payload' from public.dfp_eventos_saida e where e.entidade_id = '${id}' and e.conector_id = 'con_j_push' order by e.id desc limit 1`,
      );
    try {
      Deno.env.set("DFP_CRON_SECRET", "cron-ficticio-j-0001");
      Deno.env.set("DFP_WEBHOOK_REDE_INTERNA", "sim"); // middleware dentro da rede da prefeitura (127.0.0.1)
      const cert = `${tmp}/cert.pem`, chave = `${tmp}/chave.pem`;
      const o = await new Deno.Command("openssl", {
        args: [
          "req",
          "-x509",
          "-newkey",
          "rsa:2048",
          "-nodes",
          "-keyout",
          chave,
          "-out",
          cert,
          "-days",
          "1",
          "-subj",
          "/CN=127.0.0.1",
          "-addext",
          "subjectAltName=IP:127.0.0.1",
        ],
        stdout: "null",
        stderr: "null",
      }).output();
      assert(o.success, "certificado do receptor HTTPS");
      // HTTPS na frente do PHP (o servidor embutido do PHP não fala TLS): repassa método, cabeçalhos e corpo intactos
      tls = Deno.serve({
        port: PORTAS.tls,
        hostname: "127.0.0.1",
        cert: await Deno.readTextFile(cert),
        key: await Deno.readTextFile(chave),
        signal: ac.signal,
        onListen() {},
      }, async (req) => {
        const u = new URL(req.url);
        const r = await fetch(`http://127.0.0.1:${PORTAS.php}${u.pathname}`, { method: req.method, headers: req.headers, body: await req.arrayBuffer() });
        return new Response(await r.arrayBuffer(), { status: r.status, headers: r.headers });
      });
      await subirPhp(SEGREDO_PUSH);

      await t.step("conector PUSH (middleware PHP do município) recebe documento.* assinado; o PHP aceita (200) e o evento fica SUCESSO", async () => {
        await b.q(`select teste_agente.mod('niteroi-rj', 'api_webhooks', true)`);
        await b.q(`insert into public.dfp_conectores (id, tenant_id, tipo, nome, sistema, modo, ativo, endpoint_url, eventos, config)
                   values ('con_j_push', 'niteroi-rj', 'WEBHOOK_GENERICO', 'Middleware PHP (teste J)', 'GENERICO', 'PUSH', true, 'https://127.0.0.1:${PORTAS.tls}/dfp', '{documento.*}', '{}')`);
        await b.q(`insert into public.dfp_conectores_segredos (conector_id, hmac_secret) values ('con_j_push', '${SEGREDO_PUSH}')`);
        await b.q(`select teste_j.auto('jh_1', 9991, 'Comercio de Teste DFP Ltda', '99000001000101', 'PJ', 10, 5)`);
        await b.q(sqlAssinar("jh_1", "niteroi-rj/fj/jh_1-assinado.pdf", "e".repeat(64), 5)); // gatilho: documento.assinado
        const e0 = await ev("jh_1");
        assertEquals([e0?.evento_tipo, e0?.status], ["documento.assinado", "PENDENTE"]);
        const r = await rodarDespacho();
        assert(r.entregues >= 1 || r.enviados >= 1, JSON.stringify(r));
        const e1 = await ev("jh_1");
        assertEquals([e1?.status, e1?.http_status], ["SUCESSO", 200], JSON.stringify(e1));
        const linhas = (await Deno.readTextFile(registro)).trim().split("\n").map((l) => JSON.parse(l));
        assertEquals(linhas.length, 1);
        assertEquals([linhas[0].evento, linhas[0].evento_id, linhas[0].segredo], ["documento.assinado", e1?.evento_uuid, "atual"]);
      });

      await t.step(
        "replay: o DFP reenvia o mesmo evento (mesmo X-DFP-Evento-Id) → o PHP responde 409 e o DFP registra como entregue (sem duplicar no município)",
        async () => {
          await b.q(
            `update public.dfp_eventos_saida set status = 'PENDENTE', proxima_tentativa_em = now() where entidade_id = 'jh_1' and conector_id = 'con_j_push'`,
          );
          await rodarDespacho();
          const e = await ev("jh_1");
          assertEquals([e?.status, e?.http_status], ["SUCESSO", 409], JSON.stringify(e));
          assertEquals((await Deno.readTextFile(registro)).trim().split("\n").length, 1, "o município processou o evento uma vez só");
        },
      );

      await t.step("segredo trocado só no município → o PHP recusa (401 ASSINATURA) e o DFP pausa o conector; nada se perde", async () => {
        await subirPhp("segredo-errado-no-municipio-0000000000000000000000000000000000");
        await b.q(`select teste_j.auto('jh_2', 9992, 'Comercio de Teste DFP Ltda', '99000001000101', 'PJ', 10, 5)`);
        await b.q(sqlAssinar("jh_2", "niteroi-rj/fj/jh_2-assinado.pdf", "e".repeat(64), 5));
        await rodarDespacho();
        const e = await ev("jh_2");
        assertEquals(e?.http_status, 401, JSON.stringify(e));
        assert(e?.status !== "SUCESSO", JSON.stringify(e));
        const recusas = (await Deno.readTextFile(`${registro}.recusas`)).trim().split("\n").map((l) => JSON.parse(l).motivo);
        assertEquals(recusas, ["ASSINATURA"]);
        const pausa = await b.q(`select coalesce(pausado_motivo, '') from public.dfp_conectores where id = 'con_j_push'`);
        linha(`push: 200 aceito → replay 409 → segredo trocado 401 (evento ${e?.status}; conector: ${pausa || "não pausado"})`);
        assertMatch(pausa, /401/, "o DFP pausa o conector com o motivo");
        assertEquals(e?.status, "PENDENTE", "o evento volta à fila (não é dado como entregue)");
      });
    } finally {
      ac.abort();
      if (tls) await tls.finished.catch(() => {});
      if (srvPhp) {
        (srvPhp as Deno.ChildProcess).kill("SIGTERM");
        await (srvPhp as Deno.ChildProcess).status;
      }
      if (envAntes.cron === undefined) Deno.env.delete("DFP_CRON_SECRET");
      if (envAntes.rede === undefined) Deno.env.delete("DFP_WEBHOOK_REDE_INTERNA");
      await droparDfp(b);
      await Deno.remove(tmp, { recursive: true }).catch(() => {});
    }
  },
});
