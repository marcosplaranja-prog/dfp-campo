// Apoio dos testes do SEI (tests/sei): simulador em 127.0.0.1 (portas 8821-8829), executor apontado para ele, envelopes v2
// no formato que o banco (migração C) monta e PDFs fictícios. Nada aqui é dado real.
import { criarSimulador, type OpcoesSimulador, type SimuladorSei } from "../../ferramentas/sei-simulador/simulador.ts";
import {
  ClienteSei, type ContratoSei, type EnvelopeComando, type EnvelopeRetorno, ExecutorSei, OperacoesSei, type PreparoInstancia,
} from "../../supabase/functions/_shared/sei/mod.ts";

export const CHAVE = "chave-ficticia-simulador-nit-0001";
export const OCORRIDO = "2026-12-01T10:00:00-03:00";

export interface Ambiente {
  sim: SimuladorSei;
  url: string;
  urlWs: string;
  parar: () => Promise<void>;
}

export async function comSimulador<T>(porta: number, f: (a: Ambiente) => Promise<T>, o: OpcoesSimulador = {}): Promise<T> {
  const sim = criarSimulador(o);
  const s = sim.iniciar(porta);
  try {
    return await f({ sim, url: s.url, urlWs: `${s.url}/sei/ws/SeiWS.php`, parar: s.parar });
  } finally {
    await s.parar();
  }
}

export function cliente(a: Ambiente, o: { chave?: string; contrato?: ContratoSei; tempoLimiteMs?: number; registrar?: ConstructorParameters<typeof ClienteSei>[0]["registrar"] } = {}): ClienteSei {
  return new ClienteSei({
    urlWs: a.urlWs, siglaSistema: "DFP", chaveAcesso: o.chave ?? CHAVE, permitirHttp: true, tempoLimiteMs: o.tempoLimiteMs ?? 2000,
    contrato: o.contrato, registrar: o.registrar,
  });
}

/** PDF fictício de n bytes ("%PDF-1.4" … "%%EOF"), determinístico pela semente */
export function pdfFicticio(n = 2048, semente = 7): Uint8Array {
  const cab = new TextEncoder().encode("%PDF-1.4\n% documento ficticio de teste\n");
  const fim = new TextEncoder().encode("\n%%EOF\n");
  const b = new Uint8Array(Math.max(n, cab.length + fim.length));
  b.set(cab, 0);
  for (let i = cab.length; i < b.length - fim.length; i++) b[i] = (i * 31 + semente * 17) & 0xff;
  b.set(fim, b.length - fim.length);
  return b;
}

export async function sha256(b: Uint8Array): Promise<string> {
  const d = await crypto.subtle.digest("SHA-256", b as BufferSource);
  return Array.from(new Uint8Array(d)).map((x) => x.toString(16).padStart(2, "0")).join("");
}

export function executor(a: Ambiente, o: {
  pdfs?: Map<string, Uint8Array>; ops?: OperacoesSei; instancia?: PreparoInstancia; chave?: string; orgaoSigla?: string; idUnidade?: string;
  tempoLimiteMs?: number; parteBytes?: number;
} = {}): ExecutorSei {
  const ops = o.ops ?? new OperacoesSei(cliente(a, { chave: o.chave, tempoLimiteMs: o.tempoLimiteMs }));
  return new ExecutorSei({
    ops, esperaReconciliacaoMs: 0, siglaSistema: "DFP", instancia: o.instancia, parteBytes: o.parteBytes,
    obterPdf: (doc) => {
      const b = o.pdfs?.get(doc);
      if (!b) return Promise.reject(new Error(`sem PDF de ${doc}`));
      return Promise.resolve({ bytes: b });
    },
    descoberta: {
      baixarWsdl: async () => await (await fetch(`${a.urlWs}?wsdl`)).text(),
      orgaoSigla: o.orgaoSigla ?? "NIT", idUnidade: o.idUnidade ?? "110000001", idOrgao: "11",
    },
  });
}

let seq = 0;
export function uuid(): string {
  return crypto.randomUUID();
}

