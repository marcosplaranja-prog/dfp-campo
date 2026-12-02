// Logs sem dados pessoais nem segredos (síntese §6.9; LGPD).
import { assert, assertEquals, assertFalse } from "@std/assert";
import { erroSeguro, Log, mascarar } from "../src/log.ts";

Deno.test("mascarar: CPF, CNPJ (inclusive alfanumérico), e-mail, telefone, sequências longas e segredos hexadecimais", () => {
  const t = mascarar(
    "cpf 990.000.001-30 e 99000000130; cnpj 99.000.001/0001-01, 99000001000101 e 12.ABC.345/01DE-35; e-mail fulana@exemplo.test; " +
      "fone (21) 98765-4321; numpre 900123; hmac 0123456789abcdef0123456789abcdef0123456789abcdef",
  );
  for (
    const x of [
      "990.000.001-30",
      "99000000130",
      "99.000.001/0001-01",
      "99000001000101",
      "12.ABC.345/01DE-35",
      "fulana@exemplo.test",
      "98765-4321",
      "0123456789abcdef0123",
    ]
  ) {
    assertFalse(t.includes(x), `${x} em ${t}`);
  }
  assert(t.includes("900123"), "identificadores curtos (numpre) continuam legíveis");
});

Deno.test("log: lista fechada de campos (dados/payload descartados), identificadores com formato conferido, texto mascarado", () => {
  const linhas: string[] = [];
  const log = new Log({ saida: (l) => linhas.push(l) });
  log.info("evento executado", {
    evento_uuid: "6f1c9d0e-2b7a-4c55-9a51-0d3e1f2a7b10",
    evento: "auto.definitivo",
    entidade: "doc_1",
    codigo: "CGM_AMBIGUO",
    dados: { sujeito_passivo: { nome: "Joana Ficticia", cpf_cnpj: "99000000130" } },
    payload: "Joana",
    nome: "Joana",
    mensagem: "Joana 99000000130",
    erro: "CPF 990.000.001-30 recusado",
    contadores: { processados: 3, nome: "Joana" },
  });
  const l = JSON.parse(linhas[0]);
  assertEquals([l.evento_uuid, l.evento, l.entidade, l.codigo], ["6f1c9d0e-2b7a-4c55-9a51-0d3e1f2a7b10", "auto.definitivo", "doc_1", "CGM_AMBIGUO"]);
  assertEquals([l.dados, l.payload, l.nome, l.mensagem], [undefined, undefined, undefined, undefined]);
  assertFalse(linhas[0].includes("990.000.001-30"));
  assertEquals(l.contadores.processados, 3);
  // identificador com formato errado não passa texto livre
  log.info("x", { entidade: "Joana Ficticia da Silva" });
  assertFalse(linhas[1].includes("Joana"));
  // nível
  const so = new Log({ nivel: "erro", saida: (x) => linhas.push(x) });
  so.info("não sai");
  assertEquals(linhas.length, 2);
});

Deno.test("erroSeguro: JSON.parse (que cita o texto lido) vira 'JSON inválido'; erro do PostgreSQL sem o valor da chave", () => {
  let e: unknown;
  try {
    JSON.parse('{"nome": "Joana Ficticia da Silva" x');
  } catch (x) {
    e = x;
  }
  assertEquals(erroSeguro(e), "JSON inválido");
  const pg = Object.assign(new Error('duplicate key value violates unique constraint "x" (cpf)=(99000000130)'), { code: "23505" });
  const s = erroSeguro(pg);
  assert(s.startsWith("23505: "));
  assertFalse(s.includes("99000000130"));
});
