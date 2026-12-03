// PONTA A PONTA — resiliência e segurança (síntese §8.6: F5, F6, F7, F8, F9) com o DFP, as Edge Functions, o agente e a cópia
// do e-Cidade reais:
//   F5 agente desligado 24 h com 50 autos constituídos (e 5 anulados enquanto isso) → pendência CONECTOR_SEM_CONTATO; na volta,
//      fila processada em ordem (lotes FIFO), nada dos anulados chega ao e-Cidade, pendência resolvida;
//   F6 queda do agente DEPOIS do COMMIT no e-Cidade e antes do retorno; queda NO MEIO da transação — nada duplica;
//   F7 rotação do segredo no meio da operação (o anterior vale 24 h), recarga do agente, segredo antigo recusado depois;
//   F8 replay byte a byte de pull, ack e retorno (401 NONCE_REPETIDO) e pedidos fora da janela (401 FORA_DA_JANELA);
//   F9 conector de outro município não alcança documento, evento nem fila de Niterói.
import { assert, assertEquals, assertMatch } from "@std/assert";
import { QuedaSimulada } from "../../agente/src/ciclo.ts";
import { ClienteDfp, ErroDfp } from "../../agente/src/dfp_cliente.ts";
import {
  type AgenteTeste,
  captura,
  ciclos,
  clonarDfp,
  clonarEcidade,
  comoUsuario,
  CON_EC,
  conferirPrivacidade,
  dataLocal,
  droparDfp,
  type Interceptador,
  type J,
  liberarEcidade,
  LIGADO,
  linha,
  novoAgente,
  SEGREDOS_CONECTORES,
  servirDfp,
  UID,
} from "./_ambiente.ts";

/** autos já assinados e cientificados (ciência pessoal há 60 dias): definitivos por revelia */
const SQL_AUTOS = (prefixo: string, de: number, ate: number, seq0: number, razao = "Comercio de Teste DFP Ltda", doc = "99000001000101") => `
  select count(teste_j.auto('${prefixo}' || lpad(g::text, 2, '0'), ${seq0} + g, '${razao}', '${doc}', 'PJ', 100 + g, 70)) from generate_series(${de}, ${ate}) g;
  update public.dfp_documentos set assinatura_status = 'VALIDA', assinatura_meio = 'GOVBR', assinatura_assinante = 'FISCAL A', assinatura_data = emitido_em + interval '2 hours',
         status_doc = 'ASSINADO', entrega_situacao = 'PRONTO_PARA_ENTREGA', pdf_assinado_path = pdf_path, hash_pdf_assinado_sha256 = repeat('e', 64)
   where id like '${prefixo}%' and assinatura_status is distinct from 'VALIDA';
  select count(teste.dar_ciencia(id, current_date - 60)) from public.dfp_documentos where id like '${prefixo}%' and ciencia_em is null`;

