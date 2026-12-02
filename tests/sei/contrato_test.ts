// Teste de contrato com o WSDL anexo (síntese §7.3/§8.7; CRITICA S1 e S08): o contrato do cliente é gerado do WSDL de
// referência (nomes EXATOS e ORDEM das partes), a ativação DIRETO/PULL exige o WSDL da PRÓPRIA instância verificado e o
// WSDL alterado depois da verificação bloqueia a escrita. Porta 8824.
import { assert, assertEquals, assertMatch } from "jsr:@std/assert@1";
import { gerar, OPERACOES_USADAS as USADAS_GERADOR } from "../../ferramentas/sei-simulador/gerar_contrato.ts";
import { aplicarVariante, type VarianteWsdl } from "../../ferramentas/sei-simulador/variantes_wsdl.ts";
import {
  CAMPOS_ESSENCIAIS, compararContrato, CONTRATO_REFERENCIA, impressaoDigital, lerWsdl, OPERACOES_USADAS, prepararInstancia, REFERENCIA_SHA256,
  REFERENCIA_USADO_SHA256, verificarContrato,
} from "../../supabase/functions/_shared/sei/mod.ts";
import { chamadas, cliente, comSimulador, dadosRegistrar, env, executor, pdfFicticio, sha256 } from "./_apoio.ts";

const P = 8824;
const WSDL = Deno.readTextFileSync(new URL("../../ferramentas/sei-simulador/wsdl/sei-5x-referencia.wsdl", import.meta.url));

Deno.test("contrato_wsdl.ts é exatamente o gerado do WSDL de referência (nada editado à mão)", async () => {
  const atual = Deno.readTextFileSync(new URL("../../supabase/functions/_shared/sei/contrato_wsdl.ts", import.meta.url));
  assertEquals(await gerar(), atual, "rode: deno run --allow-read --allow-write ferramentas/sei-simulador/gerar_contrato.ts");
  const w = lerWsdl(WSDL);
  assertEquals(await impressaoDigital(w), REFERENCIA_SHA256);
  assertEquals(await impressaoDigital(w, OPERACOES_USADAS), REFERENCIA_USADO_SHA256);
  assertEquals([...USADAS_GERADOR], [...OPERACOES_USADAS]);
});

Deno.test("WSDL de referência: 68 operações SOAP 1.1 RPC/encoded, namespace Sei, SOAPAction SeiAction; nomes exatos da §7.4", () => {
  const w = lerWsdl(WSDL);
  const ops = Object.values(w.operacoes);
  assertEquals(ops.length, 68);
  assert(ops.every((o) => o.estilo === "rpc" && o.uso === "encoded" && o.soapAction === "SeiAction" && o.namespace === "Sei"));
  assertEquals(w.namespace, "Sei");
  for (const nome of OPERACOES_USADAS) assert(w.operacoes[nome], `operação ${nome} existe com esse nome exato`);
  assert(!w.operacoes["relacionarProcedimento"] && w.operacoes["relacionarProcesso"], "relacionarProcesso (não relacionarProcedimento)");
  assert(!w.operacoes["lançarAndamento"] && w.operacoes["lancarAndamento"]);
  assert(!("IdUnidade" in Object.fromEntries(w.operacoes["listarUnidades"].entrada.map((p) => [p.nome, 1]))), "listarUnidades não tem IdUnidade");
});

