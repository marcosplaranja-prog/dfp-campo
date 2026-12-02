// Cliente SOAP do SeiWS (síntese §7.3): POST em …/sei/ws/SeiWS.php, SOAP 1.1 RPC/encoded, SOAPAction "SeiAction",
// SiglaSistema + IdentificacaoServico (a chave de acesso) como as duas primeiras partes de toda operação.
// Classifica as falhas (sei-ws.md §5.3/§9) em ACESSO | NEGOCIO | INFRA e, sobretudo, separa:
//   - ANTES_DO_ENVIO: certeza de que o SEI não executou (conexão recusada, DNS, certificado recusado, 503/429) → pode repetir;
//   - RESPOSTA: o SEI respondeu de forma definitiva (Fault, 4xx) → nada foi gravado (o SEI desfaz a transação no Fault);
//   - SEM_RESPOSTA: o pedido pode ter chegado e não há resposta definitiva (tempo esgotado, resposta truncada ou ilegível,
//     502/504, conexão caída ou fechada sem o close_notify do TLS) → numa operação NÃO idempotente o resultado é INCERTO
//     (síntese §7.9): nunca repetir sozinho.
// Segurança: a chave nunca vai para log nem para mensagens de erro; nada de redirecionamento (a chave iria a outro host);
// resposta com limite de tamanho; XML lido sem DTD (xml_leitor.ts); url_ws em rede local/privada só com "rede interna"
// (agente do município ou servidor próprio — _shared/integracao/rede.ts). Sem dependências externas: importável fora do Supabase.
import { enderecoPermitido, enderecoPermitidoResolvido, redeInternaLiberada } from "../integracao/rede.ts";
import { CONTRATO_REFERENCIA } from "./contrato_wsdl.ts";
import type { ContratoSei } from "./wsdl.ts";
import { ErroSerializacao, type FaultSoap, lerRespostaSoap, montarPedidoSoap, type ValorSoap } from "./xml.ts";

export type ClasseFalha = "ACESSO" | "NEGOCIO" | "INFRA";
export type FaseFalha = "ANTES_DO_ENVIO" | "RESPOSTA" | "SEM_RESPOSTA";

/** operações que duplicam efeito se repetidas depois de um tempo esgotado (sei-ws.md §6, síntese §7.9) */
export const NAO_IDEMPOTENTES = new Set([
  "gerarProcedimento", "incluirDocumento", "adicionarArquivo", "adicionarConteudoArquivo", "gerarBloco", "lancarAndamento", "enviarProcesso",
  "agendarPublicacao", "enviarEmail", "registrarOuvidoria",
]);

/** operações só de leitura (podem ser repetidas) */
export const LEITURA = new Set([
  "consultarProcedimento", "consultarDocumento", "consultarBloco", "listarAndamentos", "listarUnidades", "listarTiposProcedimento", "listarSeries",
  "listarHipotesesLegais", "listarFeriados", "listarExtensoesPermitidas", "listarUsuarios",
]);

const PADROES_ACESSO = [
  /acesso negado/i, /n[ãa]o (possui|tem) (acesso|permiss)/i, /n[ãa]o (est[áa] |foi )?(liberad|autorizad|habilitad)/i, /chave de acesso/i,
  /identifica[çc][ãa]o (do )?servi[çc]o/i, /(sistema|servi[çc]o)\b.{0,80}\bn[ãa]o (encontrad|cadastrad|localizad)/i,
  /endere[çc]o\b.{0,40}\bn[ãa]o (autorizad|permitid|cadastrad)/i, /\bip\b.{0,40}\bn[ãa]o (autorizad|permitid|liberad)/i, /permiss[ãa]o negada/i,
];
const PADROES_INFRA = [
  /banco de dados/i, /\bdatabase\b/i, /erro (de|na) conex[ãa]o/i, /\bconnection\b/i, /\btimeout\b/i, /tempo (limite|esgotado)/i,
  /indispon[ií]vel/i, /deadlock/i, /lock wait/i, /out of memory/i, /mem[óo]ria insuficiente/i, /internal server error/i, /servi[çc]o temporariamente/i,
];

