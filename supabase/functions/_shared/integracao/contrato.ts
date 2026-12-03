// Contrato de integração v2 — tipos, limites, códigos de erro e validação por JSON Schema (DFP Campo 2.14).
// Módulo SEM dependências: usado pelas Edge Functions (integracao-fila, integracao-retorno, integracao-pdf, sei-retorno,
// despachar-webhooks, sei-direto) e pelo agente do município (dfp-agente), para os dois lados validarem com os MESMOS esquemas.
// Os esquemas oficiais estão em contratos/integracao/v2/*.schema.json; esquemas_gerado.ts é a cópia embutida (as Edge Functions
// não leem arquivos fora de supabase/functions), gerada por contratos/integracao/v2/gerar_ts.ts — um teste confere que as
// duas cópias são iguais.
import { ESQUEMAS } from "./esquemas_gerado.ts";

export const VERSAO_CONTRATO = 2;
/** Limites de tamanho (bytes, UTF-8). */
export const LIMITES = {
  envelope_saida: 65_536, //   envelope v2 do DFP (o PDF nunca vai no envelope)
  pedido_fila: 65_536, //      corpo do pull/ack
  retorno: 262_144, //         envelope de retorno (a descoberta do SEI é grande)
  pedido_pdf: 4_096,
  resposta_push: 4_096, //     o despachante guarda no máximo 4 KB da resposta do endpoint
  itens_ack: 100,
  limite_pull: 100,
  limite_pull_padrao: 20,
  url_pdf_segundos: 300, //    URL assinada do PDF (5 min)
} as const;

/** Códigos de erro padronizados (síntese §2.12 + CRITICA). Os de prefixo (GERAARRECAD_<n>, CALCULO_INDISPONIVEL_<n>)
 *  aparecem com o número no fim. Os de transporte (HTTP das Edge Functions) estão no fim. */
export const CODIGOS_NEGOCIO = [
  "CONTRATO_VERSAO_NAO_SUPORTADA", "ESQUEMA_INVALIDO", "SESSAO_INCOMPLETA", "CONFIG_PROCDIVER", "CONFIG_PROCED_TRIBUTARIA",
  "CONFIG_FISCALPROC", "CONFIG_INFLATOR", "CGM_AMBIGUO", "CGM_INCOMPLETO", "CNPJ_ALFANUMERICO_SEM_SUPORTE_ECIDADE",
  "MUNICIPIO_IBGE_NAO_ENCONTRADO", "DOCUMENTO_INVALIDO", "CARACTERE_INVALIDO", "VALOR_PRECISAO", "GERAARRECAD_<n>",
  "AUTODEINFRACAO_TEXTO", "POS_VERIFICACAO_FALHOU", "DUPLICIDADE_SUSPEITA", "CANCELAMENTO_BLOQUEADO_PAGO", "REQUER_ATO_PROCURADORIA",
  "NAO_ENCONTRADO", "FINGERPRINT_DIVERGENTE", "ERRO_INTERNO",
  // CRITICA E2, E4, E5, E9, E12, J3
  "CONFIG_DIVERGENTE", "PROCDIVER_NAO_AUTORIZADA", "VALOR_ACIMA_DO_LIMITE", "TITULAR_ALTERADO", "PROCEDENCIA_DIVIDA_MANUAL",
  "PROCEDENCIA_DIVIDA_INCOMPATIVEL", "CANCELAMENTO_REQUER_BAIXA_BOLETO", "CALCULO_INDISPONIVEL_<n>", "DOMICILIO_NAO_CONFIRMADO",
] as const;
export const CODIGOS_TRANSPORTE = [
  "NAO_AUTENTICADO", "ASSINATURA_INVALIDA", "FORA_DA_JANELA", "NONCE_REPETIDO", "CONECTOR_INATIVO", "MODULO_INATIVO",
  "MODO_NAO_PERMITIDO", "PROIBIDO", "PDF_INDISPONIVEL", "ROTA_DESCONHECIDA", "METODO_NAO_PERMITIDO", "CORPO_GRANDE_DEMAIS",
  "JSON_INVALIDO", "ESQUEMA_INVALIDO", "CONTRATO_VERSAO_NAO_SUPORTADA", "INDISPONIVEL", "ERRO_INTERNO",
] as const;
export type CodigoTransporte = typeof CODIGOS_TRANSPORTE[number];

