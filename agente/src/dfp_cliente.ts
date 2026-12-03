// Cliente HTTP do agente para as Edge Functions do DFP (contrato v2 — síntese §2.3, CRITICA E18).
//   POST <url>/integracao-fila/pull  · POST <url>/integracao-fila/ack · POST <url>/integracao-retorno · POST <url>/integracao-pdf
// Cada pedido é assinado com o segredo do conector sobre "<t>.<nonce>.<MÉTODO> <caminho>.<corpo>" (assinatura.ts do lote D,
// o MESMO código que o DFP usa para conferir). Cada resposta 2xx precisa vir assinada com o mesmo segredo sobre
// "<t>.<nonce>.RESPOSTA <status> <caminho>.<corpo>": sem isso o agente DESCARTA a resposta (um proxy TLS da prefeitura,
// ou qualquer intermediário, não consegue injetar nem alterar eventos).
// Só conexões de SAÍDA. Não segue redirecionamento. https obrigatório (http só com permitir_http, em teste local).
// HTTPS_PROXY e a CA da prefeitura (DENO_CERT / DENO_TLS_CA_STORE=system) são tratados pelo próprio runtime.
import {
  agoraUnix,
  assinarPedido,
  CABECALHO_AGORA,
  CABECALHO_ASSINATURA,
  CABECALHO_NONCE,
  lerCabecalhoAssinatura,
  verificarResposta,
} from "../../supabase/functions/_shared/integracao/assinatura.ts";
import type { EnvelopeRetorno, ItemAck } from "../../supabase/functions/_shared/integracao/contrato.ts";
import type { Log } from "./log.ts";
import { erroSeguro } from "./log.ts";

export const ROTAS = {
  pull: "/integracao-fila/pull",
  ack: "/integracao-fila/ack",
  retorno: "/integracao-retorno",
  pdf: "/integracao-pdf",
} as const;
export type Rota = typeof ROTAS[keyof typeof ROTAS];

/** Erro de um pedido ao DFP. repetir = vale tentar de novo depois (rede, 5xx, relógio, credencial a corrigir). */
export class ErroDfp extends Error {
  constructor(
    readonly status: number,
    readonly codigo: string,
    mensagem: string,
    readonly extra: { repetir: boolean; desvio_s?: number; agora_servidor?: number; autenticada?: boolean; detalhes?: unknown } = { repetir: true },
  ) {
    super(mensagem);
    this.name = "ErroDfp";
  }
  get repetir(): boolean {
    return this.extra.repetir;
  }
}

export interface OpcoesClienteDfp {
  /** base das funções: https://<projeto>.supabase.co/functions/v1 */
  url: string;
  conector: string;
  /** lido a cada pedido: a recarga (SIGHUP) troca o segredo sem reiniciar */
  segredo: () => string | null;
  tempoLimiteMs?: number;
  permitirHttp?: boolean;
  /** relógio local em ms (testes: relógio adiantado — F13) */
  agora?: () => number;
  fetch?: typeof fetch;
  log?: Log;
  maxRespostaBytes?: number;
}

export interface Desvio {
  /** segundos; positivo = relógio do agente ADIANTADO em relação ao DFP */
  s: number;
  /** medido numa resposta assinada (true) ou no erro 401 sem assinatura (false) */
  autenticado: boolean;
  em: number;
}

export interface RespostaPull {
  ok: boolean;
  eventos: Record<string, unknown>[];
  pausado: boolean;
  motivo_pausa: string | null;
  retidos: number;
}

export interface RespostaAck {
  /** codigo: por que um ack foi ignorado (ENTREGA_VENCIDA, TENTATIVA_AUSENTE, TENTATIVA_INVALIDA) */
  itens: { evento_uuid: string; resultado: string; codigo?: string; status?: string }[];
  aplicados: number;
}

/**
 * Item de ack do agente 2.14: a `tentativa` do envelope é OBRIGATÓRIA (o DFP a aceita opcional só por compatibilidade). Amarra o
 * ack à entrega: o ack atrasado de uma reserva vencida (outro agente já recebeu o evento de novo) volta IGNORADO e não muda nada
 * (DEFEITO-J-3 do teste ponta a ponta).
 */
export type ItemAckAgente = ItemAck & { tentativa: number };

export interface RespostaRetorno {
  ok: boolean;
  resultado: string;
  entrada_id?: number;
  erro?: string;
  resultado_original?: string;
}

export interface RespostaPdf {
  url: string;
  sha256: string | null;
  nome: string;
  assinado: boolean;
  papel: string;
}

async function lerLimitado(res: Response, max: number): Promise<Uint8Array | null> {
  const cl = Number(res.headers.get("content-length") ?? "0");
  if (Number.isFinite(cl) && cl > max) {
    await res.body?.cancel().catch(() => {});
    return null;
  }
  if (!res.body) return new Uint8Array(0);
  const leitor = res.body.getReader();
  const partes: Uint8Array[] = [];
  let total = 0;
  while (true) {
    const { done, value } = await leitor.read();
    if (done) break;
    total += value.byteLength;
    if (total > max) {
      await leitor.cancel().catch(() => {});
      return null;
    }
    partes.push(value);
  }
  const b = new Uint8Array(total);
  let p = 0;
  for (const x of partes) {
    b.set(x, p);
    p += x.byteLength;
  }
  return b;
}

