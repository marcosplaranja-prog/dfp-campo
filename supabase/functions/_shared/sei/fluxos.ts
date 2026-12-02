// Executor dos comandos sei.* da fila v2 (síntese §7.5, §7.8, §7.9, §7.11; CRITICA S1–S3; D7) — o MESMO código no modo
// DIRETO (Edge Function sei-direto) e no PULL (agente na rede do município, lote F). Recebe o envelope v2 que o banco
// montou (app.sei_montar_documento, app.sei_comando, app.sei_verificar, dfp_sei_consultar_processo,
// dfp_admin_solicitar_diagnostico) e devolve os envelopes de RETORNO para dfp_srv_integracao_retorno.
//
// Regras de segurança/idempotência:
//   - operação de escrita NÃO idempotente sem resposta definitiva (tempo esgotado, resposta truncada) nunca é repetida:
//     o executor procura o efeito no SEI (S2: incluirDocumento por listarAndamentos 2/13 + consultarDocumento casando Série,
//     Número e Data; lancarAndamento pelo IdOrigem = evento_uuid; enviarProcesso pelas unidades abertas) e, se não achar,
//     devolve sei.operacao_incerta (o evento vai a INCERTO + pendência SEI_INCERTO; a rotina do banco pede nova procura);
//   - gerarProcedimento incerto não tem busca por identificador externo: incerta com o marcador [DFP tenant=… doc=…];
//   - upload em partes (adicionarArquivo/adicionarConteudoArquivo) que cai no meio recomeça do zero uma vez (o arquivo
//     sem documento é apagado pelo SEI em 24 h) — nada de documento duplicado;
//   - S3/§7.6: sigiloso nunca; restrito exige hipótese; especificação/observação/descrição sem CPF; interessado sem CPF;
//   - D7: consulta de processo minimizada já na origem (sem CPF, sem interessado pessoa física).
// Sem dependências do runtime das Edge Functions: importável pelo agente (deno compile) e pelos testes.
import { ErroSei, mascararPii } from "./cliente.ts";
import { deslocamentoDoIso, epochDeDataHoraSei, epochDeIso, type Fuso, isoComFuso } from "./datas.ts";
import { descobrir, type OpcoesDescoberta, type PreparoInstancia, verificarContrato } from "./descoberta.ts";
import { base64DeBytes, conteudoBase64, montarHtmlDocumento, normalizarCharset } from "./html_documento.ts";
import { md5Hex } from "./md5.ts";
import type { ContratoSei } from "./wsdl.ts";
import { type AndamentoSei, type ContatoSei, type DocumentoSei, OperacoesSei, validarAcesso, validarDocumento } from "./operacoes.ts";

// ------------------------------------------------------------------------------------------------ tipos do contrato v2
export interface EnvelopeComando {
  versao: number;
  evento_uuid: string;
  evento: string;
  ocorrido_em?: string;
  tenant_id?: string;
  conector_id?: string;
  entidade?: { tipo?: string; id?: string; numero?: string } | null;
  sequencia_entidade?: number | null;
  chave_idempotencia?: string;
  tentativa?: number;
  dados: Record<string, unknown>;
}

export interface EnvelopeRetorno {
  versao: 2;
  evento_uuid: string;
  em_resposta_a?: string;
  evento: string;
  ocorrido_em: string;
  entidade?: { tipo: "documento"; id: string };
  versao_externa?: number;
  dados: Record<string, unknown>;
}

export interface ArquivoPdf {
  bytes: Uint8Array;
  /** SHA-256 que o DFP informou para o arquivo (conferido de novo aqui) */
  sha256?: string;
  nome?: string;
}

export interface ContextoSei {
  ops: OperacoesSei;
  /** PDF do documento (DIRETO: Storage pelo dfp_srv_integracao_pdf; PULL: integracao-pdf) */
  obterPdf?: (documentoId: string, papel: string) => Promise<ArquivoPdf>;
  /** fuso do município (IANA ou deslocamento em minutos). Padrão: o do ocorrido_em do envelope, senão America/Sao_Paulo */
  fuso?: Fuso;
  agora?: () => Date;
  esperar?: (ms: number) => Promise<void>;
  /** espera antes de procurar no SEI o efeito de uma escrita sem resposta (padrão 5 s) */
  esperaReconciliacaoMs?: number;
  /** tamanho de cada parte do upload (padrão 5 MiB de bytes) */
  parteBytes?: number;
  /** sigla do sistema no SEI (para reconhecer os andamentos do próprio DFP) */
  siglaSistema?: string;
  /** preparo da instância (contrato do WSDL conferido); com bloqueio, escritas são adiadas */
  instancia?: PreparoInstancia;
  /** descoberta: como obter o WSDL e os dados do órgão */
  descoberta?: OpcoesDescoberta & { baixarWsdl?: () => Promise<string> };
  registrar?: (linha: Record<string, unknown>) => void;
}

export interface ResultadoExecucao {
  /** envelopes de retorno (na ordem) para dfp_srv_integracao_retorno */
  retornos: EnvelopeRetorno[];
  /** recusa do comando sem chamar o SEI (esquema/versão): ack REJEITADO */
  ack?: { status: "REJEITADO"; codigo: string; motivo: string };
  /** devolver à fila sem gastar entrega (ack ADIAR) */
  adiar?: { segundos: number; codigo: string; motivo: string };
  /** resumo para log (sem dados pessoais) */
  resumo: string;
}

/** eventos que gravam no SEI (catálogo da A: escrita = true) — o executor confirma a entrega ANTES de executar */
export const EVENTOS_ESCRITA = new Set(["sei.documento_registrar", "sei.andamento_lancar", "sei.processo_enviar", "sei.processo_concluir"]);
export const EVENTOS_CONHECIDOS = new Set([...EVENTOS_ESCRITA, "sei.processo_verificar", "sei.processo_consultar", "sei.descoberta_solicitada"]);

export function ehEscrita(evento: string): boolean {
  return EVENTOS_ESCRITA.has(evento);
}

// ------------------------------------------------------------------------------------------------ utilitários
const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const CPF_RE = /\b\d{3}\.?\d{3}\.?\d{3}-?\d{2}\b/;

async function sha256Hex(b: Uint8Array | string): Promise<string> {
  const bytes = typeof b === "string" ? new TextEncoder().encode(b) : b;
  const d = await crypto.subtle.digest("SHA-256", bytes as BufferSource);
  return Array.from(new Uint8Array(d)).map((x) => x.toString(16).padStart(2, "0")).join("");
}

/** UUID determinístico do retorno: a mesma entrega gera os mesmos UUIDs (o DFP descarta o reenvio como duplicado) */
export async function uuidDerivado(...partes: (string | number | undefined)[]): Promise<string> {
  const h = await sha256Hex(partes.map((p) => String(p ?? "")).join("|"));
  const v = h.slice(0, 32).split("");
  v[12] = "5";
  v[16] = ((parseInt(v[16], 16) & 0x3) | 0x8).toString(16);
  const x = v.join("");
  return `${x.slice(0, 8)}-${x.slice(8, 12)}-${x.slice(12, 16)}-${x.slice(16, 20)}-${x.slice(20, 32)}`;
}