export function env(evento: string, dados: Record<string, unknown>, documentoId?: string | null, extra: Partial<EnvelopeComando> = {}): EnvelopeComando {
  return {
    versao: 2, evento_uuid: uuid(), evento, ocorrido_em: OCORRIDO, tenant_id: "niteroi-rj", conector_id: "con_sei_teste",
    entidade: documentoId ? { tipo: "documento", id: documentoId, numero: "AI-2026-0001" } : null, sequencia_entidade: documentoId ? ++seq : null,
    chave_idempotencia: `niteroi-rj:${documentoId ?? ""}:${evento}:${seq}`, tentativa: 1, dados, ...extra,
  };
}

/** dados de sei.documento_registrar no formato de app.sei_montar_documento (migração C) */
export function dadosRegistrar(o: {
  documentoId: string; numero?: string; tipo?: string; papel?: string; protocolo?: string | null; tipoSei?: "R" | "G"; sha256?: string; natureza?: "PF" | "PJ";
  nivel?: string; hipotese?: string | null; interessados?: Record<string, unknown>[]; especificacao?: string; limiteInline?: number; serie?: string;
  campos?: Record<string, unknown>; charset?: string; data?: string;
}): Record<string, unknown> {
  const numero = o.numero ?? "AI-2026-0001";
  const tipoSei = o.tipoSei ?? "R";
  const nivel = o.nivel ?? "1";
  const hip = o.hipotese === undefined ? (o.natureza === "PJ" ? "30" : "4") : o.hipotese;
  const marcador = `[DFP tenant=niteroi-rj doc=${o.documentoId}]`;
  const abrir = o.protocolo ? null : {
    id_tipo_procedimento: "100", especificacao: o.especificacao ?? `Auto de Infração ${numero} — Fiscalização de Posturas`,
    assuntos: [{ codigo: "01.02" }], interessados: o.interessados ?? (o.natureza === "PJ" ? [{ nome: "BAR FICTICIO LTDA" }] : []),
    observacao: marcador, nivel_acesso: nivel, id_hipotese_legal: hip,
  };
  return JSON.parse(JSON.stringify({
    schema: "dfp.sei.documento_registrar/2", papel: o.papel ?? "ATO", tipo_sei: tipoSei, estrategia: tipoSei === "G" ? "gerado_bloco_sei" : "externo_assinado_dfp",
    documento: { documento_id: o.documentoId, tipo: o.tipo ?? "AUTO DE INFRAÇÃO", numero, natureza: o.natureza ?? "PF", fiscal: { matricula: "1001", sei_sigla: "fiscal.a" } },
    processo: o.protocolo ? { protocolo: o.protocolo } : { protocolo: null, abrir },
    sei: {
      sigla_sistema: "DFP", id_unidade: "110000001", id_serie: o.serie ?? "501", tipo: tipoSei, numero, data: o.data ?? "01/12/2026",
      descricao: `Auto de Infração ${numero} (DFP Campo)`, nome_arvore: numero, nivel_acesso: nivel, id_hipotese_legal: hip,
      remetente_nome: "Fiscalização de Posturas — DFP Campo", sin_bloqueado: "S", interessados: o.natureza === "PJ" ? [{ nome: "BAR FICTICIO LTDA" }] : [],
      limite_inline_bytes: o.limiteInline ?? 4194304, conteudo_charset: o.charset ?? "UTF-8",
    },
    arquivo: tipoSei === "R" ? { papel: o.papel ?? "ATO", nome: `${numero}.pdf`, sha256: o.sha256, assinado: true } : undefined,
    conteudo: tipoSei === "G" ? { formato: "campos_do_ato", campos: o.campos ?? { relato: "Mesas e cadeiras no passeio público sem licença.", multa: "R$ 1.971,00" } } : undefined,
    bloco: tipoSei === "G" ? { tipo: "A", descricao: "DFP - 01/12/2026 - fiscal.a", unidades_disponibilizacao: ["110000001"], assinante_sigla: "fiscal.a" } : undefined,
    marcador,
  }));
}

export function porEvento(rs: EnvelopeRetorno[], evento: string): EnvelopeRetorno[] {
  return rs.filter((r) => r.evento === evento);
}

export function chamadas(sim: SimuladorSei, op?: string) {
  return sim.estado.chamadas.filter((c) => !op || c.operacao === op);
}
