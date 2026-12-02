// Contrato do SeiWS (WSDL SOAP 1.1 RPC/encoded): leitura, impressão digital canônica e teste de contrato (CRITICA S1).
// - lerWsdl(xml): operações (partes em ORDEM — o PHP SoapServer em RPC é posicional), binding (rpc/encoded, SOAPAction,
//   namespace) e tipos complexos (estruturas xsd:all e listas SOAP-ENC:Array).
// - impressaoDigital(contrato): SHA-256 de uma forma canônica do contrato INTEIRO (todas as operações e tipos), insensível a
//   formatação, comentários, documentação e ao endereço (soap:address). É o "wsdl_sha256" do Testar e descobrir: qualquer
//   mudança real do contrato muda a impressão (o banco revoga a homologação — "sem novo aceite", síntese §7.3).
// - compararContrato(instancia, referencia, operacoes): divergências que impedem o DFP de operar com segurança naquela
//   instância (parte ausente/fora de ordem/tipo trocado, operação ausente, binding diferente, campo que o DFP envia ou lê
//   ausente, campo obrigatório novo que o DFP não preenche). Campos opcionais novos (ex.: Documento.SinAssinado) são só
//   informados (o cliente serializa pelo contrato da instância e só manda o que ela declara).
import { atributo, filhos, lerXml, namespacesDeclarados, type NoXml } from "./xml_leitor.ts";

export const NS_XSD = "http://www.w3.org/2001/XMLSchema";
export const NS_SOAP_ENC = "http://schemas.xmlsoap.org/soap/encoding/";

export interface CampoTipo {
  nome: string;
  /** "xsd:string", "xsd:base64Binary" ou "tns:<Tipo>" */
  tipo: string;
  minOccurs: number;
  nillable: boolean;
}

export type TipoComplexo =
  | { nome: string; categoria: "estrutura"; campos: CampoTipo[] }
  | { nome: string; categoria: "lista"; item: string };

export interface Parte {
  nome: string;
  tipo: string;
}

export interface Operacao {
  nome: string;
  entrada: Parte[];
  saida: Parte[];
  soapAction: string;
  estilo: string;
  uso: string;
  namespace: string;
}

export interface ContratoSei {
  /** targetNamespace (no SEI: "Sei") */
  namespace: string;
  operacoes: Record<string, Operacao>;
  tipos: Record<string, TipoComplexo>;
}

export interface WsdlLido extends ContratoSei {
  /** soap:address (informativo: nunca usado para chamar — a URL vem da configuração) */
  endereco?: string;
}

export class ErroWsdl extends Error {
  constructor(m: string) {
    super(m);
    this.name = "ErroWsdl";
  }
}

/** resolve um QName ("tns:Documento", "xsd:string") para a forma canônica do contrato */
function resolverTipo(qname: string | undefined, ns: Record<string, string>, alvo: string): string {
  if (!qname) return "xsd:string";
  const p = qname.indexOf(":");
  const prefixo = p < 0 ? "" : qname.slice(0, p);
  const local = p < 0 ? qname : qname.slice(p + 1);
  const uri = ns[prefixo];
  if (uri === NS_XSD) return `xsd:${local}`;
  if (uri === NS_SOAP_ENC) return `SOAP-ENC:${local}`;
  if (uri === alvo || uri === undefined) return `tns:${local}`;
  return `{${uri}}${local}`;
}

function escopoNs(pai: Record<string, string>, no: NoXml): Record<string, string> {
  const d = namespacesDeclarados(no);
  return Object.keys(d).length ? { ...pai, ...d } : pai;
}