function texto(x: unknown): string {
  return x === null || x === undefined ? "" : typeof x === "string" ? x : typeof x === "number" ? String(x) : "";
}
function obj(x: unknown): Record<string, unknown> {
  return x && typeof x === "object" && !Array.isArray(x) ? x as Record<string, unknown> : {};
}
function arr(x: unknown): unknown[] {
  return Array.isArray(x) ? x : [];
}

class ErroComando extends Error {
  constructor(public codigo: string, m: string) {
    super(m);
  }
}
function exigir(cond: unknown, campo: string): asserts cond {
  if (!cond) throw new ErroComando("ESQUEMA_INVALIDO", `campo obrigatório ausente ou inválido: ${campo}`);
}
function semCpf(valor: string, campo: string) {
  if (CPF_RE.test(valor)) throw new ErroComando("ESQUEMA_INVALIDO", `${campo} contém número de CPF (proibido no SEI: §7.6)`);
}

/** "SEI_LESTE"-like: id configurado em formato livre ("123" | 123 | {"id": "123"}) */
function idCfg(x: unknown): string | null {
  if (typeof x === "string" || typeof x === "number") return String(x).trim() || null;
  const o = obj(x);
  return o.id !== undefined ? String(o.id).trim() || null : null;
}

function codigoAssunto(x: unknown): string | null {
  if (typeof x === "string" || typeof x === "number") return String(x).trim() || null;
  const o = obj(x);
  return texto(o.codigo ?? o.CodigoEstruturado ?? o.id).trim() || null;
}

// ------------------------------------------------------------------------------------------------ executor
export class ExecutorSei {
  private avisouContrato = false;
  constructor(readonly ctx: ContextoSei) {}

  private agora(): Date {
    return this.ctx.agora ? this.ctx.agora() : new Date();
  }

  private fusoDe(env: EnvelopeComando): Fuso {
    if (this.ctx.fuso !== undefined) return this.ctx.fuso;
    const d = deslocamentoDoIso(env.ocorrido_em);
    return d ?? "America/Sao_Paulo";
  }

  private log(l: Record<string, unknown>) {
    try {
      this.ctx.registrar?.(l);
    } catch { /* nunca derruba */ }
  }

  private async retorno(env: EnvelopeComando, indice: number, evento: string, dados: Record<string, unknown>, o: {
    emRespostaA?: string | null; documentoId?: string | null; versaoExterna?: number;
  } = {}): Promise<EnvelopeRetorno> {
    const r: EnvelopeRetorno = {
      versao: 2,
      evento_uuid: await uuidDerivado(env.evento_uuid, env.tentativa ?? 1, indice, evento),
      evento,
      ocorrido_em: isoComFuso(this.agora(), this.fusoDe(env)),
      dados: JSON.parse(JSON.stringify(dados)),   // sem chaves undefined: o objeto validado é o JSON enviado
    };
    const resp = o.emRespostaA === undefined ? env.evento_uuid : o.emRespostaA;
    if (resp) r.em_resposta_a = resp;
    if (o.documentoId) r.entidade = { tipo: "documento", id: o.documentoId };
    if (o.versaoExterna !== undefined) r.versao_externa = o.versaoExterna;
    return r;
  }

  /** retorno de falha da operação no SEI */
  private async falha(env: EnvelopeComando, indice: number, operacao: string, e: unknown, documentoId?: string | null, extra: Record<string, unknown> = {}): Promise<EnvelopeRetorno> {
    // incerta: escrita não idempotente sem resposta definitiva — ou erro INESPERADO numa escrita (o SEI pode já ter gravado)
    const inesperadoNaEscrita = ehEscrita(env.evento) && !(e instanceof ErroSei) && !(e instanceof ErroComando);
    if ((e instanceof ErroSei && e.incerto) || inesperadoNaEscrita) {
      return await this.retorno(env, indice, "sei.operacao_incerta", {
        operacao, enviado_em: isoComFuso(this.agora(), this.fusoDe(env)),
        mensagem: mascararPii(`${inesperadoNaEscrita ? "erro inesperado no executor: " : ""}${(e as Error).message}`).slice(0, 500),
        tentativa_reconciliacao: false, ...extra,
      }, { documentoId });
    }
    const classe = e instanceof ErroSei ? e.classe : e instanceof ErroComando ? "NEGOCIO" : "INFRA";
    const msg = mascararPii(e instanceof Error ? e.message : String(e)).slice(0, 500);
    const codigo = e instanceof ErroComando ? e.codigo
      : classe === "ACESSO" ? "SEI_ACESSO_NEGADO" : classe === "INFRA" ? "SEI_INDISPONIVEL" : "SEI_REGRA_NEGOCIO";
    // regra de negócio é definitiva (corrigir a configuração e Regerar); infraestrutura/acesso: reenviar depois
    const definitivo = e instanceof ErroComando ? true : classe === "NEGOCIO";
    return await this.retorno(env, indice, "sei.operacao_rejeitada", {
      operacao, classe, codigo, definitivo, mensagem: msg,
      fault_code: e instanceof ErroSei ? e.extra.faultCode : undefined, fault_string: e instanceof ErroSei ? (e.extra.faultString ?? msg) : msg,
      http_status: e instanceof ErroSei ? e.extra.httpStatus : undefined, ...extra,
    }, { documentoId });
  }

  /** valida o envelope sem chamar o SEI (ack REJEITADO quando não serve) */
  validar(env: EnvelopeComando): { codigo: string; motivo: string } | null {
    if (!env || typeof env !== "object") return { codigo: "ESQUEMA_INVALIDO", motivo: "envelope ausente" };
    if (env.versao !== 2) return { codigo: "CONTRATO_VERSAO_NAO_SUPORTADA", motivo: `versão ${env.versao} do contrato` };
    if (!UUID_RE.test(String(env.evento_uuid ?? ""))) return { codigo: "ESQUEMA_INVALIDO", motivo: "evento_uuid inválido" };
    if (!EVENTOS_CONHECIDOS.has(env.evento)) return { codigo: "CONTRATO_VERSAO_NAO_SUPORTADA", motivo: `evento desconhecido pelo executor: ${String(env.evento).slice(0, 60)}` };
    if (!env.dados || typeof env.dados !== "object" || Array.isArray(env.dados)) return { codigo: "ESQUEMA_INVALIDO", motivo: "dados deve ser objeto" };
    const sch = texto(env.dados.schema);
    if (sch) {
      const m = /^dfp\.(sei\.[a-z_]+)\/(\d+)$/.exec(sch);
      if (!m || m[1] !== env.evento) return { codigo: "ESQUEMA_INVALIDO", motivo: `schema ${sch.slice(0, 60)} não corresponde ao evento ${env.evento}` };
      if (m[2] !== "2") return { codigo: "CONTRATO_VERSAO_NAO_SUPORTADA", motivo: `schema ${sch.slice(0, 60)} (o executor conhece a versão 2)` };
    }
    return null;
  }

