// Edge Function "despachar-webhooks" (verify_jwt = false; protegida por DFP_CRON_SECRET).
// Processa a fila dfp_eventos_saida no SERVIDOR: assina com HMAC-SHA256 (segredo nunca vai ao app),
// envia com tempo limite, reenvia com espera exponencial e move para DEAD_LETTER após 8 tentativas.
// Cabeçalho enviado: X-DFP-Assinatura: t=<unix>,v1=<hex(HMAC(segredo, `${t}.${corpo}`))>
import { clienteServico, hmacSha256Hex } from "../_shared/comum.ts";

const MAX_TENTATIVAS = 8;
const LOTE = 50;

Deno.serve(async (req: Request) => {
  const segredoCron = Deno.env.get("DFP_CRON_SECRET") ?? "";
  if (!segredoCron || req.headers.get("x-dfp-cron-secret") !== segredoCron) {
    return new Response(JSON.stringify({ error: "não autorizado" }), { status: 401 });
  }
  const admin = clienteServico();
  const agora = new Date().toISOString();
  const { data: eventos } = await admin.from("dfp_eventos_saida")
    .select("id, tenant_id, conector_id, evento_tipo, entidade_id, payload, tentativas")
    .eq("status", "PENDENTE").lte("proxima_tentativa_em", agora)
    .order("id", { ascending: true }).limit(LOTE);

  let enviados = 0, falhas = 0;
  for (const ev of eventos ?? []) {
    // Reserva otimista do evento (evita envio duplicado por execuções concorrentes)
    const { data: pego } = await admin.from("dfp_eventos_saida")
      .update({ status: "ENVIANDO", atualizado_em: agora }).eq("id", ev.id).eq("status", "PENDENTE").select("id");
    if (!pego?.length) continue;

    const { data: con } = await admin.from("dfp_conectores").select("endpoint_url, metodo, ativo").eq("id", ev.conector_id).maybeSingle();
    const { data: seg } = await admin.from("dfp_conectores_segredos").select("hmac_secret").eq("conector_id", ev.conector_id).maybeSingle();
    if (!con?.ativo || !seg?.hmac_secret) {
      await admin.from("dfp_eventos_saida").update({ status: "DEAD_LETTER", ultimo_erro: "conector inativo ou sem segredo", atualizado_em: new Date().toISOString() }).eq("id", ev.id);
      falhas++;
      continue;
    }
    const corpo = JSON.stringify({ id: ev.id, evento: ev.evento_tipo, tenant_id: ev.tenant_id, entidade_id: ev.entidade_id, dados: ev.payload });
    const t = Math.floor(Date.now() / 1000);
    const assinatura = await hmacSha256Hex(seg.hmac_secret, `${t}.${corpo}`);
    let httpStatus = 0;
    let erro = "";
    try {
      const ctrl = new AbortController();
      const timer = setTimeout(() => ctrl.abort(), 10000);
      const res = await fetch(con.endpoint_url, {
        method: con.metodo || "POST",
        headers: { "Content-Type": "application/json", "X-DFP-Evento": ev.evento_tipo, "X-DFP-Id": String(ev.id), "X-DFP-Assinatura": `t=${t},v1=${assinatura}` },
        body: corpo,
        signal: ctrl.signal,
      });
      clearTimeout(timer);
      httpStatus = res.status;
      if (!res.ok) erro = `HTTP ${res.status}`;
    } catch (e) {
      erro = (e as Error).name === "AbortError" ? "tempo limite" : String((e as Error).message ?? e).slice(0, 200);
    }
    const tentativas = (ev.tentativas ?? 0) + 1;
    if (!erro) {
      await admin.from("dfp_eventos_saida").update({ status: "SUCESSO", tentativas, http_status: httpStatus, ultimo_erro: null, atualizado_em: new Date().toISOString() }).eq("id", ev.id);
      enviados++;
    } else {
      const morto = tentativas >= MAX_TENTATIVAS;
      const esperaMin = Math.min(360, 2 ** tentativas);
      await admin.from("dfp_eventos_saida").update({
        status: morto ? "DEAD_LETTER" : "PENDENTE", tentativas, http_status: httpStatus || null, ultimo_erro: erro,
        proxima_tentativa_em: new Date(Date.now() + esperaMin * 60_000).toISOString(), atualizado_em: new Date().toISOString(),
      }).eq("id", ev.id);
      falhas++;
    }
  }
  return new Response(JSON.stringify({ processados: (eventos ?? []).length, enviados, falhas }), { headers: { "Content-Type": "application/json" } });
});
