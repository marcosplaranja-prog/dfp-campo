// v2.11 — F0 (crítico): a cadeia tem de ser conferida para o certificado do ASSINANTE, não para um certificado qualquer
// anexado ao CMS. Ataque: certificado AUTOASSINADO com CN/CPF/CNPJ da vítima e política ICP-Brasil + um certificado público
// (e-CPF de terceiro, e-CNPJ, AC Final gov.br) anexado. Antes da correção saía VALIDA/Q3 ou A2; agora: INVALIDA e nível null.
// F1: a validade do certificado é conferida na hora do servidor quando o chamador a fixa (dataReferencia), e não na data
// declarada pelo próprio assinante (signingTime / /M).
// Fixtures FICTÍCIAS (nenhum certificado real):
//   python3 tests/assinatura/gerar_fixtures.py /tmp/fx && DFP_FIXTURES=/tmp/fx deno test --allow-env --allow-read tests/assinatura/
import { assert, assertEquals } from "jsr:@std/assert@1";
import { classificarNivel, verificarPdfAssinado } from "../../supabase/functions/_shared/assinatura_pdf.ts";
import { type DadosTermo, montarTermoCiencia } from "../../supabase/functions/_shared/termo_ciencia.ts";
import { assinarPdfIncremental } from "./_assinar_pdf.ts";

const DIR = Deno.env.get("DFP_FIXTURES") ?? "/tmp/fx";
const ler = (n: string) => Deno.readFileSync(`${DIR}/${n}`);
const txt = (n: string) => new TextDecoder().decode(ler(n));
const ORIGINAL = ler("original.pdf");
const ICP = { pem: txt("icp_raiz.pem"), familia: "ICP" as const };
const GOVBR = { pem: txt("govbr_raiz.pem"), familia: "GOVBR" as const };
const RAIZES = [ICP, GOVBR];

async function conferir(bytes: Uint8Array, original: Uint8Array = ORIGINAL, extra: { demonstracao?: boolean; nomeFiscal?: string; dataReferencia?: Date } = {}) {
  const r = await verificarPdfAssinado(bytes, { original, raizes: RAIZES, exigirCadeia: true, demonstracao: false, ...extra });
  const a = r.assinaturas.find((x) => x.cobre_arquivo_inteiro) ?? r.assinaturas[r.assinaturas.length - 1];
  return { r, a };
}

// [PDF gerado pelo openssl (gerar_fixtures.py), certificado forjado, certificado público anexado, caso]
// O openssl grava os certificados do CMS em SET OF ordenado pelo DER (a ordem muda a cada geração); por isso cada caso é
// conferido também num PDF montado aqui com ordem fixa (forjado primeiro, anexado por último — a ordem que enganava o pkijs).
const FORJADOS: [string, string, string, string][] = [
  ["forjado_ecpf.pdf", "forjado", "ecpf.pem", "autoassinado + e-CPF de terceiro anexado"],
  ["forjado_govbr.pdf", "forjado", "govbr_final.pem", "autoassinado + AC Final do Governo Federal (gov.br) anexada"],
  ["forjado_ecnpj.pdf", "forjado_ecnpj", "ecnpj.pem", "autoassinado com o CNPJ da vítima + e-CNPJ anexado"],
  ["forjado_raiz.pdf", "forjado", "icp_raiz.pem", "autoassinado + só a raiz ICP anexada (controle)"],
];

for (const [arq, forjado, anexo, caso] of FORJADOS) {
  Deno.test(`F0: ${caso} → INVALIDA, cadeia não confiável, nível null`, async () => {
    const montado = await assinarPdfIncremental(ORIGINAL, txt(`${forjado}.pem`), txt(`${forjado}.key`), [txt(anexo)]);
    for (const [nome, bytes, demonstracao] of [[arq, ler(arq), false], [arq, ler(arq), true], [`${arq} (ordem fixa)`, montado, false],
      [`${arq} (ordem fixa)`, montado, true]] as [string, Uint8Array, boolean][]) {
      const { r, a } = await conferir(bytes, ORIGINAL, { demonstracao });
      assertEquals(r.status, "INVALIDA", `${nome} demonstracao=${demonstracao}: ${JSON.stringify(r.motivos)}`);
      assertEquals(a.integridade, true, "a assinatura em si é íntegra: o defeito é só de confiança");
      assertEquals(a.cadeia_confiavel, false);
      assertEquals(a.cadeia_raiz ?? null, null);
      assertEquals(a.assinante?.nivel ?? null, null);
      assertEquals(classificarNivel(a, RAIZES, { demonstracao }), null);
      assert(r.motivos.some((m) => m.includes("autoridade certificadora confiável")), JSON.stringify(r.motivos));
    }
  });
}