/** Lê o WSDL do SeiWS. Lança ErroWsdl se não for um WSDL utilizável. */
export function lerWsdl(xml: string): WsdlLido {
  let raiz: NoXml;
  try {
    raiz = lerXml(xml, { maxCaracteres: 4 * 1024 * 1024, maxElementos: 100_000 });
  } catch (e) {
    throw new ErroWsdl(`WSDL ilegível: ${(e as Error).message}`);
  }
  if (raiz.local !== "definitions") throw new ErroWsdl("o documento não é um WSDL (raiz diferente de definitions)");
  const nsRaiz = escopoNs({}, raiz);
  const alvo = atributo(raiz, "targetNamespace") ?? "";
  const tipos: Record<string, TipoComplexo> = {};
  // tipos (xsd:schema dentro de wsdl:types)
  for (const t of filhos(raiz, "types")) {
    const nsT = escopoNs(nsRaiz, t);
    for (const sch of filhos(t, "schema")) {
      const nsS = escopoNs(nsT, sch);
      for (const ct of filhos(sch, "complexType")) {
        const nsC = escopoNs(nsS, ct);
        const nome = atributo(ct, "name");
        if (!nome) continue;
        const all = filhos(ct, "all")[0] ?? filhos(ct, "sequence")[0];
        const cc = filhos(ct, "complexContent")[0];
        if (all) {
          tipos[nome] = {
            nome,
            categoria: "estrutura",
            campos: filhos(all, "element").map((el) => ({
              nome: atributo(el, "name") ?? "",
              tipo: resolverTipo(atributo(el, "type"), escopoNs(nsC, el), alvo),
              minOccurs: Number(atributo(el, "minOccurs") ?? "1"),
              nillable: (atributo(el, "nillable") ?? "false") === "true",
            })),
          };
        } else if (cc) {
          const rest = filhos(cc, "restriction")[0];
          const at = rest ? filhos(rest, "attribute")[0] : undefined;
          const arrayType = at ? (at.atributos["wsdl:arrayType"] ?? atributo(at, "arrayType")) : undefined;
          if (arrayType) {
            tipos[nome] = { nome, categoria: "lista", item: resolverTipo(arrayType.replace(/\[\]$/, ""), escopoNs(nsC, at!), alvo) };
          } else {
            tipos[nome] = { nome, categoria: "estrutura", campos: [] };
          }
        } else {
          tipos[nome] = { nome, categoria: "estrutura", campos: [] };
        }
      }
    }
  }
  // mensagens
  const mensagens: Record<string, Parte[]> = {};
  for (const m of filhos(raiz, "message")) {
    const nome = atributo(m, "name");
    if (!nome) continue;
    const nsM = escopoNs(nsRaiz, m);
    mensagens[nome] = filhos(m, "part").map((p) => ({
      nome: atributo(p, "name") ?? "",
      tipo: resolverTipo(atributo(p, "type") ?? atributo(p, "element"), escopoNs(nsM, p), alvo),
    }));
  }
  const semPrefixo = (q: string | undefined) => (q ?? "").replace(/^[^:]*:/, "");
  // binding (estilo, uso, SOAPAction, namespace)
  const bind: Record<string, { soapAction: string; estilo: string; uso: string; namespace: string }> = {};
  for (const b of filhos(raiz, "binding")) {
    const sb = b.filhos.find((f) => f.local === "binding");
    const estiloPadrao = sb ? (atributo(sb, "style") ?? "document") : "document";
    for (const op of filhos(b, "operation")) {
      const nome = atributo(op, "name") ?? "";
      const so = op.filhos.find((f) => f.local === "operation");
      const inp = filhos(op, "input")[0];
      const body = inp?.filhos.find((f) => f.local === "body");
      bind[nome] = {
        soapAction: so ? (atributo(so, "soapAction") ?? "") : "",
        estilo: so ? (atributo(so, "style") ?? estiloPadrao) : estiloPadrao,
        uso: body ? (atributo(body, "use") ?? "") : "",
        namespace: body ? (atributo(body, "namespace") ?? "") : "",
      };
    }
  }
  // portType → operações
  const operacoes: Record<string, Operacao> = {};
  for (const pt of filhos(raiz, "portType")) {
    for (const op of filhos(pt, "operation")) {
      const nome = atributo(op, "name");
      if (!nome) continue;
      const entrada = mensagens[semPrefixo(atributo(filhos(op, "input")[0] ?? op, "message"))];
      const saida = mensagens[semPrefixo(atributo(filhos(op, "output")[0] ?? op, "message"))];
      if (!entrada) throw new ErroWsdl(`operação ${nome}: mensagem de entrada não encontrada`);
      const b = bind[nome] ?? { soapAction: "", estilo: "", uso: "", namespace: "" };
      operacoes[nome] = { nome, entrada, saida: saida ?? [], ...b };
    }
  }
  if (Object.keys(operacoes).length === 0) throw new ErroWsdl("WSDL sem operações");
  let endereco: string | undefined;
  for (const s of filhos(raiz, "service")) {
    for (const p of filhos(s, "port")) {
      const a = p.filhos.find((f) => f.local === "address");
      if (a) endereco = atributo(a, "location");
    }
  }
  return { namespace: alvo, operacoes, tipos, endereco };
}

