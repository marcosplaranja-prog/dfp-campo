// Verificação de assinaturas digitais em PDF (PAdES / CMS destacado: assinador gov.br, ICP-Brasil, Adobe).
// Confere, para cada assinatura do arquivo:
//   1. integridade: o resumo dos bytes cobertos (/ByteRange) bate com o "messageDigest" assinado e a assinatura
//      confere com a chave pública do certificado do assinante;
//   2. cobertura: a última assinatura cobre o arquivo inteiro (nada foi acrescentado depois de assinar);
//   3. cadeia: o certificado do assinante leva a uma raiz confiável configurada (ICP-Brasil / gov.br) e era válido
//      na data da assinatura. Revogação (LCR/OCSP) NÃO é consultada: fica registrado no resultado;
//   4. vínculo: o PDF assinado começa exatamente com o PDF oficial emitido (assinatura incremental) e o nome do
//      assinante confere com o do fiscal responsável.
// Roda só no servidor. Não envia o arquivo a terceiros.
import * as asn1js from "npm:asn1js@4.1.0";
import * as pkijs from "npm:pkijs@4.0.1";

pkijs.setEngine("dfp", new pkijs.CryptoEngine({ name: "dfp", crypto: globalThis.crypto }));

export type StatusAssinatura = "VALIDA" | "VALIDA_SEM_CADEIA" | "INVALIDA" | "SEM_ASSINATURA";

/** Nível da assinatura do recebedor/agente (Lei 14.063/2020): A2 = avançada gov.br; Q3 = qualificada ICP-Brasil. */
export type NivelAssinatura = "A2" | "Q3";
export type FamiliaRaiz = "ICP" | "GOVBR";
/** Raiz de confiança com a família (ICP-Brasil ou gov.br), usada para classificar o nível da assinatura. */
export interface RaizRotulada { nome?: string; familia: FamiliaRaiz; pem: string }

export interface Assinante {
  nome: string;
  cpf_mascarado: string;
  /** CPF completo (só para conferência no servidor; NUNCA é gravado — use semCpf() antes de guardar o resultado). */
  cpf?: string;
  /** e-CNPJ: CNPJ da empresa (otherName 2.16.76.1.3.3). CNPJ não é dado pessoal e pode ser gravado. */
  cnpj?: string;
  /** e-CNPJ: CPF do responsável (otherName 2.16.76.1.3.4) — também removido por semCpf(). */
  cpf_responsavel?: string;
  /** OIDs das políticas de certificado ICP-Brasil (2.16.76.1.2.*) presentes no certificado. */
  politicas: string[];
  /** Nível reconhecido (A2/Q3) ou null quando a assinatura não alcança nenhum nível aceito. */
  nivel: NivelAssinatura | null;
  emissor: string;
  serie: string;
  valido_de: string;
  valido_ate: string;
}

export interface DetalheAssinatura {
  indice: number;
  subfiltro: string;
  cobre_arquivo_inteiro: boolean;
  integridade: boolean;
  cadeia_confiavel: boolean | null; // null = raízes não configuradas
  /** Raiz em que a cadeia terminou (quando conferida): nome e nº de série, para saber a família (ICP/GOVBR). */
  cadeia_raiz?: { nome: string; serie: string } | null;
  certificado_valido_na_data: boolean | null;
  data_assinatura: string | null;
  carimbo_tempo: boolean;
  algoritmo: string;
  assinante: Assinante | null;
  erro?: string;
}

export interface ResultadoVerificacao {
  status: StatusAssinatura;
  motivos: string[];
  assinaturas: DetalheAssinatura[];
  contem_original: boolean | null;
  assinante_confere_fiscal: boolean | null;
  revogacao_consultada: false;
}

