// Leitor de XML mínimo, ESTRITO e seguro — respostas SOAP do SEI, WSDL da instância e (no simulador) pedidos SOAP.
// Sem dependências (roda no Deno, nas Edge Functions, no agente compilado e no Node 18+).
// Segurança:
//   - recusa DTD (<!DOCTYPE …>, <!ENTITY …>): sem XXE, sem expansão de entidades ("billion laughs"). O SOAP 1.1 proíbe DTD
//     na mensagem, e o WSDL do SEI não usa DTD.
//   - só as 5 entidades predefinidas e referências numéricas a caracteres válidos do XML 1.0;
//   - limites de tamanho (caracteres), profundidade e número de elementos;
//   - nomes de elemento e de atributo conferidos; atributo repetido recusado; marcação desbalanceada recusada.
// Não resolve namespaces: quem lê usa o nome local (sem prefixo) — o prefixo de cada instância varia (SOAP-ENV, soap, ns1…).

export interface NoXml {
  /** nome qualificado como veio (ex.: "SOAP-ENV:Body") */
  nome: string;
  /** nome sem prefixo ("Body") */
  local: string;
  /** prefixo ("SOAP-ENV") ou "" */
  prefixo: string;
  atributos: Record<string, string>;
  filhos: NoXml[];
  /** texto direto do elemento (concatenado, entidades já decodificadas; sem o texto dos filhos) */
  texto: string;
}

export interface LimitesXml {
  /** tamanho máximo do documento em caracteres (padrão 8 MiB) */
  maxCaracteres?: number;
  /** profundidade máxima de elementos (padrão 64) */
  maxProfundidade?: number;
  /** número máximo de elementos (padrão 200 000) */
  maxElementos?: number;
}

export class ErroXml extends Error {
  constructor(mensagem: string) {
    super(mensagem);
    this.name = "ErroXml";
  }
}

const NOME = /^[A-Za-z_À-￿][A-Za-z0-9_.:\-·À-￿]*$/;
const ENTIDADES: Record<string, string> = { lt: "<", gt: ">", amp: "&", quot: '"', apos: "'" };

/** caractere permitido no XML 1.0 (#x9 | #xA | #xD | [#x20-#xD7FF] | [#xE000-#xFFFD] | [#x10000-#x10FFFF]) */
export function caractereXmlValido(cp: number): boolean {
  return cp === 0x9 || cp === 0xa || cp === 0xd || (cp >= 0x20 && cp <= 0xd7ff) || (cp >= 0xe000 && cp <= 0xfffd) ||
    (cp >= 0x10000 && cp <= 0x10ffff);
}

function decodificar(s: string, onde: string): string {
  if (s.indexOf("&") < 0) return s;
  let saida = "";
  let i = 0;
  while (i < s.length) {
    const amp = s.indexOf("&", i);
    if (amp < 0) {
      saida += s.slice(i);
      break;
    }
    saida += s.slice(i, amp);
    const fim = s.indexOf(";", amp);
    if (fim < 0 || fim - amp > 12) throw new ErroXml(`referência de entidade malformada em ${onde}`);
    const ref = s.slice(amp + 1, fim);
    if (ref[0] === "#") {
      const cp = ref[1] === "x" || ref[1] === "X" ? parseInt(ref.slice(2), 16) : parseInt(ref.slice(1), 10);
      const valido = ref[1] === "x" || ref[1] === "X" ? /^#[xX][0-9a-fA-F]{1,6}$/.test(ref) : /^#[0-9]{1,7}$/.test(ref);
      if (!valido || !Number.isFinite(cp) || !caractereXmlValido(cp)) {
        throw new ErroXml(`referência a caractere inválido (&${ref};) em ${onde}`);
      }
      saida += String.fromCodePoint(cp);
    } else {
      const v = ENTIDADES[ref];
      if (v === undefined) throw new ErroXml(`entidade não permitida (&${ref};) em ${onde}: só as predefinidas do XML`);
      saida += v;
    }
    i = fim + 1;
  }
  return saida;
}

