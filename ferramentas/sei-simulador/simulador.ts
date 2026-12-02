// Simulador SOAP do SEI (síntese §8.4) — servidor Deno fiel ao WSDL do SEI 5.x (wsdl/sei-5x-referencia.wsdl), para os
// testes do cliente (tests/sei), da Edge Function sei-direto e do agente (lote F), e para ensaios de homologação.
//   POST /sei/ws/SeiWS.php                 SOAP 1.1 RPC/encoded (SOAPAction "SeiAction")
//   GET  /sei/ws/SeiWS.php?wsdl            WSDL servido (com soap:address deste servidor)
//   GET  /sei/controlador_ws.php?servico=sei  idem
// MODO ESTRITO (padrão): confere nome, ORDEM e presença de TODAS as partes e os campos das estruturas pelo WSDL servido, e
// responde Fault como o SoapServer do PHP ("SOAP-ERROR: Encoding: …", HTTP 500). Regras de negócio do SEI: Documento
// (sei-ws.md §7.1), nível de acesso/hipótese legal, série aplicável (externo E/T, gerado I/T), extensão e tamanho, processo
// aberto na unidade, upload em partes com MD5 e Tamanho (arquivo sem documento some em 24 h), bloco de assinatura só com
// documento GERADO, listarAndamentos exige filtro, lancarAndamento só tarefa 65 (com DESCRICAO) ou ≥ 1000.
// Instância regional com DOIS órgãos (NIT = Niterói, MAR = Maricá): numeração NIT-050133/000001/2026 por órgão.
// Administração (só para testes; o servidor escuta em 127.0.0.1):
//   POST /_sim/assinar   {documento, sigla, nome?, cargo?, id_usuario?, acao?: ASSINATURA|AUTENTICACAO, data_hora?}
//   POST /_sim/falha     {operacao|"*", tipo: TIMEOUT_APOS_COMMIT|TIMEOUT_ANTES|FAULT_ACESSO|FAULT_NEGOCIO|FAULT_INFRA|HTTP_502|HTTP_503|
//                         TRUNCADA|DUPLICIDADE, vezes?, atraso_ms?, mensagem?}
//   POST /_sim/charset   {modo: utf8|latin1}       POST /_sim/wsdl {variante}   POST /_sim/relogio {avancar_s}
//   POST /_sim/processo  {unidade, especificacao, interessados?, tipo?, nivel?, hipotese?}   (processo pré-existente)
//   POST /_sim/peticionar {protocolo, serie?, usuario?}   (documento incluído por usuário externo — J1)
//   POST /_sim/sistema   {sigla, chave, servico?, operacoes?, unidades?}     POST /_sim/reset     GET /_sim/estado
// Estado em memória (exportável em JSON com --estado arquivo.json na linha de comando). Dados 100% fictícios.
import { lerWsdl, type WsdlLido } from "../../supabase/functions/_shared/sei/wsdl.ts";
import { lerPedidoSoap, montarFault, montarRespostaSoap, type ValorSoap } from "../../supabase/functions/_shared/sei/xml.ts";
import { md5Hex } from "../../supabase/functions/_shared/sei/md5.ts";
import { aplicarVariante, type VarianteWsdl } from "./variantes_wsdl.ts";

export const WSDL_REFERENCIA_URL = new URL("./wsdl/sei-5x-referencia.wsdl", import.meta.url);

// ------------------------------------------------------------------------------------------------ modelo
interface UnidadeSim { IdUnidade: string; Sigla: string; Descricao: string; orgao: string }
interface UsuarioSim { IdUsuario: string; Sigla: string; Nome: string; unidade: string }
interface AtributoSim { Nome: string; Valor: string; IdOrigem: string | null }
interface AndamentoSim { IdAndamento: string; IdTarefa: string; Descricao: string; DataHora: string; unidade: string; usuario: string; atributos: AtributoSim[] }
interface AssinaturaSim { Nome: string; CargoFuncao: string; DataHora: string; IdUsuario: string; Sigla: string; IdOrigem: string; IdOrgao: string; acao: "ASSINATURA" | "AUTENTICACAO" }
interface ContatoSim { Nome: string | null; Cpf: string | null; Cnpj: string | null }
export interface ProcessoSim {
  IdProcedimento: string; ProcedimentoFormatado: string; IdTipoProcedimento: string; Especificacao: string; DataAutuacao: string;
  NivelAcesso: string; IdHipoteseLegal: string | null; assuntos: { CodigoEstruturado: string; Descricao: string | null }[]; interessados: ContatoSim[];
  observacoes: { unidade: string; Descricao: string }[]; abertoEm: string[]; andamentos: AndamentoSim[]; documentos: string[]; relacionados: string[];
  geradoPor: string; criadoPorSistema: string | null;
}
export interface DocumentoSim {
  IdDocumento: string; DocumentoFormatado: string; Tipo: "R" | "G"; processo: string; IdSerie: string; Numero: string | null; Data: string;
  Descricao: string | null; NomeArvore: string | null; NomeArquivo: string | null; conteudoB64: string | null; html: string | null; md5: string | null;
  sha256: string | null; tamanho: number; NivelAcesso: string; IdHipoteseLegal: string | null; remetente: string | null; interessados: ContatoSim[];
  unidade: string; SinBloqueado: string | null; IdTipoConferencia: string | null; assinaturas: AssinaturaSim[]; blocos: string[]; viaArquivo: boolean;
}
interface ArquivoSim { IdArquivo: string; Nome: string; Tamanho: number; Hash: string; partes: string[]; recebido: number; criadoEm: number; unidade: string; usado: boolean; ativo: boolean }
interface BlocoSim { IdBloco: string; Tipo: string; Descricao: string; unidade: string; Estado: string; unidadesDisp: string[]; protocolos: string[] }
interface SistemaSim { sigla: string; chave: string; servico: string; operacoes?: string[]; unidades?: string[] }
export interface FalhaProgramada { operacao: string; tipo: string; vezes: number; atraso_ms?: number; mensagem?: string }

export interface Catalogo {
  orgaos: { sigla: string; codigo: string; IdOrgao: string }[];
  unidades: UnidadeSim[];
  usuarios: UsuarioSim[];
  tipos: { IdTipoProcedimento: string; Nome: string }[];
  series: { IdSerie: string; Nome: string; Aplicabilidade: string }[];
  hipoteses: { IdHipoteseLegal: string; Nome: string; BaseLegal: string; NivelAcesso: string }[];
  feriados: { Data: string; Descricao: string; IdOrgao: string | null }[];
  extensoes: { IdArquivoExtensao: string; Extensao: string; Descricao: string; maxBytes: number }[];
}

export interface EstadoSim {
  seq: { processo: Record<string, number>; documento: number; arquivo: number; bloco: number; andamento: number; id: number };
  processos: Record<string, ProcessoSim>;
  documentos: Record<string, DocumentoSim>;
  arquivos: Record<string, ArquivoSim>;
  blocos: Record<string, BlocoSim>;
  chamadas: { operacao: string; sistema: string; resultado: string; quando: string; resumo?: Record<string, unknown> }[];
}