const OID_CN = "2.5.4.3";
const OID_SIGNING_TIME = "1.2.840.113549.1.9.5";
const OID_MESSAGE_DIGEST = "1.2.840.113549.1.9.4";
const OID_TIMESTAMP = "1.2.840.113549.1.9.16.2.14";
const OID_SIGNED_DATA = "1.2.840.113549.1.7.2";
const ALGS: Record<string, string> = {
  "1.2.840.113549.1.1.1": "RSA", "1.2.840.113549.1.1.11": "RSA-SHA256", "1.2.840.113549.1.1.12": "RSA-SHA384",
  "1.2.840.113549.1.1.13": "RSA-SHA512", "1.2.840.113549.1.1.10": "RSA-PSS", "1.2.840.10045.4.3.2": "ECDSA-SHA256",
  "1.2.840.10045.4.3.3": "ECDSA-SHA384", "1.2.840.10045.4.3.4": "ECDSA-SHA512",
};

export function normalizarNome(s: string): string {
  return String(s || "").normalize("NFD").replace(/[\u0300-\u036f]/g, "").toUpperCase().replace(/[^A-Z ]/g, " ").replace(/\s+/g, " ").trim();
}

/** Nome do assinante confere com o do fiscal: mesmos nomes, na mesma ordem (aceita abreviação do meio). */
export function nomesConferem(assinante: string, fiscal: string): boolean {
  const a = normalizarNome(assinante).split(" ").filter((p) => p.length > 2);
  const f = normalizarNome(fiscal).split(" ").filter((p) => p.length > 2);
  if (!a.length || !f.length) return false;
  if (a[0] !== f[0] || a[a.length - 1] !== f[f.length - 1]) return false;
  const meioA = new Set(a.slice(1, -1));
  return f.slice(1, -1).filter((p) => !meioA.has(p)).length <= 1;
}

function pemParaDer(pem: string): ArrayBuffer[] {
  const blocos = pem.match(/-----BEGIN CERTIFICATE-----[\s\S]+?-----END CERTIFICATE-----/g) ?? [];
  return blocos.map((b) => {
    const b64 = b.replace(/-----(BEGIN|END) CERTIFICATE-----/g, "").replace(/\s+/g, "");
    const bin = atob(b64);
    const u = new Uint8Array(bin.length);
    for (let i = 0; i < bin.length; i++) u[i] = bin.charCodeAt(i);
    return u.buffer;
  });
}

export function carregarRaizes(pems: string[]): pkijs.Certificate[] {
  const out: pkijs.Certificate[] = [];
  for (const pem of pems) for (const der of pemParaDer(pem)) {
    try { out.push(pkijs.Certificate.fromBER(der)); } catch { /* ignora bloco inválido */ }
  }
  return out;
}

function valorRdn(nome: pkijs.RelativeDistinguishedNames, oid: string): string {
  const tv = nome.typesAndValues.find((t) => t.type === oid);
  // deno-lint-ignore no-explicit-any
  return tv ? String((tv.value as any).valueBlock?.value ?? "") : "";
}

function hexDeBytes(b: ArrayBuffer): string {
  return Array.from(new Uint8Array(b)).map((x) => x.toString(16).padStart(2, "0")).join("");
}

/** ICP-Brasil: o CPF do titular está no subjectAltName (otherName 2.16.76.1.3.1 = nascimento DDMMAAAA + CPF + ...). */
export function cpfDoCertificadoDer(der: Uint8Array): string {
  const oid = [0x06, 0x05, 0x60, 0x4c, 0x01, 0x03, 0x01];
  for (let i = 0; i + oid.length < der.length; i++) {
    if (!oid.every((b, k) => der[i + k] === b)) continue;
    // depois do OID: [0] explícito e uma string (OCTET/Printable/UTF8) com os dígitos
    const resto = new TextDecoder("latin1").decode(der.subarray(i + oid.length, Math.min(der.length, i + oid.length + 80)));
    const m = /(\d{8})(\d{11})/.exec(resto);
    if (m) return m[2];
  }
  return "";
}

/** Remove o CPF completo (do titular e do responsável do e-CNPJ) de qualquer nível antes de gravar o resultado. */
export function semCpf<T>(r: T): T {
  return JSON.parse(JSON.stringify(r, (k, v) => (k === "cpf" || k === "cpf_responsavel" ? undefined : v)));
}

const OID_SAN = "2.5.29.17";
const OID_POLITICAS = "2.5.29.32";
const OID_ICP_CPF_TITULAR = "2.16.76.1.3.1";
const OID_ICP_CNPJ = "2.16.76.1.3.3";
const OID_ICP_CPF_RESPONSAVEL = "2.16.76.1.3.4";
const PREFIXO_POLITICA_ICP = "2.16.76.1.2.";

