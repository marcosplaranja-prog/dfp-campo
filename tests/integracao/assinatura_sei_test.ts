// PONTA A PONTA — assinatura NO SEI (estratégia gerado_bloco_sei; síntese §7.5(b), §7.10, L-05) com o DFP, as Edge Functions,
// o agente e o simulador do SEI reais: o fiscal pede a assinatura no SEI → o agente gera o documento (HTML do ato) num processo
// novo e o põe num bloco de assinatura disponibilizado à unidade → o fiscal assina no SEI → a rotina do DFP pede a conferência
// (polling) → o agente lê o bloco/documento e devolve sei.documento_assinado → o DFP só reconhece a autoria se a sigla e o id do
// SEI forem do fiscal emitente: o ato fica assinado (meio SEI) e pronto para entrega. Assinatura por outra pessoa → pendência
// (L-05); autenticação ≠ assinatura.
import { assert, assertEquals } from "@std/assert";
import {
  type AgenteTeste,
  captura,
  chaves,
  CHAVES_PROIBIDAS,
  ciclos,
  clonarDfp,
  comoUsuario,
  droparDfp,
  type J,
  LIGADO,
  linha,
  lit,
  novoAgente,
  novoSimulador,
  PORTAS,
  prepararSei,
  servirDfp,
  UID,
} from "./_ambiente.ts";