Deno.test("F0: o assinante continua sendo o certificado autoassinado (CN da 'vítima'), não o anexado", async () => {
  const { a } = await conferir(ler("forjado_ecpf.pdf"));
  assertEquals(a.assinante?.cpf, "11144477735");
  assertEquals(a.assinante?.emissor, "VITIMA FICTICIA DE TAL:11144477735");
});

Deno.test("F0 (verificar-assinatura): forjado com o nome do 'fiscal' passa na conferência do nome, mas sai INVALIDA e sem nível", async () => {
  // mesma chamada de verificar-assinatura: nomeFiscal + classificarNivel(ultima, raizes, { demonstracao })
  const pdfs: [string, Uint8Array][] = [["forjado_ecpf.pdf", ler("forjado_ecpf.pdf")], ["forjado_govbr.pdf", ler("forjado_govbr.pdf")]];
  for (const anexo of ["ecpf.pem", "govbr_final.pem"]) {
    pdfs.push([`ordem fixa + ${anexo}`, await assinarPdfIncremental(ORIGINAL, txt("forjado.pem"), txt("forjado.key"), [txt(anexo)])]);
  }
  for (const [arq, bytes] of pdfs) {
    const { r, a } = await conferir(bytes, ORIGINAL, { nomeFiscal: "VITIMA FICTICIA DE TAL" });
    assertEquals(r.assinante_confere_fiscal, true);
    assertEquals(r.status, "INVALIDA", arq);
    assertEquals(classificarNivel(a, RAIZES, { demonstracao: false }), null, arq);
  }
});

Deno.test("F0 (confirmar-recebimento): Termo de Ciência assinado com certificado forjado + e-CPF/gov.br anexados → INVALIDA e nível null", async () => {
  const termo = await montarTermoCiencia(TERMO);
  for (const anexo of ["ecpf.pem", "govbr_final.pem", "icp_raiz.pem"]) {
    const assinado = await assinarPdfIncremental(termo, txt("forjado.pem"), txt("forjado.key"), [txt(anexo)]);
    const { r, a } = await conferir(assinado, termo, { dataReferencia: new Date() });
    assertEquals(r.status, "INVALIDA", `${anexo}: ${JSON.stringify(r.motivos)}`);
    assertEquals(r.contem_original, true);
    assertEquals(a.cadeia_confiavel, false);
    assertEquals(a.assinante?.nivel ?? null, null);
  }
  // o forjado repetido no CMS (o pkijs descarta duplicados) também não engana
  const dup = await assinarPdfIncremental(termo, txt("forjado.pem"), txt("forjado.key"), [txt("ecpf.pem"), txt("forjado.pem"), txt("ecpf.pem")]);
  const { r: rd, a: ad } = await conferir(dup, termo);
  assertEquals(rd.status, "INVALIDA");
  assertEquals(ad.assinante?.nivel ?? null, null);
});