Deno.test({
  name: "ponta a ponta F5-F9: agente desligado, quedas, rotação do segredo, replay e isolamento entre municípios",
  ignore: !LIGADO,
  sanitizeOps: false,
  sanitizeResources: false,
  async fn(t) {
    const t0 = Date.now();
    const b = await clonarDfp("dfp_int_j_resil");
    const ec = await clonarEcidade("dfp_ec_j_resil");
    const ic: Interceptador = {};
    const cap = captura({ antes: (r, q, c) => ic.antes?.(r, q, c) ?? null });
    const srv = servirDfp(b, cap.interceptador);
    const agentes: AgenteTeste[] = [];
    const novo = async (o: Partial<Parameters<typeof novoAgente>[0]> = {}) => {
      const x = await novoAgente({ dfpUrl: srv.url, ecidadeDb: ec.db, sei: false, ...o });
      agentes.push(x);
      return x;
    };
    const evento = (id: string, tipo: string) =>
      b.json<J>(
        `select to_jsonb(e) - 'payload' - 'resposta' from public.dfp_eventos_saida e where e.entidade_id = '${id}' and e.evento_tipo = '${tipo}' order by e.id desc limit 1`,
      );
    const cobranca = (id: string) =>
      b.json<J>(`select coalesce((select to_jsonb(c) from public.dfp_auto_cobranca c where c.documento_id = '${id}'), '{}'::jsonb)`);
    /** débitos com o marcador do auto (padrão LIKE: _ e % valem como curinga) */
    const diversos = async (like: string) => Number(await ec.q(`select count(*) from diversos.diversos where dv05_obs like '%[DFP:${like}]%'`));
    const pendAberta = (tipo: string) =>
      b.q(`select count(*) from public.dfp_integracao_pendencias where conector_id = '${CON_EC}' and tipo = '${tipo}' and status = 'ABERTA'`);
    let a!: AgenteTeste;

    try {
      await t.step("preparação: agente instalado, diagnóstico sem falhas, e-Cidade homologado (lançamento real)", async () => {
        a = await novo();
        await liberarEcidade(b, a);
      });

      // ================================================================== F5
      await t.step(
        "F5 agente desligado 25 h: 50 autos constituídos pela rotina ficam na fila; CONECTOR_SEM_CONTATO aberta; 5 anulados pela chefia nesse meio tempo",
        async () => {
          await b.q(SQL_AUTOS("j5_", 1, 50, 9300));
          await b.q(`update public.dfp_conectores set ultimo_contato_em = now() - interval '25 hours' where id = '${CON_EC}'`);
          await b.q(`select public.dfp_srv_integracao_rotina()::text`);
          assertEquals(
            await b.q(
              `select count(*) from public.dfp_eventos_saida where entidade_id like 'j5\\_%' and evento_tipo = 'auto.definitivo' and status = 'PENDENTE'`,
            ),
            "50",
          );
          assertEquals(await pendAberta("CONECTOR_SEM_CONTATO"), "1", "o painel avisa: agente sem contato");
          // enquanto o agente está fora, 5 autos são anulados (recurso conhecido de ofício e provido)
          for (let i = 1; i <= 5; i++) {
            const id = `j5_0${i}`;
            const d = await comoUsuario(b, UID.coord, `public.dfp_contencioso_registrar('${id}', 'REC-J5-${i}/2026', '${dataLocal(0)}'::date)`);
            const r = await comoUsuario(
              b,
              UID.coord,
              `public.dfp_contencioso_decidir('${d.id}'::uuid, 'PROCEDENTE', 'Conhecido de ofício: auto nulo (ficticio).', null, null)`,
            );
            assert(r.cobranca, JSON.stringify(r));
          }
          const st = await b.json<string[]>(
            `select jsonb_agg(distinct status) from public.dfp_eventos_saida where entidade_id in ('j5_01','j5_02','j5_03','j5_04','j5_05') and evento_tipo = 'auto.definitivo'`,
          );
          assertEquals(st, ["DESCARTADO"], "lançamento não entregue de auto anulado sai da fila");
          assertEquals((await cobranca("j5_01")).situacao, "EXTINTO");
        },
      );

      await t.step(
        "F5 (cont.) o agente volta: lotes FIFO de 20, 45 débitos (um por auto, nenhum dos anulados), pendência resolvida, um só diverso por auto",
        async () => {
          const lotes: string[][] = [];
          ic.antes = (rota, _q, _c) => {
            if (rota === "/integracao-fila/pull") lotes.push([]);
            return null;
          };
          const antes = cap.envelopes.length;
          const tt = await ciclos(b, a, { n: 8 });
          ic.antes = undefined;
          assertEquals(tt.falhas, []);
          assertEquals(await pendAberta("CONECTOR_SEM_CONTATO"), "0", "contato retomado: pendência resolvida");
          assertEquals(await b.q(`select count(*) from public.dfp_auto_cobranca where documento_id like 'j5\\_%' and situacao = 'LANCADO'`), "45");
          assertEquals(await diversos("j5_0_"), 4, "j5_06..j5_09 lançados; j5_01..j5_05 (anulados) nunca chegaram ao e-Cidade");
          assertEquals(await diversos("j5_%"), 45);
          assertEquals(
            await ec.q(
              `select count(*) from (select documento_id from dfp_integracao.vinculo where documento_id like 'j5\\_%' group by 1 having count(*) > 1) x`,
            ),
            "0",
          );
          // ordem: os lotes do pull seguem a ordem da fila (ids crescentes entre lotes; o agente executa na ordem de chegada)
          const ids = cap.envelopes.slice(antes).filter((e) => e.evento === "auto.definitivo" && String(e.entidade?.id).startsWith("j5_")).map((e) =>
            e.entidade.id as string
          );
          assertEquals(ids.length, 45);
          const idEv = await b.json<Record<string, number>>(
            `select jsonb_object_agg(entidade_id, id) from public.dfp_eventos_saida where entidade_id like 'j5\\_%' and evento_tipo = 'auto.definitivo'`,
          );
          const lotesIds: number[][] = [];
          for (let i = 0, k = 0; i < ids.length; i += 20, k++) lotesIds.push(ids.slice(i, i + 20).map((x) => idEv[x]));
          for (let k = 1; k < lotesIds.length; k++) assert(Math.max(...lotesIds[k - 1]) < Math.min(...lotesIds[k]), `lote ${k} fora da ordem da fila`);
          // o e-Cidade numerou os débitos na ordem em que o agente executou (= ordem de entrega)
          const porNumpre = (await ec.q(`select string_agg(documento_id, ',' order by numpre) from dfp_integracao.vinculo where documento_id like 'j5\\_%'`))
            .split(",");
          assertEquals(porNumpre, ids, "execução na ordem de entrega");
          linha(`F5: 45 lançados em ${lotesIds.length} lotes (${lotesIds.map((l) => l.length).join("+")}), 5 anulados fora do e-Cidade`);
        },
      );

      // ================================================================== F6
      await t.step(
        "F6 (a) queda do agente DEPOIS do COMMIT no e-Cidade e antes de gravar o resultado: na volta reexecuta, ja_existia=true, MESMO numpre",
        async () => {
          await b.q(SQL_AUTOS("j6a_", 1, 1, 9400));
          await b.q(`select public.dfp_srv_integracao_rotina()::text`);
          const dir = await Deno.makeTempDir({ prefix: "dfp-j-f6-" });
          const q = await novo({
            dir,
            ganchos: {
              aposExecutar: (_u, ev) => {
                if (ev === "auto.definitivo") throw new QuedaSimulada();
              },
            },
          });
          let caiu = false;
          await q.agente.cicloEcidade().catch((e) => (caiu = e instanceof QuedaSimulada));
          assert(caiu);
          await q.abortar();
          assertEquals(await diversos("j6a_01"), 1, "o COMMIT aconteceu");
          assertEquals((await evento("j6a_01", "auto.definitivo"))?.status, "ENTREGUE");
          const np = await ec.q(`select numpre from dfp_integracao.vinculo where documento_id = 'j6a_01'`);
          const volta = await novo({ dir });
          assertEquals(volta.diario.vivos(CON_EC).find((x) => x.entidade === "j6a_01")?.fase, "EXECUTANDO");
          await ciclos(b, volta, { rotina: false });
          assertEquals(await diversos("j6a_01"), 1, "sem duplicidade");
          assertEquals([(await cobranca("j6a_01")).situacao, String((await cobranca("j6a_01")).numpre)], ["LANCADO", np]);
          assert(volta.linhas.some((l) => /"ja_existia":true/.test(l)));
          await volta.fechar();
        },
      );

      await t.step("F6 (b) conexão derrubada NO MEIO da transação (antes do COMMIT): nada fica no e-Cidade; nova tentativa local lança uma vez", async () => {
        await b.q(SQL_AUTOS("j6b_", 1, 1, 9410));
        await b.q(`select public.dfp_srv_integracao_rotina()::text`);
        let derrubar = true;
        let relogio = Date.now();
        const q = await novo({
          agora: () => relogio,
          ganchos: {
            antesDoCommit: async (f, tx) => {
              if (derrubar && f === "fc_implantar_documento") {
                derrubar = false;
                await tx`select pg_terminate_backend(pg_backend_pid())`;
              }
            },
          },
        });
        await ciclos(b, q, { n: 2, rotina: false });
        assertEquals(await diversos("j6b_01"), 0, "transação desfeita pelo servidor");
        assertEquals(q.diario.vivos(CON_EC).find((x) => x.entidade === "j6b_01")?.codigo, "ECIDADE_INDISPONIVEL");
        relogio = Date.now() + 120_000;
        await ciclos(b, q, { rotina: false });
        assertEquals(await diversos("j6b_01"), 1);
        assertEquals((await cobranca("j6b_01")).situacao, "LANCADO");
        await q.fechar();
      });

      // ================================================================== F7
      let segredoNovo = "";
      await t.step("F7 rotação do segredo NO MEIO de um lote: o agente termina com o segredo anterior (válido 24 h) sem nenhuma falha", async () => {
        await b.q(SQL_AUTOS("j7_", 1, 3, 9500));
        await b.q(`select public.dfp_srv_integracao_rotina()::text`);
        let girou = false;
        const q = await novo({
          ganchos: {
            aposExecutar: async (_u, ev) => {
              if (girou || ev !== "auto.definitivo") return;
              girou = true;
              const r = await comoUsuario(b, UID.admin, `public.dfp_admin_rotacionar_segredo('${CON_EC}')`);
              segredoNovo = String(r.segredo);
            },
          },
        });
        const tt = await ciclos(b, q, { rotina: false });
        assert(girou && segredoNovo.length >= 32 && segredoNovo !== SEGREDOS_CONECTORES[CON_EC]);
        assertEquals(tt.falhas, [], "nenhuma falha com o segredo anterior durante a janela de 24 h");
        for (const id of ["j7_01", "j7_02", "j7_03"]) assertEquals((await cobranca(id)).situacao, "LANCADO", id);
        const exp = await b.q(
          `select round(extract(epoch from anterior_expira_em - now()) / 3600) from public.dfp_conectores_segredos where conector_id = '${CON_EC}'`,
        );
        assertEquals(exp, "24", "o anterior vale 24 h");
        await q.fechar();
      });

      await t.step(
        "F7 (cont.) o agente recarrega o segredo novo (SIGHUP) e segue; vencidas as 24 h, quem usa o antigo recebe 401 e nada é processado",
        async () => {
          await b.q(SQL_AUTOS("j7_", 4, 4, 9500));
          await a.agente.recarregar(a.agente.cfg, { ...a.agente.segredos, dfp_segredo_ecidade: segredoNovo });
          let tt = await ciclos(b, a);
          assertEquals(tt.falhas, []);
          assertEquals((await cobranca("j7_04")).situacao, "LANCADO");
          await b.q(`update public.dfp_conectores_segredos set anterior_expira_em = now() - interval '1 minute' where conector_id = '${CON_EC}'`);
          await b.q(SQL_AUTOS("j7_", 5, 5, 9500));
          await b.q(`select public.dfp_srv_integracao_rotina()::text`);
          const velho = await novo(); // segredo antigo (SEGREDOS_CONECTORES)
          const [r] = [await velho.agente.cicloEcidade()];
          assertEquals([r.falhaDfp, r.puxados], ["401 ASSINATURA_INVALIDA", 0]);
          assertEquals((await evento("j7_05", "auto.definitivo"))?.status, "PENDENTE", "nada foi entregue ao segredo vencido");
          await velho.fechar();
          tt = await ciclos(b, a);
          assertEquals((await cobranca("j7_05")).situacao, "LANCADO");
        },
      );

      // ================================================================== F8
      await t.step(
        "F8 replay byte a byte de pull, ack e retorno capturados na rede → 401 NONCE_REPETIDO, sem efeito; fora da janela → 401 FORA_DA_JANELA",
        async () => {
          await b.q(SQL_AUTOS("j8_", 1, 1, 9600));
          const ini = srv.pedidos.length;
          await ciclos(b, a);
          assertEquals((await cobranca("j8_01")).situacao, "LANCADO");
          const novos = srv.pedidos.slice(ini);
          const ultimo = (rota: string, f: (c: string) => boolean = () => true) => [...novos].reverse().find((p) => p.rota === rota && f(p.corpo))!;
          const alvo = [
            ultimo("/integracao-fila/pull"),
            ultimo("/integracao-fila/ack", (c) => c.includes("ENTREGUE")),
            ultimo("/integracao-retorno", (c) => c.includes('"j8_01"')),
          ];
          const entradaAntes = await b.q(`select count(*) from public.dfp_eventos_entrada`);
          for (const p of alvo) {
            assert(p, "pedido capturado");
            const r = await fetch(`${srv.url}${p.rota}`, { method: "POST", headers: p.cab, body: p.corpo });
            const j = await r.json();
            assertEquals([r.status, j.codigo], [401, "NONCE_REPETIDO"], `${p.rota}: ${JSON.stringify(j)}`);
          }
          assertEquals(await b.q(`select count(*) from public.dfp_eventos_entrada`), entradaAntes, "o replay não registrou nada");
          // assinatura de uma rota não serve em outra (o HMAC cobre método e rota)
          const ack = alvo[1];
          const cab = { ...ack.cab, "x-dfp-nonce": crypto.randomUUID().replace(/-/g, "") };
          const r2 = await fetch(`${srv.url}/integracao-retorno`, { method: "POST", headers: cab, body: ack.corpo });
          assertEquals(r2.status, 401);
          await r2.body?.cancel();
          // relógio 10 min atrasado: pull, ack e retorno recusados antes de tocar no banco (desvio informado)
          const atrasado = new ClienteDfp({
            url: srv.url,
            conector: CON_EC,
            segredo: () => segredoNovo,
            permitirHttp: true,
            agora: () => Date.now() - 600_000,
          });
          const recusas: string[] = [];
          for (
            const f of [
              () => atrasado.pull(5, { versao: "1.0.0" }),
              () => atrasado.ack([{ evento_uuid: crypto.randomUUID(), tentativa: 1, status: "ENTREGUE" }]),
              () => atrasado.retorno({ versao: 2, evento_uuid: crypto.randomUUID(), evento: "ecidade.diagnostico", dados: { ok: true } }),
            ]
          ) {
            try {
              await f();
              recusas.push("aceito");
            } catch (e) {
              recusas.push(e instanceof ErroDfp ? `${e.status} ${e.codigo}` : String(e));
            }
          }
          assertEquals(recusas, ["401 FORA_DA_JANELA", "401 FORA_DA_JANELA", "401 FORA_DA_JANELA"]);
          assertEquals(await b.q(`select count(*) from public.dfp_eventos_entrada`), entradaAntes);
        },
      );

      // ================================================================== F9
      await t.step(
        "F9 conector de Manaus: retorno para documento de Niterói (403), em_resposta_a de evento de Niterói (403), ack de evento de Niterói (NAO_ENCONTRADO), pull só de Manaus",
        async () => {
          const man = new ClienteDfp({ url: srv.url, conector: "con_ag_man", segredo: () => SEGREDOS_CONECTORES.con_ag_man, permitirHttp: true });
          const ev = await evento("j8_01", "auto.definitivo");
          const antes = JSON.stringify(await cobranca("j8_01"));
          const st: number[] = [];
          for (
            const env of [
              {
                versao: 2,
                evento_uuid: crypto.randomUUID(),
                evento: "ecidade.situacao_atualizada",
                entidade: { tipo: "documento", id: "j8_01" },
                versao_externa: 99,
                dados: { numpre: 1, situacao: "PAGO" },
              },
              {
                versao: 2,
                evento_uuid: crypto.randomUUID(),
                em_resposta_a: ev.evento_uuid,
                evento: "ecidade.debito_cancelado",
                entidade: null,
                dados: { numpre: 1, cancdebitos: 1, data: dataLocal(0), motivo: "RECURSO_PROCEDENTE", versao_constituicao: 1 },
              },
            ]
          ) {
            try {
              await man.retorno(env);
              st.push(200);
            } catch (e) {
              st.push((e as ErroDfp).status);
            }
          }
          assertEquals(st, [403, 403]);
          const ack = await man.ack([{ evento_uuid: ev.evento_uuid, tentativa: 1, status: "REJEITADO", codigo: "ESQUEMA_INVALIDO", motivo: "tentativa de outro município" }]);
          assertEquals(ack.itens[0]?.resultado, "NAO_ENCONTRADO");
          const p = await man.pull(50, { versao: "1.0.0" });
          assert(p.eventos.every((e) => e.tenant_id === "manaus-am"), "o pull de Manaus nunca traz evento de Niterói");
          assertEquals(JSON.stringify(await cobranca("j8_01")), antes, "nada mudou em Niterói");
          assertEquals((await evento("j8_01", "auto.definitivo"))?.status, "CONCLUIDO");
        },
      );

      await t.step("privacidade de tudo o que saiu do DFP neste arquivo (envelopes e logs)", () => {
        const r = conferirPrivacidade(cap.envelopes);
        assert(r.envelopes >= 50, String(r.envelopes));
        for (const l of agentes.flatMap((x) => x.linhas)) {
          assertMatch(l, /^\{/);
          assert(!l.includes("99000001000101") && !l.includes(segredoNovo || "§§") && !l.includes(SEGREDOS_CONECTORES[CON_EC]), l.slice(0, 160));
        }
        linha(`resiliência: ${r.envelopes} envelopes e ${agentes.flatMap((x) => x.linhas).length} linhas de log conferidos`);
      });
    } finally {
      for (const x of agentes) await x.fechar().catch(() => {});
      await srv.parar();
      await droparDfp(b);
      await ec.dropar();
      linha(`resiliência: ${((Date.now() - t0) / 1000).toFixed(1)} s`);
    }
  },
});