export function catalogoPadrao(ano: number): Catalogo {
  return {
    orgaos: [{ sigla: "NIT", codigo: "050133", IdOrgao: "11" }, { sigla: "MAR", codigo: "070001", IdOrgao: "12" }],
    unidades: [
      { IdUnidade: "110000001", Sigla: "NIT/SMF/FIPO", Descricao: "Coordenação de Fiscalização de Posturas (fictícia)", orgao: "NIT" },
      { IdUnidade: "110000002", Sigla: "NIT/SMF/JUR", Descricao: "Junta de Julgamento de 1ª instância (fictícia)", orgao: "NIT" },
      { IdUnidade: "110000003", Sigla: "NIT/SMF/CRF", Descricao: "Conselho de Recursos Fiscais (fictício)", orgao: "NIT" },
      { IdUnidade: "110000004", Sigla: "NIT/PGM/DAT", Descricao: "Dívida Ativa — Procuradoria (fictícia)", orgao: "NIT" },
      { IdUnidade: "220000001", Sigla: "MAR/SEFAZ", Descricao: "Fazenda de Maricá (fictícia)", orgao: "MAR" },
      { IdUnidade: "220000002", Sigla: "MAR/FISC", Descricao: "Fiscalização de Maricá (fictícia)", orgao: "MAR" },
    ],
    usuarios: [
      { IdUsuario: "9001", Sigla: "fiscal.a", Nome: "FISCAL A FICTICIO", unidade: "110000001" },
      { IdUsuario: "9002", Sigla: "fiscal.b", Nome: "FISCAL B FICTICIO", unidade: "110000001" },
      { IdUsuario: "9003", Sigla: "chefe.c", Nome: "CHEFE C FICTICIO", unidade: "110000001" },
      { IdUsuario: "9010", Sigla: "julgador.j", Nome: "JULGADOR J FICTICIO", unidade: "110000002" },
      { IdUsuario: "9101", Sigla: "mar.fiscal", Nome: "FISCAL DE MARICA FICTICIO", unidade: "220000002" },
    ],
    tipos: [
      { IdTipoProcedimento: "100", Nome: "Fiscalização de Posturas: Auto de Infração" },
      { IdTipoProcedimento: "101", Nome: "Fiscalização de Posturas: Intimação" },
      { IdTipoProcedimento: "102", Nome: "Fiscalização de Posturas: Notificação" },
      { IdTipoProcedimento: "103", Nome: "Fiscalização de Posturas: Termo de Orientação" },
      { IdTipoProcedimento: "110", Nome: "Ouvidoria: Denúncia" },
    ],
    series: [
      { IdSerie: "501", Nome: "Auto de Infração", Aplicabilidade: "T" }, { IdSerie: "502", Nome: "Intimação", Aplicabilidade: "T" },
      { IdSerie: "503", Nome: "Notificação", Aplicabilidade: "T" }, { IdSerie: "504", Nome: "Termo de Orientação", Aplicabilidade: "T" },
      { IdSerie: "505", Nome: "Comprovante de Ciência", Aplicabilidade: "E" }, { IdSerie: "506", Nome: "Defesa", Aplicabilidade: "E" },
      { IdSerie: "507", Nome: "Decisão", Aplicabilidade: "I" }, { IdSerie: "508", Nome: "Requerimento", Aplicabilidade: "E" },
      { IdSerie: "600", Nome: "Despacho", Aplicabilidade: "I" },
    ],
    hipoteses: [
      { IdHipoteseLegal: "4", Nome: "Informação Pessoal", BaseLegal: "Art. 31 da Lei nº 12.527/2011", NivelAcesso: "1" },
      { IdHipoteseLegal: "18", Nome: "Situação Econômico-Financeira de Sujeito Passivo", BaseLegal: "Art. 198, caput, da Lei nº 5.172/1966 (CTN)", NivelAcesso: "1" },
      { IdHipoteseLegal: "30", Nome: "Documento Preparatório", BaseLegal: "Art. 7º, § 3º, da Lei nº 12.527/2011", NivelAcesso: "1" },
      { IdHipoteseLegal: "40", Nome: "Controle Interno", BaseLegal: "Art. 26, § 3º, da Lei nº 10.180/2001", NivelAcesso: "2" },
    ],
    feriados: [
      { Data: `20/01/${ano}`, Descricao: "Dia de São Sebastião (fictício)", IdOrgao: null },
      { Data: `22/11/${ano}`, Descricao: "Aniversário do município (fictício)", IdOrgao: "11" },
      { Data: `25/12/${ano}`, Descricao: "Natal", IdOrgao: null },
      { Data: `01/01/${ano + 1}`, Descricao: "Confraternização Universal", IdOrgao: null },
      { Data: `20/01/${ano + 1}`, Descricao: "Dia de São Sebastião (fictício)", IdOrgao: null },
      { Data: `26/05/${ano}`, Descricao: "Feriado de Maricá (fictício)", IdOrgao: "12" },
    ],
    extensoes: [
      { IdArquivoExtensao: "1", Extensao: "pdf", Descricao: "Portable Document Format", maxBytes: 200 * 1024 * 1024 },
      { IdArquivoExtensao: "2", Extensao: "png", Descricao: "Imagem PNG", maxBytes: 10 * 1024 * 1024 },
      { IdArquivoExtensao: "3", Extensao: "html", Descricao: "Página HTML", maxBytes: 5 * 1024 * 1024 },
    ],
  };
}

class FaultSim extends Error {
  constructor(public codigo: string, mensagem: string, public tipoExcecao = "INFRA_ERRO") {
    super(mensagem);
  }
}
const negocio = (m: string) => new FaultSim("SOAP-ENV:Client", m, "INFRA_VALIDACAO");

export interface OpcoesSimulador {
  /** WSDL servido (padrão: referência SEI 5.x) */
  wsdlXml?: string;
  /** confere nome/ordem/presença das partes (padrão true) */
  estrito?: boolean;
  sistemas?: SistemaSim[];
  /** relógio inicial (padrão: agora) */
  agora?: Date;
  charset?: "utf8" | "latin1";
  /** host fictício dos links de acesso */
  hostLinks?: string;
  /** limite do corpo do pedido (padrão 64 MiB) */
  maxPedidoBytes?: number;
}

const p2 = (n: number) => String(n).padStart(2, "0");

export class SimuladorSei {
  wsdlBase: string;
  wsdlXml: string;
  contrato: WsdlLido;
  estrito: boolean;
  charset: "utf8" | "latin1";
  sistemas: SistemaSim[];
  catalogo: Catalogo;
  estado: EstadoSim;
  falhas: FalhaProgramada[] = [];
  private deslocamentoMs = 0;
  private relogioBase: number;
  private pendentes = new Set<{ cancelar: () => void }>();
  private hostLinks: string;
  private maxPedido: number;

  constructor(o: OpcoesSimulador = {}) {
    this.wsdlBase = o.wsdlXml ?? Deno.readTextFileSync(WSDL_REFERENCIA_URL);
    this.wsdlXml = this.wsdlBase;
    this.contrato = lerWsdl(this.wsdlXml);
    this.estrito = o.estrito ?? true;
    this.charset = o.charset ?? "utf8";
    this.sistemas = o.sistemas ?? [{ sigla: "DFP", chave: "chave-ficticia-simulador-nit-0001", servico: "DFP_NIT" }];
    this.relogioBase = (o.agora ?? new Date()).getTime() - Date.now();
    this.catalogo = catalogoPadrao(this.agora().getUTCFullYear());
    this.estado = this.estadoVazio();
    this.hostLinks = o.hostLinks ?? "https://sei-simulado.exemplo.test";
    this.maxPedido = o.maxPedidoBytes ?? 64 * 1024 * 1024;
  }

  private estadoVazio(): EstadoSim {
    return { seq: { processo: {}, documento: 4000, arquivo: 700, bloco: 300, andamento: 50000, id: 1210000000000 }, processos: {}, documentos: {}, arquivos: {}, blocos: {}, chamadas: [] };
  }

  agora(): Date {
    return new Date(Date.now() + this.relogioBase + this.deslocamentoMs);
  }

  /** "dd/mm/aaaa hh:mm:ss" no horário de Brasília (o servidor do SEI responde no horário local, sem fuso) */
  dataHora(d = this.agora()): string {
    const x = new Date(d.getTime() - 3 * 3600_000);
    return `${p2(x.getUTCDate())}/${p2(x.getUTCMonth() + 1)}/${x.getUTCFullYear()} ${p2(x.getUTCHours())}:${p2(x.getUTCMinutes())}:${p2(x.getUTCSeconds())}`;
  }
  dataSimples(d = this.agora()): string {
    return this.dataHora(d).slice(0, 10);
  }

  reset() {
    this.estado = this.estadoVazio();
    this.falhas = [];
    this.charset = "utf8";
    this.wsdlXml = this.wsdlBase;
    this.contrato = lerWsdl(this.wsdlXml);
    this.deslocamentoMs = 0;
  }

  /** cancela respostas que estavam esperando (TIMEOUT_*) — chamado ao parar o servidor */
  cancelarPendentes() {
    for (const p of this.pendentes) p.cancelar();
    this.pendentes.clear();
  }

  /** espera cancelável (parar() libera todas — o servidor não fica preso a respostas atrasadas de propósito) */
  private esperar(ms: number): Promise<void> {
    return new Promise((resolve) => {
      const reg = { cancelar: () => { clearTimeout(t); resolve(); } };
      const t = setTimeout(() => { this.pendentes.delete(reg); resolve(); }, ms);
      this.pendentes.add(reg);
    });
  }