/** forma canônica (JSON estável) do contrato: só o que importa para a chamada */
export function formaCanonica(c: ContratoSei, soOperacoes?: readonly string[]): string {
  const ops = Object.keys(c.operacoes).filter((n) => !soOperacoes || soOperacoes.includes(n)).sort();
  const usados = soOperacoes ? tiposUsados(c, ops) : new Set(Object.keys(c.tipos));
  const tiposOrd = [...usados].filter((n) => c.tipos[n]).sort();
  return JSON.stringify({
    namespace: c.namespace,
    operacoes: ops.map((n) => {
      const o = c.operacoes[n];
      return [o.nome, o.soapAction, o.estilo, o.uso, o.namespace, o.entrada.map((p) => [p.nome, p.tipo]), o.saida.map((p) => [p.nome, p.tipo])];
    }),
    tipos: tiposOrd.map((n) => {
      const t = c.tipos[n];
      return t.categoria === "lista"
        ? [t.nome, "lista", t.item]
        : [t.nome, "estrutura", [...t.campos].sort((a, b) => a.nome.localeCompare(b.nome)).map((f) => [f.nome, f.tipo, f.minOccurs, f.nillable])];
    }),
  });
}

async function sha256Texto(s: string): Promise<string> {
  const d = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(s));
  return Array.from(new Uint8Array(d)).map((b) => b.toString(16).padStart(2, "0")).join("");
}

/** impressão digital canônica do contrato inteiro (ou só das operações dadas) — hex de 64 */
export function impressaoDigital(c: ContratoSei, soOperacoes?: readonly string[]): Promise<string> {
  return sha256Texto(formaCanonica(c, soOperacoes));
}

/** nomes (sem "tns:") dos tipos complexos alcançáveis a partir das partes das operações dadas */
export function tiposUsados(c: ContratoSei, operacoes: readonly string[]): Set<string> {
  const r = new Set<string>();
  const visitar = (tipo: string) => {
    if (!tipo.startsWith("tns:")) return;
    const n = tipo.slice(4);
    if (r.has(n)) return;
    r.add(n);
    const t = c.tipos[n];
    if (!t) return;
    if (t.categoria === "lista") visitar(t.item);
    else for (const f of t.campos) visitar(f.tipo);
  };
  for (const o of operacoes) {
    const op = c.operacoes[o];
    if (!op) continue;
    for (const p of [...op.entrada, ...op.saida]) visitar(p.tipo);
  }
  return r;
}

/** tipos que o DFP ENVIA (alcançáveis pelas partes de entrada) */
function tiposDeEntrada(c: ContratoSei, operacoes: readonly string[]): Set<string> {
  const so: ContratoSei = {
    namespace: c.namespace,
    tipos: c.tipos,
    operacoes: Object.fromEntries(operacoes.filter((o) => c.operacoes[o]).map((o) => [o, { ...c.operacoes[o], saida: [] }])),
  };
  return tiposUsados(so, operacoes);
}

export interface ResultadoComparacao {
  ok: boolean;
  /** problemas que impedem operar (contrato divergente) */
  divergencias: string[];
  /** diferenças toleradas (ex.: campo opcional novo na instância) */
  avisos: string[];
}

/**
 * Teste de contrato (S1): a instância serve para o DFP chamar `operacoes`?
 * `essenciais`: campos que o DFP preenche ou lê (por tipo); ausentes na instância = divergência.
 */
