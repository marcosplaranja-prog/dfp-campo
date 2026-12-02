// Contrato v2 nos DOIS lados (síntese §8.7): todo retorno que o executor SEI produz passa no JSON Schema
// retorno.sei.schema.json (lote D) e todo exemplo oficial de comando sei.* (contratos/integracao/v2/exemplos) é aceito pelo
// executor. Porta 8826.
import { assert, assertEquals } from "jsr:@std/assert@1";
import { validarEnvelopeSaida, validarRetorno } from "../../supabase/functions/_shared/integracao/contrato.ts";
import { type EnvelopeComando, type EnvelopeRetorno, ExecutorSei } from "../../supabase/functions/_shared/sei/mod.ts";
import { comSimulador, dadosRegistrar, env, executor, pdfFicticio, sha256 } from "./_apoio.ts";

const P = 8826;

Deno.test("todos os tipos de retorno do executor passam no esquema retorno.sei (lote D)", async () => {
  const todos: EnvelopeRetorno[] = [];
  await comSimulador(P, async (a) => {
    const pdf = pdfFicticio(1500, 51);
    const h = await sha256(pdf);
    const ex = executor(a, { pdfs: new Map([["doc_1", pdf], ["doc_2", pdf]]) });
    const run = async (e: EnvelopeComando) => {
      const r = await ex.executar(e);
      todos.push(...r.retornos);
      return r;
    };
    let r = await run(env("sei.documento_registrar", dadosRegistrar({ documentoId: "doc_1", sha256: h }), "doc_1"));
    const prot = String(r.retornos[0].dados.protocolo_formatado);
    r = await run(env("sei.documento_registrar", dadosRegistrar({ documentoId: "doc_g", tipoSei: "G", natureza: "PJ" }), "doc_g"));
    const dg = r.retornos[1].dados;
    a.sim.assinar({ documento: String(dg.documento_formatado), sigla: "fiscal.a" });
    await run(env("sei.processo_verificar", { motivo: "ASSINATURA", protocolo: dg.protocolo_processo, documento_id: "doc_g", id_unidade: "110000001",
      documentos: [{ id_documento: dg.id_documento, documento_formatado: dg.documento_formatado, id_bloco: dg.id_bloco }] }, null));
    await run(env("sei.andamento_lancar", { protocolo: prot, id_unidade: "110000001", texto: "DFP Campo: andamento de teste." }, "doc_1"));
    await run(env("sei.processo_enviar", { protocolo: prot, id_unidade: "110000001", unidades_destino: ["110000002"] }, "doc_1"));
    await run(env("sei.processo_concluir", { protocolo: prot, id_unidade: "110000001" }, "doc_1"));
    await run(env("sei.processo_verificar", { motivo: "POLLING", protocolo: prot, documento_id: "doc_1", id_unidade: "110000001" }, null));
    await run(env("sei.processo_verificar", { motivo: "INFORMADO", protocolo: "NIT-050133/999999/2026", documento_id: "doc_1", id_unidade: "110000001" }, null));
    a.sim.peticionar({ protocolo: prot });
    await run(env("sei.processo_verificar", { motivo: "PETICAO", protocolo: prot, documento_id: "doc_1", id_unidade: "110000001", peticoes_desde: "2026-01-01" }, null));
    await run(env("sei.processo_verificar", { motivo: "RECONCILIAR", protocolo: prot, documento_id: "doc_1", id_unidade: "110000001",
      reconciliar: { evento_uuid: crypto.randomUUID(), id_serie: "501", numero: "AI-2026-0001", data: "01/12/2026", enviado_em: new Date(Date.now() - 60_000).toISOString() } }, null));
    await run(env("sei.processo_consultar", { protocolo: prot, consulta_id: crypto.randomUUID(), id_unidade: "110000001" }, null));
    await run(env("sei.processo_consultar", { protocolo: "NIT-050133/999999/2026", consulta_id: crypto.randomUUID() }, null));
    await run(env("sei.descoberta_solicitada", {}, null));
    a.sim.falhas.push({ operacao: "gerarProcedimento", tipo: "FAULT_NEGOCIO", vezes: 1 });
    await run(env("sei.documento_registrar", dadosRegistrar({ documentoId: "doc_2", sha256: h }), "doc_2"));
    a.sim.falhas.push({ operacao: "lancarAndamento", tipo: "TIMEOUT_ANTES", vezes: 1, atraso_ms: 1500 });
    const ex2 = executor(a, { tempoLimiteMs: 300 });
    const r2 = await ex2.executar(env("sei.andamento_lancar", { protocolo: prot, id_unidade: "110000001", texto: "DFP Campo: outro andamento." }, "doc_1"));
    todos.push(...r2.retornos);
  });
  const tipos = new Set(todos.map((t) => t.evento));
  assertEquals([...tipos].sort(), ["sei.andamento_lancado", "sei.descoberta", "sei.documento_assinado", "sei.documento_registrado", "sei.operacao_incerta",
    "sei.operacao_rejeitada", "sei.processo_concluido", "sei.processo_consultado", "sei.processo_enviado", "sei.processo_registrado", "sei.processo_verificado"]);
  for (const t of todos) {
    try {
      validarRetorno("SEI", t);
    } catch (e) {
      throw new Error(`${t.evento} fora do contrato v2: ${(e as Error).message}`);
    }
  }
});

Deno.test("os exemplos oficiais de comandos sei.* (contrato v2) são aceitos pelo executor", () => {
  const dir = new URL("../../contratos/integracao/v2/exemplos/", import.meta.url);
  const nomes = [...Deno.readDirSync(dir)].map((x) => x.name).filter((n) => n.startsWith("saida.sei."));
  assert(nomes.length >= 5, "há exemplos de comandos do SEI");
  const ex = new ExecutorSei({} as never);
  for (const n of nomes) {
    const e = JSON.parse(Deno.readTextFileSync(new URL(n, dir)));
    assert(validarEnvelopeSaida(e).ok, `${n}: exemplo válido no esquema`);
    assertEquals(ex.validar(e), null, `${n}: aceito pelo executor`);
  }
});
