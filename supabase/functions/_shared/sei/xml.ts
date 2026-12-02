// Mensagens SOAP 1.1 RPC/encoded do SeiWS (síntese §7.3; sei-ws.md §4 e §13.1), guiadas pelo CONTRATO (WSDL):
//   - montarPedidoSoap: uma parte por wsdl:part, NA ORDEM DO WSDL (o SoapServer do PHP em RPC é posicional), todas presentes,
//     xsi:nil nos vazios, listas SOAP-ENC:Array com arrayType, estruturas com os campos do tipo na ordem do WSDL;
//     campo que o contrato da instância não declara NUNCA é enviado (com valor → erro, para não sumir dado em silêncio);
//   - lerRespostaSoap: corpo da resposta → valores JS (estrutura → objeto, lista → array, nil → null), Fault → FaultSoap;
//     referências href/id (multiRef do PHP) resolvidas; leitor estrito sem DTD (xml_leitor.ts);
//   - escaparXml: escape das 5 entidades e remoção de caracteres proibidos no XML 1.0 (controle, substitutos isolados).
// Usado pelo cliente (Edge Function sei-direto e agente) e pelo simulador (lado servidor: lerPedidoSoap, montarRespostaSoap,
// montarFault). Sem dependências: importável fora do Supabase.
import type { ContratoSei, Operacao, TipoComplexo } from "./wsdl.ts";
import { atributo, caractereXmlValido, ehNulo, ErroXml, filho, type LimitesXml, lerXml, type NoXml } from "./xml_leitor.ts";

export const NS_SOAP_ENV = "http://schemas.xmlsoap.org/soap/envelope/";
export const NS_SOAP_ENC = "http://schemas.xmlsoap.org/soap/encoding/";
export const NS_XSD = "http://www.w3.org/2001/XMLSchema";
export const NS_XSI = "http://www.w3.org/2001/XMLSchema-instance";

/** valor de uma parte: texto (xsd:string), estrutura (objeto), lista (array); null/undefined = vazio (xsi:nil) */
export type ValorSoap = string | number | null | undefined | ValorSoap[] | { [campo: string]: ValorSoap };

export class ErroSerializacao extends Error {
  constructor(m: string) {
    super(m);
    this.name = "ErroSerializacao";
  }
}

/** remove caracteres que o XML 1.0 proíbe (controle, substitutos isolados, U+FFFE/U+FFFF) — nunca têm significado no SEI */
export function limparTextoXml(s: string): string {
  let r = "";
  let mudou = false;
  for (const ch of s) {
    const cp = ch.codePointAt(0)!;
    if (caractereXmlValido(cp) && !(cp >= 0xd800 && cp <= 0xdfff)) r += ch;
    else mudou = true;
  }
  return mudou ? r : s;
}

/** escape para texto e atributos XML */
export function escaparXml(s: string): string {
  return limparTextoXml(s).replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;").replace(/"/g, "&quot;")
    .replace(/'/g, "&apos;").replace(/\r/g, "&#13;");
}

const MAX_PROF = 24;

function tipoLocal(tipo: string): string | null {
  return tipo.startsWith("tns:") ? tipo.slice(4) : null;
}

function definicao(contrato: ContratoSei, tipo: string): TipoComplexo | undefined {
  const n = tipoLocal(tipo);
  return n ? contrato.tipos[n] : undefined;
}

function ehLista(contrato: ContratoSei, tipo: string): boolean {
  return definicao(contrato, tipo)?.categoria === "lista";
}

function rotuloTipo(tipo: string, pfx: string): string {
  if (tipo.startsWith("tns:")) return `${pfx}:${tipo.slice(4)}`;
  return tipo; // xsd:string, xsd:base64Binary
}