function separarNome(nome: string): { local: string; prefixo: string } {
  const p = nome.indexOf(":");
  return p < 0 ? { local: nome, prefixo: "" } : { local: nome.slice(p + 1), prefixo: nome.slice(0, p) };
}

/** Lê um documento XML inteiro e devolve o elemento raiz. Lança ErroXml se não for XML bem-formado dentro dos limites. */
export function lerXml(xml: string, limites: LimitesXml = {}): NoXml {
  const maxCar = limites.maxCaracteres ?? 8 * 1024 * 1024;
  const maxProf = limites.maxProfundidade ?? 64;
  const maxEl = limites.maxElementos ?? 200_000;
  if (typeof xml !== "string") throw new ErroXml("documento XML ausente");
  if (xml.length > maxCar) throw new ErroXml(`documento XML acima do limite (${xml.length} > ${maxCar} caracteres)`);
  let i = xml.charCodeAt(0) === 0xfeff ? 1 : 0;
  const pilha: NoXml[] = [];
  let raiz: NoXml | null = null;
  let elementos = 0;
  const n = xml.length;
  while (i < n) {
    const lt = xml.indexOf("<", i);
    const texto = xml.slice(i, lt < 0 ? n : lt);
    if (texto.length) {
      if (pilha.length === 0) {
        if (/\S/.test(texto)) throw new ErroXml(raiz ? "conteúdo depois do elemento raiz" : "texto antes do elemento raiz");
      } else {
        if (texto.indexOf("]]>") >= 0) throw new ErroXml("sequência ]]> fora de CDATA");
        pilha[pilha.length - 1].texto += decodificar(texto, pilha[pilha.length - 1].nome);
      }
    }
    if (lt < 0) break;
    if (xml.startsWith("<?", lt)) {
      const fim = xml.indexOf("?>", lt + 2);
      if (fim < 0) throw new ErroXml("instrução de processamento sem fim");
      i = fim + 2;
      continue;
    }
    if (xml.startsWith("<!--", lt)) {
      const fim = xml.indexOf("-->", lt + 4);
      if (fim < 0) throw new ErroXml("comentário sem fim");
      i = fim + 3;
      continue;
    }
    if (xml.startsWith("<![CDATA[", lt)) {
      const fim = xml.indexOf("]]>", lt + 9);
      if (fim < 0) throw new ErroXml("CDATA sem fim");
      if (pilha.length === 0) throw new ErroXml("CDATA fora do elemento raiz");
      pilha[pilha.length - 1].texto += xml.slice(lt + 9, fim);
      i = fim + 3;
      continue;
    }
    if (xml.startsWith("<!", lt)) {
      // DOCTYPE, ENTITY, ELEMENT, ATTLIST…: nunca (XXE / expansão de entidades)
      throw new ErroXml("declaração de tipo de documento (DTD/ENTITY) não é aceita");
    }
    if (xml.startsWith("</", lt)) {
      const fim = xml.indexOf(">", lt + 2);
      if (fim < 0) throw new ErroXml("marca de fechamento sem fim");
      const nome = xml.slice(lt + 2, fim).trim();
      const topo = pilha.pop();
      if (!topo || topo.nome !== nome) throw new ErroXml(`fechamento </${nome.slice(0, 60)}> não corresponde à abertura`);
      if (pilha.length === 0) raiz = topo;
      i = fim + 1;
      continue;
    }
    // marca de abertura: <nome atr="v" …> ou <nome …/>
    if (raiz && pilha.length === 0) throw new ErroXml("mais de um elemento raiz");
    let j = lt + 1;
    while (j < n && !/[\s/>]/.test(xml[j])) j++;
    const nome = xml.slice(lt + 1, j);
    if (!NOME.test(nome)) throw new ErroXml(`nome de elemento inválido: ${nome.slice(0, 60)}`);
    const atributos: Record<string, string> = {};
    let autoFechado = false;
    for (;;) {
      while (j < n && /\s/.test(xml[j])) j++;
      if (j >= n) throw new ErroXml(`marca <${nome}> sem fim`);
      if (xml[j] === ">") {
        j++;
        break;
      }
      if (xml[j] === "/" && xml[j + 1] === ">") {
        autoFechado = true;
        j += 2;
        break;
      }
      const ini = j;
      while (j < n && !/[\s=/>]/.test(xml[j])) j++;
      const an = xml.slice(ini, j);
      if (!NOME.test(an)) throw new ErroXml(`nome de atributo inválido em <${nome}>`);
      while (j < n && /\s/.test(xml[j])) j++;
      if (xml[j] !== "=") throw new ErroXml(`atributo ${an} sem valor em <${nome}>`);
      j++;
      while (j < n && /\s/.test(xml[j])) j++;
      const q = xml[j];
      if (q !== '"' && q !== "'") throw new ErroXml(`valor do atributo ${an} sem aspas em <${nome}>`);
      const fimV = xml.indexOf(q, j + 1);
      if (fimV < 0) throw new ErroXml(`valor do atributo ${an} sem fim em <${nome}>`);
      const bruto = xml.slice(j + 1, fimV);
      if (bruto.indexOf("<") >= 0) throw new ErroXml(`"<" no valor do atributo ${an}`);
      if (Object.prototype.hasOwnProperty.call(atributos, an)) throw new ErroXml(`atributo ${an} repetido em <${nome}>`);
      atributos[an] = decodificar(bruto, `${nome}@${an}`);
      j = fimV + 1;
      if (j < n && !/[\s/>]/.test(xml[j])) throw new ErroXml(`atributos sem espaço entre si em <${nome}>`);
    }
    if (++elementos > maxEl) throw new ErroXml(`documento com elementos demais (> ${maxEl})`);
    if (pilha.length + 1 > maxProf) throw new ErroXml(`profundidade acima do limite (${maxProf})`);
    const { local, prefixo } = separarNome(nome);
    const no: NoXml = { nome, local, prefixo, atributos, filhos: [], texto: "" };
    if (pilha.length) pilha[pilha.length - 1].filhos.push(no);
    if (autoFechado) {
      if (pilha.length === 0) raiz = no;
    } else {
      pilha.push(no);
    }
    i = j;
  }
  if (pilha.length) throw new ErroXml(`documento truncado: <${pilha[pilha.length - 1].nome.slice(0, 60)}> sem fechamento`);
  if (!raiz) throw new ErroXml("documento sem elemento raiz");
  return raiz;
}