  /** executa um comando da fila e devolve os retornos (nunca lança: erros viram retorno/ack) */
  async executar(env: EnvelopeComando): Promise<ResultadoExecucao> {
    const inv = this.validar(env);
    if (inv) return { retornos: [], ack: { status: "REJEITADO", ...inv }, resumo: `recusado: ${inv.codigo}` };
    const bloq = this.ctx.instancia?.bloqueio;
    if (bloq && ehEscrita(env.evento)) {
      // S1: WSDL mudou (ou não pôde ser conferido) — escrita adiada; uma descoberta não solicitada avisa o DFP, que
      // revoga a homologação/contrato e abre a pendência para o administrador
      const retornos: EnvelopeRetorno[] = [];
      if (bloq.codigo === "SEI_CONTRATO_DIVERGENTE" && this.ctx.instancia?.verificacao && !this.avisouContrato) {
        this.avisouContrato = true;
        const v = this.ctx.instancia.verificacao;
        retornos.push(await this.retorno(env, 90, "sei.descoberta", {
          contrato_ok: v.contrato_ok, wsdl_sha256: v.wsdl_sha256, wsdl_sha256_completo: v.wsdl_sha256_completo, versao_sei: v.versao_sei,
          divergencias: v.divergencias.slice(0, 50), avisos: v.avisos.slice(0, 20), ok: false, falhas: [bloq.motivo], nao_solicitada: true,
        }, { emRespostaA: null }));
      }
      return { retornos, adiar: { segundos: bloq.adiar_s, codigo: bloq.codigo, motivo: bloq.motivo }, resumo: `adiado: ${bloq.codigo}` };
    }
    try {
      switch (env.evento) {
        case "sei.documento_registrar":
          return await this.documentoRegistrar(env);
        case "sei.andamento_lancar":
          return await this.andamentoLancar(env);
        case "sei.processo_enviar":
          return await this.processoEnviar(env);
        case "sei.processo_concluir":
          return await this.processoConcluir(env);
        case "sei.processo_verificar":
          return await this.processoVerificar(env);
        case "sei.processo_consultar":
          return await this.processoConsultar(env);
        case "sei.descoberta_solicitada":
          return await this.descoberta(env);
      }
    } catch (e) {
      if (e instanceof ErroComando) return { retornos: [], ack: { status: "REJEITADO", codigo: e.codigo, motivo: e.message }, resumo: `recusado: ${e.codigo}` };
      // erro inesperado do executor (sem dados pessoais): numa ESCRITA não se sabe se o SEI já gravou → incerta (nunca
      // reenvio automático); numa leitura → rejeitado como infraestrutura (reenviável)
      const doc = texto(obj(env.dados.documento).documento_id) || texto(env.entidade?.id) || null;
      return { retornos: [await this.falha(env, 99, env.evento, e, doc)], resumo: mascararPii(`erro: ${(e as Error).message}`).slice(0, 200) };
    }
    return { retornos: [], ack: { status: "REJEITADO", codigo: "CONTRATO_VERSAO_NAO_SUPORTADA", motivo: env.evento }, resumo: "desconhecido" };
  }