  // -------------------------------------------------------------------------------------------- utilitários do modelo
  private unidade(id: unknown): UnidadeSim {
    const u = this.catalogo.unidades.find((x) => x.IdUnidade === String(id ?? ""));
    if (!u) throw negocio(`Unidade [${String(id ?? "")}] não encontrada.`);
    return u;
  }
  private orgao(sigla: string) {
    return this.catalogo.orgaos.find((o) => o.sigla === sigla)!;
  }
  private processo(protocolo: unknown, idProcedimento?: unknown): ProcessoSim {
    const p = this.estado.processos[String(protocolo ?? "")] ??
      Object.values(this.estado.processos).find((x) => idProcedimento && x.IdProcedimento === String(idProcedimento));
    if (!p || p.NivelAcesso === "2") throw negocio(`Processo [${String(protocolo ?? idProcedimento ?? "")}] não encontrado.`);
    return p;
  }
  private documento(protocolo: unknown): DocumentoSim {
    const d = this.estado.documentos[String(protocolo ?? "")];
    if (!d) throw negocio(`Documento [${String(protocolo ?? "")}] não encontrado.`);
    return d;
  }
  private novoId(): string {
    return String(++this.estado.seq.id);
  }
  private andamento(p: ProcessoSim, tarefa: string, descricao: string, unidade: string, usuario: string, atributos: AtributoSim[] = []) {
    p.andamentos.push({ IdAndamento: String(++this.estado.seq.andamento), IdTarefa: tarefa, Descricao: descricao, DataHora: this.dataHora(), unidade, usuario, atributos });
  }
  private link(tipo: "processo" | "documento", id: string): string {
    return `${this.hostLinks}/sei/controlador.php?acao=${tipo === "processo" ? "procedimento_trabalhar&id_procedimento" : "documento_visualizar&id_documento"}=${id}`;
  }

  private validarAcesso(nivel: unknown, hipotese: unknown, onde: string) {
    const n = String(nivel ?? "");
    if (!["0", "1", "2"].includes(n)) throw negocio(`Nível de acesso inválido no ${onde}.`);
    if (n === "0") {
      if (hipotese) throw negocio(`Hipótese legal não deve ser informada para ${onde} público.`);
      return;
    }
    const h = this.catalogo.hipoteses.find((x) => x.IdHipoteseLegal === String(hipotese ?? ""));
    if (!h) throw negocio(`Hipótese legal não informada ou inválida para ${onde} ${n === "1" ? "restrito" : "sigiloso"}.`);
    if (h.NivelAcesso !== n) throw negocio(`Hipótese legal [${h.Nome}] não se aplica ao nível de acesso do ${onde}.`);
  }

  private contatos(lst: unknown): ContatoSim[] {
    return (Array.isArray(lst) ? lst : []).map((c) => {
      const o = (c ?? {}) as Record<string, unknown>;
      const r = { Nome: (o.Nome as string) ?? null, Cpf: (o.Cpf as string) ?? null, Cnpj: (o.Cnpj as string) ?? null };
      if (!r.Nome && !r.Cpf && !r.Cnpj && !o.IdContato) throw negocio("Interessado sem identificação (Nome, CPF, CNPJ ou IdContato).");
      return r;
    });
  }

  private decodificarB64(b64: string, campo: string): Uint8Array {
    try {
      if (!/^[A-Za-z0-9+/\s]*={0,2}$/.test(b64)) throw new Error();
      const bin = atob(b64.replace(/\s/g, ""));
      const r = new Uint8Array(bin.length);
      for (let i = 0; i < bin.length; i++) r[i] = bin.charCodeAt(i);
      return r;
    } catch {
      throw negocio(`Conteúdo do campo ${campo} não está em Base64.`);
    }
  }

  /** valida e grava um Documento (incluirDocumento ou dentro de gerarProcedimento) */
  private criarDocumento(doc: Record<string, unknown>, p: ProcessoSim, unidade: string, sistema: string): DocumentoSim {
    const tipo = String(doc.Tipo ?? "");
    if (tipo !== "R" && tipo !== "G") throw negocio("Tipo do documento inválido (G ou R).");
    const serie = this.catalogo.series.find((s) => s.IdSerie === String(doc.IdSerie ?? ""));
    if (!serie) throw negocio(`Tipo de documento [${String(doc.IdSerie ?? "")}] não encontrado.`);
    if (tipo === "R" && !["E", "T"].includes(serie.Aplicabilidade)) throw negocio(`Tipo de documento [${serie.Nome}] não é aplicável a documentos externos.`);
    if (tipo === "G" && !["I", "T"].includes(serie.Aplicabilidade)) throw negocio(`Tipo de documento [${serie.Nome}] não é aplicável a documentos gerados.`);
    this.validarAcesso(doc.NivelAcesso, doc.IdHipoteseLegal, "documento");
    let conteudoB64: string | null = null, html: string | null = null, md5: string | null = null, tamanho = 0, viaArquivo = false;
    let bytes: Uint8Array | null = null;
    if (tipo === "R") {
      if (!doc.Data || !/^\d{2}\/\d{2}\/\d{4}$/.test(String(doc.Data))) throw negocio("Data do documento externo não informada.");
      if (!doc.NomeArquivo) throw negocio("Nome do arquivo não informado.");
      const rem = (doc.Remetente ?? null) as Record<string, unknown> | null;
      if (!rem || !rem.Nome) throw negocio("Remetente do documento externo não informado.");
      const temC = !!doc.Conteudo, temA = !!doc.IdArquivo;
      if (temC === temA) throw negocio("Informe o conteúdo do documento OU o arquivo (IdArquivo).");
      if (doc.ConteudoSecoes && (doc.ConteudoSecoes as unknown[]).length) throw negocio("Documento externo não aceita seções.");
      const ext = String(doc.NomeArquivo).split(".").pop()!.toLowerCase();
      const e = this.catalogo.extensoes.find((x) => x.Extensao === ext);
      if (!e) throw negocio(`Extensão do arquivo [${ext}] não permitida.`);
      if (temC) {
        bytes = this.decodificarB64(String(doc.Conteudo), "Conteudo");
      } else {
        const a = this.estado.arquivos[String(doc.IdArquivo)];
        if (!a || !a.ativo || this.agora().getTime() - a.criadoEm > 24 * 3600_000) throw negocio(`Arquivo [${String(doc.IdArquivo)}] não encontrado.`);
        if (a.usado) throw negocio(`Arquivo [${a.IdArquivo}] já associado a outro documento.`);
        if (a.Nome.split(".").pop()!.toLowerCase() !== ext) throw negocio("Extensão do arquivo diferente da informada no documento.");
        a.usado = true;
        bytes = this.bytesDoArquivo(a);
        viaArquivo = true;
      }
      if (bytes.length > e.maxBytes) throw negocio(`Arquivo maior que o permitido para a extensão ${ext}.`);
      conteudoB64 = a64(bytes);
      md5 = md5Hex(bytes);
      tamanho = bytes.length;
    } else {
      const temC = !!doc.Conteudo, temS = Array.isArray(doc.ConteudoSecoes) && (doc.ConteudoSecoes as unknown[]).length > 0;
      if (temC === temS) throw negocio("Documento gerado: informe o conteúdo OU as seções.");
      if (doc.IdArquivo) throw negocio("Documento gerado não aceita arquivo.");
      if (temC) {
        bytes = this.decodificarB64(String(doc.Conteudo), "Conteudo");
        html = new TextDecoder(this.charset === "latin1" ? "windows-1252" : "utf-8").decode(bytes);
      }
    }
    const n = ++this.estado.seq.documento;
    const d: DocumentoSim = {
      IdDocumento: this.novoId(), DocumentoFormatado: String(n).padStart(7, "0"), Tipo: tipo as "R" | "G", processo: p.ProcedimentoFormatado,
      IdSerie: serie.IdSerie, Numero: (doc.Numero as string) ?? null, Data: tipo === "R" ? String(doc.Data) : this.dataSimples(), Descricao: (doc.Descricao as string) ?? null,
      NomeArvore: (doc.NomeArvore as string) ?? null, NomeArquivo: (doc.NomeArquivo as string) ?? null, conteudoB64, html, md5, sha256: null, tamanho,
      NivelAcesso: String(doc.NivelAcesso), IdHipoteseLegal: (doc.IdHipoteseLegal as string) ?? null,
      remetente: ((doc.Remetente ?? {}) as Record<string, string>).Nome ?? null, interessados: this.contatos(doc.Interessados), unidade,
      SinBloqueado: (doc.SinBloqueado as string) ?? null, IdTipoConferencia: (doc.IdTipoConferencia as string) ?? null, assinaturas: [], blocos: [], viaArquivo,
    };
    this.estado.documentos[d.DocumentoFormatado] = d;
    p.documentos.push(d.DocumentoFormatado);
    this.andamento(p, tipo === "R" ? "13" : "2", tipo === "R" ? `Registro de documento externo ${serie.Nome} ${d.Numero ?? ""} (${d.DocumentoFormatado})`
      : `Gerado documento ${d.NivelAcesso === "0" ? "público" : "restrito"} ${serie.Nome} (${d.DocumentoFormatado})`, unidade, sistema,
      [{ Nome: "DOCUMENTO", Valor: d.DocumentoFormatado, IdOrigem: d.IdDocumento }]);
    return d;
  }