Deno.test("ordem das partes = a da síntese/CRITICA (tabela verificada no WSDL)", () => {
  const nomes = (op: string) => CONTRATO_REFERENCIA.operacoes[op].entrada.map((p) => p.nome);
  const base = ["SiglaSistema", "IdentificacaoServico"];
  assertEquals(nomes("gerarProcedimento"), [...base, "IdUnidade", "Procedimento", "Documentos", "ProcedimentosRelacionados", "UnidadesEnvio",
    "SinManterAbertoUnidade", "SinEnviarEmailNotificacao", "DataRetornoProgramado", "DiasRetornoProgramado", "SinDiasUteisRetornoProgramado", "IdMarcador",
    "TextoMarcador", "DataControlePrazo", "DiasControlePrazo", "SinDiasUteisControlePrazo"]);
  assertEquals(nomes("incluirDocumento"), [...base, "IdUnidade", "Documento"]);
  assertEquals(nomes("adicionarArquivo"), [...base, "IdUnidade", "Nome", "Tamanho", "Hash", "Conteudo"]);
  assertEquals(nomes("adicionarConteudoArquivo"), [...base, "IdUnidade", "IdArquivo", "Conteudo"]);
  assertEquals(nomes("lancarAndamento"), [...base, "IdUnidade", "ProtocoloProcedimento", "IdTarefa", "IdTarefaModulo", "Atributos"]);
  assertEquals(nomes("listarAndamentos"), [...base, "IdUnidade", "ProtocoloProcedimento", "SinRetornarAtributos", "Andamentos", "Tarefas", "TarefasModulos"]);
  assertEquals(nomes("consultarDocumento"), [...base, "IdUnidade", "ProtocoloDocumento", "SinRetornarAndamentoGeracao", "SinRetornarAssinaturas",
    "SinRetornarPublicacao", "SinRetornarCampos", "SinRetornarBlocos"]);
  assertEquals(nomes("consultarBloco"), [...base, "IdUnidade", "IdBloco", "SinRetornarProtocolos"]);
  assertEquals(nomes("enviarProcesso"), [...base, "IdUnidade", "ProtocoloProcedimento", "UnidadesDestino", "SinManterAbertoUnidade", "SinRemoverAnotacao",
    "SinEnviarEmailNotificacao", "DataRetornoProgramado", "DiasRetornoProgramado", "SinDiasUteisRetornoProgramado", "SinReabrir"]);
  assertEquals(nomes("listarFeriados"), [...base, "IdUnidade", "IdOrgao", "DataInicial", "DataFinal"]);
  const at = CONTRATO_REFERENCIA.tipos["AtributoAndamento"];
  assert(at.categoria === "estrutura" && at.campos.map((c) => c.nome).join() === "Nome,Valor,IdOrigem", "AtributoAndamento = {Nome, Valor, IdOrigem} (S2)");
});

const casos: [VarianteWsdl, boolean, RegExp | null][] = [
  ["referencia", true, null],
  ["ordem_trocada", false, /incluirDocumento: partes da entrada diferentes \(mesmas partes em outra ordem\)/],
  ["sem_operacao", false, /consultarDocumento: operação ausente/],
  ["campo_obrigatorio_novo", false, /campo obrigatório novo CodigoNovo/],
  ["campo_removido", false, /Documento: campo IdHipoteseLegal ausente na instância \(o DFP usa este campo\)/],
  ["soap_action", false, /gerarProcedimento: SOAPAction "SeiAction2"/],
  ["document_literal", false, /binding document\/literal/],
  ["campo_opcional_novo", true, null],
  ["endereco_diferente", true, null],
  ["operacao_extra_nao_usada", true, null],
];

Deno.test("S08 teste de contrato: instância divergente recusada; opcional novo, outro endereço e operação extra tolerados", async () => {
  const ref = await verificarContrato(WSDL);
  for (const [v, ok, re] of casos) {
    const r = await verificarContrato(aplicarVariante(WSDL, v));
    assertEquals(r.contrato_ok, ok, `${v}: contrato_ok`);
    if (re) assert(r.divergencias.some((d) => re.test(d)), `${v}: divergência esperada; veio ${JSON.stringify(r.divergencias)}`);
    if (v === "campo_opcional_novo") assert(r.avisos.some((a) => /SinAssinado/.test(a)) && r.wsdl_sha256 !== ref.wsdl_sha256, "opcional novo: aviso e nova impressão (exige novo aceite)");
    if (v === "endereco_diferente") assertEquals([r.wsdl_sha256, r.wsdl_sha256_completo], [ref.wsdl_sha256, ref.wsdl_sha256_completo], "endereço não muda a impressão");
    if (v === "operacao_extra_nao_usada") {
      assertEquals(r.wsdl_sha256, ref.wsdl_sha256, "operação que o DFP não usa não revoga a homologação");
      assert(r.wsdl_sha256_completo !== ref.wsdl_sha256_completo);
    }
  }
  // CAMPOS_ESSENCIAIS: o que o DFP envia/lê está todo no contrato de referência
  for (const [t, campos] of Object.entries(CAMPOS_ESSENCIAIS)) {
    const def = CONTRATO_REFERENCIA.tipos[t];
    assert(def && def.categoria === "estrutura", t);
    for (const c of campos) assert(def.campos.some((f) => f.nome === c), `${t}.${c}`);
  }
  assertEquals(compararContrato(lerWsdl(WSDL), CONTRATO_REFERENCIA, OPERACOES_USADAS).ok, true);
});

