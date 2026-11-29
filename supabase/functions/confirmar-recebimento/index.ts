// Edge Function "confirmar-recebimento" (verify_jwt = false; o token de 256 bits do e-mail é a credencial, uso único).
// A página do app (?confirmar=<token>) chama:
//   POST {acao: "consultar", token}  → mostra qual documento é (não grava nada; robôs que abrem links não confirmam)
//   POST {acao: "confirmar", token, nome?} → grava RECEBIMENTO_CONFIRMADO com data, hora, IP e navegador (prova da ciência)
import { cabecalhosCors, clienteServico, ipCliente, json, origemPermitida, sha256Hex } from "../_shared/comum.ts";
import { semControle, tokenFormatoValido } from "../_shared/email_seguro.ts";

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cabecalhosCors(req) });
  if (req.method !== "POST") return json(req, 405, { status: "metodo_invalido" });
  if (!origemPermitida(req)) return json(req, 403, { status: "origem_nao_autorizada" });
  const p = await req.json().catch(() => ({})) as Record<string, unknown>;
  const token = String(p.token ?? "");
  if (!tokenFormatoValido(token)) return json(req, 200, { status: "invalido" });
  const admin = clienteServico();
  const hash = await sha256Hex(token);
  const { data: t } = await admin.from("dfp_comunicacoes_tokens").select("*").eq("token_sha256", hash).maybeSingle();
  if (!t || new Date(t.expira_em) < new Date()) return json(req, 200, { status: "invalido" });
  const { data: doc } = await admin.from("dfp_documentos").select("tipo, numero_doc, codigo_verificacao, razao_social, tenant_id, status_doc")
    .eq("id", t.documento_id).eq("tenant_id", t.tenant_id).maybeSingle();
  const { data: ten } = await admin.from("dfp_tenants").select("nome_municipio, sigla_orgao").eq("id", t.tenant_id).maybeSingle();
  const info = {
    tipo: doc?.tipo, numero: doc?.numero_doc, contribuinte: doc?.razao_social, situacao: doc?.status_doc,
    orgao: `${ten?.sigla_orgao ?? ""} • ${ten?.nome_municipio ?? ""}`, municipio: t.tenant_id, codigo: doc?.codigo_verificacao,
  };
  if (t.usado_em) return json(req, 200, { status: "ja_confirmado", confirmado_em: t.usado_em, ...info });
  if (p.acao !== "confirmar") return json(req, 200, { status: "pendente", ...info });

  // uso único e atômico: só quem mudar usado_em de nulo para agora grava a ciência
  const agora = new Date().toISOString();
  const { data: marcado } = await admin.from("dfp_comunicacoes_tokens").update({ usado_em: agora })
    .eq("token_sha256", hash).is("usado_em", null).select("token_sha256").maybeSingle();
  if (!marcado) return json(req, 200, { status: "ja_confirmado", ...info });
  const { data: ev } = await admin.from("dfp_comunicacoes_eventos").insert({
    tenant_id: t.tenant_id, comunicacao_id: t.comunicacao_id, documento_id: t.documento_id, tipo: "RECEBIMENTO_CONFIRMADO",
    origem: "CONTRIBUINTE", id_externo: `token:${hash.slice(0, 32)}`, ocorrido_em: agora,
    detalhes: { ip: ipCliente(req), navegador: semControle(req.headers.get("user-agent") ?? "", 200), nome_declarado: semControle(p.nome ?? "", 120) },
  }).select("id, hash_registro_sha256").single();
  return json(req, 200, { status: "confirmado", confirmado_em: agora, protocolo: ev?.hash_registro_sha256 ?? null, ...info });
});