  // -------------------------------------------------------------------------------------------- operações
  private ops: Record<string, (v: Record<string, unknown>, sis: SistemaSim) => ValorSoap> = {
    gerarProcedimento: (v, sis) => {
      const u = this.unidade(v.IdUnidade);
      const pr = (v.Procedimento ?? {}) as Record<string, unknown>;
      if (!this.catalogo.tipos.some((t) => t.IdTipoProcedimento === String(pr.IdTipoProcedimento ?? ""))) {
        throw negocio(`Tipo de processo [${String(pr.IdTipoProcedimento ?? "")}] não encontrado.`);
      }
      this.validarAcesso(pr.NivelAcesso, pr.IdHipoteseLegal, "processo");
      const docs = (v.Documentos ?? []) as Record<string, unknown>[];
      if (docs.length > 5) throw negocio("Número máximo de documentos por chamada excedido (5).");
      const envio = (v.UnidadesEnvio ?? []) as string[];
      envio.forEach((x) => this.unidade(x));
      const org = this.orgao(u.orgao);
      const seq = (this.estado.seq.processo[org.sigla] = (this.estado.seq.processo[org.sigla] ?? 0) + 1);
      const fmt = `${org.sigla}-${org.codigo}/${String(seq).padStart(6, "0")}/${this.agora().getUTCFullYear()}`;
      const p: ProcessoSim = {
        IdProcedimento: this.novoId(), ProcedimentoFormatado: fmt, IdTipoProcedimento: String(pr.IdTipoProcedimento), Especificacao: String(pr.Especificacao ?? ""),
        DataAutuacao: this.dataSimples(), NivelAcesso: String(pr.NivelAcesso), IdHipoteseLegal: (pr.IdHipoteseLegal as string) ?? null,
        assuntos: ((pr.Assuntos ?? []) as Record<string, string>[]).map((a) => ({ CodigoEstruturado: a.CodigoEstruturado, Descricao: a.Descricao ?? null })),
        interessados: this.contatos(pr.Interessados), observacoes: pr.Observacao ? [{ unidade: u.IdUnidade, Descricao: String(pr.Observacao) }] : [],
        abertoEm: [u.IdUnidade], andamentos: [], documentos: [], relacionados: [], geradoPor: u.IdUnidade, criadoPorSistema: sis.sigla,
      };
      // tudo ou nada (como a transação do SEI): documentos validados antes de gravar o processo
      const salvo = structuredClone(this.estado);
      try {
        this.estado.processos[fmt] = p;
        this.andamento(p, "1", `Processo ${p.NivelAcesso === "0" ? "público" : "restrito"} gerado`, u.IdUnidade, sis.sigla);
        const criados = docs.map((d) => this.criarDocumento(d, p, u.IdUnidade, sis.sigla));
        for (const x of envio) if (!p.abertoEm.includes(x)) {
          p.abertoEm.push(x);
          this.andamento(p, "32", `Processo remetido pela unidade ${u.Sigla}`, u.IdUnidade, sis.sigla);
        }
        if (v.SinManterAbertoUnidade === "N" && envio.length) p.abertoEm = p.abertoEm.filter((x) => x !== u.IdUnidade);
        return {
          IdProcedimento: p.IdProcedimento, ProcedimentoFormatado: fmt, LinkAcesso: this.link("processo", p.IdProcedimento),
          RetornoInclusaoDocumentos: criados.map((d) => ({ IdDocumento: d.IdDocumento, DocumentoFormatado: d.DocumentoFormatado, LinkAcesso: this.link("documento", d.IdDocumento) })),
        };
      } catch (e) {
        this.estado = salvo;
        this.estado.seq.processo[org.sigla] = seq; // a sequência não volta (como no banco)
        throw e;
      }
    },
    incluirDocumento: (v, sis) => {
      const u = this.unidade(v.IdUnidade);
      const doc = (v.Documento ?? {}) as Record<string, unknown>;
      if (!doc.ProtocoloProcedimento && !doc.IdProcedimento) throw negocio("Processo do documento não informado.");
      const p = this.processo(doc.ProtocoloProcedimento, doc.IdProcedimento);
      if (!p.abertoEm.includes(u.IdUnidade)) throw negocio(`Processo [${p.ProcedimentoFormatado}] não está aberto na unidade [${u.Sigla}].`);
      const d = this.criarDocumento(doc, p, u.IdUnidade, sis.sigla);
      return { IdDocumento: d.IdDocumento, DocumentoFormatado: d.DocumentoFormatado, LinkAcesso: this.link("documento", d.IdDocumento) };
    },
    adicionarArquivo: (v) => {
      const u = this.unidade(v.IdUnidade);
      const nome = String(v.Nome ?? "");
      const ext = nome.split(".").pop()!.toLowerCase();
      const e = this.catalogo.extensoes.find((x) => x.Extensao === ext);
      if (!nome || !e) throw negocio(`Extensão do arquivo [${ext}] não permitida.`);
      const tam = Number(v.Tamanho);
      if (!Number.isInteger(tam) || tam <= 0) throw negocio("Tamanho do arquivo inválido.");
      if (tam > e.maxBytes) throw negocio(`Arquivo maior que o permitido para a extensão ${ext}.`);
      if (!/^[0-9a-f]{32}$/i.test(String(v.Hash ?? ""))) throw negocio("Hash do arquivo inválido (MD5 hexadecimal).");
      const b = this.decodificarB64(String(v.Conteudo ?? ""), "Conteudo");
      if (b.length > tam) throw negocio("Conteúdo maior que o tamanho informado do arquivo.");
      const a: ArquivoSim = {
        IdArquivo: String(++this.estado.seq.arquivo), Nome: nome, Tamanho: tam, Hash: String(v.Hash).toLowerCase(), partes: [a64(b)], recebido: b.length,
        criadoEm: this.agora().getTime(), unidade: u.IdUnidade, usado: false, ativo: false,
      };
      this.estado.arquivos[a.IdArquivo] = a;
      this.fecharArquivo(a);
      return a.IdArquivo;
    },
    adicionarConteudoArquivo: (v) => {
      this.unidade(v.IdUnidade);
      const a = this.estado.arquivos[String(v.IdArquivo ?? "")];
      if (!a || this.agora().getTime() - a.criadoEm > 24 * 3600_000) throw negocio(`Arquivo [${String(v.IdArquivo ?? "")}] não encontrado.`);
      if (a.ativo) throw negocio(`Arquivo [${a.IdArquivo}] já está completo.`);
      const b = this.decodificarB64(String(v.Conteudo ?? ""), "Conteudo");
      if (a.recebido + b.length > a.Tamanho) throw negocio("Conteúdo excede o tamanho informado do arquivo.");
      a.partes.push(a64(b));
      a.recebido += b.length;
      this.fecharArquivo(a);
      return "1";
    },
    lancarAndamento: (v, sis) => {
      const u = this.unidade(v.IdUnidade);
      const p = this.processo(v.ProtocoloProcedimento);
      const tarefa = String(v.IdTarefa ?? "");
      if (!tarefa && !v.IdTarefaModulo) throw negocio("Tarefa do andamento não informada.");
      if (tarefa && tarefa !== "65" && !(Number(tarefa) >= 1000)) throw negocio(`Tarefa [${tarefa}] não permitida para lançamento por sistema.`);
      const atr = ((v.Atributos ?? []) as Record<string, string>[]).map((a) => ({ Nome: a.Nome, Valor: a.Valor, IdOrigem: a.IdOrigem ?? null }));
      const desc = atr.find((a) => a.Nome === "DESCRICAO");
      if (tarefa === "65" && !desc?.Valor) throw negocio("Atributo DESCRICAO obrigatório para a tarefa de atualização de andamento.");
      this.andamento(p, tarefa, desc?.Valor ?? `Tarefa ${tarefa}`, u.IdUnidade, sis.sigla, atr);
      const a = p.andamentos[p.andamentos.length - 1];
      return this.andamentoSoap(a, true);
    },
    enviarProcesso: (v, sis) => {
      const u = this.unidade(v.IdUnidade);
      const p = this.processo(v.ProtocoloProcedimento);
      if (!p.abertoEm.includes(u.IdUnidade)) {
        if (v.SinReabrir === "S" && p.andamentos.some((a) => a.unidade === u.IdUnidade)) p.abertoEm.push(u.IdUnidade);
        else throw negocio(`Processo [${p.ProcedimentoFormatado}] não está aberto na unidade [${u.Sigla}].`);
      }
      const dest = (v.UnidadesDestino ?? []) as string[];
      if (!dest.length) throw negocio("Unidade de destino não informada.");
      dest.forEach((x) => {
        const ud = this.unidade(x);
        if (!p.abertoEm.includes(x)) p.abertoEm.push(x);
        this.andamento(p, "32", `Processo remetido pela unidade ${u.Sigla}`, u.IdUnidade, sis.sigla);
        this.andamento(p, "48", "Processo recebido na unidade", ud.IdUnidade, sis.sigla);
      });
      if (v.SinManterAbertoUnidade === "N") p.abertoEm = p.abertoEm.filter((x) => x !== u.IdUnidade);
      return "1";
    },
    concluirProcesso: (v, sis) => {
      const u = this.unidade(v.IdUnidade);
      const p = this.processo(v.ProtocoloProcedimento);
      if (!p.abertoEm.includes(u.IdUnidade)) throw negocio(`Processo [${p.ProcedimentoFormatado}] não está aberto na unidade [${u.Sigla}].`);
      p.abertoEm = p.abertoEm.filter((x) => x !== u.IdUnidade);
      this.andamento(p, "28", "Conclusão do processo na unidade", u.IdUnidade, sis.sigla);
      return "1";
    },
    reabrirProcesso: (v, sis) => {
      const u = this.unidade(v.IdUnidade);
      const p = this.processo(v.ProtocoloProcedimento);
      if (p.abertoEm.includes(u.IdUnidade)) throw negocio(`Processo [${p.ProcedimentoFormatado}] já está aberto na unidade [${u.Sigla}].`);
      p.abertoEm.push(u.IdUnidade);
      this.andamento(p, "29", "Reabertura do processo na unidade", u.IdUnidade, sis.sigla);
      return "1";
    },
    relacionarProcesso: (v) => {
      this.unidade(v.IdUnidade);
      const a = this.processo(v.ProtocoloProcedimento1), b = this.processo(v.ProtocoloProcedimento2);
      if (a === b) throw negocio("Não é possível relacionar o processo com ele mesmo.");
      if (!a.relacionados.includes(b.ProcedimentoFormatado)) a.relacionados.push(b.ProcedimentoFormatado);
      if (!b.relacionados.includes(a.ProcedimentoFormatado)) b.relacionados.push(a.ProcedimentoFormatado);
      return "1";
    },
    gerarBloco: (v) => {
      const u = this.unidade(v.IdUnidade);
      const tipo = String(v.Tipo ?? "");
      if (!["A", "R", "I"].includes(tipo)) throw negocio("Tipo de bloco inválido.");
      const docs = ((v.Documentos ?? []) as string[]).map((d) => this.documento(d));
      if (tipo === "A" && docs.some((d) => d.Tipo !== "G")) throw negocio("Documento externo não pode ser incluído em bloco de assinatura.");
      const disp = ((v.UnidadesDisponibilizacao ?? []) as string[]).map((x) => this.unidade(x).IdUnidade);
      const b: BlocoSim = {
        IdBloco: String(++this.estado.seq.bloco), Tipo: tipo, Descricao: String(v.Descricao ?? ""), unidade: u.IdUnidade,
        Estado: v.SinDisponibilizar === "S" && disp.length ? "D" : "A", unidadesDisp: disp, protocolos: docs.map((d) => d.DocumentoFormatado),
      };
      for (const d of docs) d.blocos.push(b.IdBloco);
      this.estado.blocos[b.IdBloco] = b;
      return b.IdBloco;
    },
    incluirDocumentoBloco: (v) => {
      this.unidade(v.IdUnidade);
      const b = this.bloco(v.IdBloco);
      const d = this.documento(v.ProtocoloDocumento);
      if (b.Tipo === "A" && d.Tipo !== "G") throw negocio("Documento externo não pode ser incluído em bloco de assinatura.");
      if (!b.protocolos.includes(d.DocumentoFormatado)) {
        b.protocolos.push(d.DocumentoFormatado);
        d.blocos.push(b.IdBloco);
      }
      return "1";
    },
    disponibilizarBloco: (v) => {
      this.unidade(v.IdUnidade);
      const b = this.bloco(v.IdBloco);
      b.Estado = "D";
      return "1";
    },
    concluirBloco: (v) => {
      this.unidade(v.IdUnidade);
      const b = this.bloco(v.IdBloco);
      b.Estado = "C";
      return "1";
    },
    consultarProcedimento: (v) => {
      if (v.IdUnidade) this.unidade(v.IdUnidade);
      const p = this.processo(v.ProtocoloProcedimento);
      const S = (k: string) => v[k] === "S";
      const tipo = this.catalogo.tipos.find((t) => t.IdTipoProcedimento === p.IdTipoProcedimento)!;
      const unid = (id: string) => this.unidadeSoap(id);
      const primeiro = p.andamentos[0], ultimo = p.andamentos[p.andamentos.length - 1];
      const conc = [...p.andamentos].reverse().find((a) => a.IdTarefa === "28");
      return {
        IdProcedimento: p.IdProcedimento, ProcedimentoFormatado: p.ProcedimentoFormatado, Especificacao: p.Especificacao, DataAutuacao: p.DataAutuacao,
        LinkAcesso: this.link("processo", p.IdProcedimento), NivelAcessoLocal: p.NivelAcesso, NivelAcessoGlobal: p.NivelAcesso,
        TipoProcedimento: { IdTipoProcedimento: tipo.IdTipoProcedimento, Nome: tipo.Nome, SinOuvidoriaAnonimo: "N" },
        AndamentoGeracao: S("SinRetornarAndamentoGeracao") && primeiro ? this.andamentoSoap(primeiro, false) : null,
        AndamentoConclusao: S("SinRetornarAndamentoConclusao") && conc ? this.andamentoSoap(conc, false) : null,
        UltimoAndamento: S("SinRetornarUltimoAndamento") && ultimo ? this.andamentoSoap(ultimo, false) : null,
        UnidadesProcedimentoAberto: S("SinRetornarUnidadesProcedimentoAberto")
          ? p.abertoEm.map((id) => ({ Unidade: unid(id), UsuarioAtribuicao: null })) : [],
        Assuntos: S("SinRetornarAssuntos") ? p.assuntos : [],
        Interessados: S("SinRetornarInteressados") ? p.interessados.map((i) => ({ IdContato: null, Cpf: i.Cpf, Cnpj: i.Cnpj, Sigla: null, Nome: i.Nome })) : [],
        Observacoes: S("SinRetornarObservacoes") ? p.observacoes.map((o) => ({ Descricao: o.Descricao, Unidade: unid(o.unidade) })) : [],
        ProcedimentosRelacionados: S("SinRetornarProcedimentosRelacionados") ? p.relacionados.map((r) => {
          const x = this.estado.processos[r];
          const t = this.catalogo.tipos.find((y) => y.IdTipoProcedimento === x.IdTipoProcedimento)!;
          return { IdProcedimento: x.IdProcedimento, ProcedimentoFormatado: x.ProcedimentoFormatado, TipoProcedimento: { IdTipoProcedimento: t.IdTipoProcedimento, Nome: t.Nome } };
        }) : [],
        ProcedimentosAnexados: [], TipoPrioridade: null,
      };
    },
    consultarDocumento: (v) => {
      if (v.IdUnidade) this.unidade(v.IdUnidade);
      const d = this.documento(v.ProtocoloDocumento);
      const p = this.estado.processos[d.processo];
      if (p.NivelAcesso === "2") throw negocio(`Documento [${d.DocumentoFormatado}] não encontrado.`);
      const se = this.catalogo.series.find((s) => s.IdSerie === d.IdSerie)!;
      const ger = p.andamentos.find((a) => a.atributos.some((x) => x.Nome === "DOCUMENTO" && x.Valor === d.DocumentoFormatado));
      return {
        IdProcedimento: p.IdProcedimento, ProcedimentoFormatado: p.ProcedimentoFormatado, IdDocumento: d.IdDocumento, DocumentoFormatado: d.DocumentoFormatado,
        LinkAcesso: this.link("documento", d.IdDocumento), NivelAcessoLocal: d.NivelAcesso, NivelAcessoGlobal: d.NivelAcesso,
        Serie: { IdSerie: se.IdSerie, Nome: se.Nome, Aplicabilidade: se.Aplicabilidade }, Numero: d.Numero ?? "", NomeArvore: d.NomeArvore ?? "",
        DinValor: null, Descricao: d.Descricao ?? "", Data: d.Data, UnidadeElaboradora: this.unidadeSoap(d.unidade),
        AndamentoGeracao: v.SinRetornarAndamentoGeracao === "S" && ger ? this.andamentoSoap(ger, false) : null,
        Assinaturas: v.SinRetornarAssinaturas === "S" ? d.assinaturas.map((a) => this.assinaturaSoap(a)) : [],
        Publicacao: null, Campos: [],
        Blocos: v.SinRetornarBlocos === "S" ? d.blocos.map((b) => this.blocoSoap(this.estado.blocos[b])) : null,
      };
    },
    consultarBloco: (v) => {
      if (v.IdUnidade) this.unidade(v.IdUnidade);
      const b = this.bloco(v.IdBloco);
      return {
        ...this.blocoSoap(b),
        Protocolos: v.SinRetornarProtocolos === "S" ? b.protocolos.map((f) => {
          const d = this.estado.documentos[f];
          return { ProtocoloFormatado: f, Identificacao: `${this.catalogo.series.find((s) => s.IdSerie === d.IdSerie)?.Nome ?? ""} ${d.Numero ?? ""}`.trim(), Assinaturas: d.assinaturas.map((a) => this.assinaturaSoap(a)) };
        }) : [],
      };
    },
    listarAndamentos: (v) => {
      if (v.IdUnidade) this.unidade(v.IdUnidade);
      const p = this.processo(v.ProtocoloProcedimento);
      const ids = (v.Andamentos ?? []) as string[], tar = (v.Tarefas ?? []) as string[], mod = (v.TarefasModulos ?? []) as string[];
      if (!ids.length && !tar.length && !mod.length) throw negocio("Nenhum filtro informado para a listagem de andamentos (andamentos, tarefas ou tarefas de módulo).");
      return p.andamentos.filter((a) => (ids.length && ids.includes(a.IdAndamento)) || (tar.length && tar.includes(a.IdTarefa)))
        .map((a) => this.andamentoSoap(a, v.SinRetornarAtributos === "S"));
    },
    listarUnidades: () => {
      // instância regional: lista as unidades de TODOS os órgãos (o DFP filtra as do órgão do município — D1/S13)
      return this.catalogo.unidades.map((u) => this.unidadeSoap(u.IdUnidade));
    },
    listarTiposProcedimento: (v) => {
      if (v.IdUnidade) this.unidade(v.IdUnidade);
      return this.catalogo.tipos.map((t) => ({ IdTipoProcedimento: t.IdTipoProcedimento, Nome: t.Nome, SinOuvidoriaAnonimo: "N" }));
    },
    listarSeries: (v) => {
      if (v.IdUnidade) this.unidade(v.IdUnidade);
      return this.catalogo.series.map((s) => ({ IdSerie: s.IdSerie, Nome: s.Nome, Aplicabilidade: s.Aplicabilidade }));
    },
    listarHipotesesLegais: (v) => {
      if (v.IdUnidade) this.unidade(v.IdUnidade);
      return this.catalogo.hipoteses.filter((h) => !v.NivelAcesso || h.NivelAcesso === String(v.NivelAcesso))
        .map((h) => ({ IdHipoteseLegal: h.IdHipoteseLegal, Nome: h.Nome, BaseLegal: h.BaseLegal, NivelAcesso: h.NivelAcesso }));
    },
    listarFeriados: (v) => {
      if (v.IdUnidade) this.unidade(v.IdUnidade);
      const ep = (s: unknown) => {
        const m = /^(\d{2})\/(\d{2})\/(\d{4})$/.exec(String(s ?? ""));
        if (!m) throw negocio("Data inválida (dd/mm/aaaa).");
        return Date.UTC(Number(m[3]), Number(m[2]) - 1, Number(m[1]));
      };
      const ini = ep(v.DataInicial), fim = ep(v.DataFinal);
      return this.catalogo.feriados.filter((f) => (!f.IdOrgao || !v.IdOrgao || f.IdOrgao === String(v.IdOrgao)) && ep(f.Data) >= ini && ep(f.Data) <= fim)
        .map((f) => ({ Data: f.Data, Descricao: f.Descricao }));
    },
    listarExtensoesPermitidas: (v) => {
      if (v.IdUnidade) this.unidade(v.IdUnidade);
      return this.catalogo.extensoes.map((e) => ({ IdArquivoExtensao: e.IdArquivoExtensao, Extensao: e.Extensao, Descricao: e.Descricao }));
    },
    listarUsuarios: (v) => {
      const u = this.unidade(v.IdUnidade);
      return this.catalogo.usuarios.filter((x) => x.unidade === u.IdUnidade && (!v.IdUsuario || x.IdUsuario === String(v.IdUsuario)))
        .map((x) => ({ IdUsuario: x.IdUsuario, Sigla: x.Sigla, Nome: x.Nome }));
    },
  };