export interface DadosIcp {
  /** CPF do titular (e-CPF / gov.br): otherName 2.16.76.1.3.1 = nascimento DDMMAAAA + CPF + ... */
  cpfTitular: string;
  /** CNPJ (e-CNPJ): otherName 2.16.76.1.3.3 — 14 caracteres (aceita o CNPJ alfanumérico). */
  cnpj: string;
  /** CPF do responsável pelo e-CNPJ: otherName 2.16.76.1.3.4 = nascimento + CPF + ... */
  cpfResponsavel: string;
  /** OIDs de certificatePolicies (2.5.29.32) com prefixo ICP-Brasil 2.16.76.1.2 */
  politicas: string[];
}

// deno-lint-ignore no-explicit-any
function bytesDoValor(el: any): Uint8Array {
  // OCTET STRING → bytes; strings (Printable/UTF8/IA5/Visible) → texto
  if (el instanceof asn1js.OctetString) return new Uint8Array(el.valueBlock.valueHexView);
  const v = el?.valueBlock?.value;
  if (typeof v === "string") return new TextEncoder().encode(v);
  const hex = el?.valueBlock?.valueHexView;
  return hex ? new Uint8Array(hex) : new Uint8Array();
}

function digitosIcp(bytes: Uint8Array): string {
  return new TextDecoder("latin1").decode(bytes).replace(/[^0-9A-Za-z]/g, "");
}

/** Lê do certificado (DER) os campos ICP-Brasil: CPF do titular, CNPJ, CPF do responsável e políticas. */
export function dadosIcp(der: Uint8Array): DadosIcp {
  const out: DadosIcp = { cpfTitular: "", cnpj: "", cpfResponsavel: "", politicas: [] };
  let cert: pkijs.Certificate;
  try {
    cert = pkijs.Certificate.fromBER(der.slice().buffer);
  } catch {
    out.cpfTitular = cpfDoCertificadoDer(der);
    return out;
  }
  for (const ext of cert.extensions ?? []) {
    try {
      const interno = asn1js.fromBER(new Uint8Array(ext.extnValue.valueBlock.valueHexView).slice().buffer);
      if (interno.offset === -1) continue;
      // deno-lint-ignore no-explicit-any
      const itens: any[] = (interno.result as any).valueBlock?.value ?? [];
      if (ext.extnID === OID_SAN) {
        for (const nome of itens) {
          // GeneralName otherName = [0] IMPLICIT SEQUENCE { type-id OID, value [0] EXPLICIT ANY }
          if (nome.idBlock?.tagClass !== 3 || nome.idBlock?.tagNumber !== 0) continue;
          const partes = nome.valueBlock?.value ?? [];
          const oid = partes[0] instanceof asn1js.ObjectIdentifier ? partes[0].valueBlock.toString() : "";
          const valor = partes[1]?.valueBlock?.value?.[0] ?? partes[1];
          if (!oid || !valor) continue;
          const txt = digitosIcp(bytesDoValor(valor));
          if (oid === OID_ICP_CPF_TITULAR || oid === OID_ICP_CPF_RESPONSAVEL) {
            const m = /^\d{8}(\d{11})/.exec(txt);
            if (m) {
              if (oid === OID_ICP_CPF_TITULAR) out.cpfTitular = m[1];
              else out.cpfResponsavel = m[1];
            }
          } else if (oid === OID_ICP_CNPJ) {
            const m = /^([0-9A-Z]{12}\d{2})/.exec(txt.toUpperCase());
            if (m) out.cnpj = m[1];
          }
        }
      } else if (ext.extnID === OID_POLITICAS) {
        for (const pol of itens) {
          const id = pol?.valueBlock?.value?.[0];
          if (id instanceof asn1js.ObjectIdentifier) {
            const oid = id.valueBlock.toString();
            if (oid.startsWith(PREFIXO_POLITICA_ICP) && !out.politicas.includes(oid)) out.politicas.push(oid);
          }
        }
      }
    } catch { /* extensão em formato inesperado: ignora */ }
  }
  if (!out.cpfTitular) out.cpfTitular = cpfDoCertificadoDer(der);
  return out;
}