function textoEscalar(nome: string, v: ValorSoap): string {
  if (typeof v === "string") return v;
  if (typeof v === "number") {
    if (!Number.isFinite(v)) throw new ErroSerializacao(`${nome}: número inválido`);
    return String(v);
  }
  throw new ErroSerializacao(`${nome}: esperado texto, recebido ${Array.isArray(v) ? "lista" : typeof v}`);
}

/** serializa um valor de um elemento de nome `nome` e tipo `tipo` do contrato */
export function serializarValor(nome: string, tipo: string, valor: ValorSoap, contrato: ContratoSei, pfx = "sei", prof = 0): string {
  if (prof > MAX_PROF) throw new ErroSerializacao(`${nome}: estrutura profunda demais`);
  const def = definicao(contrato, tipo);
  if (def?.categoria === "lista") {
    const itens = valor === null || valor === undefined ? [] : valor;
    if (!Array.isArray(itens)) throw new ErroSerializacao(`${nome}: esperada lista (${tipo})`);
    const itemTipo = def.item;
    const corpo = itens.map((x) => serializarValor("item", itemTipo, x, contrato, pfx, prof + 1)).join("");
    return `<${nome} SOAP-ENC:arrayType="${rotuloTipo(itemTipo, pfx)}[${itens.length}]" xsi:type="${rotuloTipo(tipo, pfx)}">${corpo}</${nome}>`;
  }
  if (valor === null || valor === undefined) return `<${nome} xsi:nil="true"/>`;
  if (def?.categoria === "estrutura") {
    if (typeof valor !== "object" || Array.isArray(valor)) throw new ErroSerializacao(`${nome}: esperada estrutura ${tipo}`);
    const obj = valor as Record<string, ValorSoap>;
    const declarados = new Set(def.campos.map((c) => c.nome));
    for (const [k, v] of Object.entries(obj)) {
      if (!declarados.has(k) && v !== null && v !== undefined) {
        throw new ErroSerializacao(`${nome}.${k}: campo não declarado no contrato (${tipo}) da instância`);
      }
    }
    const corpo = def.campos.map((c) => serializarValor(c.nome, c.tipo, obj[c.nome], contrato, pfx, prof + 1)).join("");
    return `<${nome} xsi:type="${rotuloTipo(tipo, pfx)}">${corpo}</${nome}>`;
  }
  if (tipo.startsWith("tns:")) throw new ErroSerializacao(`${nome}: tipo ${tipo} ausente do contrato`);
  return `<${nome} xsi:type="${rotuloTipo(tipo, pfx)}">${escaparXml(textoEscalar(nome, valor))}</${nome}>`;
}

const CABECALHO_ENVELOPE = `<?xml version="1.0" encoding="UTF-8"?>`;

function abrirEnvelope(prefixoEnv: string, pfx: string, ns: string, extra = ""): string {
  return `${CABECALHO_ENVELOPE}<${prefixoEnv}:Envelope xmlns:${prefixoEnv}="${NS_SOAP_ENV}" xmlns:SOAP-ENC="${NS_SOAP_ENC}" ` +
    `xmlns:xsd="${NS_XSD}" xmlns:xsi="${NS_XSI}" xmlns:${pfx}="${escaparXml(ns)}"${extra}><${prefixoEnv}:Body>`;
}

/** operação do contrato (erro se a instância não a declara) */
export function operacaoDoContrato(contrato: ContratoSei, operacao: string): Operacao {
  const op = contrato.operacoes[operacao];
  if (!op) throw new ErroSerializacao(`operação ${operacao} não existe no contrato (WSDL) da instância`);
  return op;
}

/**
 * Pedido SOAP de `operacao` com as partes do contrato NA ORDEM DO WSDL. `valores` traz as partes pelo nome; parte não
 * informada vai como xsi:nil (lista: vazia); parte informada que o contrato não declara → erro.
 */