/** classe de um Fault do SEI (MonteiroTI FaultMapper + ANPD): acesso negado, infraestrutura ou regra de negócio */
export function classificarFault(f: { codigo?: string; mensagem?: string }): ClasseFalha {
  const m = f.mensagem ?? "";
  if (PADROES_ACESSO.some((r) => r.test(m))) return "ACESSO";
  if (PADROES_INFRA.some((r) => r.test(m))) return "INFRA";
  if (!m.trim() && /server/i.test(f.codigo ?? "")) return "INFRA";
  return "NEGOCIO";
}

/** mascara CPF/CNPJ e e-mail em mensagens (log, pendências) */
export function mascararPii(s: string): string {
  return s.replace(/\b\d{3}\.?\d{3}\.?\d{3}-?\d{2}\b/g, "***.***.***-**")
    .replace(/\b\d{2}\.?\d{3}\.?\d{3}\/?\d{4}-?\d{2}\b/g, "**.***.***/****-**")
    .replace(/[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}/g, "***@***");
}

export class ErroSei extends Error {
  constructor(
    public operacao: string,
    public classe: ClasseFalha,
    public fase: FaseFalha,
    mensagem: string,
    public extra: { faultCode?: string; faultString?: string; httpStatus?: number; detalhe?: Record<string, string> } = {},
  ) {
    super(mensagem);
    this.name = "ErroSei";
  }
  /** pode ter sido executado no SEI sem confirmação (só importa nas operações não idempotentes) */
  get semResposta(): boolean {
    return this.fase === "SEM_RESPOSTA";
  }
  /** operação incerta: escrita não idempotente sem resposta definitiva */
  get incerto(): boolean {
    return this.fase === "SEM_RESPOSTA" && NAO_IDEMPOTENTES.has(this.operacao);
  }
  /** seguro repetir agora (leitura, ou escrita que certamente não chegou) */
  get repetivel(): boolean {
    return this.fase === "ANTES_DO_ENVIO" || (LEITURA.has(this.operacao) && this.classe === "INFRA");
  }
  /** Fault de "não encontrado" (processo/documento inexistente ou sigiloso) */
  get naoEncontrado(): boolean {
    return this.fase === "RESPOSTA" && this.classe === "NEGOCIO" && /(n[ãa]o (foi )?encontrad|inexistente|n[ãa]o localizad|not found)/i.test(this.extra.faultString ?? this.message);
  }
}

export interface RegistroChamada {
  operacao: string;
  duracao_ms: number;
  http?: number;
  resultado: "OK" | "FAULT" | "ERRO";
  classe?: ClasseFalha;
  fase?: FaseFalha;
  /** mensagem já mascarada (sem chave, sem CPF) */
  mensagem?: string;
  bytes_pedido: number;
  bytes_resposta?: number;
}

export interface ConfigCliente {
  /** URL de execução (…/sei/ws/SeiWS.php). Só https (http apenas com permitirHttp, para o simulador local) */
  urlWs: string;
  /** SiglaSistema cadastrada em Administração › Sistemas (sensível a maiúsculas) */
  siglaSistema: string;
  /** IdentificacaoServico = chave de acesso do serviço. Nunca registrada. */
  chaveAcesso: string;
  /** contrato da INSTÂNCIA (WSDL verificado); padrão: referência SEI 5.x */
  contrato?: ContratoSei;
  /** tempo limite por chamada (padrão 60 s) */
  tempoLimiteMs?: number;
  /** tamanho máximo da resposta (padrão 16 MiB) */
  maxRespostaBytes?: number;
  /** fetch alternativo (testes, proxy da prefeitura): quem o fornece responde pelo destino (a resolução DNS não é conferida) */
  fetch?: typeof fetch;
  /** só simulador/testes: aceita http e endereço local */
  permitirHttp?: boolean;
  /**
   * O SEI fica na rede interna (agente do município; ou servidor próprio com DFP_WEBHOOK_REDE_INTERNA=sim)? Sem isto — modo
   * DIRETO na nuvem — url_ws em endereço local/privado, ou em nome que resolve para dentro, é recusada (SSRF).
   */
  redeInterna?: boolean;
  /** recebe um registro por chamada (sem chave, sem conteúdo) */
  registrar?: (r: RegistroChamada) => void;
}

/** mensagem do erro de rede com as causas encadeadas (o Deno põe o motivo real em `cause`: "fetch failed" ← "Connection refused") */
function mensagemErroRede(e: unknown): string {
  const partes: string[] = [];
  let x: unknown = e;
  for (let i = 0; x && i < 4; i++) {
    partes.push((x as Error).message ?? String(x));
    x = (x as Error).cause;
  }
  const m = partes.join(" ← ");
  return m.length > 300 ? m.slice(0, 300) + "…" : m;
}