export type Sistema = "GENERICO" | "ECIDADE" | "SEI";
export type Modo = "PUSH" | "PULL" | "DIRETO" | "MANUAL";

/** Módulo de plano que libera o sistema (mesmo mapa de app.integracao_modulo no banco). */
export const MODULO_DO_SISTEMA: Record<Sistema, string> = {
  GENERICO: "api_webhooks",
  ECIDADE: "integracao_ecidade",
  SEI: "integracao_sei",
};

export interface EntidadeEnvelope {
  tipo: "documento";
  id: string;
  numero?: string | null;
}

/** Envelope v2 de saída (DFP → conector), igual ao que dfp_srv_fila_pull / dfp_srv_integracao_envelope devolvem. */
export interface EnvelopeSaida {
  versao: 2;
  evento_uuid: string;
  evento: string;
  ocorrido_em: string;
  tenant_id: string;
  conector_id: string;
  entidade: EntidadeEnvelope | null;
  sequencia_entidade: number | null;
  chave_idempotencia: string;
  tentativa: number;
  dados: Record<string, unknown>;
  dry_run?: boolean; // só e-Cidade: simulação vigente no momento do pull (E3)
  contrato_wsdl_sha256?: string; // só SEI: impressão do WSDL homologado vigente no momento do pull (S1)
}

/** Envelope v2 de retorno (conector → DFP). O município vem SEMPRE do conector autenticado (o tenant_id do corpo é ignorado). */
export interface EnvelopeRetorno {
  versao: 2;
  evento_uuid: string;
  em_resposta_a?: string | null;
  evento: string;
  ocorrido_em?: string;
  tenant_id?: string;
  entidade?: { tipo?: "documento"; id: string } | null;
  chave_idempotencia?: string | null;
  versao_externa?: number | null;
  dados: Record<string, unknown>;
}

export interface ItemAck {
  evento_uuid: string;
  /**
   * `tentativa` do envelope confirmado (número da entrega): amarra o ack à entrega (DEFEITO-J-3). Opcional na LEITURA (executores
   * anteriores à regra; a sei-direto); o agente 2.14 sempre envia — ver ItemAckAgente em agente/src/dfp_cliente.ts.
   */
  tentativa?: number;
  status: "ENTREGUE" | "REJEITADO" | "ADIAR";
  codigo?: string;
  motivo?: string;
  adiar_segundos?: number;
}

/** Eventos de saída do contrato v2, por sistema (catálogo dfp_integracao_eventos, sentido SAIDA). */
export const EVENTOS_SAIDA: Record<string, "ECIDADE" | "SEI"> = {
  "auto.definitivo": "ECIDADE",
  "auto.simular": "ECIDADE",
  "auto.cancelamento_solicitado": "ECIDADE",
  "contribuinte.verificar": "ECIDADE",
  "ecidade.situacao_solicitada": "ECIDADE",
  "ecidade.reconciliacao_solicitada": "ECIDADE",
  "ecidade.vinculo_manual_solicitado": "ECIDADE",
  "ecidade.diagnostico_solicitado": "ECIDADE",
  "sei.documento_registrar": "SEI",
  "sei.andamento_lancar": "SEI",
  "sei.processo_enviar": "SEI",
  "sei.processo_concluir": "SEI",
  "sei.processo_verificar": "SEI",
  "sei.processo_consultar": "SEI",
  "sei.descoberta_solicitada": "SEI",
};
/** Eventos de saída que GRAVAM no sistema externo (só saem com o conector liberado: homologado e fora da simulação — E3). */
export const EVENTOS_DE_ESCRITA = new Set([
  "auto.definitivo", "auto.cancelamento_solicitado", "sei.documento_registrar", "sei.andamento_lancar", "sei.processo_enviar",
  "sei.processo_concluir",
]);
/** Eventos de saída que levam dados ao tributário: lista fechada + nenhuma chave proibida (L-01/L-08). */
export const EVENTOS_DADOS_TRIBUTARIO = new Set(["auto.definitivo", "auto.simular", "auto.cancelamento_solicitado", "contribuinte.verificar"]);
/** Retornos conhecidos (catálogo, sentido ENTRADA). Outros "ecidade.*"/"sei.*" passam pelo esquema e o banco guarda como REJEITADO. */
export const RETORNOS_CONHECIDOS: Record<string, "ECIDADE" | "SEI"> = {
  "ecidade.contribuinte_verificado": "ECIDADE", "ecidade.contribuinte_rejeitado": "ECIDADE", "ecidade.debito_lancado": "ECIDADE",
  "ecidade.lancamento_simulado": "ECIDADE", "ecidade.lancamento_rejeitado": "ECIDADE", "ecidade.situacao_atualizada": "ECIDADE",
  "ecidade.situacao_rejeitada": "ECIDADE", "ecidade.debito_cancelado": "ECIDADE", "ecidade.cancelamento_rejeitado": "ECIDADE",
  "ecidade.reconciliacao_resultado": "ECIDADE", "ecidade.reconciliacao_rejeitada": "ECIDADE", "ecidade.diagnostico": "ECIDADE",
  "ecidade.vinculo_manual_rejeitado": "ECIDADE",
  "sei.processo_registrado": "SEI", "sei.documento_registrado": "SEI", "sei.documento_assinado": "SEI", "sei.andamento_lancado": "SEI",
  "sei.processo_enviado": "SEI", "sei.processo_concluido": "SEI", "sei.processo_verificado": "SEI", "sei.processo_consultado": "SEI",
  "sei.operacao_rejeitada": "SEI", "sei.operacao_incerta": "SEI", "sei.descoberta": "SEI",
};