export function montarPedidoSoap(operacao: string, valores: Record<string, ValorSoap>, contrato: ContratoSei): string {
  const op = operacaoDoContrato(contrato, operacao);
  const nomes = new Set(op.entrada.map((p) => p.nome));
  for (const [k, v] of Object.entries(valores)) {
    if (!nomes.has(k) && v !== undefined && v !== null) throw new ErroSerializacao(`${operacao}: parte ${k} não declarada no WSDL da instância`);
  }
  const ns = op.namespace || contrato.namespace;
  const corpo = op.entrada.map((p) => serializarValor(p.nome, p.tipo, valores[p.nome], contrato, "sei")).join("");
  return abrirEnvelope("soapenv", "sei", ns) + `<sei:${operacao} soapenv:encodingStyle="${NS_SOAP_ENC}">${corpo}</sei:${operacao}>` +
    `</soapenv:Body></soapenv:Envelope>`;
}

/** resposta (lado servidor/simulador), no formato do SoapServer do PHP: <ns1:{op}Response><parametros xsi:type=…> */
export function montarRespostaSoap(operacao: string, valores: Record<string, ValorSoap>, contrato: ContratoSei): string {
  const op = operacaoDoContrato(contrato, operacao);
  const ns = op.namespace || contrato.namespace;
  const corpo = op.saida.map((p) => serializarValor(p.nome, p.tipo, valores[p.nome], contrato, "ns1")).join("");
  return abrirEnvelope("SOAP-ENV", "ns1", ns, ` SOAP-ENV:encodingStyle="${NS_SOAP_ENC}"`) +
    `<ns1:${operacao}Response>${corpo}</ns1:${operacao}Response></SOAP-ENV:Body></SOAP-ENV:Envelope>`;
}

/** Fault no formato do SoapServer do PHP com o detalhe infra_tipo_excecao do SEI (sei-ws.md §5.3, §9) */
export function montarFault(codigo: string, mensagem: string, tipoExcecao = "INFRA_ERRO"): string {
  return `${CABECALHO_ENVELOPE}<SOAP-ENV:Envelope xmlns:SOAP-ENV="${NS_SOAP_ENV}"><SOAP-ENV:Body><SOAP-ENV:Fault>` +
    `<faultcode>${escaparXml(codigo)}</faultcode><faultstring>${escaparXml(mensagem)}</faultstring>` +
    `<detail><item><key>infra_tipo_excecao</key><value>${escaparXml(tipoExcecao)}</value></item></detail>` +
    `</SOAP-ENV:Fault></SOAP-ENV:Body></SOAP-ENV:Envelope>`;
}

export interface FaultSoap {
  codigo: string;
  mensagem: string;
  detalhe: Record<string, string>;
}

export interface MensagemSoap {
  /** nome local do elemento da operação (pedido: "gerarProcedimento"; resposta: "gerarProcedimentoResponse") */
  elemento: string;
  corpo: NoXml;
  fault?: FaultSoap;
  /** índice id → elemento (multiRef/href do SOAP-ENC) */
  refs: Map<string, NoXml>;
}

function indexarRefs(no: NoXml, refs: Map<string, NoXml>, prof = 0) {
  if (prof > 64) return;
  const id = no.atributos["id"];
  if (id !== undefined) refs.set(id, no);
  for (const f of no.filhos) indexarRefs(f, refs, prof + 1);
}