// Fase de uma falha de rede (sem resposta HTTP), pela mensagem do erro. Decide se uma ESCRITA pode ser repetida:
//   ANTES_DO_ENVIO → nada chegou ao SEI (repetir é seguro);  SEM_RESPOSTA → o pedido pode ter sido gravado (INCERTO: reconcilia,
//   nunca repete sozinho — §7.9/S2).
// Regra: só é "antes do envio" o que comprovadamente falhou ao CONECTAR (TCP, DNS, certificado). Conexão fechada, reiniciada
// ou sem close_notify do TLS acontece DEPOIS de o servidor receber o pedido (PHP ou proxy caiu depois de gravar) e fica como
// SEM_RESPOSTA. Na dúvida, SEM_RESPOSTA (lado seguro). As palavras soltas "tls", "ssl", "handshake" e "connection error" não
// servem de critério: aparecem nas duas fases ("peer closed connection without sending TLS close_notify").
const FALHA_AO_CONECTAR_RE = /client error \(Connect\)/i; // hyper/Deno: erro na fase de conexão (TCP + handshake TLS), antes de enviar
const DEPOIS_DO_ENVIO_RE =
  /(SendRequest|close_notify|connection closed|connection reset|reset by peer|broken pipe|os error 104|os error 32|unexpected eof|incomplete message|econnreset|epipe|other side closed|socket hang up|body write)/i;
const ANTES_DO_ENVIO_RE =
  /(connection refused|os error 111|os error 113|dns error|failed to lookup|name or service not known|no address|econnrefused|enotfound|eai_again|ehostunreach|enetunreach|invalid peer certificate|invalid url|unreachable|no route)/i;

/** fase da falha de rede pela mensagem (com as causas encadeadas) */
export function faseDaFalhaDeRede(mensagem: string): "ANTES_DO_ENVIO" | "SEM_RESPOSTA" {
  if (FALHA_AO_CONECTAR_RE.test(mensagem)) return "ANTES_DO_ENVIO";
  if (DEPOIS_DO_ENVIO_RE.test(mensagem)) return "SEM_RESPOSTA";
  return ANTES_DO_ENVIO_RE.test(mensagem) ? "ANTES_DO_ENVIO" : "SEM_RESPOSTA";
}

async function lerCorpoLimitado(res: Response, max: number): Promise<Uint8Array> {
  if (!res.body) return new Uint8Array(0);
  const tam = Number(res.headers.get("content-length") ?? "NaN");
  if (Number.isFinite(tam) && tam > max) {
    await res.body.cancel().catch(() => {});
    throw new Error(`resposta acima do limite (${tam} bytes)`);
  }
  const leitor = res.body.getReader();
  const partes: Uint8Array[] = [];
  let total = 0;
  for (;;) {
    const { done, value } = await leitor.read();
    if (done) break;
    total += value.length;
    if (total > max) {
      await leitor.cancel().catch(() => {});
      throw new Error(`resposta acima do limite (${max} bytes)`);
    }
    partes.push(value);
  }
  const r = new Uint8Array(total);
  let o = 0;
  for (const p of partes) {
    r.set(p, o);
    o += p.length;
  }
  return r;
}