  private fecharArquivo(a: ArquivoSim) {
    if (a.recebido !== a.Tamanho) return;
    const bytes = this.bytesDoArquivo(a);
    if (md5Hex(bytes) !== a.Hash) {
      delete this.estado.arquivos[a.IdArquivo];
      throw negocio("Hash MD5 do arquivo não confere com o conteúdo recebido.");
    }
    a.ativo = true;
  }

  /** conteúdo do arquivo enviado em partes (cada parte é um Base64 independente) */
  private bytesDoArquivo(a: ArquivoSim): Uint8Array {
    const partes = a.partes.map((p) => this.decodificarB64(p, "Conteudo"));
    const r = new Uint8Array(partes.reduce((n, p) => n + p.length, 0));
    let o = 0;
    for (const p of partes) {
      r.set(p, o);
      o += p.length;
    }
    return r;
  }

  private bloco(id: unknown): BlocoSim {
    const b = this.estado.blocos[String(id ?? "")];
    if (!b) throw negocio(`Bloco [${String(id ?? "")}] não encontrado.`);
    return b;
  }

  private unidadeSoap(id: string) {
    const u = this.catalogo.unidades.find((x) => x.IdUnidade === id)!;
    return { IdUnidade: u.IdUnidade, Sigla: u.Sigla, Descricao: u.Descricao, SinProtocolo: "N", SinArquivamento: "N", SinOuvidoria: "N" };
  }