/** Chaves que NUNCA podem aparecer nos dados enviados ao tributário (juridico L-08 / síntese §8.7), em qualquer nível. */
export const CHAVES_PROIBIDAS = [
  "telefone", "telefones", "celular", "email", "e_mail", "whatsapp", "recebedor", "ip", "geo", "geolocalizacao", "latitude",
  "longitude", "lat", "lng", "fotos", "foto", "relato", "contatos",
];

// ---------------------------------------------------------------------------------------------------- validador JSON Schema
// Subconjunto do JSON Schema 2020-12 suficiente para o contrato. Palavra-chave desconhecida = erro (nunca ignorada em silêncio).
export interface ErroEsquema {
  caminho: string;
  mensagem: string;
}

type Esquema = Record<string, unknown> | boolean;

const ANOTACOES = new Set(["$schema", "$id", "title", "description", "$comment", "examples", "default", "deprecated", "readOnly", "writeOnly"]);
const SUPORTADAS = new Set([
  "type", "enum", "const", "properties", "required", "additionalProperties", "items", "minItems", "maxItems", "uniqueItems",
  "minLength", "maxLength", "pattern", "format", "minimum", "maximum", "exclusiveMinimum", "exclusiveMaximum", "multipleOf",
  "$ref", "$defs", "oneOf", "anyOf", "allOf", "if", "then", "else", "not", "minProperties", "maxProperties", "propertyNames",
  "patternProperties",
]);

const RE_DATA = /^(\d{4})-(\d{2})-(\d{2})$/;
const RE_DATA_HORA = /^(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2})(:(\d{2})(\.\d{1,9})?)?(Z|[+-]\d{2}:\d{2})$/;
const RE_UUID = /^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$/;
const cacheRegex = new Map<string, RegExp>();
function regex(p: string): RegExp {
  let r = cacheRegex.get(p);
  if (!r) {
    r = new RegExp(p, "u");
    cacheRegex.set(p, r);
  }
  return r;
}
function dataValida(s: string): boolean {
  const m = RE_DATA.exec(s.slice(0, 10));
  if (!m) return false;
  const d = new Date(Date.UTC(+m[1], +m[2] - 1, +m[3]));
  return d.getUTCFullYear() === +m[1] && d.getUTCMonth() === +m[2] - 1 && d.getUTCDate() === +m[3];
}
function confereFormato(formato: string, v: string): boolean {
  switch (formato) {
    case "date": return RE_DATA.test(v) && dataValida(v);
    case "date-time": return RE_DATA_HORA.test(v) && dataValida(v);
    case "uuid": return RE_UUID.test(v);
    default: throw new Error(`formato não suportado pelo validador do contrato: ${formato}`);
  }
}
function tipoDe(v: unknown): string {
  if (v === null) return "null";
  if (Array.isArray(v)) return "array";
  if (typeof v === "number") return Number.isInteger(v) ? "integer" : "number";
  return typeof v;
}
function confereTipo(tipo: string, v: unknown): boolean {
  const t = tipoDe(v);
  if (tipo === "number") return t === "number" || t === "integer";
  if (tipo === "integer") return t === "integer";
  return t === tipo;
}
function igual(a: unknown, b: unknown): boolean {
  return JSON.stringify(ordenar(a)) === JSON.stringify(ordenar(b));
}
function ordenar(v: unknown): unknown {
  if (Array.isArray(v)) return v.map(ordenar);
  if (v && typeof v === "object") {
    return Object.fromEntries(Object.keys(v as Record<string, unknown>).sort().map((k) => [k, ordenar((v as Record<string, unknown>)[k])]));
  }
  return v;
}
function ptr(caminho: string, k: string | number): string {
  return `${caminho}/${String(k).replace(/~/g, "~0").replace(/\//g, "~1")}`;
}

