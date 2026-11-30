// v2.11 — Termo de Ciência: gerado no servidor, assinado pelo recebedor (aqui com certificado FICTÍCIO de teste) e conferido
// por verificarPdfAssinado com o termo como "original": prefixo igual é aceito; termo alterado é recusado.
//   python3 tests/assinatura/gerar_fixtures.py /tmp/fx && DFP_FIXTURES=/tmp/fx deno test --allow-env --allow-read --allow-run=pdftotext --allow-write tests/assinatura/
//   (sem --allow-run, os testes que leem o texto do PDF com pdftotext são ignorados)
import { assert, assertEquals } from "jsr:@std/assert@1";
import { verificarPdfAssinado } from "../../supabase/functions/_shared/assinatura_pdf.ts";
import { type DadosTermo, montarTermoCiencia } from "../../supabase/functions/_shared/termo_ciencia.ts";
import { dataBr, dataHoraBr, fusoValido, rotuloFuso } from "../../supabase/functions/_shared/pdf_escritor.ts";
import { assinarPdfIncremental } from "./_assinar_pdf.ts";

const DIR = Deno.env.get("DFP_FIXTURES") ?? "/tmp/fx";
const txt = (n: string) => new TextDecoder().decode(Deno.readFileSync(`${DIR}/${n}`));
const ICP = { pem: txt("icp_raiz.pem"), familia: "ICP" as const };
const GOVBR = { pem: txt("govbr_raiz.pem"), familia: "GOVBR" as const };

const TERMO: DadosTermo = {
  tipo: "INTIMAÇÃO", numero: "INT-2026-000123", codigo: "ABCD2345EFGH", emitido_em: "2026-11-20T13:05:00Z",
  pdf_sha256: "a".repeat(64), contribuinte: "Bar Fictício da Demonstração Ltda", documento_contribuinte: "11.444.777/0001-61",
  natureza: "PJ", recebedor: "João da Silva Teste", cpf_mascarado: "***.982.247-**", qualidade: "REPRESENTANTE_LEGAL",
  cargo: "Sócio-administrador", canal: "EMAIL", nivel_exigido: "N2",
  declaracao: { versao: "TERMO_V1", texto: "Declaro que recebi o inteiro teor do ato identificado neste termo. ".repeat(6), sha256: "b".repeat(64) },
  privacidade: { versao: "PRIVACIDADE_V1", texto: "Aviso de privacidade fictício para teste. ".repeat(8), sha256: "c".repeat(64) },
  fundamento: { lei_posturas: "Lei 9.999/2001 (fictícia)", artigo_ciencia: "art. 10", ato_nivel_minimo: "Decreto 1.234/2026 (fictício)" },
  gerado_em: "2026-11-30T15:00:00Z", demonstracao: true, orgao: "SMF • Município Fictício",
};

Deno.test("termo gerado é um PDF de texto, com o mesmo conteúdo produzindo o mesmo arquivo", async () => {
  const a = await montarTermoCiencia(TERMO);
  const b = await montarTermoCiencia(TERMO);
  assertEquals(new TextDecoder("latin1").decode(a.subarray(0, 5)), "%PDF-");
  assertEquals(a.length, b.length);
  assert(a.every((x, i) => x === b[i]), "geração determinística");
});

Deno.test("termo assinado (e-CPF ICP-Brasil) com o termo como prefixo é aceito: VALIDA e nível Q3", async () => {
  const termo = await montarTermoCiencia(TERMO);
  const assinado = await assinarPdfIncremental(termo, txt("ecpf.pem"), txt("ecpf.key"));
  const r = await verificarPdfAssinado(assinado, { original: termo, raizes: [ICP, GOVBR], exigirCadeia: true, exigirOriginal: true });
  assertEquals(r.status, "VALIDA", JSON.stringify(r.motivos));
  assertEquals(r.contem_original, true);
  assertEquals(r.assinaturas[0].assinante?.nivel, "Q3");
  assertEquals(r.assinaturas[0].assinante?.cpf, "52998224725");
});

Deno.test("termo assinado com gov.br (cadeia com intermediária) → A2", async () => {
  const termo = await montarTermoCiencia(TERMO);
  const assinado = await assinarPdfIncremental(termo, txt("cidadao_govbr.pem"), txt("cidadao_govbr.key"), [txt("govbr_final.pem")]);
  const r = await verificarPdfAssinado(assinado, { original: termo, raizes: [ICP, GOVBR], exigirCadeia: true, exigirOriginal: true });
  assertEquals(r.status, "VALIDA", JSON.stringify(r.motivos));
  assertEquals(r.assinaturas[0].assinante?.nivel, "A2");
});

