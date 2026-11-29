// Edge Function "email-eventos" (verify_jwt = false; autenticada pela ASSINATURA do aviso, segredo RESEND_WEBHOOK_SECRET).
// Recebe da Resend os avisos de entrega (entregue, atrasado, devolvido, reclamação, falha) e grava em
// dfp_comunicacoes_eventos (só acrescenta; reenvio do mesmo aviso não duplica). Abertura e clique são ignorados (LGPD).
// Cadastre na Resend: Webhooks → endpoint https://<projeto>.supabase.co/functions/v1/email-eventos
//   eventos: email.sent, email.delivered, email.delivery_delayed, email.bounced, email.complained, email.failed
import { clienteServico } from "../_shared/comum.ts";
import { EVENTOS_PROVEDOR, semControle, verificarAssinaturaSvix } from "../_shared/email_seguro.ts";

const MAX_CORPO = 64 * 1024;
const resp = (status: number, corpo: unknown) => new Response(JSON.stringify(corpo), { status, headers: { "Content-Type": "application/json" } });

Deno.serve(async (req: Request) => {
  if (req.method !== "POST") return resp(405, { error: "método não permitido" });
  const segredo = Deno.env.get("RESEND_WEBHOOK_SECRET") ?? "";
  if (!segredo) return resp(503, { error: "aviso de entrega não configurado" });
  const corpo = await req.text();
  if (corpo.length > MAX_CORPO) return resp(413, { error: "aviso grande demais" });
  const id = req.headers.get("svix-id") ?? "";
  const ok = await verificarAssinaturaSvix(segredo, id, req.headers.get("svix-timestamp") ?? "", corpo, req.headers.get("svix-signature") ?? "");
  if (!ok) return resp(401, { error: "assinatura inválida" });

  let ev: { type?: string; created_at?: string; data?: Record<string, unknown> };
  try { ev = JSON.parse(corpo); } catch { return resp(400, { error: "JSON inválido" }); }
  const tipo = EVENTOS_PROVEDOR[String(ev.type ?? "")];
  if (!tipo) return resp(200, { ignorado: ev.type ?? "" });
  const emailId = semControle(ev.data?.email_id ?? "", 100);
  if (!emailId) return resp(200, { ignorado: "sem email_id" });

  const admin = clienteServico();
  const { data: com } = await admin.from("dfp_comunicacoes").select("id, tenant_id, documento_id")
    .eq("canal", "EMAIL").eq("protocolo_provedor", emailId).maybeSingle();
  if (!com) return resp(200, { ignorado: "comunicação desconhecida" });

  const quando = Date.parse(String(ev.created_at ?? ""));
  const bounce = (ev.data?.bounce ?? {}) as Record<string, unknown>;
  const { error } = await admin.from("dfp_comunicacoes_eventos").insert({
    tenant_id: com.tenant_id, comunicacao_id: com.id, documento_id: com.documento_id, tipo, origem: "PROVEDOR",
    id_externo: `svix:${semControle(id, 100)}`, ocorrido_em: Number.isFinite(quando) ? new Date(quando).toISOString() : new Date().toISOString(),
    detalhes: { tipo_provedor: semControle(ev.type, 40), ...(tipo === "DEVOLVIDO" ? { motivo: semControle(bounce.message ?? bounce.subType ?? "", 200) } : {}) },
  });
  if (error && !/duplicate|unique/i.test(error.message)) return resp(500, { error: "falha ao gravar" });
  return resp(200, { gravado: tipo });
});