  // ---------------------------------------------------------------------------------------------- documento_registrar
  private async documentoRegistrar(env: EnvelopeComando): Promise<ResultadoExecucao> {
    const d = env.dados;
    const doc = obj(d.documento), sei = obj(d.sei), proc = obj(d.processo), arq = obj(d.arquivo), abrir = obj(proc.abrir);
    const documentoId = texto(doc.documento_id);
    exigir(documentoId, "documento.documento_id");
    if (env.entidade?.id && env.entidade.id !== documentoId) throw new ErroComando("ESQUEMA_INVALIDO", "entidade diferente de documento.documento_id");
    const tipoSei = texto(d.tipo_sei || sei.tipo) === "G" ? "G" : "R";
    const papel = texto(d.papel || arq.papel) || "ATO";
    const idUnidade = texto(sei.id_unidade);
    exigir(idUnidade, "sei.id_unidade");
    exigir(texto(sei.id_serie), "sei.id_serie");
    exigir(/^\d{2}\/\d{2}\/\d{4}$/.test(texto(sei.data)), "sei.data (dd/mm/aaaa)");
    const protocolo = texto(proc.protocolo);
    const abrirProcesso = !protocolo;
    if (abrirProcesso) exigir(Object.keys(abrir).length && idCfg(abrir.id_tipo_procedimento), "processo.abrir.id_tipo_procedimento (ou processo.protocolo)");
    for (const [campo, v] of [["sei.descricao", sei.descricao], ["sei.nome_arvore", sei.nome_arvore], ["processo.abrir.especificacao", abrir.especificacao],
      ["processo.abrir.observacao", abrir.observacao]] as [string, unknown][]) semCpf(texto(v), campo);
    const contatos = (lst: unknown, campo: string): ContatoSei[] =>
      arr(lst).map((x) => {
        const o = obj(x);
        if (o.cpf || o.Cpf) throw new ErroComando("ESQUEMA_INVALIDO", `${campo}: CPF de interessado nunca vai ao SEI (§7.6)`);
        const nome = texto(o.nome ?? o.Nome).trim().slice(0, 250);
        const cnpj = texto(o.cnpj ?? o.Cnpj).replace(/[^0-9A-Za-z]/g, "").toUpperCase();
        return { Nome: nome || null, Cnpj: cnpj || null };
      }).filter((c) => c.Nome);
    // tudo validado ANTES de buscar o PDF ou chamar o SEI
    const interessadosDoc = contatos(sei.interessados, "sei.interessados");
    const interessadosProc = abrirProcesso ? contatos(abrir.interessados, "processo.abrir.interessados") : [];
    const acesso = validarAcesso(texto(sei.nivel_acesso) || null, texto(sei.id_hipotese_legal) || null, "documento");
    if (abrirProcesso) acesso.push(...validarAcesso(texto(abrir.nivel_acesso) || null, texto(abrir.id_hipotese_legal) || null, "processo"));
    if (acesso.length) throw new ErroComando("ESQUEMA_INVALIDO", acesso.join("; "));

    // conteúdo: PDF assinado (R) ou HTML gerado (G)
    let hashEnviado: string | undefined;
    let conteudo: string | null = null;
    let idArquivo: string | null = null;
    const r0: EnvelopeRetorno[] = [];
    if (tipoSei === "R") {
      exigir(this.ctx.obterPdf, "obterPdf (executor sem acesso ao PDF)");
      exigir(texto(arq.nome), "arquivo.nome");
      let pdf: ArquivoPdf;
      try {
        pdf = await this.ctx.obterPdf(documentoId, papel);
      } catch (e) {
        // falha do lado do DFP (armazenamento): nada foi ao SEI; reenviável
        const err = new ErroSei("obterPdf", "INFRA", "ANTES_DO_ENVIO", `PDF do DFP indisponível: ${(e as Error).message}`);
        return { retornos: [await this.falha(env, 0, "obterPdf", err, documentoId, { codigo: "ERRO_INTERNO" })], resumo: "pdf indisponível" };
      }
      hashEnviado = await sha256Hex(pdf.bytes);
      const esperado = texto(arq.sha256).toLowerCase();
      if (esperado && esperado !== hashEnviado) {
        const e = new ErroComando("SEI_HASH_DIVERGENTE", "o PDF obtido do DFP não tem o SHA-256 do documento assinado: nada foi enviado ao SEI");
        return { retornos: [await this.falha(env, 0, "obterPdf", e, documentoId)], resumo: "hash divergente" };
      }
      const limite = Number(sei.limite_inline_bytes) > 0 ? Number(sei.limite_inline_bytes) : 4 * 1024 * 1024;
      if (pdf.bytes.length <= limite) {
        conteudo = base64DeBytes(pdf.bytes);
      } else {
        try {
          idArquivo = await this.enviarEmPartes(idUnidade, texto(arq.nome), pdf.bytes);
        } catch (e) {
          // upload sem documento: nada foi criado no SEI (o arquivo parcial é apagado em 24 h) → rejeitado, reenviável
          const err = e instanceof ErroSei && e.fase !== "RESPOSTA"
            ? new ErroSei(e.operacao, "INFRA", "RESPOSTA", `envio do arquivo em partes falhou (nenhum documento criado): ${e.message}`) : e;
          return { retornos: [await this.falha(env, 0, "adicionarArquivo", err, documentoId)], resumo: "upload falhou" };
        }
      }
    } else {
      const ct = obj(d.conteudo);
      const html = montarHtmlDocumento({ tipo: texto(doc.tipo) || "DOCUMENTO", numero: texto(sei.numero) || texto(doc.numero), data: texto(sei.data), campos: obj(ct.campos) });
      conteudo = conteudoBase64(html, normalizarCharset(sei.conteudo_charset ?? ct.charset));
    }
    const documento: DocumentoSei = {
      Tipo: tipoSei, ProtocoloProcedimento: abrirProcesso ? null : protocolo, IdSerie: texto(sei.id_serie), Numero: texto(sei.numero) || null,
      NomeArvore: texto(sei.nome_arvore).slice(0, 50) || null, Data: texto(sei.data), Descricao: texto(sei.descricao).slice(0, 250) || null,
      Remetente: tipoSei === "R" ? { Nome: texto(sei.remetente_nome).slice(0, 250) || "DFP Campo" } : null,
      Interessados: interessadosDoc, NomeArquivo: tipoSei === "R" ? texto(arq.nome) : null,
      NivelAcesso: texto(sei.nivel_acesso), IdHipoteseLegal: texto(sei.id_hipotese_legal) || null, Conteudo: conteudo, IdArquivo: idArquivo,
      SinBloqueado: tipoSei === "R" ? (texto(sei.sin_bloqueado) === "N" ? "N" : "S") : "N",
    };
    const prob = validarDocumento(documento, abrirProcesso);
    if (prob.length) throw new ErroComando("ESQUEMA_INVALIDO", prob.join("; "));
    const enviadoEm = this.agora();
    const base = { tipo_sei: tipoSei, papel, ...(hashEnviado ? { hash_pdf_enviado: hashEnviado } : {}) };
    let protocoloFinal = protocolo;
    let reg: { id_documento: string; documento_formatado: string; link_acesso: string; link_processo?: string; reconciliado?: boolean; duplicados?: string[] };
    if (abrirProcesso) {
      try {
        const g = await this.ctx.ops.gerarProcedimento({
          idUnidade,
          procedimento: {
            IdTipoProcedimento: idCfg(abrir.id_tipo_procedimento)!, Especificacao: texto(abrir.especificacao).slice(0, 100) || null,
            Assuntos: arr(abrir.assuntos).map(codigoAssunto).filter((c): c is string => !!c).map((c) => ({ CodigoEstruturado: c })),
            Interessados: interessadosProc, Observacao: texto(abrir.observacao) || texto(d.marcador) || null,
            NivelAcesso: texto(abrir.nivel_acesso), IdHipoteseLegal: texto(abrir.id_hipotese_legal) || null,
          },
          documentos: [documento], sinManterAbertoUnidade: true, sinEnviarEmailNotificacao: false,
        });
        const dr = g.documentos[0];
        if (!g.procedimento_formatado || !dr?.documento_formatado) throw new ErroSei("gerarProcedimento", "INFRA", "SEM_RESPOSTA", "resposta de gerarProcedimento sem o processo ou o documento");
        protocoloFinal = g.procedimento_formatado;
        r0.push(await this.retorno(env, 0, "sei.processo_registrado", {
          protocolo_formatado: g.procedimento_formatado, id_procedimento: g.id_procedimento, link_acesso: g.link_acesso || undefined, origem: "CRIADO_PELO_DFP",
        }, { documentoId }));
        reg = { ...dr, link_processo: g.link_acesso || undefined };
      } catch (e) {
        // §7.9: gerarProcedimento incerto não tem busca por identificador externo → marcador para o operador
        const ret = await this.falha(env, 0, "gerarProcedimento", e, documentoId, { marcador: texto(d.marcador) || texto(abrir.observacao) || undefined });
        return { retornos: [ret], resumo: `gerarProcedimento: ${ret.evento}` };
      }
    } else {
      try {
        reg = await this.ctx.ops.incluirDocumento(idUnidade, documento);
        if (!reg.documento_formatado) throw new ErroSei("incluirDocumento", "INFRA", "SEM_RESPOSTA", "resposta de incluirDocumento sem o número do documento");
      } catch (e) {
        if (e instanceof ErroSei && e.incerto) {
          // S2: procura o documento no processo (Série + Número + Data) antes de declarar incerto
          await this.esperarReconciliacao();
          let achado: Awaited<ReturnType<ExecutorSei["procurarDocumento"]>> | null = null;
          let tentativa: "NAO_ENCONTRADO" | "FALHOU" = "NAO_ENCONTRADO";
          try {
            achado = await this.procurarDocumento(env, idUnidade, protocolo, { idSerie: texto(sei.id_serie), numero: texto(sei.numero), data: texto(sei.data), enviadoEm: enviadoEm.getTime() });
          } catch {
            tentativa = "FALHOU";
          }
          if (!achado) {
            return { retornos: [await this.falha(env, 0, "incluirDocumento", e, documentoId, { tentativa_reconciliacao: true, reconciliacao: tentativa })], resumo: "incluirDocumento incerto" };
          }
          reg = { id_documento: achado.id_documento, documento_formatado: achado.documento_formatado, link_acesso: achado.link_acesso, reconciliado: true, duplicados: achado.duplicados };
        } else {
          return { retornos: [await this.falha(env, 0, "incluirDocumento", e, documentoId)], resumo: "incluirDocumento recusado" };
        }
      }
    }
    // estratégia G: bloco de assinatura para o fiscal assinar no SEI (§7.5 b)
    let idBloco: string | undefined;
    let avisoBloco: string | undefined;
    if (tipoSei === "G") {
      const b = obj(d.bloco);
      try {
        idBloco = await this.ctx.ops.gerarBloco({
          idUnidade, descricao: texto(b.descricao).slice(0, 250) || `DFP - ${texto(sei.data)}`,
          unidadesDisponibilizacao: arr(b.unidades_disponibilizacao).map((u) => idCfg(u)).filter((u): u is string => !!u && u !== idUnidade),
          documentos: [reg.documento_formatado], sinDisponibilizar: true,
        }) || undefined;
      } catch (e) {
        avisoBloco = e instanceof ErroSei && e.incerto
          ? "bloco de assinatura sem confirmação: confira no SEI antes de criar outro"
          : `bloco de assinatura não criado: ${mascararPii((e as Error).message).slice(0, 200)}`;
      }
    }
    r0.push(await this.retorno(env, 1, "sei.documento_registrado", {
      protocolo_processo: protocoloFinal, id_documento: reg.id_documento, documento_formatado: reg.documento_formatado,
      link_acesso: reg.link_acesso || undefined, link_processo: reg.link_processo, id_bloco: idBloco, aviso_bloco: avisoBloco, ...base,
      ...(reg.reconciliado ? { reconciliado: true } : {}), ...(reg.duplicados?.length ? { duplicados: reg.duplicados } : {}),
    }, { documentoId }));
    return { retornos: r0, resumo: `${abrirProcesso ? "gerarProcedimento" : "incluirDocumento"} ok` };
  }