export function compararContrato(
  instancia: ContratoSei,
  referencia: ContratoSei,
  operacoes: readonly string[],
  essenciais: Record<string, readonly string[]> = {},
): ResultadoComparacao {
  const div: string[] = [];
  const av: string[] = [];
  if (instancia.namespace !== referencia.namespace) {
    div.push(`namespace do serviço "${instancia.namespace}" (esperado "${referencia.namespace}")`);
  }
  for (const nome of operacoes) {
    const r = referencia.operacoes[nome];
    const i = instancia.operacoes[nome];
    if (!r) continue;
    if (!i) {
      div.push(`${nome}: operação ausente no WSDL da instância`);
      continue;
    }
    if (i.estilo !== r.estilo || i.uso !== r.uso) div.push(`${nome}: binding ${i.estilo}/${i.uso} (esperado ${r.estilo}/${r.uso})`);
    if (i.soapAction !== r.soapAction) div.push(`${nome}: SOAPAction "${i.soapAction}" (esperado "${r.soapAction}")`);
    if (i.namespace !== r.namespace) div.push(`${nome}: namespace do corpo "${i.namespace}" (esperado "${r.namespace}")`);
    const ni = i.entrada.map((p) => p.nome).join(", ");
    const nr = r.entrada.map((p) => p.nome).join(", ");
    if (ni !== nr) {
      const faltam = r.entrada.filter((p) => !i.entrada.some((q) => q.nome === p.nome)).map((p) => p.nome);
      const sobram = i.entrada.filter((p) => !r.entrada.some((q) => q.nome === p.nome)).map((p) => p.nome);
      const det = faltam.length || sobram.length
        ? [faltam.length ? `ausentes: ${faltam.join(", ")}` : "", sobram.length ? `a mais: ${sobram.join(", ")}` : ""].filter(Boolean).join("; ")
        : "mesmas partes em outra ordem";
      div.push(`${nome}: partes da entrada diferentes (${det}) — esperado [${nr}], instância [${ni}]`);
    } else {
      r.entrada.forEach((p, k) => {
        if (i.entrada[k].tipo !== p.tipo) div.push(`${nome}: parte ${p.nome} do tipo ${i.entrada[k].tipo} (esperado ${p.tipo})`);
      });
    }
    const si = i.saida.map((p) => `${p.nome}:${p.tipo}`).join(", ");
    const sr = r.saida.map((p) => `${p.nome}:${p.tipo}`).join(", ");
    if (si !== sr) div.push(`${nome}: saída [${si}] (esperado [${sr}])`);
  }
  const entrada = tiposDeEntrada(referencia, operacoes);
  for (const nome of tiposUsados(referencia, operacoes)) {
    const r = referencia.tipos[nome];
    const i = instancia.tipos[nome];
    if (!r) continue;
    if (!i) {
      div.push(`tipo ${nome} ausente no WSDL da instância`);
      continue;
    }
    if (i.categoria !== r.categoria) {
      div.push(`tipo ${nome}: ${i.categoria} (esperado ${r.categoria})`);
      continue;
    }
    if (r.categoria === "lista" && i.categoria === "lista") {
      if (r.item !== i.item) div.push(`tipo ${nome}: lista de ${i.item} (esperado ${r.item})`);
      continue;
    }
    if (r.categoria !== "estrutura" || i.categoria !== "estrutura") continue;
    const ess = new Set(essenciais[nome] ?? []);
    for (const f of r.campos) {
      const g = i.campos.find((x) => x.nome === f.nome);
      if (!g) {
        if (ess.has(f.nome)) div.push(`tipo ${nome}: campo ${f.nome} ausente na instância (o DFP usa este campo)`);
        else av.push(`tipo ${nome}: campo ${f.nome} ausente na instância (não usado pelo DFP)`);
      } else if (g.tipo !== f.tipo) {
        div.push(`tipo ${nome}: campo ${f.nome} do tipo ${g.tipo} (esperado ${f.tipo})`);
      }
    }
    for (const g of i.campos) {
      if (r.campos.some((x) => x.nome === g.nome)) continue;
      const obrigatorio = g.minOccurs > 0 && !g.nillable;
      if (entrada.has(nome) && obrigatorio) {
        div.push(`tipo ${nome}: campo obrigatório novo ${g.nome} na instância (o DFP não preenche)`);
      } else {
        av.push(`tipo ${nome}: campo ${g.nome} só na instância (${obrigatorio ? "obrigatório" : "opcional"})`);
      }
    }
  }
  return { ok: div.length === 0, divergencias: div, avisos: av };
}

/** inferência grosseira da versão do SEI pelo contrato (o SOAP não informa a versão) */
export function versaoInferida(c: ContratoSei): string {
  const doc = c.tipos["Documento"];
  const campos = doc && doc.categoria === "estrutura" ? doc.campos.map((f) => f.nome) : [];
  if (campos.includes("SinAssinado")) return "5.1+ (inferida do WSDL)";
  if (c.operacoes["alterarBloco"] || campos.includes("IdItemEtapa")) return "5.x (inferida do WSDL)";
  if (c.operacoes["listarTiposPrioridade"]) return "4.x (inferida do WSDL)";
  return "3.x (inferida do WSDL)";
}