Deno.test({
  name: "ponta a ponta — assinatura no SEI (bloco): pedido do fiscal → documento gerado + bloco → assinatura no SEI → polling → ato assinado no DFP",
  ignore: !LIGADO,
  sanitizeOps: false,
  sanitizeResources: false,
  async fn(t) {
    const t0 = Date.now();
    const b = await clonarDfp("dfp_int_j_assin");
    const cap = captura();
    const srv = servirDfp(b, cap.interceptador);
    const { sim, parar: pararSim } = novoSimulador();
    const agentes: AgenteTeste[] = [];
    const doc = (id: string) =>
      b.json<J>(`select jsonb_build_object('meio', assinatura_meio, 'status', assinatura_status, 'doc', status_doc, 'entrega', entrega_situacao,
                                              'sei', sei_protocolo) from public.dfp_documentos where id = '${id}'`);
    const seiDoc = (id: string) => comoUsuario(b, UID.fa, `public.dfp_sei_documento('${id}')`);
    const assinarNoSei = async (documento: string, sigla: string, acao = "ASSINATURA") => {
      const r = await fetch(`http://127.0.0.1:${PORTAS.sei}/_sim/assinar`, { method: "POST", body: JSON.stringify({ documento, sigla, acao }) });
      assertEquals(r.status, 200, await r.text());
    };
    let a!: AgenteTeste;
    try {
      await t.step("preparação: SEI PULL com estratégia gerado_bloco_sei; sigla do SEI do fiscal cadastrada pelo admin", async () => {
        a = await novoAgente({ dfpUrl: srv.url, ecidadeDb: null, sei: true });
        agentes.push(a);
        await prepararSei(b, a);
        const cfg = await b.json<J>(`select config from public.dfp_conectores where id = 'con_ag_sei'`);
        const s = await comoUsuario(
          b,
          UID.admin,
          `public.dfp_admin_salvar_conector(${lit({ id: "con_ag_sei", config: { ...cfg, estrategia_assinatura: "gerado_bloco_sei" } })})`,
        );
        assertEquals(s.bloqueios_operacao, [], JSON.stringify(s));
        const r = await comoUsuario(b, UID.admin, `public.dfp_admin_servidor_sei('u_fa', 'fiscal.a', '9001')`);
        assertEquals(r.sei_sigla, "fiscal.a");
        for (const [id, seq] of [["jg_1", 9601], ["jg_2", 9602], ["jg_3", 9603]] as const) {
          await b.q(`select teste_j.auto('${id}', ${seq}, 'Comercio de Teste DFP Ltda', '99000001000101', 'PJ', 500, 2)`);
        }
      });

      await t.step(
        "o fiscal pede a assinatura no SEI → documento GERADO (conteúdo do ato, sem contatos) num processo novo e bloco de assinatura na unidade do fiscal",
        async () => {
          for (const id of ["jg_1", "jg_2", "jg_3"]) {
            const r = await comoUsuario(b, UID.fa, `public.dfp_sei_solicitar_assinatura('${id}')`);
            assertEquals(r.estrategia, "gerado_bloco_sei", JSON.stringify(r));
          }
          // sem a rotina aqui: a conferência periódica das assinaturas (polling_min) só roda depois que alguém assinar no SEI
          const tt = await ciclos(b, a, { so: "SEI", rotina: false });
          assertEquals(tt.falhas, []);
          for (const id of ["jg_1", "jg_2", "jg_3"]) {
            const sd = (await seiDoc(id)).documentos.find((d: J) => d.papel === "ATO" && d.tipo_sei === "G");
            assertEquals(sd?.situacao, "EM_BLOCO", `${id}: ${JSON.stringify(sd)}`);
            const sdoc = sim.estado.documentos[sd.documento_formatado];
            assertEquals([sdoc.Tipo, sdoc.blocos.length > 0], ["G", true]);
            assert(sdoc.html && !/21987654321|autuada@exemplo/.test(sdoc.html), "o HTML do ato vai sem telefone e e-mail");
          }
          const blocos = Object.values(sim.estado.blocos);
          assertEquals(blocos.length, 3, "um bloco de assinatura por ato");
          assert(blocos.every((x) => x.Tipo === "A" && x.unidade === "110000001" && x.protocolos.length === 1), JSON.stringify(blocos));
          for (const e of cap.envelopes.filter((x) => x.evento === "sei.documento_registrar")) {
            const ks = chaves(e.dados.conteudo ?? {});
            for (const k of CHAVES_PROIBIDAS.filter((x) => x !== "relato")) assert(!ks.has(k), `conteúdo do ato com "${k}"`);
          }
        },
      );

      await t.step(
        "assinaturas no SEI: jg_1 pelo fiscal emitente, jg_2 por outra pessoa, jg_3 só autenticado → polling da rotina → retorno conferido (L-05)",
        async () => {
          const df = async (id: string) => (await seiDoc(id)).documentos.find((d: J) => d.tipo_sei === "G").documento_formatado as string;
          await assinarNoSei(await df("jg_1"), "fiscal.a");
          await assinarNoSei(await df("jg_2"), "chefe.c");
          await assinarNoSei(await df("jg_3"), "fiscal.a", "AUTENTICACAO");
          const tt = await ciclos(b, a, { so: "SEI" });
          assertEquals(tt.falhas, []);
          const pedidos = await b.q(
            `select count(*) from public.dfp_eventos_saida where evento_tipo = 'sei.processo_verificar' and payload->>'motivo' = 'ASSINATURA'`,
          );
          assert(Number(pedidos) >= 1, "a rotina pediu a conferência das assinaturas");
          assertEquals(await doc("jg_1"), { meio: "SEI", status: "VALIDA", doc: "ASSINADO", entrega: "PRONTO_PARA_ENTREGA", sei: await df("jg_1") });
          assertEquals((await seiDoc("jg_1")).documentos.find((d: J) => d.tipo_sei === "G").situacao, "ASSINADO");
          const d2 = await doc("jg_2");
          assertEquals(d2.meio, null, "assinatura de outra pessoa não confere autoria");
          const p2 = (await comoUsuario(b, UID.coord, `public.dfp_documento_integracoes('jg_2')`)).pendencias.map((x: J) => x.tipo);
          assert(p2.includes("SEI_ASSINATURA_DIVERGENTE"), JSON.stringify(p2));
          assertEquals((await doc("jg_3")).meio, null, "autenticação não é assinatura");
          assertEquals((await seiDoc("jg_3")).documentos.find((d: J) => d.tipo_sei === "G").situacao, "AUTENTICADO");
          linha(
            `assinatura no SEI: jg_1 assinado por fiscal.a (meio SEI); jg_2 (chefe.c) → pendência; jg_3 autenticado → sem autoria; ${pedidos} conferências`,
          );
        },
      );
    } finally {
      for (const x of agentes) await x.fechar().catch(() => {});
      await pararSim();
      await srv.parar();
      await droparDfp(b);
      linha(`assinatura no SEI: ${((Date.now() - t0) / 1000).toFixed(1)} s`);
    }
  },
});