const mascararCpf = (d: string) => (d.length === 11 ? `***.${d.slice(3, 6)}.${d.slice(6, 9)}-**` : "");

function assinanteDe(cert: pkijs.Certificate): Assinante {
  const cn = valorRdn(cert.subject, OID_CN);
  const [nome, doc] = cn.includes(":") ? [cn.split(":")[0], cn.split(":").slice(1).join(":")] : [cn, ""];
  let icp: DadosIcp = { cpfTitular: "", cnpj: "", cpfResponsavel: "", politicas: [] };
  try { icp = dadosIcp(new Uint8Array(cert.toSchema().toBER(false))); } catch { /* sem dados ICP */ }
  const docCn = doc.toUpperCase().replace(/[^0-9A-Z]/g, "");
  const cpf = /^\d{11}$/.test(docCn) ? docCn : icp.cpfTitular;
  const cnpj = /^[0-9A-Z]{12}\d{2}$/.test(docCn) ? docCn : icp.cnpj;
  return {
    nome: nome.trim(),
    ...(cpf.length === 11 ? { cpf } : {}),
    ...(cnpj ? { cnpj } : {}),
    ...(icp.cpfResponsavel ? { cpf_responsavel: icp.cpfResponsavel } : {}),
    cpf_mascarado: mascararCpf(cpf) || mascararCpf(icp.cpfResponsavel),
    politicas: icp.politicas,
    nivel: null,
    emissor: valorRdn(cert.issuer, OID_CN),
    serie: hexDeBytes(cert.serialNumber.valueBlock.valueHexView.slice().buffer),
    valido_de: cert.notBefore.value.toISOString(),
    valido_ate: cert.notAfter.value.toISOString(),
  };
}

/** Separa blocos PEM e rotula a família de cada raiz (informada ou deduzida pelo nome: "Governo Federal"/gov.br → GOVBR). */
export function raizesRotuladas(lista: (string | { pem: string; familia?: FamiliaRaiz; nome?: string })[]): RaizRotulada[] {
  const out: RaizRotulada[] = [];
  for (const item of lista) {
    const pem = typeof item === "string" ? item : item.pem;
    const familia = typeof item === "string" ? undefined : item.familia;
    for (const bloco of pem.match(/-----BEGIN CERTIFICATE-----[\s\S]+?-----END CERTIFICATE-----/g) ?? []) {
      const [c] = carregarRaizes([bloco]);
      if (!c) continue;
      const nome = valorRdn(c.subject, OID_CN);
      out.push({ nome, pem: bloco, familia: familia ?? (/governo federal|gov\.?br/i.test(nome) ? "GOVBR" : "ICP") });
    }
  }
  return out;
}

function familiaDaRaiz(raiz: { nome: string; serie: string }, raizes: RaizRotulada[]): FamiliaRaiz | null {
  for (const r of raizes) {
    const [c] = carregarRaizes([r.pem]);
    if (!c) continue;
    const serie = hexDeBytes(c.serialNumber.valueBlock.valueHexView.slice().buffer);
    if (serie === raiz.serie && valorRdn(c.subject, OID_CN) === raiz.nome) return r.familia;
  }
  return null;
}

const EMISSOR_GOVBR = /AC Final do Governo Federal do Brasil|governo federal do brasil|gov\.?br/i;

/** Classifica o nível da assinatura (Lei 14.063/2020):
 *  - 'Q3' (qualificada): política ICP-Brasil (2.16.76.1.2.*) e cadeia conferida até uma raiz da família ICP;
 *  - 'A2' (avançada gov.br): cadeia conferida até uma raiz da família GOVBR;
 *  - só em DEMONSTRAÇÃO e sem raízes configuradas: emissor "AC Final do Governo Federal do Brasil"/gov.br → 'A2';
 *    política ICP-Brasil → 'Q3' (a cadeia não é conferida; o banco aceita VALIDA_SEM_CADEIA só em demonstração);
 *  - null nos demais casos (assinatura sem nível reconhecido: recusa). */