  /** upload em partes (§7.7): adicionarArquivo (Tamanho total + MD5 do arquivo inteiro + 1ª parte) e adicionarConteudoArquivo */
  private async enviarEmPartes(idUnidade: string, nome: string, bytes: Uint8Array): Promise<string> {
    const parte = this.ctx.parteBytes ?? 5 * 1024 * 1024;
    const hash = md5Hex(bytes);
    for (let tentativa = 1; ; tentativa++) {
      try {
        const id = await this.ctx.ops.adicionarArquivo(idUnidade, nome, bytes.length, hash, base64DeBytes(bytes.subarray(0, parte)));
        if (!id) throw new ErroSei("adicionarArquivo", "INFRA", "SEM_RESPOSTA", "adicionarArquivo sem IdArquivo");
        for (let o = parte; o < bytes.length; o += parte) {
          await this.ctx.ops.adicionarConteudoArquivo(idUnidade, id, base64DeBytes(bytes.subarray(o, o + parte)));
        }
        return id;
      } catch (e) {
        // Fault (MD5/tamanho/extensão) é definitivo; queda no meio: recomeça do zero UMA vez (sem documento, nada duplica)
        if (tentativa >= 2 || !(e instanceof ErroSei) || e.fase === "RESPOSTA") throw e;
        this.log({ evento: "sei.upload_recomecado", motivo: e.message.slice(0, 120) });
      }
    }
  }

  /**
   * S2: documento incluído sem resposta → listarAndamentos (tarefas 2 e 13, com atributos) no processo; para cada
   * DOCUMENTO gerado/registrado a partir de (enviado − 2 min), consultarDocumento e casa Série, Número e Data.
   */
  private async procurarDocumento(env: EnvelopeComando, idUnidade: string | null, protocolo: string, alvo: { idSerie: string; numero: string; data: string; enviadoEm: number | null }) {
    const fuso = this.fusoDe(env);
    const ands = await this.ctx.ops.listarAndamentos(idUnidade, protocolo, { tarefas: ["2", "13"], atributos: true });
    const candidatos: string[] = [];
    for (const a of ands) {
      const t = epochDeDataHoraSei(a.data_hora, fuso);
      if (alvo.enviadoEm !== null && t !== null && t < alvo.enviadoEm - 120_000) continue;
      for (const at of a.atributos) {
        if (at.nome.toUpperCase() === "DOCUMENTO" && at.valor && !candidatos.includes(at.valor)) candidatos.push(at.valor);
      }
    }
    const achados: { id_documento: string; documento_formatado: string; link_acesso: string }[] = [];
    for (const c of candidatos.slice(0, 30)) {
      const doc = await this.ctx.ops.consultarDocumento(idUnidade, c, {});
      const mesmaSerie = !alvo.idSerie || doc.serie?.id === alvo.idSerie;
      const mesmoNumero = !alvo.numero || doc.numero.trim() === alvo.numero.trim();
      const mesmaData = !alvo.data || doc.data.trim().slice(0, 10) === alvo.data;
      if (mesmaSerie && mesmoNumero && mesmaData) achados.push({ id_documento: doc.id_documento, documento_formatado: doc.documento_formatado, link_acesso: doc.link_acesso });
    }
    if (!achados.length) return null;
    // mais de um (proxy que repetiu o pedido): fica o primeiro; os outros vão para a chefia cancelar no SEI
    achados.sort((a, b) => a.documento_formatado.localeCompare(b.documento_formatado));
    return { ...achados[0], duplicados: achados.slice(1).map((x) => x.documento_formatado) };
  }

  // ---------------------------------------------------------------------------------------------- andamentos e tramitação
  private async andamentoLancar(env: EnvelopeComando): Promise<ResultadoExecucao> {
    const d = env.dados;
    const documentoId = texto(env.entidade?.id) || null;
    const protocolo = texto(d.protocolo), idUnidade = texto(d.id_unidade), idTarefa = texto(d.id_tarefa) || "65";
    exigir(protocolo, "protocolo");
    exigir(idUnidade, "id_unidade");
    exigir(idTarefa === "65" || (/^\d+$/.test(idTarefa) && Number(idTarefa) >= 1000), "id_tarefa (65 ou ≥ 1000)");
    let atributos = arr(d.atributos).map((a) => {
      const o = obj(a);
      return { nome: texto(o.nome).toUpperCase(), valor: mascararPii(texto(o.valor)).slice(0, 2000), id_origem: env.evento_uuid };
    }).filter((a) => a.nome && a.valor);
    if (!atributos.length && texto(d.texto)) atributos = [{ nome: "DESCRICAO", valor: mascararPii(texto(d.texto)).slice(0, 2000), id_origem: env.evento_uuid }];
    exigir(idTarefa !== "65" || atributos.some((a) => a.nome === "DESCRICAO"), "atributo DESCRICAO (tarefa 65)");
    const enviadoEm = this.agora().getTime();
    try {
      const a = await this.ctx.ops.lancarAndamento(idUnidade, protocolo, idTarefa, atributos);
      return { retornos: [await this.retorno(env, 0, "sei.andamento_lancado", { protocolo, id_andamento: a?.id_andamento }, { documentoId })], resumo: "andamento ok" };
    } catch (e) {
      if (e instanceof ErroSei && e.incerto) {
        // o andamento leva IdOrigem = evento_uuid: dá para saber se o SEI gravou
        await this.esperarReconciliacao();
        try {
          const ands = await this.ctx.ops.listarAndamentos(idUnidade, protocolo, { tarefas: [idTarefa], atributos: true });
          const desc = atributos.find((x) => x.nome === "DESCRICAO")?.valor;
          const fuso = this.fusoDe(env);
          const achado = ands.find((x) => x.atributos.some((at) => at.id_origem === env.evento_uuid))
            ?? ands.find((x) => desc && x.atributos.some((at) => at.nome.toUpperCase() === "DESCRICAO" && at.valor === desc)
              && (epochDeDataHoraSei(x.data_hora, fuso) ?? 0) >= enviadoEm - 120_000);
          if (achado) {
            return { retornos: [await this.retorno(env, 0, "sei.andamento_lancado", { protocolo, id_andamento: achado.id_andamento, reconciliado: true }, { documentoId })], resumo: "andamento reconciliado" };
          }
          return { retornos: [await this.falha(env, 0, "lancarAndamento", e, documentoId, { tentativa_reconciliacao: true, reconciliacao: "NAO_ENCONTRADO" })], resumo: "andamento incerto" };
        } catch {
          return { retornos: [await this.falha(env, 0, "lancarAndamento", e, documentoId, { tentativa_reconciliacao: true, reconciliacao: "FALHOU" })], resumo: "andamento incerto" };
        }
      }
      return { retornos: [await this.falha(env, 0, "lancarAndamento", e, documentoId)], resumo: "andamento recusado" };
    }
  }

