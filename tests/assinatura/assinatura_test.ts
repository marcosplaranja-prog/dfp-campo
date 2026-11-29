// Testes do verificador de assinaturas (deno test). Gere os PDFs antes:
//   python3 tests/assinatura/gerar_fixtures.py /tmp/fx && DFP_FIXTURES=/tmp/fx deno test --allow-env --allow-read tests/assinatura/
import { nomesConferem, verificarPdfAssinado } from "../../supabase/functions/_shared/assinatura_pdf.ts";

const DIR = Deno.env.get("DFP_FIXTURES") ?? "/tmp/fx";
const ler = (n: string) => Deno.readFileSync(`${DIR}/${n}`);
const RAIZ = new TextDecoder().decode(ler("raiz.pem"));
const ORIGINAL = ler("original.pdf");
const FISCAL = "Fiscal Demonstração da Silva";

function esperar(cond: boolean, msg: string) { if (!cond) throw new Error(msg); }

async function v(arquivo: string, raizes = [RAIZ], exigir = true) {
  return await verificarPdfAssinado(ler(arquivo), { original: ORIGINAL, nomeFiscal: FISCAL, raizes, exigirCadeia: exigir });
}

Deno.test("assinatura válida: íntegra, cobre o arquivo, cadeia confiável, contém o original e é do fiscal", async () => {
  const r = await v("assinado_ok.pdf");
  esperar(r.status === "VALIDA", JSON.stringify(r));
  const a = r.assinaturas[0];
  esperar(a.integridade && a.cobre_arquivo_inteiro && a.cadeia_confiavel === true && a.certificado_valido_na_data === true, "detalhes");
  esperar(a.assinante?.nome === "FISCAL DEMONSTRACAO DA SILVA" && a.assinante.cpf_mascarado === "***.456.789-**", "assinante/CPF mascarado");
  esperar(r.contem_original === true && r.assinante_confere_fiscal === true, "vínculo");
  esperar(a.algoritmo === "RSA-SHA256" || a.algoritmo === "RSA", a.algoritmo);
});

Deno.test("conteúdo adulterado depois de assinar é recusado", async () => {
  const r = await v("adulterado.pdf");
  esperar(r.status === "INVALIDA" && r.assinaturas[0].integridade === false, JSON.stringify(r.motivos));
});

Deno.test("bytes acrescentados depois da assinatura são detectados", async () => {
  const r = await v("alterado_depois.pdf");
  esperar(r.status === "INVALIDA" && r.assinaturas[0].cobre_arquivo_inteiro === false, JSON.stringify(r.motivos));
});

Deno.test("assinatura de outra pessoa é recusada", async () => {
  const r = await v("assinante_errado.pdf");
  esperar(r.status === "INVALIDA" && r.assinante_confere_fiscal === false && r.assinaturas[0].integridade, JSON.stringify(r.motivos));
});

Deno.test("PDF assinado que não é o documento emitido é recusado", async () => {
  const r = await v("outro_documento.pdf");
  esperar(r.status === "INVALIDA" && r.contem_original === false, JSON.stringify(r.motivos));
});

Deno.test("certificado de autoridade não confiável é recusado", async () => {
  const r = await v("raiz_desconhecida.pdf");
  esperar(r.status === "INVALIDA" && r.assinaturas[0].cadeia_confiavel === false && r.assinaturas[0].integridade, JSON.stringify(r.motivos));
});

Deno.test("sem raízes configuradas: íntegra, mas marcada VALIDA_SEM_CADEIA (ou recusada se exigir cadeia)", async () => {
  esperar((await v("assinado_ok.pdf", [], false)).status === "VALIDA_SEM_CADEIA", "sem cadeia");
  esperar((await v("assinado_ok.pdf", [], true)).status === "INVALIDA", "exigir cadeia");
});

Deno.test("PDF sem assinatura", async () => {
  esperar((await v("sem_assinatura.pdf")).status === "SEM_ASSINATURA", "sem assinatura");
});

Deno.test("comparação de nomes tolera acentos, caixa e abreviação do meio", () => {
  esperar(nomesConferem("MARIA DA SILVA SOUZA", "Maria Silva Souza"), "1");
  esperar(nomesConferem("JOSÉ CARLOS PEREIRA", "Jose C. Pereira"), "2");
  esperar(!nomesConferem("MARIA DA SILVA", "Maria Souza"), "3");
  esperar(!nomesConferem("JOAO PEREIRA", "Maria Pereira"), "4");
});
