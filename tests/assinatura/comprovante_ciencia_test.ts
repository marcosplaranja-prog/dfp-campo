// v2.11 — Comprovante de ciência e entrega (nº <ato>/CC): PDF montado só com os dados do banco, em várias páginas,
// sem dados pessoais completos (CPF, IP, HMAC, e-mail, telefone, geolocalização exata). Dados FICTÍCIOS.
import { assert, assertEquals } from "jsr:@std/assert@1";
import { linkValidacao, montarComprovante, semPii } from "../../supabase/functions/_shared/comprovante_ciencia.ts";

const H = (c: string) => c.repeat(64);
const DADOS = {
  status: "ok", ciencia_id: "00000000-0000-0000-0000-000000000001", documento_id: "doc_ficticio", tenant_id: "municipio-ficticio",
  numero_comprovante: "INT-2026-0042/CC", demonstracao: true, existente: null, orgao: "SMF", municipio: "Município Fictício",
  fundamento: { lei_posturas: "Lei 9.999/2001 (fictícia)", artigo_ciencia: "art. 10", ato_nivel_minimo: "Decreto 1.234/2026 (fictício)" },
  regra_versao: "v-ficticia",
  ato: { tipo: "INTIMAÇÃO", numero: "INT-2026-0042", codigo: "ABCD2345", emitido_em: "2026-11-20T13:00:00Z", hash_pdf: H("a"),
    hash_pdf_assinado: H("b"), assinatura_meio: "ICP", assinatura_assinante: "FISCAL FICTICIO", assinatura_data: "2026-11-20T13:10:00Z", assinatura_status: "VALIDA" },
  sujeito: { nome: "Comércio Fictício Ltda", natureza: "PJ", documento: "11.444.777/0001-61" },
  ciencia: { meio: "EMAIL_CONFIRMADO", nivel: "A2", nivel_minimo: "N2", atende: true, data: "2026-11-28", hora: "2026-11-28T17:30:00Z",
    prazo_inicio: "2026-11-30", prazo_dias: 10, prazo_vencimento: "2026-12-09", regra_data: null, renovacao: false, hash: H("c"), hash_anterior: H("d"),
    evidencias: { assinatura: "GOVBR_AVANCADA", emissor: "AC Final do Governo Federal do Brasil v1", serie: "0a1b", ip_truncado: "200.10.20.0/24",
      ip: "200.10.20.30", cpf: "52998224725", doc_hmac: H("e"), termo_sha256: H("f"), termo_path: "municipio-ficticio/ciencia/x.pdf",
      geo: { lat: -22.123456, lng: -43.123456 }, geo_aprox: { lat: -22.123, lng: -43.123 }, revogacao_consultada: false } },
  recebedor: { nome: "Maria Demonstracao Souza", documento: "***.982.247-**", qualidade: "REPRESENTANTE_LEGAL", cargo: "Sócia-administradora",
    declaracao: { versao: "TERMO_V1", texto: "Declaração fictícia de teste.", sha256: H("1") } },
  provas: [{ tipo: "QSA_DADOS_ABERTOS", sha256: H("2"), resultado: "CONFERE", conferido_em: "2026-11-28T17:00:00Z" }],
  cronologia: Array.from({ length: 45 }, (_, i) => ({
    meio: "EMAIL", evento: i % 2 ? "PDF_ACESSADO" : "ENVIADO", em: "2026-11-27T12:00:00Z", hash: H(String(i % 10)), hash_anterior: H("9"),
    detalhes: { canal: "EMAIL", email: "contribuinte@exemplo.test", telefone: "21999990000", destino_final: "nte@exemplo.test", nivel_exigido: "N2" },
  })),
  ancora: { dia: "2026-11-28", hash_raiz: H("7") },
  validacao_url: "https://validador.exemplo.test/",
};

Deno.test("semPii remove CPF, IP completo, HMAC, e-mail, telefone, geolocalização exata e caminhos internos (em qualquer nível)", () => {
  const r = semPii({ ...DADOS.ciencia.evidencias, sub: { cpf: "1", email: "a@b.c", ok: 1 } });
  const t = JSON.stringify(r);
  for (const proibido of ["52998224725", "200.10.20.30", H("e"), "-22.123456", "x.pdf", "a@b.c"]) assert(!t.includes(proibido), proibido);
  assertEquals(r.ip_truncado, "200.10.20.0/24");
  assertEquals(r.geo_aprox, { lat: -22.123, lng: -43.123 });
  assertEquals(r.sub, { ok: 1 });
});