class Validador {
  erros: ErroEsquema[] = [];
  constructor(private readonly registro: Record<string, Record<string, unknown>>, private readonly maxErros = 25) {}

  private resolver(ref: string, raiz: Record<string, unknown>): { esquema: Esquema; raiz: Record<string, unknown> } {
    const [arquivo, frag = ""] = ref.split("#");
    const r = arquivo ? this.registro[arquivo] : raiz;
    if (!r) throw new Error(`$ref para esquema desconhecido: ${ref}`);
    let alvo: unknown = r;
    for (const parte of frag.split("/").filter(Boolean)) {
      alvo = (alvo as Record<string, unknown>)?.[parte.replace(/~1/g, "/").replace(/~0/g, "~")];
      if (alvo === undefined) throw new Error(`$ref não encontrado: ${ref}`);
    }
    return { esquema: alvo as Esquema, raiz: r };
  }

  /** Valida; devolve true/false. Erros acumulados em this.erros (só quando "registrar"). */
  validar(e: Esquema, v: unknown, caminho: string, raiz: Record<string, unknown>, registrar = true): boolean {
    if (e === true) return true;
    if (e === false) return this.falha(registrar, caminho, "nenhum valor é permitido aqui");
    for (const k of Object.keys(e)) {
      if (!SUPORTADAS.has(k) && !ANOTACOES.has(k)) throw new Error(`palavra-chave de esquema não suportada: ${k} (em ${caminho || "/"})`);
    }
    let ok = true;
    const s = e as Record<string, unknown>;
    if (typeof s.$ref === "string") {
      const r = this.resolver(s.$ref, raiz);
      if (!this.validar(r.esquema, v, caminho, r.raiz, registrar)) ok = false;
    }
    if (s.type !== undefined) {
      const tipos = Array.isArray(s.type) ? s.type as string[] : [s.type as string];
      if (!tipos.some((t) => confereTipo(t, v))) {
        return this.falha(registrar, caminho, `deve ser ${tipos.join(" ou ")} (veio ${tipoDe(v)})`);
      }
    }
    if (s.const !== undefined && !igual(s.const, v)) ok = this.falha(registrar, caminho, `deve ser ${JSON.stringify(s.const)}`);
    if (Array.isArray(s.enum) && !s.enum.some((x) => igual(x, v))) {
      ok = this.falha(registrar, caminho, `valor fora da lista (${s.enum.slice(0, 12).map((x) => JSON.stringify(x)).join(", ")})`);
    }
    if (typeof v === "string") {
      const n = [...v].length;
      if (typeof s.minLength === "number" && n < s.minLength) ok = this.falha(registrar, caminho, `mínimo de ${s.minLength} caracteres`);
      if (typeof s.maxLength === "number" && n > s.maxLength) ok = this.falha(registrar, caminho, `máximo de ${s.maxLength} caracteres`);
      if (typeof s.pattern === "string" && !regex(s.pattern).test(v)) ok = this.falha(registrar, caminho, `formato inválido (${s.pattern})`);
      if (typeof s.format === "string" && !confereFormato(s.format, v)) ok = this.falha(registrar, caminho, `não é ${s.format} válido`);
    }
    if (typeof v === "number") {
      if (typeof s.minimum === "number" && v < s.minimum) ok = this.falha(registrar, caminho, `mínimo ${s.minimum}`);
      if (typeof s.maximum === "number" && v > s.maximum) ok = this.falha(registrar, caminho, `máximo ${s.maximum}`);
      if (typeof s.exclusiveMinimum === "number" && v <= s.exclusiveMinimum) ok = this.falha(registrar, caminho, `deve ser maior que ${s.exclusiveMinimum}`);
      if (typeof s.exclusiveMaximum === "number" && v >= s.exclusiveMaximum) ok = this.falha(registrar, caminho, `deve ser menor que ${s.exclusiveMaximum}`);
      if (typeof s.multipleOf === "number") {
        // tolerância relativa: 2286.32 / 0.01 = 228631.99999999997 (ponto flutuante) continua sendo múltiplo de 0,01
        const q = v / s.multipleOf;
        if (Math.abs(q - Math.round(q)) > Math.max(1e-7, Math.abs(q) * 1e-12)) ok = this.falha(registrar, caminho, `deve ser múltiplo de ${s.multipleOf}`);
      }
    }
    if (Array.isArray(v)) {
      if (typeof s.minItems === "number" && v.length < s.minItems) ok = this.falha(registrar, caminho, `mínimo de ${s.minItems} itens`);
      if (typeof s.maxItems === "number" && v.length > s.maxItems) ok = this.falha(registrar, caminho, `máximo de ${s.maxItems} itens`);
      if (s.uniqueItems === true && new Set(v.map((x) => JSON.stringify(ordenar(x)))).size !== v.length) ok = this.falha(registrar, caminho, "itens repetidos");
      if (s.items !== undefined) {
        v.forEach((x, i) => {
          if (!this.validar(s.items as Esquema, x, ptr(caminho, i), raiz, registrar)) ok = false;
        });
      }
    }
    if (v !== null && typeof v === "object" && !Array.isArray(v)) {
      const o = v as Record<string, unknown>;
      const chaves = Object.keys(o);
      if (typeof s.minProperties === "number" && chaves.length < s.minProperties) ok = this.falha(registrar, caminho, `mínimo de ${s.minProperties} campos`);
      if (typeof s.maxProperties === "number" && chaves.length > s.maxProperties) ok = this.falha(registrar, caminho, `máximo de ${s.maxProperties} campos`);
      if (Array.isArray(s.required)) {
        for (const r of s.required as string[]) if (!(r in o)) ok = this.falha(registrar, ptr(caminho, r), "campo obrigatório ausente");
      }
      const props = (s.properties ?? {}) as Record<string, Esquema>;
      const pats = (s.patternProperties ?? {}) as Record<string, Esquema>;
      for (const k of chaves) {
        let coberto = false;
        if (k in props) {
          coberto = true;
          if (!this.validar(props[k], o[k], ptr(caminho, k), raiz, registrar)) ok = false;
        }
        for (const [p, pe] of Object.entries(pats)) {
          if (regex(p).test(k)) {
            coberto = true;
            if (!this.validar(pe, o[k], ptr(caminho, k), raiz, registrar)) ok = false;
          }
        }
        if (!coberto && s.additionalProperties !== undefined) {
          if (s.additionalProperties === false) ok = this.falha(registrar, ptr(caminho, k), "campo não previsto no contrato");
          else if (!this.validar(s.additionalProperties as Esquema, o[k], ptr(caminho, k), raiz, registrar)) ok = false;
        }
        if (s.propertyNames !== undefined && !this.validar(s.propertyNames as Esquema, k, ptr(caminho, k), raiz, registrar)) ok = false;
      }
    }
    if (Array.isArray(s.allOf)) for (const x of s.allOf as Esquema[]) if (!this.validar(x, v, caminho, raiz, registrar)) ok = false;
    if (Array.isArray(s.anyOf) && !(s.anyOf as Esquema[]).some((x) => this.validar(x, v, caminho, raiz, false))) {
      ok = this.falha(registrar, caminho, "não corresponde a nenhuma das formas aceitas");
    }
    if (Array.isArray(s.oneOf)) {
      const n = (s.oneOf as Esquema[]).filter((x) => this.validar(x, v, caminho, raiz, false)).length;
      if (n !== 1) ok = this.falha(registrar, caminho, n === 0 ? "não corresponde a nenhuma das formas aceitas" : "corresponde a mais de uma forma");
    }
    if (s.not !== undefined && this.validar(s.not as Esquema, v, caminho, raiz, false)) ok = this.falha(registrar, caminho, "valor proibido");
    if (s.if !== undefined) {
      if (this.validar(s.if as Esquema, v, caminho, raiz, false)) {
        if (s.then !== undefined && !this.validar(s.then as Esquema, v, caminho, raiz, registrar)) ok = false;
      } else if (s.else !== undefined && !this.validar(s.else as Esquema, v, caminho, raiz, registrar)) ok = false;
    }
    return ok;
  }

