// v2.11 — conferência do representante legal no QSA (dados abertos do CNPJ). Dados FICTÍCIOS; nenhuma consulta à rede
// (o "serviço" é simulado por uma função fetch local).
import { assertEquals, assertRejects } from "jsr:@std/assert@1";
import {
  conferirRepresentante, consultarQsa, cpfValido, mascaraCpf, normalizarQsa, provaQsaToken, QUALIFICACAO_REPRESENTANTE, type Socio,
} from "../../supabase/functions/_shared/qsa.ts";

const SOCIOS: Socio[] = [
  { nome: "MARIA DEMONSTRACAO SOUZA", cpf_mascarado: "***.982.247-**", qualificacao: "Sócio-Administrador" },
  { nome: "PEDRO FICTICIO LIMA", cpf_mascarado: "***.444.777-**", qualificacao: "Sócio" },
  { nome: "ANA SEM CPF COSTA", cpf_mascarado: "", qualificacao: "Administrador" },
];

Deno.test("CONFERE: nome (com acentos/caixa diferentes) e 6 dígitos centrais do CPF de sócio-administrador", () => {
  assertEquals(conferirRepresentante(SOCIOS, "Maria Demonstração Souza", "529.982.247-25"), "CONFERE");
  assertEquals(conferirRepresentante(SOCIOS, "Maria D. Souza", "52998224725"), "CONFERE");
});

Deno.test("NAO_CONFERE: pessoa fora do QSA ou CPF que não bate", () => {
  assertEquals(conferirRepresentante(SOCIOS, "João da Silva Teste", "52998224725"), "NAO_CONFERE");
  assertEquals(conferirRepresentante(SOCIOS, "Maria Demonstracao Souza", "11144477735"), "NAO_CONFERE");
});

Deno.test("NAO_CONFERIDO: QSA vazio, sócio sem CPF mascarado ou sócio sem poder de administração", () => {
  assertEquals(conferirRepresentante([], "Maria Demonstracao Souza", "52998224725"), "NAO_CONFERIDO");
  assertEquals(conferirRepresentante(SOCIOS, "Ana Sem Cpf Costa", "52998224725"), "NAO_CONFERIDO");
  assertEquals(conferirRepresentante(SOCIOS, "Pedro Ficticio Lima", "12344477709"), "NAO_CONFERIDO");
  assertEquals(conferirRepresentante(SOCIOS, "Maria Demonstracao Souza", "123"), "NAO_CONFERIDO");
});

Deno.test("qualificação de administração: a MESMA lista do banco (administrador, diretor, presidente, titular, empresário, sócio-gerente, representante)", () => {
  const com = (q: string) => conferirRepresentante([{ nome: "MARIA DEMONSTRACAO SOUZA", cpf_mascarado: "***.982.247-**", qualificacao: q }],
    "Maria Demonstracao Souza", "52998224725");
  for (const q of ["Sócio-Administrador", "Administrador", "Diretor", "Presidente", "Titular Pessoa Física Residente no Brasil",
    "Empresário", "Sócio-Gerente", "Representante Legal"]) assertEquals(com(q), "CONFERE", q);
  // fora da lista do banco: não confere por si só (ato constitutivo, procuração ou e-CNPJ)
  for (const q of ["Sócio", "Gerente", "Responsável", "Liquidante", "Procurador"]) {
    assertEquals(QUALIFICACAO_REPRESENTANTE.test(q), false, q);
    assertEquals(com(q), "NAO_CONFERIDO", q);
  }
});

