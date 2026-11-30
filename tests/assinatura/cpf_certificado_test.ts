// v2.10: CPF do titular no certificado ICP-Brasil (otherName 2.16.76.1.3.1) e remoção do CPF antes de gravar.
import { assertEquals } from "jsr:@std/assert@1";
import { cpfDoCertificadoDer, semCpf } from "../../supabase/functions/_shared/assinatura_pdf.ts";

Deno.test("extrai o CPF do otherName ICP-Brasil (nascimento + CPF)", () => {
  const txt = new TextEncoder().encode("01011980529982247250000000000000000000000");
  const der = new Uint8Array([0x30, 0x40, 0xa0, 0x30, 0x06, 0x05, 0x60, 0x4c, 0x01, 0x03, 0x01, 0xa0, 0x2b, 0x04, 0x29, ...txt]);
  assertEquals(cpfDoCertificadoDer(der), "52998224725");
});

Deno.test("sem o OID do CPF, não inventa CPF", () => {
  assertEquals(cpfDoCertificadoDer(new TextEncoder().encode("01011980529982247250000")), "");
});

Deno.test("semCpf tira o CPF de qualquer nível antes de gravar o resultado", () => {
  const r = semCpf({ assinaturas: [{ assinante: { nome: "ANA", cpf: "52998224725", cpf_mascarado: "***.982.247-**" } }] });
  assertEquals(JSON.stringify(r).includes("52998224725"), false);
  assertEquals(r.assinaturas[0].assinante.cpf_mascarado, "***.982.247-**");
});