Deno.test("F0: assinaturas legítimas continuam VALIDA — e-CPF Q3, e-CNPJ Q3, gov.br A2", async () => {
  const esperado: [string, string][] = [["icp_ecpf.pdf", "Q3"], ["icp_ecnpj.pdf", "Q3"], ["govbr.pdf", "A2"]];
  for (const [arq, nivel] of esperado) {
    const { r, a } = await conferir(ler(arq));
    assertEquals(r.status, "VALIDA", `${arq}: ${JSON.stringify(r.motivos)}`);
    assertEquals(a.cadeia_confiavel, true);
    assertEquals(a.assinante?.nivel, nivel, arq);
    assertEquals(classificarNivel(a, RAIZES), nivel);
  }
  // termo assinado por e-CPF (com a raiz anexada) e por gov.br (com a intermediária): VALIDA Q3/A2
  const termo = await montarTermoCiencia(TERMO);
  const q3 = await conferir(await assinarPdfIncremental(termo, txt("ecpf.pem"), txt("ecpf.key"), [txt("icp_raiz.pem")]), termo, { dataReferencia: new Date() });
  assertEquals([q3.r.status, q3.a.assinante?.nivel], ["VALIDA", "Q3"]);
  const a2 = await conferir(await assinarPdfIncremental(termo, txt("cidadao_govbr.pem"), txt("cidadao_govbr.key"), [txt("govbr_final.pem")]), termo, { dataReferencia: new Date() });
  assertEquals([a2.r.status, a2.a.assinante?.nivel], ["VALIDA", "A2"]);
});

Deno.test("F1: e-CPF vencido com signingTime declarado dentro da validade — conferido na hora do servidor, sai INVALIDA", async () => {
  const declarada = new Date("2025-11-05T12:00:00Z"); // dentro de 26/10–25/11/2025, escrita pelo próprio assinante
  const termo = await montarTermoCiencia(TERMO);
  const assinado = await assinarPdfIncremental(termo, txt("ecpf_vencido.pem"), txt("ecpf_vencido.key"), [], declarada);
  // sem data de referência (comportamento antigo, ainda usado em verificar-assinatura): a data declarada decide
  const antigo = await conferir(assinado, termo);
  assertEquals(antigo.a.data_assinatura, declarada.toISOString());
  assertEquals(antigo.a.certificado_valido_na_data, true);
  // com a hora do servidor (confirmar-recebimento): fora da validade, cadeia não confere, sem nível
  const { r, a } = await conferir(assinado, termo, { dataReferencia: new Date() });
  assertEquals(r.status, "INVALIDA", JSON.stringify(r.motivos));
  assertEquals(a.certificado_valido_na_data, false);
  assertEquals(a.cadeia_confiavel, false);
  assertEquals(a.assinante?.nivel ?? null, null);
  assert(r.motivos.some((m) => m.includes("fora da validade na data da conferência")), JSON.stringify(r.motivos));
  assertEquals(r.revogacao_consultada, false);
});

Deno.test("F1: dataReferencia não afeta certificado válido hoje (e-CPF Q3 com data declarada antiga continua íntegro e válido)", async () => {
  const termo = await montarTermoCiencia(TERMO);
  const assinado = await assinarPdfIncremental(termo, txt("ecpf.pem"), txt("ecpf.key"), [], new Date());
  const { r, a } = await conferir(assinado, termo, { dataReferencia: new Date() });
  assertEquals(r.status, "VALIDA", JSON.stringify(r.motivos));
  assertEquals(a.certificado_valido_na_data, true);
  assertEquals(a.assinante?.nivel, "Q3");
});

const TERMO: DadosTermo = {
  tipo: "INTIMAÇÃO", numero: "INT-2026-000777", codigo: "FORJ2345TEST", emitido_em: "2026-11-20T13:05:00Z",
  pdf_sha256: "a".repeat(64), contribuinte: "Vitima Ficticia de Tal", documento_contribuinte: "***.444.777-**",
  natureza: "PF", recebedor: "Vitima Ficticia de Tal", cpf_mascarado: "***.444.777-**", qualidade: "TITULAR",
  cargo: "", canal: "EMAIL", nivel_exigido: "N2",
  declaracao: { versao: "TERMO_V1", texto: "Declaro que recebi o inteiro teor do ato identificado neste termo. ".repeat(4), sha256: "b".repeat(64) },
  privacidade: { versao: "PRIVACIDADE_V1", texto: "Aviso de privacidade fictício para teste. ".repeat(4), sha256: "c".repeat(64) },
  fundamento: { lei_posturas: "Lei 9.999/2001 (fictícia)", artigo_ciencia: "art. 10", ato_nivel_minimo: "Decreto 1.234/2026 (fictício)" },
  gerado_em: "2026-11-30T15:00:00Z", demonstracao: false, orgao: "SMF • Município Fictício",
};