  private falha(registrar: boolean, caminho: string, mensagem: string): false {
    if (registrar && this.erros.length < this.maxErros) this.erros.push({ caminho: caminho || "/", mensagem });
    return false;
  }
}

export interface ResultadoValidacao {
  ok: boolean;
  erros: ErroEsquema[];
}

/** Valida um valor contra um esquema do contrato pelo nome do arquivo (ex.: "retorno.ecidade.schema.json") ou por
 *  "<arquivo>#/$defs/<nome>" (ex.: "transporte.schema.json#/$defs/pedido_ack"). */
export function validarEsquema(nome: string, valor: unknown, registro: Record<string, Record<string, unknown>> = ESQUEMAS): ResultadoValidacao {
  const [arquivo, frag = ""] = nome.split("#");
  const raiz = registro[arquivo];
  if (!raiz) throw new Error(`esquema desconhecido: ${nome}`);
  let alvo: unknown = raiz;
  for (const parte of frag.split("/").filter(Boolean)) {
    alvo = (alvo as Record<string, unknown>)?.[parte];
    if (alvo === undefined) throw new Error(`esquema desconhecido: ${nome}`);
  }
  const v = new Validador(registro);
  const ok = v.validar(alvo as Esquema, valor, "", raiz, true);
  return { ok, erros: ok ? [] : v.erros };
}