  private async esperarReconciliacao() {
    const ms = this.ctx.esperaReconciliacaoMs ?? 5000;
    if (this.ctx.esperar) await this.ctx.esperar(ms);
    else if (ms > 0) await new Promise((r) => setTimeout(r, ms));
  }

  private async unidadesAbertas(idUnidade: string | null, protocolo: string): Promise<string[]> {
    const p = await this.ctx.ops.consultarProcedimento(idUnidade, protocolo, { unidadesAbertas: true });
    return p.unidades_abertas.map((u) => u.unidade?.id ?? "").filter(Boolean);
  }

  private async processoEnviar(env: EnvelopeComando): Promise<ResultadoExecucao> {
    const d = env.dados;
    const documentoId = texto(env.entidade?.id) || null;
    const protocolo = texto(d.protocolo), idUnidade = texto(d.id_unidade);
    const destinos = arr(d.unidades_destino).map(idCfg).filter((x): x is string => !!x);
    exigir(protocolo, "protocolo");
    exigir(idUnidade, "id_unidade");
    exigir(destinos.length, "unidades_destino");
    const flag = (k: string, padrao: boolean) => (texto(d[k]) ? texto(d[k]) === "S" : padrao);
    try {
      await this.ctx.ops.enviarProcesso({
        idUnidade, protocolo, unidadesDestino: destinos, sinManterAbertoUnidade: flag("sin_manter_aberto_unidade", true),
        sinRemoverAnotacao: flag("sin_remover_anotacao", false), sinEnviarEmailNotificacao: flag("sin_enviar_email_notificacao", true),
        sinReabrir: flag("sin_reabrir", true),
      });
      return { retornos: [await this.retorno(env, 0, "sei.processo_enviado", { protocolo, unidades_destino: destinos }, { documentoId })], resumo: "envio ok" };
    } catch (e) {
      if (e instanceof ErroSei && e.incerto) {
        await this.esperarReconciliacao();
        try {
          const abertas = await this.unidadesAbertas(idUnidade, protocolo);
          if (destinos.every((u) => abertas.includes(u))) {
            return { retornos: [await this.retorno(env, 0, "sei.processo_enviado", { protocolo, unidades_destino: destinos, reconciliado: true }, { documentoId })], resumo: "envio reconciliado" };
          }
          return { retornos: [await this.falha(env, 0, "enviarProcesso", e, documentoId, { tentativa_reconciliacao: true, reconciliacao: "NAO_ENCONTRADO" })], resumo: "envio incerto" };
        } catch {
          return { retornos: [await this.falha(env, 0, "enviarProcesso", e, documentoId, { tentativa_reconciliacao: true, reconciliacao: "FALHOU" })], resumo: "envio incerto" };
        }
      }
      return { retornos: [await this.falha(env, 0, "enviarProcesso", e, documentoId)], resumo: "envio recusado" };
    }
  }

  private async processoConcluir(env: EnvelopeComando): Promise<ResultadoExecucao> {
    const d = env.dados;
    const documentoId = texto(env.entidade?.id) || null;
    const protocolo = texto(d.protocolo), idUnidade = texto(d.id_unidade);
    exigir(protocolo, "protocolo");
    exigir(idUnidade, "id_unidade");
    const jaConcluido = (e: unknown) => e instanceof ErroSei && e.fase === "RESPOSTA" && e.classe === "NEGOCIO" &&
      /(j[áa] (est[áa] |se encontra )?conclu[ií]d|n[ãa]o (est[áa] |se encontra )?aberto na unidade|n[ãa]o possui andamento aberto)/i.test(e.message);
    for (let tentativa = 1; tentativa <= 2; tentativa++) {
      try {
        await this.ctx.ops.concluirProcesso(idUnidade, protocolo);
        return { retornos: [await this.retorno(env, 0, "sei.processo_concluido", { protocolo }, { documentoId })], resumo: "conclusão ok" };
      } catch (e) {
        if (jaConcluido(e)) {
          return { retornos: [await this.retorno(env, 0, "sei.processo_concluido", { protocolo, ja_concluido: true }, { documentoId })], resumo: "já concluído" };
        }
        if (e instanceof ErroSei && e.semResposta && tentativa === 1) {
          // concluir é idempotente na prática: confere e, se ainda aberto, tenta de novo (o SEI recusa concluir 2 vezes)
          await this.esperarReconciliacao();
          try {
            const abertas = await this.unidadesAbertas(idUnidade, protocolo);
            if (!abertas.includes(idUnidade)) {
              return { retornos: [await this.retorno(env, 0, "sei.processo_concluido", { protocolo, reconciliado: true }, { documentoId })], resumo: "conclusão reconciliada" };
            }
          } catch { /* tenta de novo abaixo */ }
          continue;
        }
        return { retornos: [await this.falha(env, 0, "concluirProcesso", e, documentoId)], resumo: "conclusão recusada" };
      }
    }
    return { retornos: [await this.falha(env, 0, "concluirProcesso", new ErroSei("concluirProcesso", "INFRA", "RESPOSTA", "SEI sem resposta na conclusão"), documentoId)], resumo: "conclusão falhou" };
  }

