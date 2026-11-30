// v2.11 — dadosIcp (CPF do titular, CNPJ, CPF do responsável e políticas ICP-Brasil) e classificarNivel (A2, Q3, null).
// Fixtures fictícias:  python3 tests/assinatura/gerar_fixtures.py /tmp/fx && DFP_FIXTURES=/tmp/fx deno test --allow-env --allow-read tests/assinatura/
import { assertEquals } from "jsr:@std/assert@1";
import {
  classificarNivel, dadosIcp, raizesRotuladas, semCpf, verificarPdfAssinado,
} from "../../supabase/functions/_shared/assinatura_pdf.ts";

const DIR = Deno.env.get("DFP_FIXTURES") ?? "/tmp/fx";
const ler = (n: string) => Deno.readFileSync(`${DIR}/${n}`);
const txt = (n: string) => new TextDecoder().decode(ler(n));
const ORIGINAL = ler("original.pdf");
const ICP = { pem: txt("icp_raiz.pem"), familia: "ICP" as const };
const GOVBR = { pem: txt("govbr_raiz.pem"), familia: "GOVBR" as const };

function derDoPem(pem: string): Uint8Array {
  const b64 = pem.replace(/-----(BEGIN|END) CERTIFICATE-----/g, "").replace(/\s+/g, "");
  return Uint8Array.from(atob(b64), (c) => c.charCodeAt(0));
}

async function ultima(arquivo: string, raizes: (string | { pem: string; familia: "ICP" | "GOVBR" })[], demonstracao = false) {
  const r = await verificarPdfAssinado(ler(arquivo), { original: ORIGINAL, raizes, exigirCadeia: raizes.length > 0, demonstracao });
  return { r, a: r.assinaturas[r.assinaturas.length - 1] };
}

Deno.test("dadosIcp: e-CPF traz o CPF do titular (2.16.76.1.3.1) e a política ICP-Brasil", () => {
  const d = dadosIcp(derDoPem(txt("ecpf.pem")));
  assertEquals(d.cpfTitular, "52998224725");
  assertEquals(d.cnpj, "");
  assertEquals(d.cpfResponsavel, "");
  assertEquals(d.politicas, ["2.16.76.1.2.3.1"]);
});

Deno.test("dadosIcp: e-CNPJ traz o CNPJ (2.16.76.1.3.3), o CPF do responsável (2.16.76.1.3.4) e a política", () => {
  const d = dadosIcp(derDoPem(txt("ecnpj.pem")));
  assertEquals(d.cnpj, "11444777000161");
  assertEquals(d.cpfResponsavel, "52998224725");
  assertEquals(d.cpfTitular, "");
  assertEquals(d.politicas, ["2.16.76.1.2.1.1"]);
});

Deno.test("dadosIcp: certificado sem campos ICP-Brasil não inventa dados", () => {
  const d = dadosIcp(derDoPem(txt("fiscal.pem")));
  assertEquals(d, { cpfTitular: "", cnpj: "", cpfResponsavel: "", politicas: [] });
});

Deno.test("Q3: política ICP-Brasil e cadeia até raiz da família ICP", async () => {
  const { r, a } = await ultima("icp_ecpf.pdf", [ICP, GOVBR]);
  assertEquals(r.status, "VALIDA");
  assertEquals(a.cadeia_raiz?.nome, "AC RAIZ ICP TESTE DFP");
  assertEquals(classificarNivel(a, [ICP, GOVBR]), "Q3");
  assertEquals(a.assinante?.nivel, "Q3");
  assertEquals(a.assinante?.cpf, "52998224725");
  assertEquals(a.assinante?.cpf_mascarado, "***.982.247-**");
});

Deno.test("Q3 com e-CNPJ: CNPJ e CPF do responsável no assinante; semCpf remove os dois CPFs", async () => {
  const { a } = await ultima("icp_ecnpj.pdf", [ICP]);
  assertEquals(a.assinante?.nivel, "Q3");
  assertEquals(a.assinante?.cnpj, "11444777000161");
  assertEquals(a.assinante?.cpf_responsavel, "52998224725");
  assertEquals(a.assinante?.cpf, undefined);
  const limpo = JSON.stringify(semCpf(a));
  assertEquals(limpo.includes("52998224725"), false);
  assertEquals(limpo.includes("11444777000161"), true);
});

Deno.test("A2: cadeia até raiz da família GOVBR (com intermediária 'AC Final do Governo Federal do Brasil v1')", async () => {
  const { r, a } = await ultima("govbr.pdf", [ICP, GOVBR]);
  assertEquals(r.status, "VALIDA");
  assertEquals(a.assinante?.emissor, "AC Final do Governo Federal do Brasil v1");
  assertEquals(classificarNivel(a, [ICP, GOVBR]), "A2");
  assertEquals(a.assinante?.cpf, "52998224725");
});

Deno.test("null: cadeia ICP sem política ICP-Brasil; raiz não rotulada como confiável; cadeia não conferida fora da demonstração", async () => {
  const semPol = await ultima("icp_sem_politica.pdf", [ICP]);
  assertEquals(semPol.r.status, "VALIDA");
  assertEquals(classificarNivel(semPol.a, [ICP]), null);
  // govbr assinado, mas só a raiz ICP é confiável → cadeia não confere → sem nível
  const soIcp = await ultima("govbr.pdf", [ICP]);
  assertEquals(soIcp.r.status, "INVALIDA");
  assertEquals(classificarNivel(soIcp.a, [ICP]), null);
  // sem raízes e fora da demonstração: nada é reconhecido
  const semRaiz = await ultima("govbr.pdf", []);
  assertEquals(semRaiz.r.status, "VALIDA_SEM_CADEIA");
  assertEquals(classificarNivel(semRaiz.a, []), null);
  assertEquals(semRaiz.a.assinante?.nivel, null);
});

Deno.test("demonstração sem raízes: emissor gov.br → A2; política ICP → Q3; certificado comum → null", async () => {
  const gov = await ultima("govbr.pdf", [], true);
  assertEquals(gov.a.assinante?.nivel, "A2");
  assertEquals(classificarNivel(gov.a, [], { demonstracao: true }), "A2");
  const icp = await ultima("icp_ecpf.pdf", [], true);
  assertEquals(classificarNivel(icp.a, [], { demonstracao: true }), "Q3");
  const comum = await ultima("assinado_ok.pdf", [], true);
  assertEquals(classificarNivel(comum.a, [], { demonstracao: true }), null);
});

Deno.test("adulterado nunca recebe nível", async () => {
  const { a } = await ultima("adulterado.pdf", [ICP]);
  assertEquals(classificarNivel(a, [ICP], { demonstracao: true }), null);
});

Deno.test("raizesRotuladas: deduz a família pelo nome quando não informada", () => {
  const r = raizesRotuladas([txt("govbr_raiz.pem") + "\n" + txt("icp_raiz.pem")]);
  assertEquals(r.map((x) => x.familia), ["GOVBR", "ICP"]);
});