export class ClienteDfp {
  /** último desvio de relógio medido (diagnóstico; CRITICA E18) */
  desvio: Desvio | null = null;
  /** contadores para o diagnóstico */
  readonly contadores = { pedidos: 0, falhas: 0, respostas_rejeitadas: 0 };
  private readonly base: string;

  constructor(private readonly o: OpcoesClienteDfp) {
    const u = new URL(o.url);
    if (u.protocol !== "https:" && !(o.permitirHttp && u.protocol === "http:")) throw new Error("a URL do DFP deve ser https");
    this.base = u.toString().replace(/\/+$/, "");
  }

  private agoraMs(): number {
    return this.o.agora ? this.o.agora() : Date.now();
  }

  /** Pedido assinado; confere a assinatura da resposta. Repete UMA vez, com nonce novo, em NONCE_REPETIDO. */
  private async pedir<T>(rota: Rota, corpo: unknown, tentativa = 1): Promise<T> {
    const texto = JSON.stringify(corpo);
    const segredo = this.o.segredo();
    if (!segredo) throw new ErroDfp(0, "SEM_SEGREDO", "segredo do conector não configurado", { repetir: true });
    const t = Math.floor(this.agoraMs() / 1000);
    const cab = await assinarPedido({ conector: this.o.conector, segredo, metodo: "POST", caminho: rota, corpo: texto, t });
    const ctrl = new AbortController();
    const timer = setTimeout(() => ctrl.abort(), this.o.tempoLimiteMs ?? 30_000);
    this.contadores.pedidos++;
    let res: Response;
    let bytes: Uint8Array | null;
    try {
      res = await (this.o.fetch ?? fetch)(this.base + rota, {
        method: "POST",
        headers: { ...cab, "Content-Type": "application/json; charset=utf-8", "User-Agent": "dfp-agente" },
        body: texto,
        redirect: "manual",
        signal: ctrl.signal,
      });
      bytes = await lerLimitado(res, this.o.maxRespostaBytes ?? 16 * 1024 * 1024);
    } catch (e) {
      this.contadores.falhas++;
      const msg = ctrl.signal.aborted ? "tempo esgotado" : erroSeguro(e);
      throw new ErroDfp(0, "REDE", `DFP inacessível: ${msg}`, { repetir: true });
    } finally {
      clearTimeout(timer);
    }
    if (bytes === null) {
      this.contadores.falhas++;
      throw new ErroDfp(res.status, "RESPOSTA_GRANDE_DEMAIS", "resposta do DFP acima do limite", { repetir: true });
    }
    const corpoResp = new TextDecoder().decode(bytes);
    if (res.status >= 300 && res.status < 400) {
      this.contadores.falhas++;
      throw new ErroDfp(res.status, "REDIRECIONAMENTO", "o DFP respondeu com redirecionamento (confira dfp.url)", { repetir: true });
    }
    const cabAss = res.headers.get(CABECALHO_ASSINATURA);
    let autenticada = false;
    if (cabAss) {
      const v = await verificarResposta({
        segredos: [segredo],
        nonce: cab[CABECALHO_NONCE],
        status: res.status,
        caminho: rota,
        corpo: corpoResp,
        cabecalho: cabAss,
        agora: Math.floor(this.agoraMs() / 1000),
      });
      autenticada = v.ok;
      if (v.ok) {
        const a = lerCabecalhoAssinatura(cabAss);
        if (a) this.desvio = { s: Math.round(this.agoraMs() / 1000 - a.t), autenticado: true, em: this.agoraMs() };
      }
    }
    let json: Record<string, unknown> | null = null;
    try {
      const j = JSON.parse(corpoResp);
      json = j && typeof j === "object" && !Array.isArray(j) ? j : null;
    } catch {
      json = null;
    }
    if (res.status >= 200 && res.status < 300) {
      if (!autenticada) {
        // E18: resposta sem assinatura válida é descartada (possível intermediário alterando a resposta)
        this.contadores.respostas_rejeitadas++;
        this.o.log?.erro("resposta do DFP sem assinatura válida: descartada", { http: res.status, caminho: rota, codigo: "RESPOSTA_NAO_ASSINADA" });
        throw new ErroDfp(res.status, "RESPOSTA_NAO_ASSINADA", "resposta do DFP sem assinatura válida (descartada)", { repetir: true, autenticada: false });
      }
      if (!json) throw new ErroDfp(res.status, "RESPOSTA_INVALIDA", "resposta do DFP não é JSON", { repetir: true, autenticada });
      return json as T;
    }
    this.contadores.falhas++;
    // erro: só os campos do contrato; erros 401 nunca vêm assinados (pedido não autenticado)
    const codigo = typeof json?.codigo === "string" && /^[A-Z_]{2,60}$/.test(json.codigo) ? json.codigo : `HTTP_${res.status}`;
    const agoraServidor = typeof json?.agora_servidor === "number" ? json.agora_servidor : Number(res.headers.get(CABECALHO_AGORA) ?? NaN);
    if (codigo === "NONCE_REPETIDO" && tentativa === 1) return await this.pedir<T>(rota, corpo, 2);
    let desvio: number | undefined;
    if (codigo === "FORA_DA_JANELA" && Number.isFinite(agoraServidor)) {
      desvio = Math.round(this.agoraMs() / 1000 - agoraServidor);
      this.desvio = { s: desvio, autenticado: false, em: this.agoraMs() };
    }
    const repetir = res.status >= 500 || res.status === 401 || res.status === 403 || res.status === 404 || res.status === 429 || res.status === 408;
    throw new ErroDfp(res.status, codigo, `DFP respondeu ${res.status} ${codigo}`, {
      repetir,
      desvio_s: desvio,
      agora_servidor: Number.isFinite(agoraServidor) ? agoraServidor : undefined,
      autenticada,
      detalhes: json?.detalhes,
    });
  }