/** Bytes do JSON em UTF-8. */
export function tamanhoJson(v: unknown): number {
  return new TextEncoder().encode(typeof v === "string" ? v : JSON.stringify(v)).length;
}

/** Procura chaves proibidas em qualquer nível (lista fechada do tributário). Devolve os caminhos encontrados. */
export function chavesProibidas(v: unknown, caminho = ""): string[] {
  const achadas: string[] = [];
  if (Array.isArray(v)) v.forEach((x, i) => achadas.push(...chavesProibidas(x, `${caminho}/${i}`)));
  else if (v && typeof v === "object") {
    for (const [k, x] of Object.entries(v as Record<string, unknown>)) {
      if (CHAVES_PROIBIDAS.includes(k.toLowerCase())) achadas.push(`${caminho}/${k}`);
      achadas.push(...chavesProibidas(x, `${caminho}/${k}`));
    }
  }
  return achadas;
}

/** Erro de contrato com o código padronizado (§2.12). */
export class ErroContrato extends Error {
  constructor(public readonly codigo: "ESQUEMA_INVALIDO" | "CONTRATO_VERSAO_NAO_SUPORTADA", mensagem: string, public readonly erros: ErroEsquema[] = []) {
    super(mensagem);
  }
}

export function resumoErros(erros: ErroEsquema[], max = 5): string {
  return erros.slice(0, max).map((e) => `${e.caminho}: ${e.mensagem}`).join("; ") + (erros.length > max ? ` (+${erros.length - max})` : "");
}

/** Valida um envelope de retorno (conector → DFP) para o sistema do conector. Lança ErroContrato
 *  (CONTRATO_VERSAO_NAO_SUPORTADA se a versão não for 2; ESQUEMA_INVALIDO no resto). */
export function validarRetorno(sistema: Sistema, env: unknown): EnvelopeRetorno {
  if (env === null || typeof env !== "object" || Array.isArray(env)) throw new ErroContrato("ESQUEMA_INVALIDO", "o envelope deve ser um objeto JSON");
  const versao = (env as Record<string, unknown>).versao;
  if (versao !== VERSAO_CONTRATO) {
    throw new ErroContrato("CONTRATO_VERSAO_NAO_SUPORTADA", `o DFP aceita a versão ${VERSAO_CONTRATO} do contrato (veio ${JSON.stringify(versao ?? null)})`);
  }
  if (sistema !== "ECIDADE" && sistema !== "SEI") throw new ErroContrato("ESQUEMA_INVALIDO", "conector sem retorno (sistema genérico)");
  if (tamanhoJson(env) > LIMITES.retorno) throw new ErroContrato("ESQUEMA_INVALIDO", `envelope acima de ${LIMITES.retorno / 1024} KB`);
  const nome = sistema === "ECIDADE" ? "retorno.ecidade.schema.json" : "retorno.sei.schema.json";
  const r = validarEsquema(nome, env);
  if (!r.ok) throw new ErroContrato("ESQUEMA_INVALIDO", `envelope de retorno fora do contrato: ${resumoErros(r.erros)}`, r.erros);
  return env as EnvelopeRetorno;
}