  // ---------------------------------------------------------------------------------------------- verificação (polling)
  private async processoVerificar(env: EnvelopeComando): Promise<ResultadoExecucao> {
    const d = env.dados;
    const protocolo = texto(d.protocolo);
    const idUnidade = texto(d.id_unidade) || null;
    const documentoId = texto(d.documento_id) || texto(env.entidade?.id) || null;
    const motivo = texto(d.motivo).toUpperCase() || "INFORMADO";
    exigir(protocolo, "protocolo");
    exigir(["INFORMADO", "POLLING", "PETICAO", "RECONCILIAR", "ASSINATURA"].includes(motivo), "motivo");
    const fuso = this.fusoDe(env);
    const retornos: EnvelopeRetorno[] = [];
    const versaoExterna = this.agora().getTime();
    const ret = obj(d.retornar);
    let proc;
    try {
      proc = await this.ctx.ops.consultarProcedimento(idUnidade, protocolo, {
        ultimoAndamento: texto(ret.ultimo_andamento) !== "N", unidadesAbertas: texto(ret.unidades_abertas) !== "N",
      });
    } catch (e) {
      if (e instanceof ErroSei && e.naoEncontrado) {
        retornos.push(await this.retorno(env, 9, "sei.processo_verificado", { protocolo, documento_id: documentoId ?? undefined, existe: false, motivo }, { documentoId, versaoExterna }));
        return { retornos, resumo: "processo inexistente" };
      }
      return { retornos: [await this.falha(env, 9, "consultarProcedimento", e, documentoId)], resumo: "verificação falhou" };
    }
    const dados: Record<string, unknown> = {
      protocolo, documento_id: documentoId ?? undefined, existe: true, motivo,
      unidades_abertas: proc.unidades_abertas.filter((u) => u.unidade).map((u) => ({ sigla: u.unidade!.sigla, descricao: u.unidade!.descricao.slice(0, 200) })),
      ultimo_andamento: proc.ultimo_andamento
        ? { data_hora: proc.ultimo_andamento.data_hora, descricao: mascararPii(proc.ultimo_andamento.descricao).slice(0, 300), unidade: proc.ultimo_andamento.unidade?.sigla }
        : undefined,
      concluido: proc.unidades_abertas.length === 0,
    };
    try {
      if (motivo === "PETICAO") {
        dados.peticoes = await this.peticoes(idUnidade, protocolo, texto(d.peticoes_desde), arr(d.tarefas).map(texto).filter(Boolean), fuso);
      } else if (motivo === "RECONCILIAR") {
        const rc = obj(d.reconciliar);
        const uuidOrigem = texto(rc.evento_uuid);
        exigir(UUID_RE.test(uuidOrigem), "reconciliar.evento_uuid");
        const achado = await this.procurarDocumento(env, idUnidade, protocolo, {
          idSerie: texto(rc.id_serie), numero: texto(rc.numero), data: texto(rc.data), enviadoEm: epochDeIso(texto(rc.enviado_em)),
        });
        dados.reconciliacao = { evento_uuid: uuidOrigem, encontrado: !!achado };
        if (achado && documentoId) {
          retornos.push(await this.retorno(env, 0, "sei.documento_registrado", {
            protocolo_processo: protocolo, id_documento: achado.id_documento, documento_formatado: achado.documento_formatado,
            link_acesso: achado.link_acesso || undefined, tipo_sei: "R", papel: texto(rc.papel) || "ATO", hash_pdf_enviado: texto(rc.hash_pdf) || undefined,
            reconciliado: true, ...(achado.duplicados.length ? { duplicados: achado.duplicados } : {}),
          }, { emRespostaA: uuidOrigem, documentoId }));
        }
      } else if (motivo === "ASSINATURA") {
        retornos.push(...await this.assinaturas(env, idUnidade, protocolo, documentoId, arr(d.documentos)));
      }
    } catch (e) {
      if (e instanceof ErroComando) throw e;
      // a consulta principal funcionou: a parte complementar falhou — relata a verificação e a falha
      dados.falha_complementar = mascararPii((e as Error).message).slice(0, 300);
    }
    retornos.push(await this.retorno(env, 9, "sei.processo_verificado", dados, { documentoId, versaoExterna }));
    return { retornos, resumo: `verificação ${motivo}` };
  }

  /** J1: documentos incluídos depois da ciência por quem não é o DFP (peticionamento, protocolo da unidade) */
  private async peticoes(idUnidade: string | null, protocolo: string, desde: string, tarefas: string[], fuso: Fuso) {
    const ini = /^\d{4}-\d{2}-\d{2}$/.test(desde) ? epochDeDataHoraSei(`${desde.slice(8, 10)}/${desde.slice(5, 7)}/${desde.slice(0, 4)}`, fuso) : epochDeIso(desde);
    const ands = await this.ctx.ops.listarAndamentos(idUnidade, protocolo, { tarefas: tarefas.length ? tarefas : ["2", "13"], atributos: true });
    const sistema = (this.ctx.siglaSistema ?? "").toLowerCase();
    const out: { documento_formatado: string; data_hora: string; serie?: string; tarefa?: string }[] = [];
    for (const a of ands) {
      const t = epochDeDataHoraSei(a.data_hora, fuso);
      if (ini !== null && (t === null || t < ini)) continue;
      if (sistema && (a.usuario?.sigla ?? "").toLowerCase() === sistema) continue; // incluído pelo próprio DFP
      const df = a.atributos.find((x) => x.nome.toUpperCase() === "DOCUMENTO")?.valor ?? "";
      out.push({ documento_formatado: df, data_hora: a.data_hora, tarefa: a.id_tarefa });
    }
    for (const p of out.slice(0, 10)) {
      if (!p.documento_formatado) continue;
      try {
        p.serie = (await this.ctx.ops.consultarDocumento(idUnidade, p.documento_formatado, {})).serie?.nome;
      } catch { /* série é complementar */ }
    }
    return out.slice(0, 50);
  }