Deno.test("S1/S08 Testar e descobrir contra a instância com WSDL divergente: contrato_ok=false, nada de catálogo (o banco não libera DIRETO/PULL)", async () => {
  await comSimulador(P, async (a) => {
    a.sim.definirVariante("ordem_trocada");
    const r = await executor(a).executar(env("sei.descoberta_solicitada", {}, null));
    const d = r.retornos[0].dados;
    assertEquals([r.retornos[0].evento, d.contrato_ok, d.ok], ["sei.descoberta", false, false]);
    assert((d.divergencias as string[]).some((x) => /incluirDocumento/.test(x)));
    assertEquals(d.unidades, undefined, "sem catálogos com contrato divergente");
    assertEquals(chamadas(a.sim).length, 0, "nenhuma operação chamada numa instância de contrato divergente");
    a.sim.definirVariante("referencia");
    const r2 = await executor(a).executar(env("sei.descoberta_solicitada", {}, null));
    assertEquals(r2.retornos[0].dados.contrato_ok, true);
    assertEquals(r2.retornos[0].dados.wsdl_sha256, REFERENCIA_USADO_SHA256);
  });
});

Deno.test("S1 WSDL alterado DEPOIS da verificação: escrita adiada (sem tocar o SEI) + descoberta não solicitada uma vez; leitura segue", async () => {
  await comSimulador(P, async (a) => {
    a.sim.definirVariante("campo_opcional_novo");
    const baixar = async () => await (await fetch(`${a.urlWs}?wsdl`)).text();
    const prep = await prepararInstancia({ baixar, esperadoSha256: REFERENCIA_USADO_SHA256 });
    assertEquals(prep.bloqueio?.codigo, "SEI_CONTRATO_DIVERGENTE");
    const pdf = pdfFicticio(900, 21);
    const ex = executor(a, { pdfs: new Map([["doc_w", pdf]]), instancia: prep });
    const r1 = await ex.executar(env("sei.documento_registrar", dadosRegistrar({ documentoId: "doc_w", sha256: await sha256(pdf) }), "doc_w"));
    assertEquals(r1.adiar?.codigo, "SEI_CONTRATO_DIVERGENTE");
    assertEquals(r1.retornos.map((x) => [x.evento, x.em_resposta_a, x.dados.nao_solicitada]), [["sei.descoberta", undefined, true]]);
    assertEquals(r1.retornos[0].dados.contrato_ok, true, "contrato ainda compatível: o banco revoga a homologação pela nova impressão");
    const r2 = await ex.executar(env("sei.andamento_lancar", { protocolo: "NIT-050133/000001/2026", id_unidade: "110000001", texto: "DFP Campo: teste." }, "doc_w"));
    assertEquals([r2.adiar?.codigo, r2.retornos.length], ["SEI_CONTRATO_DIVERGENTE", 0], "o aviso vai uma vez por ciclo");
    const { protocolo } = a.sim.criarProcesso({});
    const r3 = await ex.executar(env("sei.processo_verificar", { motivo: "POLLING", protocolo, documento_id: "doc_w", id_unidade: "110000001" }, null));
    assertEquals(r3.retornos.map((x) => x.evento), ["sei.processo_verificado"], "leitura continua");
    assertEquals(chamadas(a.sim).filter((c) => c.sistema === "DFP").map((c) => c.operacao), ["consultarProcedimento"]);
    // mesma impressão: instância usada com o PRÓPRIO contrato (só manda o que ela declara)
    a.sim.definirVariante("referencia");
    const ok = await prepararInstancia({ baixar, esperadoSha256: REFERENCIA_USADO_SHA256 });
    assertEquals([ok.bloqueio, Object.keys(ok.contrato.operacoes).length], [undefined, 68]);
    // WSDL inacessível: escrita adiada por 5 min (sem pendência), leitura com o contrato de referência
    const fora = await prepararInstancia({ baixar: () => Promise.reject(new Error("conexão recusada")), esperadoSha256: REFERENCIA_USADO_SHA256 });
    assertEquals([fora.bloqueio?.codigo, fora.bloqueio?.adiar_s], ["SEI_INDISPONIVEL", 300]);
  });
});

