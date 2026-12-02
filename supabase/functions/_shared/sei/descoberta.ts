// "Testar e descobrir" (síntese §7.11) e teste de contrato do WSDL da instância (CRITICA S1):
//   1. baixa o WSDL da PRÓPRIA instância (…/sei/controlador_ws.php?servico=sei ou …/SeiWS.php?wsdl);
//   2. compara nome, ordem e tipo das partes das operações usadas e os campos que o DFP envia/lê com o contrato de
//      referência (SEI 5.x) → contrato_ok + divergências; a impressão digital canônica (wsdl_sha256) é o que o banco guarda:
//      mudou depois da homologação → homologação revogada (novo aceite);
//   3. com o contrato ok, lista os catálogos (unidades, tipos de processo, séries, hipóteses legais, feriados, extensões,
//      usuários) para a configuração assistida. Na instância regional compartilhada as unidades do órgão do município são
//      marcadas (orgao_sigla) e as dos outros órgãos saem primeiro quando a lista é grande (o banco confere de novo — D1).
// Uma falha numa listagem não derruba a descoberta: vira "falhas". IDs nunca são copiados entre instâncias.
import { enderecoPermitido, enderecoPermitidoResolvido, redeInternaLiberada } from "../integracao/rede.ts";
import { CAMPOS_ESSENCIAIS, CONTRATO_REFERENCIA, OPERACOES_USADAS } from "./contrato_wsdl.ts";
import { ErroSei } from "./cliente.ts";
import { dataSei, type Fuso } from "./datas.ts";
import type { OperacoesSei } from "./operacoes.ts";
import { compararContrato, type ContratoSei, impressaoDigital, lerWsdl, versaoInferida, type WsdlLido } from "./wsdl.ts";

export interface OpcoesBaixarWsdl {
  fetch?: typeof fetch;
  tempoLimiteMs?: number;
  maxBytes?: number;
  permitirHttp?: boolean;
  /** o SEI fica na rede interna (agente do município; servidor próprio com DFP_WEBHOOK_REDE_INTERNA=sim)? Ver cliente.ts */
  redeInterna?: boolean;
}

/** URL do WSDL: a configurada (url_wsdl) ou "<url_ws>?wsdl" */
export function urlDoWsdl(urlWsdl: string | null | undefined, urlWs: string | null | undefined): string {
  if (urlWsdl && String(urlWsdl).trim()) return String(urlWsdl).trim();
  const u = new URL(String(urlWs ?? ""));
  u.search = "wsdl";
  return u.toString();
}

/** baixa o WSDL (https, sem redirecionamento, destino conferido, com limite de tamanho — lido em fluxo — e de tempo) */
export async function baixarWsdl(url: string, o: OpcoesBaixarWsdl = {}): Promise<string> {
  const u = new URL(url);
  if (u.protocol !== "https:" && !(o.permitirHttp && u.protocol === "http:")) throw new Error("o WSDL do SEI deve ser obtido por https");
  if (u.protocol === "https:") {
    // endereço configurado pelo município: sem "rede interna", nada de destino local/privado (SSRF no modo DIRETO)
    const interna = o.redeInterna ?? (o.permitirHttp ? true : redeInternaLiberada());
    const end = o.fetch ? enderecoPermitido(url, interna) : await enderecoPermitidoResolvido(url, interna);
    if (!end.ok) throw new Error(`endereço do WSDL do SEI recusado: ${end.motivo}`);
  }
  const ctrl = new AbortController();
  const t = setTimeout(() => ctrl.abort(), o.tempoLimiteMs ?? 30_000);
  try {
    const res = await (o.fetch ?? fetch)(url, { method: "GET", redirect: "manual", signal: ctrl.signal, headers: { Accept: "text/xml, application/xml" } });
    if (res.status !== 200) {
      await res.body?.cancel().catch(() => {});
      throw new Error(`o servidor do SEI respondeu HTTP ${res.status} ao pedir o WSDL`);
    }
    // leitura em fluxo: para no limite (um endereço errado ou malicioso não enche a memória da função antes da recusa)
    const max = o.maxBytes ?? 4 * 1024 * 1024;
    const declarado = Number(res.headers.get("content-length") ?? "NaN");
    if (Number.isFinite(declarado) && declarado > max) {
      await res.body?.cancel().catch(() => {});
      throw new Error(`WSDL acima do limite (${declarado} bytes)`);
    }
    if (!res.body) return "";
    const leitor = res.body.getReader();
    const partes: Uint8Array[] = [];
    let total = 0;
    for (;;) {
      const { done, value } = await leitor.read();
      if (done) break;
      total += value.length;
      if (total > max) {
        await leitor.cancel().catch(() => {});
        throw new Error(`WSDL acima do limite (${max} bytes)`);
      }
      partes.push(value);
    }
    const buf = new Uint8Array(total);
    let p = 0;
    for (const x of partes) {
      buf.set(x, p);
      p += x.length;
    }
    return new TextDecoder("utf-8").decode(buf);
  } catch (e) {
    if (ctrl.signal.aborted) throw new Error("tempo esgotado ao baixar o WSDL do SEI");
    throw e;
  } finally {
    clearTimeout(t);
  }
}