  /** estratégia G: assinaturas do bloco (consultarBloco) ou do documento (consultarDocumento); autenticação ≠ assinatura */
  private async assinaturas(env: EnvelopeComando, idUnidade: string | null, protocolo: string, documentoId: string | null, docs: unknown[]): Promise<EnvelopeRetorno[]> {
    const lista = docs.map(obj).map((x) => ({ id_documento: texto(x.id_documento), documento_formatado: texto(x.documento_formatado), id_bloco: texto(x.id_bloco) }))
      .filter((x) => x.documento_formatado);
    const porDoc = new Map<string, { nome: string; cargo: string; sigla: string; id_usuario: string; data_hora: string }[]>();
    const blocos = [...new Set(lista.map((x) => x.id_bloco).filter(Boolean))];
    for (const b of blocos) {
      const bl = await this.ctx.ops.consultarBloco(idUnidade, b);
      for (const p of bl.protocolos) {
        if (p.assinaturas.length) porDoc.set(p.protocolo_formatado, p.assinaturas.map((a) => ({ nome: a.nome, cargo: a.cargo, sigla: a.sigla, id_usuario: a.id_usuario, data_hora: a.data_hora })));
      }
    }
    for (const x of lista.filter((y) => !y.id_bloco || !porDoc.has(y.documento_formatado))) {
      const dc = await this.ctx.ops.consultarDocumento(idUnidade, x.documento_formatado, { assinaturas: true });
      if (dc.assinaturas.length) porDoc.set(x.documento_formatado, dc.assinaturas.map((a) => ({ nome: a.nome, cargo: a.cargo, sigla: a.sigla, id_usuario: a.id_usuario, data_hora: a.data_hora })));
    }
    if (!porDoc.size) return [];
    // tarefa 5 = "Assinado Documento", 115 = "Autenticado Documento" (só externo digitalizado: não confere autoria)
    let ands: AndamentoSei[] = [];
    try {
      ands = await this.ctx.ops.listarAndamentos(idUnidade, protocolo, { tarefas: ["5", "115"], atributos: true });
    } catch { /* sem andamentos: assume assinatura (o banco confere a sigla do fiscal — L-05) */ }
    const out: EnvelopeRetorno[] = [];
    let i = 1;
    for (const x of lista) {
      const ass = porDoc.get(x.documento_formatado);
      if (!ass) continue;
      const doDoc = ands.filter((a) => a.atributos.some((at) => at.nome.toUpperCase() === "DOCUMENTO" && at.valor === x.documento_formatado));
      const acao = doDoc.some((a) => a.id_tarefa === "115") && !doDoc.some((a) => a.id_tarefa === "5") ? "AUTENTICACAO" : "ASSINATURA";
      out.push(await this.retorno(env, i++, "sei.documento_assinado", {
        id_documento: x.id_documento || x.documento_formatado, documento_formatado: x.documento_formatado, processo: protocolo, acao, assinaturas: ass,
      }, { emRespostaA: null, documentoId }));
    }
    return out;
  }

  // ---------------------------------------------------------------------------------------------- consulta (D7)
  private async processoConsultar(env: EnvelopeComando): Promise<ResultadoExecucao> {
    const d = env.dados;
    const protocolo = texto(d.protocolo);
    exigir(protocolo, "protocolo");
    const r = obj(d.retornar);
    const sim = (k: string) => texto(r[k]) !== "N";
    let p;
    try {
      p = await this.ctx.ops.consultarProcedimento(texto(d.id_unidade) || null, protocolo, {
        assuntos: sim("assuntos"), interessados: sim("interessados"), observacoes: sim("observacoes"), andamentoGeracao: sim("andamento_geracao"),
        ultimoAndamento: sim("ultimo_andamento"), unidadesAbertas: sim("unidades_abertas"), relacionados: sim("relacionados"),
      });
    } catch (e) {
      if (e instanceof ErroSei && e.naoEncontrado) {
        return { retornos: [await this.retorno(env, 0, "sei.processo_consultado", { existe: false, protocolo, consulta_id: texto(d.consulta_id) || undefined })], resumo: "não encontrado" };
      }
      return { retornos: [await this.falha(env, 0, "consultarProcedimento", e, null)], resumo: "consulta falhou" };
    }
    // minimização na origem (LGPD): só PJ (com CNPJ) entre os interessados; CPF nunca sai da rede do município
    const pj = p.interessados.filter((i) => i.cnpj.replace(/\D/g, "").length === 14 && !i.cpf);
    const and = (a?: AndamentoSei) => a ? { data_hora: a.data_hora, descricao: mascararPii(a.descricao).slice(0, 300), unidade: a.unidade ? { sigla: a.unidade.sigla } : undefined } : undefined;
    const dados = {
      existe: true, consulta_id: texto(d.consulta_id) || undefined, protocolo_formatado: p.procedimento_formatado || protocolo,
      especificacao: mascararPii(p.especificacao).slice(0, 250),
      interessados: pj.map((i) => ({ nome: i.nome.slice(0, 150), cnpj: i.cnpj.replace(/[^0-9A-Za-z]/g, "").toUpperCase() })),
      interessados_omitidos: p.interessados.length - pj.length,
      tipo_procedimento: p.tipo_procedimento, assuntos: p.assuntos.slice(0, 20).map((a) => ({ codigo: a.codigo, descricao: mascararPii(a.descricao).slice(0, 200) })),
      observacoes: p.observacoes.slice(0, 10).map((o) => ({ descricao: mascararPii(o.descricao).slice(0, 500), unidade: o.unidade ? { sigla: o.unidade.sigla } : undefined })),
      unidades_abertas: p.unidades_abertas.filter((u) => u.unidade).slice(0, 20).map((u) => ({ sigla: u.unidade!.sigla, descricao: u.unidade!.descricao.slice(0, 200) })),
      link_acesso: /^https:\/\//.test(p.link_acesso) ? p.link_acesso : undefined, data_autuacao: p.data_autuacao || undefined,
      andamento_geracao: and(p.andamento_geracao), ultimo_andamento: and(p.ultimo_andamento),
      relacionados: p.relacionados.slice(0, 20).map((x) => ({ protocolo: x.procedimento_formatado, tipo: x.tipo })),
    };
    return { retornos: [await this.retorno(env, 0, "sei.processo_consultado", JSON.parse(JSON.stringify(dados)))], resumo: "consulta ok" };
  }

  // ---------------------------------------------------------------------------------------------- descoberta (§7.11, S1)
  private async descoberta(env: EnvelopeComando): Promise<ResultadoExecucao> {
    const o = this.ctx.descoberta ?? {};
    let xml: string;
    try {
      if (!o.baixarWsdl) throw new Error("executor sem a URL do WSDL da instância (url_wsdl)");
      xml = await o.baixarWsdl();
    } catch (e) {
      const dados = { contrato_ok: false, ok: false, falhas: [`WSDL da instância indisponível: ${mascararPii((e as Error).message).slice(0, 300)}`], divergencias: [] };
      return { retornos: [await this.retorno(env, 0, "sei.descoberta", dados)], resumo: "descoberta sem WSDL" };
    }
    let v;
    try {
      v = await verificarContrato(xml);
    } catch (e) {
      const dados = { contrato_ok: false, ok: false, falhas: [`WSDL da instância ilegível: ${(e as Error).message.slice(0, 300)}`], divergencias: ["WSDL ilegível"] };
      return { retornos: [await this.retorno(env, 0, "sei.descoberta", dados)], resumo: "descoberta com WSDL ilegível" };
    }
    // as listagens usam o contrato da PRÓPRIA instância (só o que ela declara)
    const ops = v.contrato_ok ? new OperacoesSei(this.comContrato(v.contrato)) : null;
    const dados = await descobrir(ops, v, { ...o, agora: this.agora(), fuso: o.fuso ?? this.fusoDe(env) });
    return { retornos: [await this.retorno(env, 0, "sei.descoberta", dados)], resumo: `descoberta: contrato ${v.contrato_ok ? "ok" : "divergente"}` };
  }

  private comContrato(c: ContratoSei) {
    // mesmo cliente (URL, sigla, chave), com o contrato lido do WSDL da instância
    return this.ctx.ops.cliente.comContrato(c);
  }

}