Deno.test("cliente estrito: com o contrato de referência numa instância que exige campo novo, o simulador estrito recusa (o teste de contrato evita isso)", async () => {
  await comSimulador(P, async (a) => {
    a.sim.definirVariante("campo_obrigatorio_novo");
    const { protocolo } = a.sim.criarProcesso({});
    const ops = new (await import("../../supabase/functions/_shared/sei/mod.ts")).OperacoesSei(cliente(a));
    const e = await ops.incluirDocumento("110000001", {
      Tipo: "R", ProtocoloProcedimento: protocolo, IdSerie: "501", Data: "01/12/2026", Remetente: { Nome: "DFP" }, NomeArquivo: "a.pdf",
      NivelAcesso: "1", IdHipoteseLegal: "4", Conteudo: btoa("%PDF-1.4"),
    }).then(() => null, (x) => x);
    assertMatch(String(e?.message), /SOAP-ERROR: Encoding: Documento\.CodigoNovo: campo obrigatório ausente/);
    assertEquals([e.classe, e.fase], ["NEGOCIO", "RESPOSTA"]);
    // partes fora de ordem também são recusadas pelo modo estrito (como o PHP, que é posicional)
    a.sim.definirVariante("ordem_trocada");
    const e2 = await ops.incluirDocumento("110000001", {
      Tipo: "R", ProtocoloProcedimento: protocolo, IdSerie: "501", Data: "01/12/2026", Remetente: { Nome: "DFP" }, NomeArquivo: "a.pdf",
      NivelAcesso: "1", IdHipoteseLegal: "4", Conteudo: btoa("%PDF-1.4"),
    }).then(() => null, (x) => x);
    assertMatch(String(e2?.message), /parte 3: esperado Documento, recebido IdUnidade/);
  });
});

Deno.test("H3 ferramenta conferir_wsdl: arquivo da instância e URL; impressão = a do Testar e descobrir; divergente sinalizado", async () => {
  const { conferir } = await import("../../ferramentas/sei-simulador/conferir_wsdl.ts");
  const dir = await Deno.makeTempDir();
  try {
    await Deno.writeTextFile(`${dir}/ok.wsdl`, aplicarVariante(WSDL, "endereco_diferente"));
    await Deno.writeTextFile(`${dir}/ruim.wsdl`, aplicarVariante(WSDL, "ordem_trocada"));
    const ok = await conferir(`${dir}/ok.wsdl`);
    assertEquals([ok.contrato_ok, ok.wsdl_sha256, ok.operacoes], [true, REFERENCIA_USADO_SHA256, 68]);
    const ruim = await conferir(`${dir}/ruim.wsdl`);
    assertEquals(ruim.contrato_ok, false);
    await comSimulador(P, async (a) => {
      const r = await conferir(`${a.urlWs}?wsdl`);
      assertEquals([r.contrato_ok, r.endereco], [true, `${a.url}/sei/ws/SeiWS.php`]);
    });
  } finally {
    await Deno.remove(dir, { recursive: true });
  }
});

// ------------------------------------------------------------------------------------------------ revisão da 2.14
Deno.test("S1 impressão do WSDL homologado desconhecida (agente com diário novo e DFP sem informar): com escrita no lote, bloqueia; só leitura, segue", async () => {
  await comSimulador(P, async (a) => {
    const baixar = async () => await (await fetch(`${a.urlWs}?wsdl`)).text();
    const semEscrita = await prepararInstancia({ baixar, esperadoSha256: null });
    assertEquals(semEscrita.bloqueio, undefined, "leitura/descoberta não dependem da impressão");
    const comEscrita = await prepararInstancia({ baixar, esperadoSha256: null, exigirEsperado: true });
    assertEquals([comEscrita.bloqueio?.codigo, comEscrita.bloqueio?.adiar_s], ["SEI_CONTRATO_DIVERGENTE", 3600]);
    assert(/desconhecida/.test(comEscrita.bloqueio!.motivo));
    const ok = await prepararInstancia({ baixar, esperadoSha256: REFERENCIA_USADO_SHA256, exigirEsperado: true });
    assertEquals(ok.bloqueio, undefined);
    // a escrita com a impressão desconhecida é adiada pelo executor, sem tocar o SEI
    const pdf = pdfFicticio(900, 22);
    const ex = executor(a, { pdfs: new Map([["doc_d", pdf]]), instancia: comEscrita });
    const r = await ex.executar(env("sei.documento_registrar", dadosRegistrar({ documentoId: "doc_d", sha256: await sha256(pdf) }), "doc_d"));
    assertEquals(r.adiar?.codigo, "SEI_CONTRATO_DIVERGENTE");
    assertEquals(chamadas(a.sim).filter((c) => c.sistema === "DFP" && /gerarProcedimento|incluirDocumento/.test(c.operacao)).length, 0);
  });
});
