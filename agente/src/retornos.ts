// Montagem dos envelopes de RETORNO v2 (conector → DFP; síntese §2.9) e utilidades comuns aos executores.
// O evento_uuid do retorno é DETERMINÍSTICO (derivado do evento de origem): reenviar o mesmo retorno depois de uma queda é
// inofensivo — o DFP responde IGNORADO_DUPLICADO (caixa de entrada idempotente pelo evento_uuid).
import { deslocamentoDoIso, type Fuso, isoComFuso, uuidDerivado } from "../../supabase/functions/_shared/sei/mod.ts";
import type { EnvelopeRetorno, EnvelopeSaida } from "../../supabase/functions/_shared/integracao/contrato.ts";

export type Envelope = EnvelopeSaida & Record<string, unknown>;

/** fuso do município: o deslocamento do ocorrido_em do envelope (o DFP manda no fuso do município) */
export function fusoDe(env: { ocorrido_em?: unknown } | null | undefined, padrao: Fuso = "America/Sao_Paulo"): Fuso {
  const d = deslocamentoDoIso(typeof env?.ocorrido_em === "string" ? env.ocorrido_em : undefined);
  return d ?? padrao;
}

export interface OpcoesRetorno {
  conector: string;
  /** envelope de origem (null = retorno espontâneo: varredura, diagnóstico) */
  origem: Envelope | null;
  /** posição do retorno entre os do mesmo evento (0, 1, …) ou chave estável do retorno espontâneo */
  indice: number | string;
  evento: string;
  dados: Record<string, unknown>;
  /** documento do DFP a que o retorno se refere (padrão: o da origem) */
  entidadeId?: string | null;
  chave?: string | null;
  versaoExterna?: number | null;
  fuso?: Fuso;
  agora?: Date;
}

export async function montarRetorno(o: OpcoesRetorno): Promise<EnvelopeRetorno> {
  const origemUuid = o.origem?.evento_uuid ?? null;
  const r: EnvelopeRetorno = {
    versao: 2,
    evento_uuid: await uuidDerivado("dfp-agente", o.conector, origemUuid ?? "espontaneo", o.indice, o.evento),
    em_resposta_a: origemUuid,
    evento: o.evento,
    ocorrido_em: isoComFuso(o.agora ?? new Date(), o.fuso ?? fusoDe(o.origem)),
    // sem chaves undefined: o objeto validado é exatamente o JSON enviado
    dados: JSON.parse(JSON.stringify(o.dados ?? {})),
  };
  const ent = o.entidadeId !== undefined ? o.entidadeId : (o.origem?.entidade?.id ?? null);
  r.entidade = ent ? { tipo: "documento", id: ent } : null;
  const chave = o.chave !== undefined ? o.chave : (o.origem?.chave_idempotencia ?? null);
  if (chave) r.chave_idempotencia = chave;
  if (typeof o.versaoExterna === "number" && Number.isInteger(o.versaoExterna) && o.versaoExterna >= 0) r.versao_externa = o.versaoExterna;
  return r;
}

/**
 * Primeiro texto com caractere fora do Latin-1 (U+0100 em diante) num valor JSON — o banco do e-Cidade (LATIN1) recusaria
 * o parâmetro inteiro com 22P05. Devolve o caminho JSON (ex.: /dados/sujeito_passivo/nome) ou null.
 */
export function foraDoLatin1(v: unknown, caminho = ""): string | null {
  if (typeof v === "string") {
    for (const ch of v) if (ch.codePointAt(0)! > 0xff) return caminho || "/";
    return null;
  }
  if (Array.isArray(v)) {
    for (let i = 0; i < v.length; i++) {
      const c = foraDoLatin1(v[i], `${caminho}/${i}`);
      if (c) return c;
    }
    return null;
  }
  if (v && typeof v === "object") {
    for (const [k, x] of Object.entries(v as Record<string, unknown>)) {
      const c = foraDoLatin1(k, `${caminho}/${k}`) ?? foraDoLatin1(x, `${caminho}/${k}`);
      if (c) return c;
    }
  }
  return null;
}