export function classificarNivel(detalhe: DetalheAssinatura | null | undefined, raizes: (string | RaizRotulada)[] = [],
  opts: { demonstracao?: boolean } = {}): NivelAssinatura | null {
  if (!detalhe || !detalhe.assinante || detalhe.integridade !== true) return null;
  const rot = raizesRotuladas(raizes);
  const politicaIcp = (detalhe.assinante.politicas ?? []).some((p) => p.startsWith(PREFIXO_POLITICA_ICP));
  if (detalhe.cadeia_confiavel === true && detalhe.cadeia_raiz) {
    const familia = familiaDaRaiz(detalhe.cadeia_raiz, rot);
    if (familia === "ICP") return politicaIcp ? "Q3" : null;
    if (familia === "GOVBR") return "A2";
    return null;
  }
  if (!rot.length && opts.demonstracao === true) {
    if (EMISSOR_GOVBR.test(detalhe.assinante.emissor ?? "")) return "A2";
    if (politicaIcp) return "Q3";
  }
  return null;
}

function dataPdf(m: string | undefined): Date | null {
  // D:AAAAMMDDHHmmSS+HH'mm'
  const r = /D:(\d{4})(\d{2})?(\d{2})?(\d{2})?(\d{2})?(\d{2})?([Zz+-])?(\d{2})?'?(\d{2})?/.exec(m ?? "");
  if (!r) return null;
  const [, a, mes = "01", d = "01", h = "00", mi = "00", s = "00", sinal, oh = "00", om = "00"] = r;
  const tz = !sinal || /z/i.test(sinal) ? "Z" : `${sinal}${oh}:${om}`;
  const dt = new Date(`${a}-${mes}-${d}T${h}:${mi}:${s}${tz}`);
  return isNaN(dt.getTime()) ? null : dt;
}

function iguaisPrefixo(maior: Uint8Array, prefixo: Uint8Array): boolean {
  if (maior.length < prefixo.length) return false;
  for (let i = 0; i < prefixo.length; i++) if (maior[i] !== prefixo[i]) return false;
  return true;
}

interface Bruta { a: number; b: number; c: number; d: number; dicionario: string }

/** Localiza os dicionários de assinatura (/ByteRange) e devolve as faixas cobertas. */
export function localizarAssinaturas(bytes: Uint8Array): Bruta[] {
  const txt = new TextDecoder("latin1").decode(bytes);
  const re = /\/ByteRange\s*\[\s*(\d+)\s+(\d+)\s+(\d+)\s+(\d+)\s*\]/g;
  const achadas: Bruta[] = [];
  let m: RegExpExecArray | null;
  while ((m = re.exec(txt))) {
    const [a, b, c, d] = m.slice(1, 5).map(Number);
    if (a !== 0 || b <= 0 || c <= b || d < 0 || c + d > bytes.length) continue;
    const ini = Math.max(0, m.index - 3000);
    achadas.push({ a, b, c, d, dicionario: txt.slice(ini, Math.min(txt.length, m.index + 3000)) });
  }
  return achadas;
}

/** Mesmo certificado (compara o TBSCertificate byte a byte). */
function mesmoCertificado(a: pkijs.Certificate, b: pkijs.Certificate): boolean {
  const x = new Uint8Array(a.tbsView), y = new Uint8Array(b.tbsView);
  return x.length === y.length && x.every((v, k) => v === y[k]);
}

