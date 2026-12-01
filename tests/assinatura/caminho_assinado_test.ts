// v2.11.1 — verificar-assinatura só confere (e, na recusa, só apaga) o PDF assinado DESTE documento; nunca o original emitido,
// nem o PDF assinado já registrado de outro documento (o nome é amarrado ao número E ao id do registro carregado, sem trecho livre).
import { assertEquals } from "jsr:@std/assert@1";
import { caminhoAssinadoValido } from "../../supabase/functions/verificar-assinatura/index.ts";

const T = "niteroi-rj", ID = "doc_559223b1d2cc4373a54c07ebcb916521", NUM = "INT-2026-0271";

Deno.test("caminho do PDF assinado: aceita o do app (sufixo novo a cada envio) e o fixo das versões anteriores", () => {
  assertEquals(caminhoAssinadoValido(`${T}/2026/${NUM}_${ID}_assinado_govbr_mi3x9k2a.pdf`, T, ID, NUM), true);
  assertEquals(caminhoAssinadoValido(`${T}/2026/${NUM}_${ID}_assinado_govbr.pdf`, T, ID, NUM), true);
});

Deno.test("caminho do PDF assinado: recusa original, versão refeita, outro documento, outro município, subpasta e sufixos estranhos", () => {
  for (const c of [
    `${T}/2026/${NUM}_${ID}.pdf`,                              // PDF original emitido
    `${T}/2026/${NUM}_${ID}_r1.pdf`,                           // original refeito (regra de ciência nova)
    `${T}/2026/${NUM}_doc_outro_assinado_govbr_a1.pdf`,         // outro documento
    `${T}/2026/INT-2026-0999_${ID}_assinado_govbr_a1.pdf`,     // outro número
    `sao-paulo-sp/2026/${NUM}_${ID}_assinado_govbr_a1.pdf`,    // outro município
    `${T}/ciencia/x/${NUM}_${ID}_assinado_govbr_a1.pdf`,       // subpasta
    `${T}/2026/../2026/${NUM}_${ID}_assinado_govbr_a1.pdf`,
    `${T}/2026/${NUM}_${ID}_assinado_govbr_A_B.pdf`,           // sufixo fora do formato
    `${T}/2026/${NUM}_${ID}_assinado_govbr_a1.pdf.exe`,
    "",
  ]) assertEquals(caminhoAssinadoValido(c, T, ID, NUM), false, c);
  assertEquals(caminhoAssinadoValido(`${T}/2026/${NUM}_${ID}_assinado_govbr.pdf`, T, "", NUM), false);
  assertEquals(caminhoAssinadoValido(`${T}/2026/${NUM}_${ID}_assinado_govbr.pdf`, T, ID, ""), false);
});

Deno.test("caminho do PDF assinado: um id que é o FIM do id de outro documento não alcança o arquivo dele (achado da revisão)", () => {
  const vitima = `${T}/2026/${NUM}_${ID}_assinado_govbr_mi3x9k2a.pdf`;
  // documento do atacante com id = parte final do id da vítima e número próprio
  assertEquals(caminhoAssinadoValido(vitima, T, "559223b1d2cc4373a54c07ebcb916521", "TO-2026-0005"), false);
  assertEquals(caminhoAssinadoValido(vitima, T, "559223b1d2cc4373a54c07ebcb916521", NUM), false);
  // número com "_" nunca é aceito (o "_" separa número e id)
  assertEquals(caminhoAssinadoValido(`${T}/2026/INT_2026_${ID}_assinado_govbr.pdf`, T, ID, "INT_2026"), false);
  // caracteres especiais do id são escapados
  assertEquals(caminhoAssinadoValido(`${T}/2026/${NUM}_a.b_assinado_govbr.pdf`, T, "a.b", NUM), true);
  assertEquals(caminhoAssinadoValido(`${T}/2026/${NUM}_aXb_assinado_govbr.pdf`, T, "a.b", NUM), false);
});