  private usuarioSoap(sigla: string) {
    const u = this.catalogo.usuarios.find((x) => x.Sigla === sigla);
    return u ? { IdUsuario: u.IdUsuario, Sigla: u.Sigla, Nome: u.Nome } : { IdUsuario: "100000001", Sigla: sigla, Nome: sigla };
  }

  private andamentoSoap(a: AndamentoSim, atributos: boolean) {
    return {
      IdAndamento: a.IdAndamento, IdTarefa: a.IdTarefa, IdTarefaModulo: null, Descricao: a.Descricao, DataHora: a.DataHora,
      Unidade: this.unidadeSoap(a.unidade), Usuario: this.usuarioSoap(a.usuario),
      Atributos: atributos ? a.atributos.map((x) => ({ Nome: x.Nome, Valor: x.Valor, IdOrigem: x.IdOrigem })) : [],
    };
  }

  private assinaturaSoap(a: AssinaturaSim) {
    return { Nome: a.Nome, CargoFuncao: a.CargoFuncao, DataHora: a.DataHora, IdUsuario: a.IdUsuario, IdOrigem: a.IdOrigem, IdOrgao: a.IdOrgao, Sigla: a.Sigla };
  }

  private blocoSoap(b: BlocoSim) {
    return {
      IdBloco: b.IdBloco, Unidade: this.unidadeSoap(b.unidade), Usuario: this.usuarioSoap("DFP"), Descricao: b.Descricao, Tipo: b.Tipo, Estado: b.Estado,
      SinPrioridade: "N", SinRevisao: "N", UsuarioAtribuicao: null, UnidadesDisponibilizacao: b.unidadesDisp.map((u) => this.unidadeSoap(u)),
    };
  }

  // -------------------------------------------------------------------------------------------- administração
  assinar(o: { documento: string; sigla: string; nome?: string; cargo?: string; id_usuario?: string; acao?: string; data_hora?: string }) {
    const d = this.documento(o.documento);
    const p = this.estado.processos[d.processo];
    const u = this.catalogo.usuarios.find((x) => x.Sigla === o.sigla);
    const acao = o.acao === "AUTENTICACAO" ? "AUTENTICACAO" : "ASSINATURA";
    const a: AssinaturaSim = {
      Nome: o.nome ?? u?.Nome ?? o.sigla, CargoFuncao: o.cargo ?? "Agente Fiscal de Posturas", DataHora: o.data_hora ?? this.dataHora(),
      IdUsuario: o.id_usuario ?? u?.IdUsuario ?? "100009999", Sigla: o.sigla, IdOrigem: o.id_usuario ?? u?.IdUsuario ?? "", IdOrgao: "0", acao,
    };
    d.assinaturas.push(a);
    this.andamento(p, acao === "ASSINATURA" ? "5" : "115", `${acao === "ASSINATURA" ? "Assinado" : "Autenticado"} Documento ${d.DocumentoFormatado} por ${o.sigla}`,
      u?.unidade ?? d.unidade, o.sigla, [{ Nome: "DOCUMENTO", Valor: d.DocumentoFormatado, IdOrigem: d.IdDocumento }, { Nome: "USUARIO", Valor: o.sigla, IdOrigem: a.IdUsuario }]);
    return { documento: d.DocumentoFormatado, assinaturas: d.assinaturas.length };
  }