Deno.test("termo alterado é recusado: assinatura de outro termo (outro recebedor) não contém o termo gerado", async () => {
  const termo = await montarTermoCiencia(TERMO);
  const outro = await montarTermoCiencia({ ...TERMO, recebedor: "Outra Pessoa Qualquer", cpf_mascarado: "***.111.222-**" });
  const assinadoOutro = await assinarPdfIncremental(outro, txt("ecpf.pem"), txt("ecpf.key"));
  const r = await verificarPdfAssinado(assinadoOutro, { original: termo, raizes: [ICP], exigirCadeia: true, exigirOriginal: true });
  assertEquals(r.status, "INVALIDA");
  assertEquals(r.contem_original, false);
});

Deno.test("termo adulterado depois de assinado é recusado (integridade)", async () => {
  const termo = await montarTermoCiencia(TERMO);
  const assinado = await assinarPdfIncremental(termo, txt("ecpf.pem"), txt("ecpf.key"));
  const adulterado = assinado.slice();
  const i = new TextDecoder("latin1").decode(adulterado).indexOf("/Producer");
  adulterado[i + 2] = adulterado[i + 2] === 0x72 ? 0x52 : 0x72; // troca um byte coberto pela assinatura
  const r = await verificarPdfAssinado(adulterado, { original: termo, raizes: [ICP], exigirCadeia: true, exigirOriginal: true });
  assertEquals(r.status, "INVALIDA");
  assertEquals(r.assinaturas[0].integridade, false);
});

Deno.test("termo assinado fora da demonstração sem raízes: VALIDA_SEM_CADEIA só se não exigir a cadeia", async () => {
  const termo = await montarTermoCiencia(TERMO);
  const assinado = await assinarPdfIncremental(termo, txt("ecpf.pem"), txt("ecpf.key"));
  assertEquals((await verificarPdfAssinado(assinado, { original: termo, raizes: [], exigirCadeia: true })).status, "INVALIDA");
  const demo = await verificarPdfAssinado(assinado, { original: termo, raizes: [], exigirCadeia: false, demonstracao: true });
  assertEquals(demo.status, "VALIDA_SEM_CADEIA");
  assertEquals(demo.assinaturas[0].assinante?.nivel, "Q3");
});

// ---- fuso do município (devolvido pelo banco em preparar_termo: termo.fuso) ------------------------------------------
async function textoPdf(pdf: Uint8Array): Promise<string> {
  const arq = await Deno.makeTempFile({ suffix: ".pdf" });
  try {
    await Deno.writeFile(arq, pdf);
    const r = await new Deno.Command("pdftotext", { args: ["-layout", arq, "-"], stdout: "piped", stderr: "null" }).output();
    return new TextDecoder().decode(r.stdout);
  } finally {
    await Deno.remove(arq).catch(() => {});
  }
}
const podeRodar = Deno.permissions.querySync?.({ name: "run", command: "pdftotext" }).state === "granted";

Deno.test("helpers de fuso: data/hora no fuso do município, rótulo legível e fuso inválido cai no padrão", () => {
  assertEquals(dataHoraBr("2026-11-30T15:00:00Z", "America/Sao_Paulo"), "30/11/2026 12:00");
  assertEquals(dataHoraBr("2026-11-30T15:00:00Z", "America/Manaus"), "30/11/2026 11:00");
  assertEquals(dataHoraBr("2026-11-30T15:00:00Z", "America/Rio_Branco"), "30/11/2026 10:00");
  assertEquals(dataHoraBr("2026-11-30T15:00:00Z", "Fuso/Inexistente"), "30/11/2026 12:00");
  assertEquals(dataBr("2026-12-01T02:30:00Z", "America/Sao_Paulo"), "30/11/2026");
  assertEquals(dataBr("2026-12-01", "America/Rio_Branco"), "01/12/2026"); // data pura não muda de fuso
  assertEquals(fusoValido(""), "America/Sao_Paulo");
  assertEquals(rotuloFuso("America/Fortaleza"), "horário de Brasília");
  assertEquals(rotuloFuso("America/Manaus"), "horário do Amazonas — America/Manaus");
});

Deno.test({ name: "termo: datas no fuso devolvido pelo banco (Manaus ≠ Brasília)", ignore: !podeRodar, fn: async () => {
  const sp = await textoPdf(await montarTermoCiencia({ ...TERMO, fuso: "America/Sao_Paulo" }));
  const mao = await textoPdf(await montarTermoCiencia({ ...TERMO, fuso: "America/Manaus" }));
  assert(sp.includes("30/11/2026 12:00") && sp.includes("horário de Brasília"), sp.slice(0, 400));
  assert(mao.includes("30/11/2026 11:00") && mao.includes("horário do Amazonas"), mao.slice(0, 400));
  assert(mao.includes("20/11/2026 09:05"), "emitido_em no fuso de Manaus");
  assert(!mao.includes("horário de Brasília"));
} });
