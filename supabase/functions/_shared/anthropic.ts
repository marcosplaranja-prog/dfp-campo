// Provedor de IA Claude (Anthropic) com saída estruturada (JSON Schema).
// Segredo: ANTHROPIC_API_KEY (Edge Functions → Secrets). Modelo: ANTHROPIC_MODEL (padrão claude-opus-5-5).
// Esforço: ANTHROPIC_EFFORT (low|medium|high; padrão medium). Aceita imagens e PDF; áudio não.
import Anthropic from "npm:@anthropic-ai/sdk@1.14.0";
import { ErroHttp } from "./comum.ts";
import type { Esquema, ParteBinaria } from "./gemini.ts";

const CHAVE = Deno.env.get("ANTHROPIC_API_KEY") ?? "";
const MODELO = Deno.env.get("ANTHROPIC_MODEL") ?? "claude-opus-5-5";
const ESFORCO = (Deno.env.get("ANTHROPIC_EFFORT") ?? "medium") as "low" | "medium" | "high";

export const temChaveAnthropic = () => CHAVE !== "";

/** Converte o esquema no formato do Gemini (OBJECT/STRING...) para JSON Schema aceito pelo Claude. */
export function paraJsonSchema(e: Esquema): Record<string, unknown> {
  const tipo = String(e.type ?? "STRING").toLowerCase();
  const out: Record<string, unknown> = { type: tipo };
  if (e.description) out.description = e.description;
  if (Array.isArray(e.enum)) out.enum = e.enum;
  if (tipo === "object") {
    const props = (e.properties ?? {}) as Record<string, Esquema>;
    out.properties = Object.fromEntries(Object.entries(props).map(([k, v]) => [k, paraJsonSchema(v)]));
    out.required = Object.keys(props); // sempre devolve todos os campos (vazios quando não houver dado)
    out.additionalProperties = false;
  }
  if (tipo === "array") out.items = paraJsonSchema((e.items ?? { type: "STRING" }) as Esquema);
  return out;
}

export async function gerarJsonAnthropic<T>(o: {
  sistema: string; texto: string; esquema: Esquema; binarios?: ParteBinaria[]; timeoutMs?: number;
}): Promise<T> {
  if (!CHAVE) throw new ErroHttp(503, "IA não configurada (ANTHROPIC_API_KEY).");
  const conteudo: Anthropic.Beta.BetaContentBlockParam[] = [];
  for (const b of o.binarios ?? []) {
    if (b.mimeType === "application/pdf") {
      conteudo.push({ type: "document", source: { type: "base64", media_type: "application/pdf", data: b.base64 } });
    } else if (/^image\/(jpeg|png|gif|webp)$/.test(b.mimeType)) {
      conteudo.push({ type: "image", source: { type: "base64", media_type: b.mimeType as "image/jpeg", data: b.base64 } });
    } else {
      throw new ErroHttp(415, `Formato não suportado pelo provedor Claude (${b.mimeType}).`);
    }
  }
  conteudo.push({ type: "text", text: o.texto });

  const cliente = new Anthropic({ apiKey: CHAVE, timeout: o.timeoutMs ?? 60000, maxRetries: 2 });
  try {
    const r = await cliente.beta.messages.create({
      model: MODELO,
      max_tokens: 16000,
      system: o.sistema,
      betas: ["server-side-fallback-2026-07-01"],
      fallbacks: "default", // se o modelo recusar por política, a própria API tenta outro modelo
      output_config: { effort: ESFORCO, format: { type: "json_schema", schema: paraJsonSchema(o.esquema) } },
      messages: [{ role: "user", content: conteudo }],
    });
    if (r.stop_reason === "refusal") throw new ErroHttp(422, "A IA recusou este conteúdo. Preencha manualmente.");
    if (r.stop_reason === "max_tokens") throw new ErroHttp(502, "Resposta da IA incompleta. Tente um arquivo menor.");
    const txt = r.content.map((c) => (c.type === "text" ? c.text : "")).join("");
    try { return JSON.parse(txt) as T; } catch { throw new ErroHttp(502, "Resposta da IA fora do formato esperado."); }
  } catch (e) {
    if (e instanceof ErroHttp) throw e;
    if (e instanceof Anthropic.APIConnectionTimeoutError) throw new ErroHttp(504, "Tempo limite da IA excedido.");
    if (e instanceof Anthropic.AuthenticationError) throw new ErroHttp(503, "Chave da IA inválida (ANTHROPIC_API_KEY).");
    if (e instanceof Anthropic.RateLimitError) throw new ErroHttp(503, "IA sobrecarregada no momento. Tente em instantes.");
    if (e instanceof Anthropic.BadRequestError) throw new ErroHttp(502, "Pedido recusado pela IA (formato).");
    if (e instanceof Anthropic.APIError) throw new ErroHttp(503, `IA indisponível (HTTP ${e.status ?? "?"}).`);
    throw new ErroHttp(502, "Erro ao consultar a IA.");
  }
}