/** Lê um envelope SOAP 1.1 (pedido ou resposta). Lança ErroXml se não for SOAP bem-formado. */
export function lerEnvelopeSoap(xml: string, limites?: LimitesXml): MensagemSoap {
  const raiz = lerXml(xml, limites);
  if (raiz.local !== "Envelope") throw new ErroXml("a mensagem não é um envelope SOAP (raiz diferente de Envelope)");
  const corpo = filho(raiz, "Body");
  if (!corpo) throw new ErroXml("envelope SOAP sem Body");
  const refs = new Map<string, NoXml>();
  indexarRefs(corpo, refs);
  const fault = filho(corpo, "Fault");
  if (fault) {
    const detalhe: Record<string, string> = {};
    const det = filho(fault, "detail");
    for (const it of det?.filhos ?? []) {
      const k = filho(it, "key");
      const v = filho(it, "value");
      if (k && v) detalhe[k.texto.trim()] = v.texto.trim();
      else if (!it.filhos.length) detalhe[it.local] = it.texto.trim();
    }
    return {
      elemento: "Fault",
      corpo,
      refs,
      fault: { codigo: (filho(fault, "faultcode")?.texto ?? "").trim(), mensagem: (filho(fault, "faultstring")?.texto ?? "").trim(), detalhe },
    };
  }
  // o elemento da operação é o primeiro filho do Body que não é multiRef (os multiRef do SOAP-ENC têm id)
  const principal = corpo.filhos.find((f) => f.atributos["id"] === undefined) ?? corpo.filhos[0];
  if (!principal) throw new ErroXml("Body do SOAP vazio");
  return { elemento: principal.local, corpo: principal, refs };
}

/** valor JS de um elemento segundo o tipo do contrato (estrutura → objeto, lista → array, nil → null) */
export function decodificarValor(no: NoXml, tipo: string | undefined, contrato: ContratoSei | undefined, refs: Map<string, NoXml>, prof = 0): unknown {
  if (prof > MAX_PROF) throw new ErroXml("resposta SOAP profunda demais");
  const href = no.atributos["href"];
  if (href && href.startsWith("#")) {
    const alvo = refs.get(href.slice(1));
    if (!alvo) throw new ErroXml(`referência ${href} inexistente na mensagem`);
    return decodificarValor(alvo, tipo, contrato, refs, prof + 1);
  }
  const def = tipo && contrato ? definicao(contrato, tipo) : undefined;
  if (ehNulo(no)) return def?.categoria === "lista" ? [] : null;
  if (def?.categoria === "lista") return no.filhos.map((f) => decodificarValor(f, def.item, contrato, refs, prof + 1));
  if (def?.categoria === "estrutura") {
    const obj: Record<string, unknown> = {};
    for (const f of no.filhos) {
      const campo = def.campos.find((c) => c.nome === f.local);
      obj[f.local] = decodificarValor(f, campo?.tipo, contrato, refs, prof + 1);
    }
    // listas declaradas e ausentes viram [] (o chamador não distingue ausência de lista vazia)
    for (const c of def.campos) if (!(c.nome in obj) && ehLista(contrato!, c.tipo)) obj[c.nome] = [];
    return obj;
  }
  if (tipo && (tipo.startsWith("xsd:") || tipo.startsWith("SOAP-ENC:"))) return no.texto;
  // tipo desconhecido: forma genérica
  if (!no.filhos.length) return no.texto;
  const tipoXsi = atributo(no, "arrayType");
  if (tipoXsi !== undefined || no.filhos.every((f) => f.local === "item")) {
    return no.filhos.map((f) => decodificarValor(f, undefined, contrato, refs, prof + 1));
  }
  const obj: Record<string, unknown> = {};
  for (const f of no.filhos) obj[f.local] = decodificarValor(f, undefined, contrato, refs, prof + 1);
  return obj;
}

export interface RespostaLida {
  fault?: FaultSoap;
  /** partes de saída pelo nome (no SeiWS: "parametros") */
  partes?: Record<string, unknown>;
}

/** Resposta do SeiWS para `operacao` (lança ErroXml se não for a resposta esperada) */
export function lerRespostaSoap(xml: string, operacao: string, contrato: ContratoSei, limites?: LimitesXml): RespostaLida {
  const m = lerEnvelopeSoap(xml, limites);
  if (m.fault) return { fault: m.fault };
  if (m.elemento !== `${operacao}Response`) throw new ErroXml(`resposta inesperada: ${m.elemento.slice(0, 80)} (esperado ${operacao}Response)`);
  const op = contrato.operacoes[operacao];
  const partes: Record<string, unknown> = {};
  for (const f of m.corpo.filhos) {
    const p = op?.saida.find((x) => x.nome === f.local);
    partes[f.local] = decodificarValor(f, p?.tipo, contrato, m.refs);
  }
  if (op) {
    for (const p of op.saida) {
      if (!(p.nome in partes)) throw new ErroXml(`resposta de ${operacao} sem a parte ${p.nome}`);
    }
  }
  return { partes };
}