  criarProcesso(o: { unidade?: string; especificacao?: string; interessados?: ContatoSim[]; tipo?: string; nivel?: string; hipotese?: string; observacao?: string; assuntos?: string[] }) {
    const r = this.ops.gerarProcedimento({
      IdUnidade: o.unidade ?? "110000001",
      Procedimento: {
        IdTipoProcedimento: o.tipo ?? "110", Especificacao: o.especificacao ?? "Denúncia de ocupação irregular do passeio (fictícia)",
        Assuntos: (o.assuntos ?? ["01.02"]).map((c) => ({ CodigoEstruturado: c, Descricao: "Fiscalização (fictício)" })),
        Interessados: (o.interessados ?? []).map((i) => ({ IdContato: null, Cpf: i.Cpf, Cnpj: i.Cnpj, Sigla: null, Nome: i.Nome })),
        Observacao: o.observacao ?? null, NivelAcesso: o.nivel ?? "0", IdHipoteseLegal: o.hipotese ?? null,
      },
      Documentos: [], UnidadesEnvio: [], SinManterAbertoUnidade: "S",
    }, { sigla: "OUVIDORIA", chave: "", servico: "" }) as Record<string, string>;
    return { protocolo: r.ProcedimentoFormatado, id_procedimento: r.IdProcedimento };
  }

  peticionar(o: { protocolo: string; serie?: string; usuario?: string; numero?: string }) {
    const p = this.processo(o.protocolo);
    const d = this.criarDocumento({
      Tipo: "R", IdSerie: o.serie ?? "506", Numero: o.numero ?? null, Data: this.dataSimples(), Descricao: "Defesa protocolada por peticionamento eletrônico (fictícia)",
      Remetente: { Nome: "USUARIO EXTERNO" }, NomeArquivo: "defesa.pdf", NivelAcesso: "1", IdHipoteseLegal: "4", Conteudo: btoa("%PDF-1.4 peticao ficticia"),
    }, p, p.abertoEm[0] ?? p.geradoPor, o.usuario ?? "usuario.externo");
    return { documento: d.DocumentoFormatado };
  }

  definirVariante(v: VarianteWsdl) {
    this.wsdlXml = aplicarVariante(this.wsdlBase, v);
    this.contrato = lerWsdl(this.wsdlXml);
  }

