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

export interface Assinante {
  nome: string;
  cpf_mascarado: string;
  /** CPF completo (só para conferência no servidor; NUNCA é gravado — use semCpf() antes de guardar o resultado). */
  cpf?: string;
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

export function semCpf<T>(r: T): T {
  return JSON.parse(JSON.stringify(r, (k, v) => (k === "cpf" ? undefined : v)));
}

function assinanteDe(cert: pkijs.Certificate): Assinante {
  const cn = valorRdn(cert.subject, OID_CN);
  const [nome, doc] = cn.includes(":") ? [cn.split(":")[0], cn.split(":").slice(1).join(":")] : [cn, ""];
  let dig = doc.replace(/\D/g, "");
  if (dig.length !== 11) {
    try { dig = cpfDoCertificadoDer(new Uint8Array(cert.toSchema().toBER(false))); } catch { dig = ""; }
  }
  return {
    nome: nome.trim(),
    ...(dig.length === 11 ? { cpf: dig } : {}),
    cpf_mascarado: dig.length === 11 ? `***.${dig.slice(3, 6)}.${dig.slice(6, 9)}-**` : "",
    emissor: valorRdn(cert.issuer, OID_CN),
    serie: hexDeBytes(cert.serialNumber.valueBlock.valueHexView.slice().buffer),
    valido_de: cert.notBefore.value.toISOString(),
    valido_ate: cert.notAfter.value.toISOString(),
  };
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

async function verificarUma(bytes: Uint8Array, s: Bruta, i: number, raizes: pkijs.Certificate[]): Promise<DetalheAssinatura> {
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
      const quando = dataAss && !isNaN(dataAss.getTime()) ? dataAss : new Date();
      base.certificado_valido_na_data = quando >= r.signerCertificate.notBefore.value && quando <= r.signerCertificate.notAfter.value;
      if (raizes.length) {
        const intermediarios = (sd.certificates ?? []).filter((c): c is pkijs.Certificate => c instanceof pkijs.Certificate);
        const motor = new pkijs.CertificateChainValidationEngine({
          trustedCerts: raizes, certs: [...intermediarios, r.signerCertificate], checkDate: quando,
        });
        const cadeia = await motor.verify({ passedWhenNotRevValues: true });
        base.cadeia_confiavel = cadeia.result === true;
      }
    }
  } catch (e) {
    base.erro = String((e as Error).message ?? e).slice(0, 200);
  }
  return base;
}

export async function verificarPdfAssinado(bytes: Uint8Array, opts: {
  original?: Uint8Array | null; nomeFiscal?: string; raizes?: string[]; exigirCadeia?: boolean; exigirOriginal?: boolean;
}): Promise<ResultadoVerificacao> {
  const raizes = carregarRaizes(opts.raizes ?? []);
  const motivos: string[] = [];
  const brutas = localizarAssinaturas(bytes);
  const res: ResultadoVerificacao = {
    status: "SEM_ASSINATURA", motivos, assinaturas: [], contem_original: null, assinante_confere_fiscal: null, revogacao_consultada: false,
  };
  if (opts.original) res.contem_original = iguaisPrefixo(bytes, opts.original);
  if (!brutas.length) { motivos.push("O arquivo não tem assinatura digital."); return res; }
  for (let i = 0; i < brutas.length; i++) res.assinaturas.push(await verificarUma(bytes, brutas[i], i, raizes));

  const ultima = res.assinaturas.find((a) => a.cobre_arquivo_inteiro);
  if (res.assinaturas.some((a) => !a.integridade)) motivos.push("Há assinatura que não confere: o conteúdo foi alterado depois de assinado.");
  if (!ultima) motivos.push("O arquivo foi modificado depois da última assinatura.");
  if (res.assinaturas.some((a) => a.certificado_valido_na_data === false)) motivos.push("Certificado fora da validade na data da assinatura.");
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