Deno.test("provaQsaToken: consulta o QSA fictício do banco, grava a prova do link e devolve só o id (sem o objeto qsa)", async () => {
  const chamadas: [string, Record<string, unknown>][] = [];
  const admin = { rpc(nome: string, args: Record<string, unknown>) {
    chamadas.push([nome, args]);
    if (nome === "dfp_srv_qsa_demo") {
      return Promise.resolve({ data: { demonstracao: true, socios: [{ nome: "MARIA DEMONSTRACAO SOUZA", cpf_mascarado: "***.982.247-**", qualificacao: "Sócio-Administrador" }] }, error: null });
    }
    return Promise.resolve({ data: "00000000-0000-0000-0000-0000000000aa", error: null });
  } } as unknown as Parameters<typeof provaQsaToken>[0];
  const r = await provaQsaToken(admin, "f".repeat(64), "municipio-ficticio", "11444777000161", "Maria Demonstracao Souza", "529.982.247-25");
  assertEquals(r.prova.resultado, "CONFERE");
  assertEquals(r.prova_id, "00000000-0000-0000-0000-0000000000aa");
  const [nome, args] = chamadas[1];
  assertEquals(nome, "dfp_srv_recebedor_prova_token");
  assertEquals(args.p_cpf, "52998224725");
  assertEquals(Object.keys(args.p_resultado as object).sort(), ["consultado_em", "fonte", "nome_informado", "qualificacao", "resultado", "sha256_resposta"]);
  // erro ao gravar → sem id (o banco responde representacao_nao_conferida); nunca CONFERE por omissão
  const falha = { rpc: (n: string) => Promise.resolve(n === "dfp_srv_qsa_demo" ? { data: { demonstracao: true, socios: [] }, error: null } : { data: null, error: { message: "DFP: link inválido" } }) } as unknown as Parameters<typeof provaQsaToken>[0];
  const r2 = await provaQsaToken(falha, "f".repeat(64), "municipio-ficticio", "11444777000161", "Maria Demonstracao Souza", "52998224725");
  assertEquals(r2.prova_id, null);
  assertEquals(r2.prova.resultado, "NAO_CONFERIDO");
});

Deno.test("normaliza a resposta dos dados abertos (formato BrasilAPI/minhareceita e ReceitaWS)", () => {
  const brasilapi = { cnpj: "11444777000161", qsa: [
    { nome_socio: "MARIA DEMONSTRACAO SOUZA", cnpj_cpf_do_socio: "***982247**", qualificacao_socio: "Sócio-Administrador" },
    { nome_socio: "EMPRESA SOCIA FICTICIA LTDA", cnpj_cpf_do_socio: "11222333000181", qualificacao_socio: "Sócio" },
  ] };
  assertEquals(normalizarQsa(brasilapi), [
    { nome: "MARIA DEMONSTRACAO SOUZA", cpf_mascarado: "***.982.247-**", qualificacao: "Sócio-Administrador" },
    { nome: "EMPRESA SOCIA FICTICIA LTDA", cpf_mascarado: "", qualificacao: "Sócio" },
  ]);
  assertEquals(normalizarQsa({ qsa: [{ nome: "MARIA DEMONSTRACAO SOUZA", qual: "49-Sócio-Administrador" }] }),
    [{ nome: "MARIA DEMONSTRACAO SOUZA", cpf_mascarado: "", qualificacao: "Sócio-Administrador" }]);
  assertEquals(mascaraCpf("***.982.247-**"), "***.982.247-**");
});

Deno.test("consultarQsa: usa a URL configurada, calcula o SHA-256 da resposta e falha (sem CONFERE) em erro de rede", async () => {
  const corpo = JSON.stringify({ qsa: [{ nome_socio: "MARIA DEMONSTRACAO SOUZA", cnpj_cpf_do_socio: "***982247**", qualificacao_socio: "Administrador" }] });
  let chamada = "";
  const falso = ((url: string) => { chamada = url; return Promise.resolve(new Response(corpo, { status: 200 })); }) as unknown as typeof fetch;
  const r = await consultarQsa("11.444.777/0001-61", { url: "https://dados-abertos.exemplo.test/cnpj/{cnpj}", fetcher: falso });
  assertEquals(chamada, "https://dados-abertos.exemplo.test/cnpj/11444777000161");
  assertEquals(r.fonte, "dados-abertos.exemplo.test");
  assertEquals(r.sha256_resposta.length, 64);
  assertEquals(conferirRepresentante(r.socios, "Maria Demonstracao Souza", "52998224725"), "CONFERE");
  const fora = (() => Promise.reject(new TypeError("rede indisponível"))) as unknown as typeof fetch;
  await assertRejects(() => consultarQsa("11444777000161", { url: "https://dados-abertos.exemplo.test/{cnpj}", fetcher: fora }));
  const http500 = (() => Promise.resolve(new Response("erro", { status: 500 }))) as unknown as typeof fetch;
  await assertRejects(() => consultarQsa("11444777000161", { url: "https://dados-abertos.exemplo.test/{cnpj}", fetcher: http500 }));
  await assertRejects(() => consultarQsa("11444777000161", { url: "http://inseguro.exemplo.test/{cnpj}", fetcher: falso }));
});

Deno.test("cpfValido confere os dígitos verificadores", () => {
  assertEquals(cpfValido("529.982.247-25"), true);
  assertEquals(cpfValido("529.982.247-26"), false);
  assertEquals(cpfValido("111.111.111-11"), false);
});