  async pull(limite: number, agente: { versao: string; pacote_ecidade?: string }): Promise<RespostaPull> {
    const corpo: Record<string, unknown> = { limite, agente: Object.fromEntries(Object.entries(agente).filter(([, v]) => typeof v === "string" && v)) };
    const r = await this.pedir<Record<string, unknown>>(ROTAS.pull, corpo);
    return {
      ok: r.ok === true,
      eventos: Array.isArray(r.eventos) ? r.eventos.filter((x) => x && typeof x === "object") as Record<string, unknown>[] : [],
      pausado: r.pausado === true,
      motivo_pausa: typeof r.motivo_pausa === "string" ? r.motivo_pausa : null,
      retidos: typeof r.retidos === "number" ? r.retidos : 0,
    };
  }

  async ack(itens: ItemAckAgente[]): Promise<RespostaAck> {
    const r = await this.pedir<Record<string, unknown>>(ROTAS.ack, { itens });
    return { itens: Array.isArray(r.itens) ? r.itens as RespostaAck["itens"] : [], aplicados: Number(r.aplicados ?? 0) };
  }

  async retorno(env: EnvelopeRetorno | Record<string, unknown>): Promise<RespostaRetorno> {
    const r = await this.pedir<Record<string, unknown>>(ROTAS.retorno, env);
    return {
      ok: r.ok === true,
      resultado: String(r.resultado ?? ""),
      entrada_id: r.entrada_id as number | undefined,
      erro: r.erro as string | undefined,
      resultado_original: r.resultado_original as string | undefined,
    };
  }

  async pdf(documentoId: string, papel: string): Promise<RespostaPdf> {
    const r = await this.pedir<Record<string, unknown>>(ROTAS.pdf, { documento_id: documentoId, papel });
    if (typeof r.url !== "string") throw new ErroDfp(200, "RESPOSTA_INVALIDA", "integracao-pdf sem url", { repetir: true });
    return {
      url: r.url,
      sha256: typeof r.sha256 === "string" ? r.sha256 : null,
      nome: String(r.nome ?? "documento.pdf"),
      assinado: r.assinado === true,
      papel: String(r.papel ?? papel),
    };
  }

  /** baixa o PDF pela URL assinada (5 min) do Storage: https, sem redirecionamento, com limite de tamanho */
  async baixar(url: string, maxBytes: number): Promise<Uint8Array> {
    const u = new URL(url);
    if (u.protocol !== "https:" && !(this.o.permitirHttp && u.protocol === "http:")) {
      throw new ErroDfp(0, "URL_INSEGURA", "URL do arquivo não é https", { repetir: false });
    }
    const ctrl = new AbortController();
    const timer = setTimeout(() => ctrl.abort(), Math.max(this.o.tempoLimiteMs ?? 30_000, 60_000));
    try {
      const res = await (this.o.fetch ?? fetch)(url, { method: "GET", redirect: "manual", signal: ctrl.signal, headers: { "User-Agent": "dfp-agente" } });
      if (res.status !== 200) {
        await res.body?.cancel().catch(() => {});
        throw new ErroDfp(res.status, `HTTP_${res.status}`, `download do arquivo respondeu ${res.status}`, {
          repetir: res.status >= 500 || res.status === 429,
        });
      }
      const b = await lerLimitado(res, maxBytes);
      if (b === null) throw new ErroDfp(200, "ARQUIVO_GRANDE_DEMAIS", "arquivo acima do limite", { repetir: false });
      return b;
    } catch (e) {
      if (e instanceof ErroDfp) throw e;
      throw new ErroDfp(0, "REDE", `download do arquivo falhou: ${ctrl.signal.aborted ? "tempo esgotado" : erroSeguro(e)}`, { repetir: true });
    } finally {
      clearTimeout(timer);
    }
  }
}

export { agoraUnix };
