// Edge Function "despachar-webhooks" (verify_jwt = false; protegida por DFP_CRON_SECRET).
// Processa a fila dfp_eventos_saida no SERVIDOR: assina com HMAC-SHA256 (segredo nunca vai ao app),
// envia com tempo limite, reenvia com espera exponencial e move para DEAD_LETTER após 8 tentativas.
// Cabeçalho enviado: X-DFP-Assinatura: t=<unix>,v1=<hex(HMAC(segredo, `${t}.${corpo}`))>
// v2.1: a reserva do lote é atômica no banco (dfp_fila_reservar_eventos, FOR UPDATE SKIP LOCKED) e eventos
// presos em ENVIANDO (execução interrompida) voltam sozinhos para a fila após 5 minutos.
import { clienteServico, hmacSha256Hex, iguaisTempoConstante } from "../_shared/comum.ts";

const MAX_TENTATIVAS = 8;
const LOTE = 20;               // 20 × 8 s cabe com folga no tempo máximo de uma execução
const TEMPO_POR_ENVIO_MS = 8000;
const ORCAMENTO_MS = 100_000;  // para de enviar antes do limite da plataforma; o resto volta para a fila

Deno.serve(async (req: Request) => {
  const segredoCron = Deno.env.get("DFP_CRON_SECRET") ?? "";
  if (!segredoCron || !iguaisTempoConstante(req.headers.get("x-dfp-cron-secret") ?? "", segredoCron)) {
    return new Response(JSON.stringify({ error: "não autorizado" }), { status: 401 });
  }
  const inicio = Date.now();
  const admin = clienteServico();
  const { data: eventos, error } = await admin.rpc("dfp_fila_reservar_eventos", { p_lote: LOTE });
  if (error) return new Response(JSON.stringify({ error: error.message }), { status: 500 });

  let enviados = 0, falhas = 0, adiados = 0;
  const moduloPorTenant = new Map<string, boolean>();
  for (const ev of (eventos ?? []) as Record<string, unknown>[]) {
    const agora = () => new Date().toISOString();
    if (Date.now() - inicio > ORCAMENTO_MS) {
      await admin.from("dfp_eventos_saida").update({ status: "PENDENTE", reservado_em: null, atualizado_em: agora() }).eq("id", ev.id);
      adiados++;
      continue;
    }
    // Fase 1 (SaaS): só despacha para município com o módulo API e Webhooks ativo (fail-closed)
    const slug = String(ev.tenant_id ?? "");
    if (!moduloPorTenant.has(slug)) {
      const { data: tem } = await admin.rpc("dfp_srv_tem_modulo", { p_slug: slug, p_feature: "api_webhooks" });
      moduloPorTenant.set(slug, tem === true);
    }
    if (!moduloPorTenant.get(slug)) {
      await admin.from("dfp_eventos_saida").update({ status: "DEAD_LETTER", ultimo_erro: "módulo API e Webhooks inativo no município", atualizado_em: agora() }).eq("id", ev.id);
      falhas++;
      continue;
    }
    const { data: con } = await admin.from("dfp_conectores").select("endpoint_url, metodo, ativo").eq("id", ev.conector_id).maybeSingle();
    const { data: seg } = await admin.from("dfp_conectores_segredos").select("hmac_secret").eq("conector_id", ev.conector_id).maybeSingle();
    if (!con?.ativo || !seg?.hmac_secret) {
      await admin.from("dfp_eventos_saida").update({ status: "DEAD_LETTER", ultimo_erro: "conector inativo ou sem segredo", atualizado_em: agora() }).eq("id", ev.id);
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
      const timer = setTimeout(() => ctrl.abort(), TEMPO_POR_ENVIO_MS);
      const res = await fetch(con.endpoint_url, {
        method: con.metodo || "POST",
        headers: { "Content-Type": "application/json", "X-DFP-Evento": String(ev.evento_tipo), "X-DFP-Id": String(ev.id), "X-DFP-Assinatura": `t=${t},v1=${assinatura}` },
        body: corpo,
        signal: ctrl.signal,
        redirect: "manual",
      });
      clearTimeout(timer);
      httpStatus = res.status;
      if (!res.ok) erro = `HTTP ${res.status}`;
    } catch (e) {
      erro = (e as Error).name === "AbortError" ? "tempo limite" : String((e as Error).message ?? e).slice(0, 200);
    }
    const tentativas = Number(ev.tentativas ?? 0) + 1;
    if (!erro) {
      await admin.from("dfp_eventos_saida").update({ status: "SUCESSO", tentativas, http_status: httpStatus, ultimo_erro: null, reservado_em: null, atualizado_em: agora() }).eq("id", ev.id);
      enviados++;
    } else {
      const morto = tentativas >= MAX_TENTATIVAS;
      const esperaMin = Math.min(360, 2 ** tentativas);
      await admin.from("dfp_eventos_saida").update({
        status: morto ? "DEAD_LETTER" : "PENDENTE", tentativas, http_status: httpStatus || null, ultimo_erro: erro, reservado_em: null,
        proxima_tentativa_em: new Date(Date.now() + esperaMin * 60_000).toISOString(), atualizado_em: agora(),
      }).eq("id", ev.id);
      falhas++;
    }
  }
  return new Response(JSON.stringify({ processados: (eventos ?? []).length, enviados, falhas, adiados }), { headers: { "Content-Type": "application/json" } });
});
