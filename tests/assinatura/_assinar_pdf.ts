// Ajudante de TESTE: assina um PDF de forma incremental (PAdES: CMS destacado com atributos assinados, /ByteRange + /Contents),
// com a chave e o certificado FICTÍCIOS gerados por gerar_fixtures.py — o mesmo formato que o assinador gov.br/ICP produz.
// Nunca use com certificado real.
import * as asn1js from "npm:asn1js@4.1.0";
import * as pkijs from "npm:pkijs@4.0.1";
import "../../supabase/functions/_shared/assinatura_pdf.ts"; // registra o motor de criptografia do pkijs

function derDePem(pem: string, rotulo: string): Uint8Array {
  const m = new RegExp(`-----BEGIN ${rotulo}-----([\\s\\S]+?)-----END ${rotulo}-----`).exec(pem);
  if (!m) throw new Error(`PEM sem ${rotulo}`);
  return Uint8Array.from(atob(m[1].replace(/\s+/g, "")), (c) => c.charCodeAt(0));
}

const latin1 = (s: string) => Uint8Array.from(s, (c) => c.charCodeAt(0) & 0xff);

/** dataAssinatura: signingTime declarado (padrão: agora) — só para os testes de data declarada × hora do servidor. */
export async function assinarPdfIncremental(base: Uint8Array, certPem: string, chavePem: string, cadeiaPem: string[] = [],
  dataAssinatura: Date = new Date()): Promise<Uint8Array> {
  const N = 16384;
  const sig = latin1("\n9999 0 obj\n<< /Type /Sig /Filter /Adobe.PPKLite /SubFilter /ETSI.CAdES.detached "
    + "/ByteRange [0 ########## ########## ##########] /Contents <" + "0".repeat(N) + "> /M (D:20261130120000-03'00') >>\nendobj\n%%EOF\n");
  const doc = new Uint8Array(base.length + sig.length);
  doc.set(base, 0);
  doc.set(sig, base.length);
  const txt = new TextDecoder("latin1").decode(doc);
  const ini = txt.lastIndexOf("/Contents <") + "/Contents ".length;
  const fim = ini + N + 2;
  const br = `[0 ${String(ini).padEnd(10)} ${String(fim).padEnd(10)} ${String(doc.length - fim).padEnd(10)}]`;
  doc.set(latin1(br), txt.lastIndexOf("[0 ##########"));
  const cobertos = new Uint8Array(ini + (doc.length - fim));
  cobertos.set(doc.subarray(0, ini), 0);
  cobertos.set(doc.subarray(fim), ini);

  const cert = pkijs.Certificate.fromBER(derDePem(certPem, "CERTIFICATE").slice().buffer);
  const cadeia = cadeiaPem.map((p) => pkijs.Certificate.fromBER(derDePem(p, "CERTIFICATE").slice().buffer));
  const chave = await crypto.subtle.importKey("pkcs8", derDePem(chavePem, "PRIVATE KEY").slice().buffer,
    { name: "RSASSA-PKCS1-v1_5", hash: "SHA-256" }, false, ["sign"]);
  const resumo = await crypto.subtle.digest("SHA-256", cobertos);
  const sd = new pkijs.SignedData({
    version: 1,
    encapContentInfo: new pkijs.EncapsulatedContentInfo({ eContentType: "1.2.840.113549.1.7.1" }),
    signerInfos: [new pkijs.SignerInfo({
      version: 1,
      sid: new pkijs.IssuerAndSerialNumber({ issuer: cert.issuer, serialNumber: cert.serialNumber }),
      signedAttrs: new pkijs.SignedAndUnsignedAttributes({
        type: 0,
        attributes: [
          new pkijs.Attribute({ type: "1.2.840.113549.1.9.3", values: [new asn1js.ObjectIdentifier({ value: "1.2.840.113549.1.7.1" })] }),
          new pkijs.Attribute({ type: "1.2.840.113549.1.9.5", values: [new asn1js.UTCTime({ valueDate: dataAssinatura })] }),
          new pkijs.Attribute({ type: "1.2.840.113549.1.9.4", values: [new asn1js.OctetString({ valueHex: resumo })] }),
        ],
      }),
    })],
    certificates: [cert, ...cadeia],
  });
  await sd.sign(chave, 0, "SHA-256");
  const ci = new pkijs.ContentInfo({ contentType: "1.2.840.113549.1.7.2", content: sd.toSchema(true) });
  const hex = Array.from(new Uint8Array(ci.toSchema().toBER(false))).map((b) => b.toString(16).padStart(2, "0")).join("");
  if (hex.length > N) throw new Error("assinatura maior que o espaço reservado");
  doc.set(latin1(hex), ini + 1);
  return doc;
}
