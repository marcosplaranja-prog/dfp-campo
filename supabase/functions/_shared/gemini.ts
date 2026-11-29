// Gateway de IA com saída estruturada (JSON Schema) e tempo limite.
// Provedor escolhido por DFP_IA_PROVEDOR: "anthropic" (Claude), "gemini" ou "simulado"
// (protótipo: respostas de exemplo, nada sai do servidor). "simulado" é recusado em produção.
// Sem DFP_IA_PROVEDOR: usa o que tiver chave (ANTHROPIC_API_KEY, depois GEMINI_API_KEY); sem chave, simulado.
import { AMBIENTE, ErroHttp } from "./comum.ts";
import { simularJson } from "./ia_simulada.ts";
import { gerarJsonAnthropic, temChaveAnthropic } from "./anthropic.ts";

const GEMINI_KEY = Deno.env.get("GEMINI_API_KEY") ?? "";
const MODELO = Deno.env.get("GEMINI_MODEL") ?? "gemini-2.5-flash";

export type Esquema = Record<string, unknown>;

export interface ParteBinaria {
  mimeType: string;
  base64: string;
}

/** Regras comuns a toda chamada: a IA sugere; o servidor público decide. */
export const DIRETRIZES_BASE = `Você apoia fiscais de posturas de uma prefeitura brasileira.
Regras obrigatórias:
- Responda em português do Brasil, em linguagem administrativa clara.
- Use SOMENTE os trechos legais, catálogos e tabelas de valores fornecidos na mensagem. Não cite artigo, lei ou valor que não esteja neles.
- Se os trechos não sustentarem uma conclusão, diga isso explicitamente e deixe o campo vazio em vez de supor.
- Não invente números de documentos, nomes, datas ou valores.
- Sua resposta é uma SUGESTÃO para revisão humana; o enquadramento final é do fiscal responsável.`;

export type Provedor = "anthropic" | "gemini" | "simulado";

export function provedorIa(): Provedor {
  const p = (Deno.env.get("DFP_IA_PROVEDOR") ?? "").toLowerCase().trim();
  if (p === "claude") return "anthropic";
  if (p === "simulado" || p === "gemini" || p === "anthropic") return p;
  if (temChaveAnthropic()) return "anthropic";
  return GEMINI_KEY ? "gemini" : "simulado";
}

/** Áudio: o Claude não recebe áudio; usa o Gemini se houver chave, senão avisa. */
function provedorPara(binarios: ParteBinaria[] | undefined): Provedor {
  const p = provedorIa();
  const temAudio = (binarios ?? []).some((b) => b.mimeType.startsWith("audio/"));
  if (p === "anthropic" && temAudio) {
    if (GEMINI_KEY) return "gemini";
    throw new ErroHttp(415, "Ditado por áudio indisponível com o provedor Claude. Use o ditado do teclado do celular.");
  }
  return p;
}

export async function gerarJson<T = Record<string, unknown>>(opts: {
  acao?: string;
  sistema: string;
  texto: string;
  esquema: Esquema;
  binarios?: ParteBinaria[];
  temperatura?: number;
  timeoutMs?: number;
}): Promise<T> {
  const provedor = provedorPara(opts.binarios);
  if (provedor === "simulado") {
    if (AMBIENTE === "producao") throw new ErroHttp(503, "IA não configurada (ANTHROPIC_API_KEY ou GEMINI_API_KEY). A IA simulada não é permitida em produção.");
    return simularJson(opts.acao ?? "", opts.esquema, opts.texto) as T;
  }
  if (provedor === "anthropic") {
    return gerarJsonAnthropic<T>({ sistema: `${DIRETRIZES_BASE}\n\n${opts.sistema}`, texto: opts.texto,
      esquema: opts.esquema, binarios: opts.binarios, timeoutMs: opts.timeoutMs ?? 60000 });
  }
  if (!GEMINI_KEY) throw new ErroHttp(503, "IA não configurada (GEMINI_API_KEY).");
  const partes: unknown[] = [{ text: opts.texto }];
  for (const b of opts.binarios ?? []) partes.push({ inlineData: { mimeType: b.mimeType, data: b.base64 } });

  const corpo = {
    systemInstruction: { parts: [{ text: `${DIRETRIZES_BASE}\n\n${opts.sistema}` }] },
    contents: [{ role: "user", parts: partes }],
    generationConfig: {
      temperature: opts.temperatura ?? 0.2,
      responseMimeType: "application/json",
      responseSchema: opts.esquema,
    },
  };

  const ctrl = new AbortController();
  const timer = setTimeout(() => ctrl.abort(), opts.timeoutMs ?? 45000);
  try {
    for (let tentativa = 1; tentativa <= 2; tentativa++) {
      const res = await fetch(`https://generativelanguage.googleapis.com/v1beta/models/${MODELO}:generateContent`, {
        method: "POST",
        headers: { "Content-Type": "application/json", "x-goog-api-key": GEMINI_KEY },
        body: JSON.stringify(corpo),
        signal: ctrl.signal,
      });
      if (res.status === 429 || res.status >= 500) {
        if (tentativa === 2) throw new ErroHttp(503, `IA indisponível no momento (HTTP ${res.status}).`);
        await new Promise((r) => setTimeout(r, 1200));
        continue;
      }
      if (!res.ok) throw new ErroHttp(502, `Falha na IA (HTTP ${res.status}).`);
      const dados = await res.json();
      const texto = dados?.candidates?.[0]?.content?.parts?.map((p: { text?: string }) => p.text ?? "").join("") ?? "";
      if (!texto) throw new ErroHttp(502, "A IA não retornou conteúdo (possível bloqueio de segurança).");
      try {
        return JSON.parse(texto) as T;
      } catch {
        throw new ErroHttp(502, "Resposta da IA fora do formato esperado.");
      }
    }
    throw new ErroHttp(503, "IA indisponível.");
  } catch (e) {
    if (e instanceof ErroHttp) throw e;
    if ((e as Error).name === "AbortError") throw new ErroHttp(504, "Tempo limite da IA excedido.");
    throw new ErroHttp(502, "Erro ao consultar a IA.");
  } finally {
    clearTimeout(timer);
  }
}

// Construtores curtos de esquema (formato OpenAPI aceito pelo Gemini)
export const S = {
  str: (description?: string): Esquema => ({ type: "STRING", ...(description ? { description } : {}) }),
  int: (description?: string): Esquema => ({ type: "INTEGER", ...(description ? { description } : {}) }),
  bool: (description?: string): Esquema => ({ type: "BOOLEAN", ...(description ? { description } : {}) }),
  arr: (items: Esquema): Esquema => ({ type: "ARRAY", items }),
  obj: (properties: Record<string, Esquema>, required: string[] = []): Esquema => ({ type: "OBJECT", properties, ...(required.length ? { required } : {}) }),
  enumStr: (values: string[]): Esquema => ({ type: "STRING", enum: values }),
};