/** Valida um envelope de saída (DFP → conector): esquema (inclusive os dados de cada evento) e as regras que o JSON Schema
 *  não expressa — chave com o prefixo do município, documento dos dados = entidade, marcador do SEI do mesmo município,
 *  nenhuma chave proibida nos dados do tributário, tamanho. Usado pelo DFP antes de entregar (integracao-fila, despachar-webhooks)
 *  e pelo agente ao receber. */
export function validarEnvelopeSaida(env: unknown): ResultadoValidacao {
  const r = validarEsquema("envelope.schema.json", env);
  const erros = [...r.erros];
  if (env && typeof env === "object" && !Array.isArray(env)) {
    const e = env as Partial<EnvelopeSaida> & Record<string, unknown>;
    const dados = (e.dados ?? {}) as Record<string, unknown>;
    if (typeof e.tenant_id === "string" && typeof e.chave_idempotencia === "string" && !e.chave_idempotencia.startsWith(e.tenant_id + ":")) {
      erros.push({ caminho: "/chave_idempotencia", mensagem: "a chave deve começar pelo município do evento ({tenant}:…)" });
    }
    if (tamanhoJson(env) > LIMITES.envelope_saida) erros.push({ caminho: "/", mensagem: `envelope acima de ${LIMITES.envelope_saida / 1024} KB` });
    if (typeof e.evento === "string" && EVENTOS_DADOS_TRIBUTARIO.has(e.evento)) {
      for (const c of chavesProibidas(dados)) erros.push({ caminho: "/dados" + c, mensagem: "dado proibido no envio ao tributário (L-08)" });
    }
    const idEnt = e.entidade && typeof e.entidade === "object" ? (e.entidade as EntidadeEnvelope).id : null;
    const auto = dados.auto as Record<string, unknown> | undefined;
    if ((e.evento === "auto.definitivo" || e.evento === "auto.simular") && auto && idEnt && auto.documento_id !== idEnt) {
      erros.push({ caminho: "/dados/auto/documento_id", mensagem: "documento dos dados difere da entidade do envelope" });
    }
    const doc = dados.documento as Record<string, unknown> | undefined;
    if (e.evento === "sei.documento_registrar" && doc && idEnt && doc.documento_id !== idEnt) {
      erros.push({ caminho: "/dados/documento/documento_id", mensagem: "documento dos dados difere da entidade do envelope" });
    }
    if (typeof dados.marcador === "string" && typeof e.tenant_id === "string" && !dados.marcador.startsWith(`[DFP tenant=${e.tenant_id} `)) {
      erros.push({ caminho: "/dados/marcador", mensagem: "marcador do SEI de outro município" });
    }
  }
  return { ok: erros.length === 0, erros };
}

/** Simulação efetiva de um evento do e-Cidade (CRITICA E3): o MAIS RESTRITIVO entre o dry_run do envelope (vigente no pull),
 *  o congelado no payload e o tipo do evento. Na dúvida (campo ausente em evento de escrita), simula. */
export function dryRunEfetivo(env: Pick<EnvelopeSaida, "evento" | "dry_run" | "dados">): boolean {
  if (env.evento === "auto.simular") return true;
  const doPayload = ((env.dados as Record<string, Record<string, unknown>> | undefined)?.ecidade)?.dry_run;
  if (env.dry_run === true || doPayload === true) return true;
  if (EVENTOS_DE_ESCRITA.has(env.evento) && EVENTOS_SAIDA[env.evento] === "ECIDADE" && env.dry_run !== false) return true;
  return false;
}

/** Versão do esquema dos dados ("dfp.auto.definitivo/2" → 2). O agente recusa (CONTRATO_VERSAO_NAO_SUPORTADA) o que não conhece. */
export function versaoDoEsquemaDosDados(dados: unknown): number | null {
  const s = (dados as Record<string, unknown> | null)?.schema;
  if (typeof s !== "string") return null;
  const m = /\/(\d+)$/.exec(s);
  return m ? Number(m[1]) : null;
}