export interface VerificacaoContrato {
  /** contrato lido do WSDL da instância (use-o no ClienteSei: só manda o que a instância declara) */
  contrato: WsdlLido;
  contrato_ok: boolean;
  /** impressão digital canônica das operações usadas pelo DFP (o "wsdl_sha256" guardado no conector) */
  wsdl_sha256: string;
  /** impressão digital canônica do WSDL inteiro (informativa) */
  wsdl_sha256_completo: string;
  versao_sei: string;
  divergencias: string[];
  avisos: string[];
}

/** teste de contrato (S1) de um WSDL já baixado */
export async function verificarContrato(xml: string, referencia: ContratoSei = CONTRATO_REFERENCIA): Promise<VerificacaoContrato> {
  const w = lerWsdl(xml);
  const cmp = compararContrato(w, referencia, OPERACOES_USADAS, CAMPOS_ESSENCIAIS);
  return {
    contrato: w,
    contrato_ok: cmp.ok,
    wsdl_sha256: await impressaoDigital(w, OPERACOES_USADAS),
    wsdl_sha256_completo: await impressaoDigital(w),
    versao_sei: versaoInferida(w),
    divergencias: cmp.divergencias,
    avisos: cmp.avisos,
  };
}

export interface PreparoInstancia {
  /** contrato a usar nas chamadas (o da instância, se verificado e igual ao homologado; senão o de referência) */
  contrato: ContratoSei;
  verificacao?: VerificacaoContrato;
  /** escrita bloqueada neste ciclo (WSDL mudou depois da verificação, ou não pôde ser conferido) */
  bloqueio?: { codigo: "SEI_CONTRATO_DIVERGENTE" | "SEI_INDISPONIVEL"; motivo: string; adiar_s: number };
}

/**
 * Antes de executar comandos: baixa o WSDL da instância e confere a impressão digital com a verificada no "Testar e
 * descobrir" (config.contrato_wsdl_sha256). Diferente → escrita bloqueada (S1: "o WSDL não pode ser alterado no meio da
 * operação sem novo aceite"). Sem impressão esperada: com `exigirEsperado` (há ESCRITA a executar) a escrita fica bloqueada —
 * quem executa não sabe qual WSDL foi homologado (diário do agente novo ou perdido e DFP sem informar) e não pode conferir;
 * sem `exigirEsperado` (só leitura/descoberta) usa o contrato da instância, se ok.
 */
export async function prepararInstancia(
  o: { xmlWsdl?: string; baixar?: () => Promise<string>; esperadoSha256?: string | null; exigirEsperado?: boolean },
): Promise<PreparoInstancia> {
  let xml = o.xmlWsdl;
  try {
    if (xml === undefined && o.baixar) xml = await o.baixar();
  } catch (e) {
    return { contrato: CONTRATO_REFERENCIA, bloqueio: { codigo: "SEI_INDISPONIVEL", motivo: `não foi possível conferir o WSDL da instância: ${(e as Error).message}`, adiar_s: 300 } };
  }
  if (xml === undefined) return { contrato: CONTRATO_REFERENCIA };
  let v: VerificacaoContrato;
  try {
    v = await verificarContrato(xml);
  } catch (e) {
    return { contrato: CONTRATO_REFERENCIA, bloqueio: { codigo: "SEI_CONTRATO_DIVERGENTE", motivo: `WSDL da instância ilegível: ${(e as Error).message}`, adiar_s: 3600 } };
  }
  const esp = (o.esperadoSha256 ?? "").toLowerCase();
  if (!esp && o.exigirEsperado) {
    return {
      contrato: CONTRATO_REFERENCIA, verificacao: v,
      bloqueio: { codigo: "SEI_CONTRATO_DIVERGENTE", motivo: "impressão do WSDL homologado desconhecida neste executor: rode Testar e descobrir (a escrita no SEI só sai com o WSDL conferido)", adiar_s: 3600 },
    };
  }
  if (esp && esp !== v.wsdl_sha256) {
    return {
      contrato: CONTRATO_REFERENCIA, verificacao: v,
      bloqueio: { codigo: "SEI_CONTRATO_DIVERGENTE", motivo: "o WSDL da instância mudou depois do teste de contrato: rode Testar e descobrir e homologue de novo", adiar_s: 3600 },
    };
  }
  if (!v.contrato_ok) {
    return {
      contrato: CONTRATO_REFERENCIA, verificacao: v,
      bloqueio: { codigo: "SEI_CONTRATO_DIVERGENTE", motivo: "WSDL da instância diverge do contrato do DFP: " + v.divergencias.slice(0, 3).join("; "), adiar_s: 3600 },
    };
  }
  return { contrato: v.contrato, verificacao: v };
}

export interface OpcoesDescoberta {
  /** sigla do órgão do município na instância (ex.: NIT) */
  orgaoSigla?: string | null;
  /** unidade usada nas listagens por unidade (unidade geradora configurada) */
  idUnidade?: string | null;
  /** IdOrgao para listarFeriados */
  idOrgao?: string | null;
  agora?: Date;
  fuso?: Fuso;
  /** tamanho máximo do resultado (JSON) — o retorno ao DFP vai até 256 KB */
  maxBytes?: number;
}

