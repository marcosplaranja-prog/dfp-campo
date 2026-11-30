// deno test --allow-env --allow-read tests/ferias/
import { PDFDocument } from "npm:pdf-lib@1.17.1";
import { limparTexto, montarPdfCi } from "../../supabase/functions/_shared/ci_pdf.ts";
import { enviarEmail } from "../../supabase/functions/ferias/index.ts";

function esperar(c: boolean, m: string) { if (!c) throw new Error(m); }

const CI = {
  ci_numero: "CI-2026-0007", ci_codigo: "ABCD2345XY", inicio: "2026-12-10", fim: "2026-12-19", quebra: null,
  ci_texto: "COMUNICAÇÃO INTERNA Nº CI-2026-0007 — SMF. De: FISCAL DEMONSTRAÇÃO, matrícula 1.000.000-3, fiscal (Licenciamento). Para: Chefia imediata. "
    + "Solicito o gozo de férias no período de 10/12/2026 a 19/12/2026 (10 dias). → seta fora da fonte",
  solicitante: { nome: "Fiscal Demonstração", matricula: "1.000.000-3", cargo: "fiscal", hash: "a".repeat(64), em: "2026-11-30T12:00:00Z" },
  aprovador: { nome: "Coordenação Demonstração", matricula: "1.000.000-2", cargo: "coordenador", hash: "b".repeat(64), em: "2026-11-30T15:30:00Z" },
  municipio: { nome: "Niterói", orgao: "SMF / FIPO", demonstracao: true, identidade: { nome_prefeitura: "PREFEITURA MUNICIPAL DE NITERÓI" } },
};

Deno.test("PDF da CI: uma página A4 válida, com título e metadados", async () => {
  const bytes = await montarPdfCi(CI);
  esperar(new TextDecoder().decode(bytes.slice(0, 5)) === "%PDF-", "cabeçalho PDF");
  const doc = await PDFDocument.load(bytes);
  esperar(doc.getPageCount() === 1, "1 página");
  esperar(doc.getTitle() === "CI-2026-0007 — Férias", `título: ${doc.getTitle()}`);
  const [w, h] = [doc.getPage(0).getWidth(), doc.getPage(0).getHeight()];
  esperar(Math.round(w) === 595 && Math.round(h) === 842, "A4");
});

Deno.test("PDF da CI: mesmo conteúdo gera PDF (acentos e caracteres fora da fonte não quebram)", async () => {
  esperar(limparTexto("Férias → retorno") === "Férias - retorno", "troca de caractere sem suporte");
  const a = await montarPdfCi({ ...CI, municipio: { ...CI.municipio, demonstracao: false }, quebra: "Saldo vencido — autorizado" });
  esperar(a.length > 1500, "tamanho mínimo");
});

Deno.test("e-mail: sem chave do provedor fica SIMULADO; endereço inválido não se aplica", async () => {
  Deno.env.delete("RESEND_API_KEY");
  esperar(await enviarEmail("servidor@exemplo.test", "x", "y") === "SIMULADO", "simulado");
  esperar(await enviarEmail("invalido", "x", "y") === "NAO_APLICA", "inválido");
});