export interface PedidoLido {
  operacao: string;
  valores: Record<string, unknown>;
  /** divergências do pedido em relação ao contrato (modo estrito do simulador: nome, ordem e presença das partes) */
  problemas: string[];
}

function conferirEstrutura(no: NoXml, tipo: string, contrato: ContratoSei, caminho: string, problemas: string[], refs: Map<string, NoXml>, prof = 0) {
  if (prof > MAX_PROF || ehNulo(no)) return;
  const href = no.atributos["href"];
  if (href && href.startsWith("#")) {
    const alvo = refs.get(href.slice(1));
    if (alvo) conferirEstrutura(alvo, tipo, contrato, caminho, problemas, refs, prof + 1);
    return;
  }
  const def = definicao(contrato, tipo);
  if (!def) return;
  if (def.categoria === "lista") {
    const at = atributo(no, "arrayType");
    const m = at ? /\[(\d+)\]$/.exec(at) : null;
    if (m && Number(m[1]) !== no.filhos.length) problemas.push(`${caminho}: arrayType declara ${m[1]} itens e a lista tem ${no.filhos.length}`);
    no.filhos.forEach((f, i) => conferirEstrutura(f, def.item, contrato, `${caminho}[${i}]`, problemas, refs, prof + 1));
    return;
  }
  const vistos = new Set<string>();
  for (const f of no.filhos) {
    const c = def.campos.find((x) => x.nome === f.local);
    if (!c) {
      problemas.push(`${caminho}.${f.local}: campo não declarado no tipo ${tipo}`);
      continue;
    }
    if (vistos.has(f.local)) problemas.push(`${caminho}.${f.local}: campo repetido`);
    vistos.add(f.local);
    conferirEstrutura(f, c.tipo, contrato, `${caminho}.${f.local}`, problemas, refs, prof + 1);
  }
  for (const c of def.campos) {
    if (c.minOccurs > 0 && !vistos.has(c.nome)) problemas.push(`${caminho}.${c.nome}: campo obrigatório ausente`);
  }
}

/** Lado servidor (simulador): lê um pedido SOAP e confere as partes contra o contrato (nome, ordem, presença, campos). */
export function lerPedidoSoap(xml: string, contrato: ContratoSei, limites?: LimitesXml): PedidoLido {
  const m = lerEnvelopeSoap(xml, limites);
  if (m.fault) throw new ErroXml("pedido SOAP com Fault");
  const operacao = m.elemento;
  const op = contrato.operacoes[operacao];
  const problemas: string[] = [];
  const valores: Record<string, unknown> = {};
  if (!op) return { operacao, valores, problemas: [`operação ${operacao} não existe no WSDL`] };
  const recebidas = m.corpo.filhos;
  op.entrada.forEach((p, i) => {
    const r = recebidas[i];
    if (!r) problemas.push(`parte ${i + 1} (${p.nome}) ausente`);
    else if (r.local !== p.nome) problemas.push(`parte ${i + 1}: esperado ${p.nome}, recebido ${r.local}`);
  });
  if (recebidas.length > op.entrada.length) {
    problemas.push(`partes a mais: ${recebidas.slice(op.entrada.length).map((r) => r.local).join(", ")}`);
  }
  for (const r of recebidas) {
    const p = op.entrada.find((x) => x.nome === r.local);
    if (!p) continue;
    conferirEstrutura(r, p.tipo, contrato, p.nome, problemas, m.refs);
    valores[r.local] = decodificarValor(r, p.tipo, contrato, m.refs);
  }
  return { operacao, valores, problemas };
}