async function verificarUma(bytes: Uint8Array, s: Bruta, i: number, raizes: pkijs.Certificate[],
  dataReferencia?: Date): Promise<DetalheAssinatura> {
  const sub = /\/SubFilter\s*\/([A-Za-z0-9.]+)/.exec(s.dicionario)?.[1] ?? "";
  const base: DetalheAssinatura = {
    indice: i, subfiltro: sub, cobre_arquivo_inteiro: s.c + s.d === bytes.length, integridade: false,
    cadeia_confiavel: raizes.length ? false : null, certificado_valido_na_data: null, data_assinatura: null,
    carimbo_tempo: false, algoritmo: "", assinante: null,
  };
  try {
    // Conteúdo da assinatura: o "buraco" entre as duas faixas, em hexadecimal entre < >
    const buraco = new TextDecoder("latin1").decode(bytes.subarray(s.a + s.b, s.c)).replace(/[<>\s]/g, "");
    if (!/^[0-9a-fA-F]+$/.test(buraco) || buraco.length < 64) throw new Error("conteúdo da assinatura ausente");
    const der = new Uint8Array(buraco.length / 2);
    for (let k = 0; k < der.length; k++) der[k] = parseInt(buraco.substr(k * 2, 2), 16);
    const asn = asn1js.fromBER(der);
    if (asn.offset === -1) throw new Error("assinatura em formato inválido");
    const ci = new pkijs.ContentInfo({ schema: asn.result });
    if (ci.contentType !== OID_SIGNED_DATA) throw new Error("não é uma assinatura CMS/PKCS#7");
    const sd = new pkijs.SignedData({ schema: ci.content });
    const si = sd.signerInfos[0];
    if (!si) throw new Error("assinatura sem assinante");
    base.algoritmo = ALGS[si.signatureAlgorithm.algorithmId] ?? si.signatureAlgorithm.algorithmId;
    base.carimbo_tempo = !!si.unsignedAttrs?.attributes.some((a) => a.type === OID_TIMESTAMP);
    if (!si.signedAttrs?.attributes.some((a) => a.type === OID_MESSAGE_DIGEST)) throw new Error("assinatura sem atributos assinados (formato não aceito)");

    const st = si.signedAttrs?.attributes.find((a) => a.type === OID_SIGNING_TIME);
    // deno-lint-ignore no-explicit-any
    const dataAss = st ? (st.values[0] as any).toDate?.() as Date : dataPdf(/\/M\s*\(([^)]*)\)/.exec(s.dicionario)?.[1]);
    base.data_assinatura = dataAss && !isNaN(dataAss.getTime()) ? dataAss.toISOString() : null;

    const dados = new Uint8Array(s.b + s.d);
    dados.set(bytes.subarray(s.a, s.a + s.b), 0);
    dados.set(bytes.subarray(s.c, s.c + s.d), s.b);

    let r: pkijs.SignedDataVerifyResult;
    try {
      r = await sd.verify({ signer: 0, data: dados.buffer, extendedMode: true, checkChain: false }) as pkijs.SignedDataVerifyResult;
    } catch (e) {
      r = e as pkijs.SignedDataVerifyResult;
    }
    if (r.signerCertificate) base.assinante = assinanteDe(r.signerCertificate);
    base.integridade = r.signatureVerified === true;
    if (!base.integridade) base.erro = "o conteúdo foi alterado depois de assinado ou a assinatura não confere";

    if (r.signerCertificate) {
      // F1: a data informada pelo assinante (signingTime ou /M) não serve de referência quando o chamador fixa uma
      // (ex.: ciência por Termo — hora do servidor no recebimento); sem carimbo de tempo, ela é só declarada.
      const quando = dataReferencia ?? (dataAss && !isNaN(dataAss.getTime()) ? dataAss : new Date());
      base.certificado_valido_na_data = quando >= r.signerCertificate.notBefore.value && quando <= r.signerCertificate.notAfter.value;
      if (raizes.length) {
        // F0: o motor do pkijs descarta duplicados e toma o ÚLTIMO certificado da lista como folha; por isso a cópia do
        // assinante que vem no CMS é retirada dos intermediários, e o caminho validado tem de começar no assinante.
        const signer = r.signerCertificate;
        const intermediarios = (sd.certificates ?? []).filter((c): c is pkijs.Certificate =>
          c instanceof pkijs.Certificate && !mesmoCertificado(c, signer));
        const motor = new pkijs.CertificateChainValidationEngine({
          trustedCerts: raizes, certs: [...intermediarios, signer], checkDate: quando,
        });
        const cadeia = await motor.verify({ passedWhenNotRevValues: true });
        const caminho = (cadeia as { certificatePath?: pkijs.Certificate[] }).certificatePath ?? [];
        base.cadeia_confiavel = cadeia.result === true && caminho.length > 0 && mesmoCertificado(caminho[0], signer);
        const raiz = base.cadeia_confiavel ? caminho[caminho.length - 1] : null;
        base.cadeia_raiz = raiz
          ? { nome: valorRdn(raiz.subject, OID_CN), serie: hexDeBytes(raiz.serialNumber.valueBlock.valueHexView.slice().buffer) }
          : null;
      }
    }
  } catch (e) {
    base.erro = String((e as Error).message ?? e).slice(0, 200);
  }
  return base;
}