function regexOrgao(sigla: string | null | undefined): RegExp | null {
  const s = String(sigla ?? "").trim().toUpperCase();
  return /^[A-Z][A-Z0-9]{1,9}$/.test(s) ? new RegExp(`^${s}([-/_. ]|$)`, "i") : null;
}

/** executa a descoberta: contrato + catálogos. Devolve os `dados` do retorno sei.descoberta. */
export async function descobrir(ops: OperacoesSei | null, verif: VerificacaoContrato, o: OpcoesDescoberta = {}): Promise<Record<string, unknown>> {
  const falhas: string[] = [];
  const r: Record<string, unknown> = {
    contrato_ok: verif.contrato_ok, wsdl_sha256: verif.wsdl_sha256, wsdl_sha256_completo: verif.wsdl_sha256_completo, versao_sei: verif.versao_sei,
    divergencias: verif.divergencias.slice(0, 50), avisos: verif.avisos.slice(0, 50),
  };
  if (!verif.contrato_ok || !ops) {
    r.ok = false;
    r.falhas = verif.contrato_ok ? ["sem cliente para listar os catálogos"] : ["contrato do WSDL divergente: catálogos não consultados"];
    return r;
  }
  const tentar = async <T>(nome: string, f: () => Promise<T>): Promise<T | undefined> => {
    try {
      return await f();
    } catch (e) {
      const m = e instanceof ErroSei ? `${e.classe}: ${e.message}` : (e as Error).message;
      falhas.push(`${nome}: ${m}`.slice(0, 300));
      return undefined;
    }
  };
  const re = regexOrgao(o.orgaoSigla);
  const unidades = (await tentar("listarUnidades", () => ops.listarUnidades())) ?? [];
  const marcadas = unidades.map((u) => ({ ...u, descricao: u.descricao.slice(0, 200), ...(re && re.test(u.sigla) ? { orgao_sigla: String(o.orgaoSigla).toUpperCase() } : {}) }));
  let idU = o.idUnidade && unidades.some((u) => u.id === o.idUnidade) ? o.idUnidade : null;
  if (!idU && re) idU = unidades.find((u) => re.test(u.sigla))?.id ?? null;
  if (!idU && o.idUnidade) idU = o.idUnidade;
  r.unidade_consultada = idU;
  const agora = o.agora ?? new Date();
  const fuso = o.fuso ?? "America/Sao_Paulo";
  const tipos = await tentar("listarTiposProcedimento", () => ops.listarTiposProcedimento(idU));
  const series = await tentar("listarSeries", () => ops.listarSeries(idU));
  const hip = await tentar("listarHipotesesLegais", () => ops.listarHipotesesLegais(idU, "1"));
  const fer = await tentar("listarFeriados", () => ops.listarFeriados(idU, o.idOrgao ?? null, dataSei(agora, fuso), dataSei(new Date(agora.getTime() + 366 * 86400000), fuso)));
  const ext = await tentar("listarExtensoesPermitidas", () => ops.listarExtensoesPermitidas(idU));
  const usu = idU ? await tentar("listarUsuarios", () => ops.listarUsuarios(idU)) : undefined;
  Object.assign(r, {
    unidades: marcadas, tipos_procedimento: tipos ?? [], series: series ?? [], hipoteses_legais: hip ?? [], feriados: fer ?? [], extensoes: ext ?? [],
    usuarios: usu ?? [],
  });
  // cabe no retorno (256 KB): primeiro saem as unidades dos outros órgãos, depois as listas são cortadas
  const max = o.maxBytes ?? 200_000;
  const tamanho = () => new TextEncoder().encode(JSON.stringify(r)).length;
  if (tamanho() > max && re) {
    const doOrgao = marcadas.filter((u) => "orgao_sigla" in u);
    r.unidades_outras_omitidas = marcadas.length - doOrgao.length;
    r.unidades = doOrgao;
  }
  // ainda grande: corta pela metade a maior lista (até 20 itens cada) até caber
  const cortadas = new Set<string>();
  for (let i = 0; i < 40 && tamanho() > max; i++) {
    const k = ["usuarios", "unidades", "series", "tipos_procedimento", "feriados", "extensoes", "hipoteses_legais"]
      .filter((x) => Array.isArray(r[x]) && (r[x] as unknown[]).length > 20)
      .sort((a, b) => JSON.stringify(r[b]).length - JSON.stringify(r[a]).length)[0];
    if (!k) break;
    const l = r[k] as unknown[];
    r[k] = l.slice(0, Math.max(20, Math.floor(l.length / 2)));
    cortadas.add(k);
  }
  for (const k of cortadas) falhas.push(`${k}: lista cortada para caber no retorno`);
  r.falhas = falhas;
  r.ok = verif.contrato_ok && falhas.filter((f) => !f.includes("lista cortada")).length === 0;
  return r;
}