  wsdlServido(origem: string): string {
    return this.wsdlXml.replace(/(<soap:address\s+location=")[^"]*(")/, `$1${origem}/sei/ws/SeiWS.php$2`);
  }

  /** estado legível (sem o conteúdo binário dos documentos) */
  resumoEstado() {
    const docs = Object.fromEntries(Object.entries(this.estado.documentos).map(([k, d]) => [k, { ...d, conteudoB64: d.conteudoB64 ? `(${d.tamanho} bytes)` : null }]));
    return { ...this.estado, documentos: docs, arquivos: Object.fromEntries(Object.entries(this.estado.arquivos).map(([k, a]) => [k, { ...a, partes: a.partes.length }])), charset: this.charset, falhas: this.falhas };
  }

  // -------------------------------------------------------------------------------------------- HTTP
  private proximaFalha(op: string): FalhaProgramada | null {
    const f = this.falhas.find((x) => (x.operacao === op || x.operacao === "*") && x.vezes > 0);
    if (!f) return null;
    f.vezes--;
    if (f.vezes <= 0) this.falhas = this.falhas.filter((x) => x !== f);
    return f;
  }

  private xml(status: number, corpo: string): Response {
    return new Response(corpo, { status, headers: { "Content-Type": "text/xml; charset=utf-8" } });
  }

  async tratar(req: Request): Promise<Response> {
    const url = new URL(req.url);
    const origem = `${url.protocol}//${url.host}`;
    try {
      if (url.pathname.startsWith("/_sim/")) return await this.admin(req, url);
      if (req.method === "GET" && ((url.pathname === "/sei/ws/SeiWS.php" && url.search.toLowerCase() === "?wsdl") ||
        (url.pathname === "/sei/controlador_ws.php" && url.searchParams.get("servico") === "sei"))) {
        return new Response(this.wsdlServido(origem), { headers: { "Content-Type": "text/xml; charset=utf-8" } });
      }
      if (url.pathname !== "/sei/ws/SeiWS.php") return new Response("não encontrado", { status: 404 });
      if (req.method !== "POST") return new Response("método não permitido", { status: 405 });
      return await this.soap(req);
    } catch (e) {
      return new Response(JSON.stringify({ erro: (e as Error).message }), { status: 500, headers: { "Content-Type": "application/json" } });
    }
  }

  private async soap(req: Request): Promise<Response> {
    const ct = req.headers.get("content-type") ?? "";
    const tam = Number(req.headers.get("content-length") ?? "0");
    if (tam > this.maxPedido) return new Response("Request Entity Too Large", { status: 413 });
    const corpo = await req.text();
    if (corpo.length > this.maxPedido) return new Response("Request Entity Too Large", { status: 413 });
    if (this.estrito && !/text\/xml/i.test(ct)) return this.xml(500, montarFault("SOAP-ENV:Client", "Bad Request: Content-Type deve ser text/xml (SOAP 1.1)"));
    let pedido;
    try {
      pedido = lerPedidoSoap(corpo, this.contrato);
    } catch (e) {
      return this.xml(500, montarFault("SOAP-ENV:Client", `Bad Request: ${(e as Error).message}`));
    }
    const op = pedido.operacao;
    const acao = (req.headers.get("soapaction") ?? "").replace(/^"|"$/g, "");
    const opc = this.contrato.operacoes[op];
    if (!opc) return this.xml(500, montarFault("SOAP-ENV:Server", `Procedure '${op}' not present`));
    if (this.estrito && acao !== opc.soapAction) return this.xml(500, montarFault("SOAP-ENV:Client", `SOAPAction "${acao}" inválida (esperado "${opc.soapAction}")`));
    if (this.estrito && pedido.problemas.length) {
      this.registrarChamada(op, "?", "FAULT_CONTRATO", { problemas: pedido.problemas.slice(0, 5) });
      return this.xml(500, montarFault("SOAP-ENV:Client", `SOAP-ERROR: Encoding: ${pedido.problemas.slice(0, 5).join("; ")}`));
    }
    const v = pedido.valores as Record<string, unknown>;
    const sis = this.sistemas.find((s) => s.sigla === String(v.SiglaSistema ?? ""));
    if (!sis) {
      this.registrarChamada(op, String(v.SiglaSistema ?? ""), "FAULT_ACESSO");
      return this.xml(500, montarFault("SOAP-ENV:Client", `Sistema [${String(v.SiglaSistema ?? "")}] não encontrado.`));
    }
    if (String(v.IdentificacaoServico ?? "") !== sis.chave) {
      this.registrarChamada(op, sis.sigla, "FAULT_ACESSO");
      return this.xml(500, montarFault("SOAP-ENV:Client", `Chave de acesso inválida para o serviço do sistema ${sis.sigla}.`));
    }
    if (sis.operacoes && !sis.operacoes.includes(op)) {
      this.registrarChamada(op, sis.sigla, "FAULT_ACESSO");
      return this.xml(500, montarFault("SOAP-ENV:Client", `Operação ${op} não foi liberada para o serviço "${sis.servico}" do sistema ${sis.sigla}.`));
    }
    if (sis.unidades && v.IdUnidade && !sis.unidades.includes(String(v.IdUnidade))) {
      this.registrarChamada(op, sis.sigla, "FAULT_ACESSO");
      return this.xml(500, montarFault("SOAP-ENV:Client", `Acesso negado: unidade [${String(v.IdUnidade)}] não liberada para o serviço "${sis.servico}".`));
    }
    const f = this.proximaFalha(op);
    if (f) {
      if (f.tipo === "FAULT_ACESSO") return this.xml(500, montarFault("SOAP-ENV:Client", f.mensagem ?? `Acesso negado ao serviço "${sis.servico}" (simulado).`));
      if (f.tipo === "FAULT_NEGOCIO") return this.xml(500, montarFault("SOAP-ENV:Client", f.mensagem ?? "Tipo de documento não liberado para a unidade (simulado).", "INFRA_VALIDACAO"));
      if (f.tipo === "FAULT_INFRA") return this.xml(500, montarFault("SOAP-ENV:Server", f.mensagem ?? "Erro de conexão com o banco de dados (simulado)."));
      if (f.tipo === "HTTP_502") return new Response("<html><body><h1>502 Bad Gateway</h1></body></html>", { status: 502, headers: { "Content-Type": "text/html" } });
      if (f.tipo === "HTTP_503") return new Response("<html><body><h1>503 Service Unavailable</h1></body></html>", { status: 503, headers: { "Content-Type": "text/html" } });
      if (f.tipo === "TIMEOUT_ANTES") {
        await this.esperar(f.atraso_ms ?? 30_000);
        return this.xml(500, montarFault("SOAP-ENV:Server", "Tempo limite (simulado: nada foi executado)."));
      }
    }
    let resultado: ValorSoap;
    try {
      resultado = this.ops[op] ? this.ops[op](v, sis) : (() => { throw new FaultSim("SOAP-ENV:Server", `Operação ${op} não implementada no simulador.`); })();
      if (f?.tipo === "DUPLICIDADE") {
        try { this.ops[op](v, sis); } catch { /* a cópia falhou: só a primeira vale */ }
      }
    } catch (e) {
      const fs = e instanceof FaultSim ? e : new FaultSim("SOAP-ENV:Server", `Erro interno do simulador: ${(e as Error).message}`);
      this.registrarChamada(op, sis.sigla, "FAULT", { mensagem: fs.message });
      return this.xml(500, montarFault(fs.codigo, fs.message, fs.tipoExcecao));
    }
    this.registrarChamada(op, sis.sigla, "OK", this.resumoPartes(op, v));
    const resposta = montarRespostaSoap(op, { parametros: resultado }, this.contrato);
    if (f?.tipo === "TIMEOUT_APOS_COMMIT") {
      await this.esperar(f.atraso_ms ?? 30_000);
      return this.xml(200, resposta);
    }
    if (f?.tipo === "TRUNCADA") return this.xml(200, resposta.slice(0, Math.floor(resposta.length * 0.6)));
    return this.xml(200, resposta);
  }

  /** resumo das partes para o registro de chamadas (sem a chave, sem Base64) */
  private resumoPartes(op: string, v: Record<string, unknown>): Record<string, unknown> {
    const r: Record<string, unknown> = {};
    const limpar = (x: unknown, prof = 0): unknown => {
      if (prof > 6) return "…";
      if (Array.isArray(x)) return x.map((y) => limpar(y, prof + 1));
      if (x && typeof x === "object") return Object.fromEntries(Object.entries(x).map(([k, y]) => [k, k === "Conteudo" && typeof y === "string" ? `(${y.length} b64)` : limpar(y, prof + 1)]));
      return x;
    };
    for (const [k, x] of Object.entries(v)) if (k !== "IdentificacaoServico") r[k] = k === "Conteudo" && typeof x === "string" ? `(${x.length} b64)` : limpar(x);
    r.__operacao = op;
    return r;
  }

  private registrarChamada(operacao: string, sistema: string, resultado: string, resumo?: Record<string, unknown>) {
    this.estado.chamadas.push({ operacao, sistema, resultado, quando: this.dataHora(), resumo });
    if (this.estado.chamadas.length > 2000) this.estado.chamadas.splice(0, 500);
  }

  private async admin(req: Request, url: URL): Promise<Response> {
    const j = (s: number, o: unknown) => new Response(JSON.stringify(o), { status: s, headers: { "Content-Type": "application/json; charset=utf-8" } });
    const corpo = req.method === "POST" ? await req.json().catch(() => ({})) as Record<string, unknown> : {};
    try {
      switch (url.pathname) {
        case "/_sim/estado":
          return j(200, this.resumoEstado());
        case "/_sim/reset":
          this.reset();
          return j(200, { ok: true });
        case "/_sim/assinar":
          return j(200, this.assinar(corpo as never));
        case "/_sim/falha": {
          const tipos = ["TIMEOUT_APOS_COMMIT", "TIMEOUT_ANTES", "FAULT_ACESSO", "FAULT_NEGOCIO", "FAULT_INFRA", "HTTP_502", "HTTP_503", "TRUNCADA", "DUPLICIDADE"];
          if (!tipos.includes(String(corpo.tipo))) return j(400, { erro: `tipo: ${tipos.join(", ")}` });
          this.falhas.push({ operacao: String(corpo.operacao ?? "*"), tipo: String(corpo.tipo), vezes: Number(corpo.vezes ?? 1), atraso_ms: corpo.atraso_ms as number | undefined, mensagem: corpo.mensagem as string | undefined });
          return j(200, { ok: true, falhas: this.falhas.length });
        }
        case "/_sim/charset":
          if (!["utf8", "latin1"].includes(String(corpo.modo))) return j(400, { erro: "modo: utf8 | latin1" });
          this.charset = corpo.modo as "utf8" | "latin1";
          return j(200, { ok: true, charset: this.charset });
        case "/_sim/wsdl":
          this.definirVariante(String(corpo.variante ?? "referencia") as VarianteWsdl);
          return j(200, { ok: true });
        case "/_sim/relogio":
          this.deslocamentoMs += Number(corpo.avancar_s ?? 0) * 1000;
          return j(200, { agora: this.agora().toISOString() });
        case "/_sim/processo":
          return j(200, this.criarProcesso(corpo as never));
        case "/_sim/peticionar":
          return j(200, this.peticionar(corpo as never));
        case "/_sim/sistema": {
          const s = { sigla: String(corpo.sigla), chave: String(corpo.chave), servico: String(corpo.servico ?? `${corpo.sigla}_SERVICO`), operacoes: corpo.operacoes as string[] | undefined, unidades: corpo.unidades as string[] | undefined };
          this.sistemas = [...this.sistemas.filter((x) => x.sigla !== s.sigla), s];
          return j(200, { ok: true });
        }
      }
      return j(404, { erro: "rota de administração desconhecida" });
    } catch (e) {
      return j(400, { erro: (e as Error).message });
    }
  }

  /** sobe o servidor (127.0.0.1) — devolve a URL base e como parar */
  iniciar(porta: number, host = "127.0.0.1"): { url: string; parar: () => Promise<void> } {
    const ac = new AbortController();
    const srv = Deno.serve({ port: porta, hostname: host, signal: ac.signal, onListen: () => {} }, (r) => this.tratar(r));
    return {
      url: `http://${host}:${porta}`,
      parar: async () => {
        this.cancelarPendentes();
        ac.abort();
        await srv.finished;
      },
    };
  }

  exportar(): string {
    return JSON.stringify({ estado: this.estado, charset: this.charset });
  }
  importar(json: string) {
    const o = JSON.parse(json);
    this.estado = o.estado;
    this.charset = o.charset ?? "utf8";
  }
}

function a64(b: Uint8Array): string {
  let s = "";
  for (let i = 0; i < b.length; i += 0x8000) s += String.fromCharCode(...b.subarray(i, i + 0x8000));
  return btoa(s);
}

export function criarSimulador(o: OpcoesSimulador = {}): SimuladorSei {
  return new SimuladorSei(o);
}

// linha de comando: deno run --allow-net --allow-read [--allow-write] ferramentas/sei-simulador/simulador.ts --porta 8821
//                   [--frouxo] [--chave <chave fictícia>] [--estado arquivo.json]
if (import.meta.main) {
  const arg = (n: string) => {
    const i = Deno.args.indexOf(n);
    return i >= 0 ? Deno.args[i + 1] : undefined;
  };
  const porta = Number(arg("--porta") ?? "8821");
  const chave = arg("--chave") ?? Deno.env.get("SEI_SIM_CHAVE") ?? "chave-ficticia-simulador-nit-0001";
  const sim = criarSimulador({ estrito: !Deno.args.includes("--frouxo"), sistemas: [{ sigla: arg("--sigla") ?? "DFP", chave, servico: "DFP_NIT" }] });
  const arq = arg("--estado");
  if (arq) {
    try {
      sim.importar(Deno.readTextFileSync(arq));
    } catch { /* arquivo novo */ }
    setInterval(() => Deno.writeTextFileSync(arq, sim.exportar()), 5000);
  }
  const s = sim.iniciar(porta);
  console.log(`Simulador do SEI em ${s.url}/sei/ws/SeiWS.php (WSDL: ${s.url}/sei/ws/SeiWS.php?wsdl) — modo ${sim.estrito ? "estrito" : "frouxo"}`);
}
