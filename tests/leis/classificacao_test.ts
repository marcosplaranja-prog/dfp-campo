// Testes da divisão e classificação heurística de leis (deno test tests/leis/)
import { classificarHeuristica, dividirEmArtigos } from "../../supabase/functions/_shared/leis_classificacao.ts";

function esperar(c: boolean, m: string) { if (!c) throw new Error(m); }

const LEI = `LEI Nº 9.999, DE 10 DE MARÇO DE 2020
Institui normas de teste.
CAPÍTULO I
DAS POSTURAS
Art. 1º É proibido ocupar a calçada com mesas, cadeiras ou mercadorias sem licença.
Parágrafo único. O infrator será intimado a regularizar no prazo de 10 (dez) dias, sob pena de multa referência M2.
Art. 2º O comércio ambulante depende de alvará.
CAPÍTULO II
DAS OBRAS
Art. 3º A obra sem licença de obra será embargada, independentemente de prévia intimação, com multa de R$ 1.500,00.
Art. 10. A emissão de ruído acima de 70 dB(A) caracteriza poluição sonora.
Art. 10-A. O ISS incide sobre a prestação de serviços (taxa e imposto).`;

Deno.test("divide a lei em artigos com rótulo, seção e ordem", () => {
  const a = dividirEmArtigos(LEI);
  esperar(a.length === 5, `5 artigos, veio ${a.length}: ${a.map((x) => x.rotulo).join(", ")}`);
  esperar(a[0].rotulo === "Art. 1º" && a[3].rotulo === "Art. 10" && a[4].rotulo === "Art. 10-A", a.map((x) => x.rotulo).join(","));
  esperar(a[0].secao.startsWith("CAPÍTULO I") && a[2].secao.startsWith("CAPÍTULO II"), "seção");
  esperar(a[0].texto.includes("Parágrafo único") && !a[0].texto.includes("Art. 2"), "parágrafo fica no artigo");
});

Deno.test("classifica fiscalização, intimação prévia, prazo e penalidade", () => {
  const [a1, a2, a3, a10, a10a] = dividirEmArtigos(LEI).map((d) => classificarHeuristica(d));
  esperar(a1.fiscalizacoes_relacionadas.includes("posturas"), "art 1 posturas");
  esperar(a1.admite_intimacao_previa === true && a1.prazo_padrao_dias === 10 && a1.penalidade_base === "M2", JSON.stringify(a1));
  esperar(a2.fiscalizacoes_relacionadas[0] === "posturas" && a2.admite_intimacao_previa === null, JSON.stringify(a2));
  esperar(a3.fiscalizacoes_relacionadas.includes("obras") && a3.admite_intimacao_previa === false && a3.penalidade_base.startsWith("R$"), JSON.stringify(a3));
  esperar(a10.fiscalizacoes_relacionadas.includes("meio_ambiente"), JSON.stringify(a10));
  esperar(a10a.fiscalizacoes_relacionadas.includes("tributos"), JSON.stringify(a10a));
});

Deno.test("sem palavra-chave usa a fiscalização da lei específica", () => {
  const c = classificarHeuristica({ rotulo: "Art. 5º", secao: "", texto: "Esta lei entra em vigor na data de sua publicação.", ordem: 1 }, ["obras"]);
  esperar(c.fiscalizacoes_relacionadas.join() === "obras", JSON.stringify(c));
});