Deno.test("comprovante: PDF em várias páginas com cronologia longa", async () => {
  const pdf = await montarComprovante(DADOS, { geradoEm: new Date("2026-11-30T12:00:00Z") });
  const txt = new TextDecoder("latin1").decode(pdf);
  assertEquals(txt.slice(0, 5), "%PDF-");
  const paginas = (txt.match(/\/Type \/Page\b/g) ?? []).length;
  assert(paginas >= 3, `páginas: ${paginas}`);
});

Deno.test("comprovante mínimo (AR, sem recebedor nem cronologia) não falha", async () => {
  const pdf = await montarComprovante({ ...DADOS, ciencia: { meio: "AR", nivel: "AR", nivel_minimo: null, data: "2026-11-27" }, recebedor: {},
    provas: [], cronologia: [], ancora: null, validacao_url: null });
  assert(pdf.length > 1000);
});

Deno.test("link do validador público com nº, código e município", () => {
  assertEquals(linkValidacao(DADOS), "https://validador.exemplo.test/?validar=INT-2026-0042&cod=ABCD2345&m=municipio-ficticio");
});

// ---- fuso do município (dfp_srv_comprovante_dados.fuso) -----------------------------------------------------------------
const podeRodar = Deno.permissions.querySync?.({ name: "run", command: "pdftotext" }).state === "granted";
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

Deno.test({ name: "comprovante: horas no fuso devolvido pelo banco; datas puras (ciência, prazos) não mudam", ignore: !podeRodar, fn: async () => {
  const quando = new Date("2026-11-30T12:00:00Z");
  const sp = await textoPdf(await montarComprovante({ ...DADOS, fuso: "America/Sao_Paulo" }, { geradoEm: quando }));
  const rb = await textoPdf(await montarComprovante({ ...DADOS, fuso: "America/Rio_Branco" }, { geradoEm: quando }));
  // ciência às 17:30Z: 14:30 em Brasília, 12:30 no Acre; data da ciência e prazos iguais (datas do calendário do município)
  assert(sp.includes("28/11/2026 às 14:30") && sp.includes("horário de Brasília"), sp.slice(0, 600));
  assert(rb.includes("28/11/2026 às 12:30") && rb.includes("horário do Acre"), rb.slice(0, 600));
  for (const t of [sp, rb]) assert(t.includes("30/11/2026") && t.includes("09/12/2026"));
  assert(rb.includes("30/11/2026 07:00"), "gerado em, no fuso do Acre");
  assert(!rb.includes("horário de Brasília"));
  // sem fuso: padrão America/Sao_Paulo
  const semFuso = await textoPdf(await montarComprovante(DADOS, { geradoEm: quando }));
  assert(semFuso.includes("28/11/2026 às 14:30"));
} });

Deno.test({ name: "comprovante M2 (via assinada): a hora é a do recibo, informada pelo fiscal — não 'hora do servidor'", ignore: !podeRodar, fn: async () => {
  const quando = new Date("2026-11-30T12:00:00Z");
  const m2 = {
    ...DADOS, fuso: "America/Manaus",
    ciencia: { ...DADOS.ciencia, meio: "PRESENCIAL", nivel: "M2", hora: "2026-11-29T14:26:00Z", data: "2026-11-29",
      evidencias: { assinatura: "MANUSCRITA_EM_VIA_IMPRESSA", teor: "VIA_IMPRESSA", declaracao_versao: "VIA_V1" } },
  };
  const t = (await textoPdf(await montarComprovante(m2, { geradoEm: quando }))).replace(/\s+/g, " ");
  assert(t.includes("29/11/2026 às 10:26 (data e hora declaradas no recibo assinado, informadas pelo fiscal"), t.slice(0, 1500));
  assert(!t.includes("sempre a do servidor"));
  assert(t.includes("registros no horário do servidor"));
  // S1/A2 eletrônico: continua 'hora do servidor'
  const el = (await textoPdf(await montarComprovante(DADOS, { geradoEm: quando }))).replace(/\s+/g, " ");
  assert(el.includes("às 14:30 (hora do servidor"));
  assert(!el.includes("declaradas no recibo"));
} });