/** valor de atributo pelo nome local (ignora o prefixo: "xsi:nil" e "nil" casam com "nil") */
export function atributo(no: NoXml, local: string): string | undefined {
  if (Object.prototype.hasOwnProperty.call(no.atributos, local)) return no.atributos[local];
  for (const [k, v] of Object.entries(no.atributos)) {
    const p = k.indexOf(":");
    if (p >= 0 && k.slice(p + 1) === local && k.slice(0, p) !== "xmlns") return v;
  }
  return undefined;
}

/** primeiro filho com o nome local dado */
export function filho(no: NoXml | undefined, local: string): NoXml | undefined {
  return no?.filhos.find((f) => f.local === local);
}

/** todos os filhos com o nome local dado */
export function filhos(no: NoXml | undefined, local: string): NoXml[] {
  return no ? no.filhos.filter((f) => f.local === local) : [];
}

/** elemento marcado como nulo (xsi:nil="true") */
export function ehNulo(no: NoXml): boolean {
  const v = atributo(no, "nil");
  return v === "true" || v === "1";
}

/** declarações xmlns:* do elemento (prefixo → URI); "" = namespace padrão */
export function namespacesDeclarados(no: NoXml): Record<string, string> {
  const r: Record<string, string> = {};
  for (const [k, v] of Object.entries(no.atributos)) {
    if (k === "xmlns") r[""] = v;
    else if (k.startsWith("xmlns:")) r[k.slice(6)] = v;
  }
  return r;
}