/** decodifica o corpo conforme a declaração XML (UTF-8 por padrão; ISO-8859-1/windows-1252 se declarado) */
export function decodificarXml(bytes: Uint8Array, contentType?: string | null): string {
  const inicio = new TextDecoder("latin1").decode(bytes.subarray(0, 200));
  const m = /encoding\s*=\s*["']([A-Za-z0-9_.:-]+)["']/.exec(inicio) ?? /charset\s*=\s*"?([A-Za-z0-9_.:-]+)/i.exec(contentType ?? "");
  const cs = (m?.[1] ?? "utf-8").toLowerCase();
  const rotulo = /^(iso-?8859-?1|latin-?1|windows-1252|cp1252)$/.test(cs) ? "windows-1252" : "utf-8";
  return new TextDecoder(rotulo).decode(bytes);
}

export class ClienteSei {
  readonly contrato: ContratoSei;
  private readonly cfg: ConfigCliente;
  private readonly redeInterna: boolean;
  /** resultado da conferência do destino (com DNS), válido por 60 s */
  private destino: { ate: number; motivo: string | null } | null = null;

  /** destino da url_ws conferido também pela resolução do nome (só sem rede interna e sem fetch próprio) */
  private async motivoDestinoRecusado(): Promise<string | null> {
    if (this.redeInterna || this.cfg.fetch || !this.cfg.urlWs.startsWith("https:")) return null;
    if (this.destino && this.destino.ate > Date.now()) return this.destino.motivo;
    const v = await enderecoPermitidoResolvido(this.cfg.urlWs, false);
    this.destino = { ate: Date.now() + 60_000, motivo: v.ok ? null : (v.motivo ?? "destino não permitido") };
    return this.destino.motivo;
  }

  constructor(cfg: ConfigCliente) {
    let u: URL;
    try {
      u = new URL(cfg.urlWs);
    } catch {
      throw new ErroSei("configuracao", "INFRA", "ANTES_DO_ENVIO", "url_ws do SEI inválida");
    }
    if (u.protocol !== "https:" && !(cfg.permitirHttp && u.protocol === "http:")) {
      throw new ErroSei("configuracao", "INFRA", "ANTES_DO_ENVIO", "url_ws do SEI deve usar https");
    }
    if (u.username || u.password) throw new ErroSei("configuracao", "INFRA", "ANTES_DO_ENVIO", "url_ws do SEI não pode conter usuário/senha");
    this.redeInterna = cfg.redeInterna ?? (cfg.permitirHttp ? true : redeInternaLiberada());
    if (u.protocol === "https:") {
      const end = enderecoPermitido(cfg.urlWs, this.redeInterna);
      if (!end.ok) throw new ErroSei("configuracao", "INFRA", "ANTES_DO_ENVIO", `url_ws do SEI recusada: ${end.motivo}`);
    }
    if (!cfg.siglaSistema?.trim()) throw new ErroSei("configuracao", "ACESSO", "ANTES_DO_ENVIO", "SiglaSistema não configurada");
    if (!cfg.chaveAcesso?.trim()) throw new ErroSei("configuracao", "ACESSO", "ANTES_DO_ENVIO", "chave de acesso do SEI não configurada");
    this.cfg = cfg;
    this.contrato = cfg.contrato ?? CONTRATO_REFERENCIA;
  }

  /** o mesmo cliente (URL, sigla, chave) com outro contrato (ex.: o lido do WSDL da instância na descoberta) */
  comContrato(contrato: ContratoSei): ClienteSei {
    return new ClienteSei({ ...this.cfg, contrato });
  }

  /** a instância declara a operação/campo? (contrato verificado) */
  temOperacao(op: string): boolean {
    return !!this.contrato.operacoes[op];
  }

  /**
   * Chama `operacao` com as partes dadas pelo nome (SiglaSistema e IdentificacaoServico são preenchidas aqui) e devolve
   * a parte de saída "parametros" já convertida. Lança ErroSei (com classe e fase) em qualquer falha.
   */
  async chamar(operacao: string, partes: Record<string, ValorSoap>): Promise<unknown> {
    const inicio = Date.now();
    let corpo: string;
    try {
      corpo = montarPedidoSoap(operacao, { ...partes, SiglaSistema: this.cfg.siglaSistema, IdentificacaoServico: this.cfg.chaveAcesso }, this.contrato);
    } catch (e) {
      const msg = e instanceof ErroSerializacao ? e.message : String(e);
      throw new ErroSei(operacao, "NEGOCIO", "ANTES_DO_ENVIO", `pedido fora do contrato da instância: ${msg}`);
    }
    const bytesPedido = new TextEncoder().encode(corpo).length;
    const reg = (r: Omit<RegistroChamada, "operacao" | "duracao_ms" | "bytes_pedido">) => {
      try {
        this.cfg.registrar?.({ operacao, duracao_ms: Date.now() - inicio, bytes_pedido: bytesPedido, ...r });
      } catch { /* log nunca derruba a chamada */ }
    };
    const limpar = (x: string) => mascararPii(x.split(this.cfg.chaveAcesso).join("[chave]"));
    const falhar = (classe: ClasseFalha, fase: FaseFalha, msg: string, extra: ErroSei["extra"] = {}): never => {
      const m = limpar(msg);
      if (extra.faultString !== undefined) extra = { ...extra, faultString: limpar(extra.faultString) };
      reg({ resultado: extra.faultString !== undefined ? "FAULT" : "ERRO", classe, fase, mensagem: m, http: extra.httpStatus });
      throw new ErroSei(operacao, classe, fase, m, extra);
    };
    const recusado = await this.motivoDestinoRecusado();
    if (recusado) return falhar("INFRA", "ANTES_DO_ENVIO", `url_ws do SEI recusada: ${recusado}`);
    const ctrl = new AbortController();
    const limite = this.cfg.tempoLimiteMs ?? 60_000;
    const timer = setTimeout(() => ctrl.abort(), limite);
    let res: Response;
    let bytes: Uint8Array;
    try {
      try {
        res = await (this.cfg.fetch ?? fetch)(this.cfg.urlWs, {
          method: "POST",
          headers: { "Content-Type": "text/xml; charset=UTF-8", "SOAPAction": `"${this.contrato.operacoes[operacao]?.soapAction || "SeiAction"}"`, "Accept": "text/xml" },
          body: corpo,
          signal: ctrl.signal,
          redirect: "manual",
        });
      } catch (e) {
        if (ctrl.signal.aborted) return falhar("INFRA", "SEM_RESPOSTA", `tempo esgotado (${Math.round(limite / 1000)} s) sem resposta do SEI`);
        const m = mensagemErroRede(e);
        return falhar("INFRA", faseDaFalhaDeRede(m), `falha de rede: ${m}`);
      }
      if (res.status >= 300 && res.status < 400) {
        await res.body?.cancel().catch(() => {});
        return falhar("INFRA", "RESPOSTA", `o SEI respondeu redirecionamento HTTP ${res.status} (confira url_ws)`, { httpStatus: res.status });
      }
      try {
        bytes = await lerCorpoLimitado(res, this.cfg.maxRespostaBytes ?? 16 * 1024 * 1024);
      } catch (e) {
        if (ctrl.signal.aborted) return falhar("INFRA", "SEM_RESPOSTA", `tempo esgotado (${Math.round(limite / 1000)} s) lendo a resposta do SEI`, { httpStatus: res.status });
        return falhar("INFRA", "SEM_RESPOSTA", `resposta do SEI interrompida: ${mensagemErroRede(e)}`, { httpStatus: res.status });
      }
    } finally {
      clearTimeout(timer);
    }
    const texto = decodificarXml(bytes, res.headers.get("content-type"));
    let lida;
    try {
      lida = lerRespostaSoap(texto, operacao, this.contrato);
    } catch (e) {
      const st = res.status;
      if (st === 503 || st === 429) return falhar("INFRA", "ANTES_DO_ENVIO", `SEI indisponível (HTTP ${st})`, { httpStatus: st });
      if (st === 401 || st === 403) return falhar("ACESSO", "RESPOSTA", `acesso recusado (HTTP ${st}: IP, firewall ou WAF)`, { httpStatus: st });
      if (st === 404 || st === 405) return falhar("INFRA", "RESPOSTA", `endereço do SeiWS não encontrado (HTTP ${st}: confira url_ws)`, { httpStatus: st });
      if (st === 413) return falhar("NEGOCIO", "RESPOSTA", "pedido grande demais para o servidor do SEI (HTTP 413: reduza limite_inline_bytes)", { httpStatus: st });
      if (st >= 400 && st < 500) return falhar("INFRA", "RESPOSTA", `HTTP ${st} sem Fault SOAP`, { httpStatus: st });
      return falhar("INFRA", "SEM_RESPOSTA", `resposta ilegível do SEI (HTTP ${st}): ${(e as Error).message}`, { httpStatus: st });
    }
    if (lida.fault) {
      const f: FaultSoap = lida.fault;
      const classe = classificarFault(f);
      return falhar(classe, "RESPOSTA", f.mensagem || f.codigo || "Fault sem mensagem", {
        faultCode: f.codigo, faultString: f.mensagem, httpStatus: res.status, detalhe: f.detalhe,
      });
    }
    if (res.status < 200 || res.status >= 300) {
      return falhar("INFRA", "SEM_RESPOSTA", `HTTP ${res.status} com resposta sem Fault`, { httpStatus: res.status });
    }
    reg({ resultado: "OK", http: res.status, bytes_resposta: bytes.length });
    return lida.partes?.["parametros"] ?? Object.values(lida.partes ?? {})[0] ?? null;
  }
}