export async function verificarPdfAssinado(bytes: Uint8Array, opts: {
  original?: Uint8Array | null; nomeFiscal?: string; raizes?: (string | RaizRotulada)[]; exigirCadeia?: boolean; exigirOriginal?: boolean;
  /** município de demonstração: sem raízes configuradas, o nível pode ser reconhecido pelo emissor/política (ver classificarNivel) */
  demonstracao?: boolean;
  /** data de referência para a validade do certificado e da cadeia (ex.: hora do servidor no recebimento). Sem ela, usa a
   *  data declarada na assinatura (signingTime ou /M), que é escrita pelo próprio assinante. */
  dataReferencia?: Date;
}): Promise<ResultadoVerificacao> {
  const rotuladas = raizesRotuladas(opts.raizes ?? []);
  const raizes = carregarRaizes(rotuladas.map((r) => r.pem));
  const motivos: string[] = [];
  const brutas = localizarAssinaturas(bytes);
  const res: ResultadoVerificacao = {
    status: "SEM_ASSINATURA", motivos, assinaturas: [], contem_original: null, assinante_confere_fiscal: null, revogacao_consultada: false,
  };
  if (opts.original) res.contem_original = iguaisPrefixo(bytes, opts.original);
  if (!brutas.length) { motivos.push("O arquivo não tem assinatura digital."); return res; }
  for (let i = 0; i < brutas.length; i++) {
    const d = await verificarUma(bytes, brutas[i], i, raizes, opts.dataReferencia);
    if (d.assinante) d.assinante.nivel = classificarNivel(d, rotuladas, { demonstracao: opts.demonstracao });
    res.assinaturas.push(d);
  }

  const ultima = res.assinaturas.find((a) => a.cobre_arquivo_inteiro);
  if (res.assinaturas.some((a) => !a.integridade)) motivos.push("Há assinatura que não confere: o conteúdo foi alterado depois de assinado.");
  if (!ultima) motivos.push("O arquivo foi modificado depois da última assinatura.");
  if (res.assinaturas.some((a) => a.certificado_valido_na_data === false)) motivos.push(opts.dataReferencia
    ? "Certificado fora da validade na data da conferência." : "Certificado fora da validade na data da assinatura.");
  if (raizes.length && res.assinaturas.some((a) => a.cadeia_confiavel === false)) motivos.push("Certificado não pertence a uma autoridade certificadora confiável (ICP-Brasil / gov.br).");
  const exigirOriginal = opts.exigirOriginal !== false;
  if (res.contem_original === false) motivos.push(exigirOriginal
    ? "O PDF assinado não contém exatamente o documento oficial emitido."
    : "Atenção: o assinador regravou o arquivo; não foi possível confirmar byte a byte que é o documento emitido.");
  if (opts.nomeFiscal && ultima?.assinante) {
    res.assinante_confere_fiscal = nomesConferem(ultima.assinante.nome, opts.nomeFiscal);
    if (!res.assinante_confere_fiscal) motivos.push(`O assinante (${ultima.assinante.nome}) não é o fiscal responsável.`);
  }

  const tecnicamenteValida = !!ultima && res.assinaturas.every((a) => a.integridade && a.certificado_valido_na_data !== false)
    && (res.contem_original !== false || !exigirOriginal) && res.assinante_confere_fiscal !== false;
  if (!tecnicamenteValida) res.status = "INVALIDA";
  else if (!raizes.length) {
    res.status = opts.exigirCadeia ? "INVALIDA" : "VALIDA_SEM_CADEIA";
    motivos.push("Raízes de confiança não configuradas: a cadeia do certificado não foi conferida.");
  } else res.status = res.assinaturas.every((a) => a.cadeia_confiavel) ? "VALIDA" : "INVALIDA";
  return res;
}
