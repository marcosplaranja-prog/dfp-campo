// PONTA A PONTA — concorrência REAL entre sessões distintas (risco aberto nº 7 da retaguarda: "dois agentes do mesmo conector;
// dois atos da mesma demanda — apoiada em travas do banco, sem teste com duas sessões"). Cada sessão abaixo é uma conexão
// própria ao PostgreSQL (backend próprio, pid conferido); o entrelaçamento é FORÇADO (a primeira transação segura a trava e a
// segunda é observada esperando em pg_stat_activity) e depois repetido sem barreira, em paralelo de verdade:
//   C1 dois pulls do mesmo conector ao mesmo tempo: nenhum evento entregue duas vezes; o ack de um não afeta o outro; dois
//      agentes reais em paralelo lançam cada auto uma única vez no e-Cidade;
//   C2 dois atos da mesma demanda assinados ao mesmo tempo: um só processo no SEI (o segundo espera o processo do primeiro),
//      ordem por documento preservada; e o lançamento disputado (rotina × chefia × chefia) sai uma vez só;
//   C3 o mesmo retorno enviado duas (e quatro) vezes em paralelo: um APLICADO, os outros IGNORADO_DUPLICADO, efeito único.
import { assert, assertEquals, assertMatch } from "@std/assert";
import { ClienteDfp } from "../../agente/src/dfp_cliente.ts";
import {
  type AgenteTeste,
  captura,
  ciclos,
  cienciaAR,
  clonarDfp,
  clonarEcidade,
  CON_EC,
  conferirPrivacidade,
  droparDfp,
  esperar,
  type Interceptador,
  type J,
  liberarEcidade,
  LIGADO,
  linha,
  novoAgente,
  novoSimulador,
  pdfFicticio,
  prepararSei,
  SEGREDOS_CONECTORES,
  servirDfp,
  sessaoDfp,
  sha256,
  sqlAssinar,
  UID,
} from "./_ambiente.ts";

type Sessao = ReturnType<typeof sessaoDfp>;
const pidDe = async (s: Sessao) => Number((await s`select pg_backend_pid() as p`)[0].p);

/** barreira simples: abre() libera quem espera em aguardar */
function barreira() {
  let abre!: () => void;
  const aguardar = new Promise<void>((r) => (abre = r));
  return { abre, aguardar };
}

Deno.test({
  name: "ponta a ponta — concorrência entre sessões reais: pulls simultâneos, atos da mesma demanda, lançamento disputado, retorno duplicado",
  ignore: !LIGADO,
  sanitizeOps: false,
  sanitizeResources: false,
  async fn(t) {
    const t0 = Date.now();
    const b = await clonarDfp("dfp_int_j_conc");
    const ec = await clonarEcidade("dfp_ec_j_conc");
    const ic: Interceptador = {};
    const cap = captura({ antes: (r, q, c) => ic.antes?.(r, q, c) ?? null });
    const srv = servirDfp(b, cap.interceptador);
    const { sim, parar: pararSim } = novoSimulador();
    const s1 = sessaoDfp(b.db), s2 = sessaoDfp(b.db), obs = sessaoDfp(b.db);
    const agentes: AgenteTeste[] = [];
    const novo = async (o: Partial<Parameters<typeof novoAgente>[0]> = {}) => {
      const x = await novoAgente({ dfpUrl: srv.url, ecidadeDb: ec.db, sei: true, ...o });
      agentes.push(x);
      return x;
    };
    const cobranca = (id: string) =>
      b.json<J>(`select coalesce((select to_jsonb(c) from public.dfp_auto_cobranca c where c.documento_id = '${id}'), '{}'::jsonb)`);
    const diversos = async (like: string) => Number(await ec.q(`select count(*) from diversos.diversos where dv05_obs like '%[DFP:${like}]%'`));
    /** espera uma sessão ficar bloqueada numa trava (prova de que as duas transações se sobrepuseram de verdade) */
    const esperando = (pid: number, evento?: string) =>
      esperar(async () => {
        const r = await obs`select wait_event_type, wait_event from pg_stat_activity where pid = ${pid}`;
        return r[0]?.wait_event_type === "Lock" && (!evento || r[0]?.wait_event === evento);
      }, 15_000);
    const pull = (tx: Sessao, n: number) =>
      tx.unsafe(`select coalesce(jsonb_agg(x), '[]'::jsonb) as r from public.dfp_srv_fila_pull('${CON_EC}', ${n}) x`) as unknown as Promise<{ r: J[] }[]>;
    let a!: AgenteTeste;

    try {
      await t.step("preparação: três sessões distintas (pids diferentes); e-Cidade homologado; SEI PULL com processo por fiscalização (demanda)", async () => {
        const pids = [await pidDe(s1), await pidDe(s2), await pidDe(obs)];
        assertEquals(new Set(pids).size, 3, `sessões distintas: ${pids}`);
        a = await novo();
        await liberarEcidade(b, a);
        await prepararSei(b, a, "por_fiscalizacao");
      });

      // ================================================================== C1
      const N = 30;
      await t.step(
        `C1 (a) dois pulls do MESMO conector em sessões distintas: o segundo espera a trava do conector; ${N} eventos, nenhum entregue duas vezes`,
        async () => {
          await b.q(
            `select count(teste_j.auto('jc_p' || lpad(g::text, 2, '0'), 9700 + g, 'Comercio de Teste DFP Ltda', '99000001000101', 'PJ', 50 + g, 400)) from generate_series(1, ${N}) g`,
          );
          await b.q(
            `update public.dfp_documentos set assinatura_status = 'VALIDA', assinatura_meio = 'GOVBR', assinatura_assinante = 'FISCAL A', assinatura_data = emitido_em + interval '2 hours',
                   status_doc = 'ASSINADO', entrega_situacao = 'PRONTO_PARA_ENTREGA', pdf_assinado_path = pdf_path, hash_pdf_assinado_sha256 = repeat('e', 64) where id like 'jc_p%'`,
          );
          await b.q(`select count(teste.dar_ciencia(id, current_date - 60)) from public.dfp_documentos where id like 'jc_p%'`);
          // (autos emitidos há 400 dias, antes do "enviar_desde" do SEI: este passo olha só a fila do e-Cidade)
          await b.q(`select public.dfp_srv_integracao_rotina()::text`);
          assertEquals(
            await b.q(
              `select count(*) from public.dfp_eventos_saida where entidade_id like 'jc_p%' and evento_tipo = 'auto.definitivo' and status = 'PENDENTE'`,
            ),
            String(N),
          );
          const pid2 = await pidDe(s2);
          const segura = barreira(), primeiro = barreira();
          let r1: J[] = [], r2: J[] = [];
          const p1 = s1.begin(async (tx) => {
            await tx`set local role service_role`;
            r1 = (await pull(tx as unknown as Sessao, 20))[0].r;
            primeiro.abre();
            await segura.aguardar; // a transação do 1º pull continua aberta (trava do conector)
          });
          await primeiro.aguardar;
          const p2 = s2.begin(async (tx) => {
            await tx`set local role service_role`;
            r2 = (await pull(tx as unknown as Sessao, 20))[0].r;
          });
          const esperou = await esperando(pid2);
          segura.abre();
          await p1;
          await p2;
          assert(esperou, "o 2º pull esperou a trava do conector (sessões sobrepostas)");
          const u1 = r1.map((e) => e.evento_uuid as string), u2 = r2.map((e) => e.evento_uuid as string);
          assertEquals([u1.length, u2.length], [20, N - 20]);
          assertEquals(u1.filter((u) => u2.includes(u)), [], "nenhum evento nos dois pulls");
          assertEquals(new Set([...u1, ...u2]).size, N);
          assertEquals(
            await b.q(
              `select count(*) from public.dfp_eventos_saida where entidade_id like 'jc_p%' and evento_tipo = 'auto.definitivo' and status = 'RESERVADO' and entregas = 1`,
            ),
            String(N),
          );
          // o ack de um não afeta o outro
          await s1.begin(async (tx) => {
            await tx`set local role service_role`;
            await tx.unsafe(`select public.dfp_srv_fila_ack('${CON_EC}', $1::jsonb)`, [u1.map((u) => ({ evento_uuid: u, status: "ENTREGUE" }))] as never[]);
          });
          const st = await b.json<Record<string, string>>(
            `select jsonb_object_agg(evento_uuid, status) from public.dfp_eventos_saida where entidade_id like 'jc_p%' and evento_tipo = 'auto.definitivo'`,
          );
          assert(u1.every((u) => st[u] === "ENTREGUE") && u2.every((u) => st[u] === "RESERVADO"), JSON.stringify(st));
          // as duas sessões confirmam ao mesmo tempo (o 2º agente os seus; o 1º repete parte dos dele): nada se mistura
          await Promise.all([
            s2.begin(async (tx) => {
              await tx`set local role service_role`;
              await tx.unsafe(`select public.dfp_srv_fila_ack('${CON_EC}', $1::jsonb)`, [u2.map((u) => ({ evento_uuid: u, status: "ENTREGUE" }))] as never[]);
            }),
            s1.begin(async (tx) => {
              await tx`set local role service_role`;
              await tx.unsafe(
                `select public.dfp_srv_fila_ack('${CON_EC}', $1::jsonb)`,
                [u1.slice(0, 5).map((u) => ({ evento_uuid: u, status: "ENTREGUE" }))] as never[],
              );
            }),
          ]);
          assertEquals(
            await b.q(
              `select count(*) from public.dfp_eventos_saida where entidade_id like 'jc_p%' and evento_tipo = 'auto.definitivo' and status = 'ENTREGUE'`,
            ),
            String(N),
          );
          linha(`C1a: pull 1 = ${u1.length}, pull 2 = ${u2.length} (esperou a trava), interseção vazia`);
        },
      );

      await t.step(
        "C1 (b) dois agentes REAIS do mesmo conector (diários e conexões próprios) em paralelo: cada auto lançado uma única vez no e-Cidade",
        async () => {
          // os eventos do C1(a) ficaram ENTREGUE sem execução: 27 h depois a rotina os devolve à fila (E11; o e-Cidade é idempotente)
          await b.q(`update public.dfp_eventos_saida set entregue_em = now() - interval '27 hours' where entidade_id like 'jc_p%' and status = 'ENTREGUE'`);
          await b.q(`select public.dfp_srv_integracao_rotina()::text`);
          const x1 = await novo({ sei: false, limitePull: 7 }), x2 = await novo({ sei: false, limitePull: 7 });
          for (let i = 0; i < 8; i++) {
            const [r1, r2] = await Promise.all([x1.agente.cicloEcidade(), x2.agente.cicloEcidade()]);
            assertEquals([r1.falhaDfp, r2.falhaDfp], [null, null]);
            if (!r1.puxados && !r2.puxados && !x1.diario.retornosPendentes(CON_EC).length && !x2.diario.retornosPendentes(CON_EC).length) break;
          }
          assertEquals(await b.q(`select count(*) from public.dfp_auto_cobranca where documento_id like 'jc_p%' and situacao = 'LANCADO'`), String(N));
          assertEquals(await diversos("jc_p%"), N, "um diverso por auto");
          assertEquals(
            await ec.q(
              `select count(*) from (select documento_id from dfp_integracao.vinculo where documento_id like 'jc_p%' group by 1 having count(*) > 1) x`,
            ),
            "0",
          );
          assertEquals(
            await b.q(
              `select count(*) from public.dfp_eventos_saida where entidade_id like 'jc_p%' and evento_tipo = 'auto.definitivo' and status = 'CONCLUIDO'`,
            ),
            String(N),
          );
          const ex1 = x1.agente.contadores.processados, ex2 = x2.agente.contadores.processados;
          assert(ex1 > 0 && ex2 > 0, `os dois agentes trabalharam (${ex1} + ${ex2})`);
          linha(`C1b: agente 1 executou ${ex1}, agente 2 executou ${ex2}; ${N} débitos, nenhum duplicado`);
          await x1.fechar();
          await x2.fechar();
        },
      );

      // ================================================================== C2
      await t.step(
        "C2 (a) dois atos da MESMA demanda assinados ao mesmo tempo em sessões distintas: o 2º espera a trava da demanda e aguarda o processo do 1º (um só gerarProcedimento)",
        async () => {
          // lançamento automático desligado durante o C2(a-c): a disputa pelo lançamento destes autos é o C2(d)
          await b.q(`update public.dfp_conectores set config = config || '{"lancamento_automatico": false}' where id = '${CON_EC}'`);
          await b.q(`select teste_j.demanda('dem_jc1', 'Comercio de Teste DFP Ltda')`);
          for (const [id, seq] of [["jc_a1", 9801], ["jc_a2", 9802]] as const) {
            await b.q(`select teste_j.auto('${id}', ${seq}, 'Comercio de Teste DFP Ltda', '99000001000101', 'PJ', 700, 70, 'dem_jc1')`);
          }
          const assinatura = async (id: string, seq: number) => {
            const pdf = pdfFicticio(2100 + seq % 40, seq);
            const path = `niteroi-rj/fj/${id}-assinado.pdf`;
            b.arquivos.set(path, pdf);
            return sqlAssinar(id, path, await sha256(pdf), 70);
          };
          const sqlA1 = await assinatura("jc_a1", 9801), sqlA2 = await assinatura("jc_a2", 9802);
          const pid2 = await pidDe(s2);
          const segura = barreira(), primeiro = barreira();
          const p1 = s1.begin(async (tx) => {
            await tx.unsafe(sqlA1);
            primeiro.abre();
            await segura.aguardar;
          });
          await primeiro.aguardar;
          const p2 = s2.begin(async (tx) => {
            await tx.unsafe(sqlA2);
          });
          const esperou = await esperando(pid2, "advisory");
          segura.abre();
          await p1;
          await p2;
          assert(esperou, "a 2ª assinatura esperou a trava consultiva da demanda");
          const sd = await b.json<J[]>(
            `select jsonb_agg(jsonb_build_object('doc', s.documento_id, 'abre', s.abre_processo, 'evento', s.evento_saida_id is not null, 'motivo', s.motivo_espera) order by s.documento_id)
                                        from public.dfp_sei_documentos s where s.documento_id in ('jc_a1', 'jc_a2') and s.papel = 'ATO'`,
          );
          assertEquals([sd[0].abre, sd[0].evento, sd[1].evento], [true, true, false], JSON.stringify(sd));
          assertMatch(String(sd[1].motivo), /aguardando o processo da fiscalização \(AI-2026-9801\)/);
        },
      );

      await t.step(
        "C2 (b) agente: um processo só, os dois atos dentro dele; ciência de cada ato registrada DEPOIS do respectivo documento (ordem por documento)",
        async () => {
          await cienciaAR(b, "jc_a1", 60);
          await cienciaAR(b, "jc_a2", 60);
          const ger0 = sim.estado.chamadas.filter((c) => c.operacao === "gerarProcedimento" && c.resultado === "OK").length;
          const tt = await ciclos(b, a, { so: "SEI" });
          assertEquals(tt.falhas, []);
          const procs = Object.values(sim.estado.processos).filter((p) => p.observacoes.some((o) => /doc=jc_a[12]\]/.test(o.Descricao)));
          assertEquals(
            procs.length,
            1,
            `um processo para a fiscalização — ${await b.q(
              `select string_agg(entidade_id || ':' || evento_tipo || ':' || status || ':' || coalesce(ultimo_erro, ''), ' | ' order by id) from public.dfp_eventos_saida where entidade_id in ('jc_a1', 'jc_a2')`,
            )}`,
          );
          assertEquals(sim.estado.chamadas.filter((c) => c.operacao === "gerarProcedimento" && c.resultado === "OK").length, ger0 + 1);
          const p = procs[0];
          const and = p.andamentos.map((x) => `${x.IdTarefa}:${x.Descricao}`);
          for (const n of ["AI-2026-9801", "AI-2026-9802"]) {
            const iDoc = and.findIndex((x) => x.startsWith("13:") && x.includes(n));
            const iCien = and.findIndex((x) => x.startsWith("65:") && x.includes("ciência do autuado") && x.includes(n));
            assert(iDoc >= 0 && iCien > iDoc, `${n}: documento (${iDoc}) antes da ciência (${iCien})\n${and.join("\n")}`);
          }
          assertEquals(p.documentos.length, 4, "2 atos + 2 comprovantes no mesmo processo");
          // ordem por documento no DFP: cada evento do SEI de um documento concluiu depois do anterior (sequência)
          const fora = await b.q(`select count(*) from (select entidade_id, sequencia_entidade, concluido_em,
                                  lag(concluido_em) over (partition by entidade_id order by sequencia_entidade) as ant
                                  from public.dfp_eventos_saida where entidade_id in ('jc_a1', 'jc_a2') and conector_id = 'con_ag_sei') x
                                 where ant is not null and concluido_em < ant`);
          assertEquals(fora, "0");
          linha(`C2b: ${p.ProcedimentoFormatado} com ${p.documentos.length} documentos; ${and.length} andamentos em ordem`);
        },
      );

      await t.step("C2 (c) atos de 5 demandas assinados em paralelo de verdade (sem barreira): sempre um processo por demanda", async () => {
        const sqls: [string, string][] = [];
        for (let d = 1; d <= 5; d++) {
          await b.q(`select teste_j.demanda('dem_jc${d + 1}', 'Outra Empresa Ficticia SA')`);
          const par: string[] = [];
          for (const k of [1, 2]) {
            const id = `jc_d${d}${k}`, seq = 9810 + d * 2 + k;
            await b.q(`select teste_j.auto('${id}', ${seq}, 'Outra Empresa Ficticia SA', '99000002000148', 'PJ', 300, 70, 'dem_jc${d + 1}')`);
            const pdf = pdfFicticio(1900 + seq % 30, seq);
            const path = `niteroi-rj/fj/${id}-assinado.pdf`;
            b.arquivos.set(path, pdf);
            par.push(sqlAssinar(id, path, await sha256(pdf), 70));
          }
          sqls.push(par as [string, string]);
        }
        await Promise.all(sqls.map(async ([x, y]) => {
          await Promise.all([s1.begin((tx) => tx.unsafe(x)), s2.begin((tx) => tx.unsafe(y))]);
        }));
        await ciclos(b, a, { so: "SEI" });
        for (let d = 1; d <= 5; d++) {
          const procs = Object.values(sim.estado.processos).filter((p) => p.observacoes.some((o) => new RegExp(`doc=jc_d${d}[12]\\]`).test(o.Descricao)));
          assertEquals(procs.length, 1, `demanda ${d}: ${procs.length} processos`);
          assertEquals(procs[0].documentos.length, 2);
        }
        linha("C2c: 5 demandas × 2 atos assinados em paralelo → 5 processos, 10 documentos");
      });

      await t.step(
        "C2 (d) lançamento disputado: chefia aperta 'Lançar' enquanto a rotina roda (a rotina espera a trava do auto) e duas chefias ao mesmo tempo → um auto.definitivo por auto, um débito no e-Cidade",
        async () => {
          assertEquals(
            await b.q(`select count(*) from public.dfp_eventos_saida where entidade_id in ('jc_a1', 'jc_a2') and evento_tipo = 'auto.definitivo'`),
            "0",
          );
          await b.q(`update public.dfp_conectores set config = config || '{"lancamento_automatico": true}' where id = '${CON_EC}'`);
          const pid2 = await pidDe(s2);
          const segura = barreira(), primeiro = barreira();
          let r1: J = {};
          const p1 = s1.begin(async (tx) => {
            await tx`select set_config('request.jwt.claim.sub', ${UID.coord}, true)`;
            await tx`set local role authenticated`;
            r1 = (await tx`select public.dfp_contencioso_lancar('jc_a1') as r`)[0].r;
            primeiro.abre();
            await segura.aguardar;
          });
          await primeiro.aguardar;
          let rot: J = {};
          const p2 = s2.begin(async (tx) => {
            rot = (await tx`select public.dfp_srv_integracao_rotina() as r`)[0].r;
          });
          const esperou = await esperando(pid2);
          segura.abre();
          await p1;
          await p2;
          linha(
            `C2d: chefia → ${r1.status}; rotina ${esperou ? "esperou a trava do auto" : "não precisou esperar"} e enviou ${
              rot.cobranca_rotina?.enviados ?? "?"
            } (o outro ato da demanda)`,
          );
          assertEquals(r1.status, "ENVIADO", JSON.stringify(r1));
          // duas chefias, o mesmo auto, ao mesmo tempo (auto da demanda 2, cientificado agora por AR com data de 60 dias atrás)
          await cienciaAR(b, "jc_d11", 60);
          const lancar = (s: Sessao) =>
            s.begin(async (tx) => {
              await tx`select set_config('request.jwt.claim.sub', ${UID.coord}, true)`;
              await tx`set local role authenticated`;
              return (await tx`select public.dfp_contencioso_lancar('jc_d11') as r`)[0].r as J;
            }).then((r) => `ok:${r.status}`, (e) => `erro:${String((e as Error).message).slice(0, 80)}`);
          const duas = await Promise.all([lancar(s1), lancar(s2)]);
          linha(`C2d: duas chefias em jc_d11 → ${duas.join(" | ")}`);
          for (const id of ["jc_a1", "jc_a2", "jc_d11"]) {
            assertEquals(await b.q(`select count(*) from public.dfp_eventos_saida where entidade_id = '${id}' and evento_tipo = 'auto.definitivo'`), "1", id);
          }
          assert(duas.filter((x) => x === "ok:ENVIADO").length <= 1, JSON.stringify(duas));
          await ciclos(b, a);
          for (const id of ["jc_a1", "jc_a2", "jc_d11"]) {
            assertEquals((await cobranca(id)).situacao, "LANCADO", id);
            assertEquals(await diversos(id), 1, `${id}: um débito`);
          }
          const p = Object.values(sim.estado.processos).find((x) => x.observacoes.some((o) => o.Descricao.includes("doc=jc_a1]")))!;
          const lanc = p.andamentos.filter((x) => x.Descricao.includes("lançado no tributário"));
          assertEquals(lanc.length, 2, "um andamento de lançamento por auto no processo da fiscalização");
        },
      );

      // ================================================================== C3
      await t.step("C3 (a) o mesmo retorno em duas sessões: a 2ª espera a 1ª (índice único da caixa de entrada) e recebe IGNORADO_DUPLICADO", async () => {
        const base = JSON.parse(await Deno.readTextFile(new URL("../../contratos/integracao/v2/exemplos/retorno.ecidade.diagnostico.json", import.meta.url)));
        const env = { ...base, evento_uuid: crypto.randomUUID(), ocorrido_em: new Date().toISOString() };
        const pid2 = await pidDe(s2);
        const segura = barreira(), primeiro = barreira();
        let r1: J = {}, r2: J = {};
        const chamada = (tx: Sessao) =>
          tx.unsafe(`select public.dfp_srv_integracao_retorno('${CON_EC}', $1::jsonb) as r`, [env] as never[]) as unknown as Promise<{ r: J }[]>;
        const p1 = s1.begin(async (tx) => {
          await tx`set local role service_role`;
          r1 = (await chamada(tx as unknown as Sessao))[0].r;
          primeiro.abre();
          await segura.aguardar;
        });
        await primeiro.aguardar;
        const p2 = s2.begin(async (tx) => {
          await tx`set local role service_role`;
          r2 = (await chamada(tx as unknown as Sessao))[0].r;
        });
        const esperou = await esperando(pid2);
        segura.abre();
        await p1;
        await p2;
        assert(esperou, "a 2ª sessão esperou o commit da 1ª");
        assertEquals([r1.resultado, r2.resultado], ["APLICADO", "IGNORADO_DUPLICADO"], JSON.stringify([r1, r2]));
        assertEquals(await b.q(`select count(*) from public.dfp_eventos_entrada where evento_uuid = '${env.evento_uuid}'`), "1");
        assertEquals(await b.q(`select count(*) from public.dfp_integracao_diagnosticos where entrada_id = ${r1.entrada_id}`), "1");
      });

      await t.step("C3 (b) retorno REAL do agente duplicado na rede em paralelo (outra conexão, nonce novo): efeito único na cobrança", async () => {
        await b.q(`select teste_j.auto('jc_r1', 9901, 'Comercio de Teste DFP Ltda', '99000001000101', 'PJ', 444.44, 400)`);
        await b.q(
          `update public.dfp_documentos set assinatura_status = 'VALIDA', assinatura_meio = 'GOVBR', assinatura_assinante = 'FISCAL A', assinatura_data = emitido_em + interval '2 hours',
                   status_doc = 'ASSINADO', entrega_situacao = 'PRONTO_PARA_ENTREGA', pdf_assinado_path = pdf_path, hash_pdf_assinado_sha256 = repeat('e', 64) where id = 'jc_r1'`,
        );
        await b.q(`select teste.dar_ciencia('jc_r1', current_date - 60)`);
        const dup = new ClienteDfp({ url: srv.url, conector: CON_EC, segredo: () => SEGREDOS_CONECTORES[CON_EC], permitirHttp: true });
        const dupl: { p: Promise<J> | null } = { p: null };
        ic.antes = (rota, _q, corpo) => {
          if (rota === "/integracao-retorno" && !dupl.p && corpo.includes('"jc_r1"') && corpo.includes("ecidade.debito_lancado")) {
            dupl.p = dup.retorno(JSON.parse(corpo)) as unknown as Promise<J>;
          }
          return null;
        };
        const x = await novo({ sei: false });
        await ciclos(b, x, { so: "ECIDADE" });
        ic.antes = undefined;
        assert(dupl.p, "retorno duplicado disparado em paralelo");
        const rDup = await dupl.p!;
        const ent = await b.json<J[]>(
          `select jsonb_agg(jsonb_build_object('uuid', evento_uuid, 'resultado', resultado)) from public.dfp_eventos_entrada where entidade_id = 'jc_r1' and evento_tipo = 'ecidade.debito_lancado'`,
        );
        assertEquals(ent.length, 1, "uma linha na caixa de entrada");
        assert(["APLICADO", "IGNORADO_DUPLICADO"].includes(String(rDup.resultado)), JSON.stringify(rDup));
        const c = await cobranca("jc_r1");
        assertEquals([c.situacao, Number(c.valor_lancado)], ["LANCADO", 444.44]);
        assertEquals(
          await b.q(`select count(*) from public.dfp_auditoria where acao = 'COBRANCA_TRANSICAO' and entidade_id = 'jc_r1' and detalhes->>'para' = 'LANCADO'`),
          "1",
          "uma transição",
        );
        assertEquals(await diversos("jc_r1"), 1);
        linha(`C3b: cópia paralela → ${rDup.resultado}; original → ${rDup.resultado === "APLICADO" ? "IGNORADO_DUPLICADO" : "APLICADO"}`);
        await x.fechar();
      });

      await t.step("C3 (c) 8 retornos × 4 cópias simultâneas por HTTP (4 conexões, nonces distintos): sempre 1 APLICADO + 3 IGNORADO_DUPLICADO", async () => {
        const base = JSON.parse(await Deno.readTextFile(new URL("../../contratos/integracao/v2/exemplos/retorno.ecidade.diagnostico.json", import.meta.url)));
        const clientes = [0, 1, 2, 3].map(() =>
          new ClienteDfp({ url: srv.url, conector: CON_EC, segredo: () => SEGREDOS_CONECTORES[CON_EC], permitirHttp: true })
        );
        const tally: Record<string, number> = {};
        for (let k = 0; k < 8; k++) {
          const env = { ...base, evento_uuid: crypto.randomUUID(), ocorrido_em: new Date().toISOString() };
          const rs = await Promise.all(clientes.map((c) => c.retorno(env)));
          const res = rs.map((r) => r.resultado).sort();
          assertEquals(res, ["APLICADO", "IGNORADO_DUPLICADO", "IGNORADO_DUPLICADO", "IGNORADO_DUPLICADO"], `rodada ${k}: ${res}`);
          for (const r of res) tally[r] = (tally[r] ?? 0) + 1;
          assertEquals(await b.q(`select count(*) from public.dfp_eventos_entrada where evento_uuid = '${env.evento_uuid}'`), "1");
        }
        linha(`C3c: ${JSON.stringify(tally)}`);
      });

      // ================================================================== DEFEITO-J-3
      await t.step({
        name:
          "DEFEITO-J-3 (P2, corrigido) ack amarrado à entrega pela tentativa: o ack atrasado de uma reserva vencida (2º agente do mesmo conector) não vale para a entrega atual — ENTREGUE ou ADIAR atrasados não repetem a escrita no SEI (um processo só); REJEITADO atrasado não recusa o lançamento em execução",
        async fn() {
          // (i) e-Cidade: A reserva, a reserva vence (10 min), B reserva e confirma; o ack REJEITADO atrasado de A deveria ser ignorado
          await b.q(`select teste_j.auto('jc_x1', 9951, 'Comercio de Teste DFP Ltda', '99000001000101', 'PJ', 77, 400)`);
          await b.q(
            `update public.dfp_documentos set assinatura_status = 'VALIDA', assinatura_meio = 'GOVBR', assinatura_assinante = 'FISCAL A', assinatura_data = emitido_em + interval '2 hours',
                     status_doc = 'ASSINADO', entrega_situacao = 'PRONTO_PARA_ENTREGA', pdf_assinado_path = pdf_path, hash_pdf_assinado_sha256 = repeat('e', 64) where id = 'jc_x1'`,
          );
          await b.q(`select teste.dar_ciencia('jc_x1', current_date - 60)`);
          await b.q(`select public.dfp_srv_integracao_rotina()::text`);
          const sv = async (s: Sessao, q: string, p: unknown[] = []) =>
            await s.begin(async (tx) => {
              await tx`set local role service_role`;
              return (await tx.unsafe(q, p as never[]))[0];
            });
          const evA = ((await sv(s1, `select coalesce(jsonb_agg(x), '[]') as r from public.dfp_srv_fila_pull('${CON_EC}', 50) x`)).r as J[]).find((e) =>
            e.entidade?.id === "jc_x1"
          )!;
          await b.q(`update public.dfp_eventos_saida set reservado_em = now() - interval '11 minutes' where evento_uuid = '${evA.evento_uuid}'`);
          const evB = ((await sv(s2, `select coalesce(jsonb_agg(x), '[]') as r from public.dfp_srv_fila_pull('${CON_EC}', 50) x`)).r as J[]).find((e) =>
            e.entidade?.id === "jc_x1"
          )!;
          assertEquals([evA.tentativa, evB.tentativa], [1, 2], "a mesma entrega foi feita duas vezes (reserva vencida)");
          await sv(s2, `select public.dfp_srv_fila_ack('${CON_EC}', $1::jsonb) as r`, [[{ evento_uuid: evB.evento_uuid, status: "ENTREGUE" }]]);
          const atrasado = (await sv(s1, `select public.dfp_srv_fila_ack('${CON_EC}', $1::jsonb) as r`, [[{
            evento_uuid: evA.evento_uuid,
            status: "REJEITADO",
            codigo: "ESQUEMA_INVALIDO",
            motivo: "ack atrasado do agente A",
          }]])).r;
          const resA = (atrasado.itens as J[])[0].resultado;
          // (ii) SEI: o ADIAR atrasado de A chega enquanto B executa a escrita → o evento volta à fila → C executa de novo
          await b.q(`select teste_j.auto('jc_x2', 9952, 'Comercio de Teste DFP Ltda', '99000001000101', 'PJ', 77, 70)`);
          const pdf = pdfFicticio(1999, 9952);
          b.arquivos.set("niteroi-rj/fj/jc_x2-assinado.pdf", pdf);
          await b.q(sqlAssinar("jc_x2", "niteroi-rj/fj/jc_x2-assinado.pdf", await sha256(pdf), 70));
          const seiA = ((await sv(s1, `select coalesce(jsonb_agg(x), '[]') as r from public.dfp_srv_fila_pull('con_ag_sei', 50) x`)).r as J[]).find((e) =>
            e.entidade?.id === "jc_x2"
          )!;
          assert(seiA, "A reservou o ato de jc_x2");
          await b.q(`update public.dfp_eventos_saida set reservado_em = now() - interval '11 minutes' where evento_uuid = '${seiA.evento_uuid}'`);
          const clienteA = new ClienteDfp({ url: srv.url, conector: "con_ag_sei", segredo: () => SEGREDOS_CONECTORES.con_ag_sei, permitirHttp: true });
          // B já baixou o PDF e a chamada gerarProcedimento está a caminho do SEI (SEI lento: até 60 s); nesse intervalo chega o
          // ADIAR atrasado de A, passam os 30 s do adiamento e C (ou o próprio A) recebe o evento de novo e o executa
          let feito = false;
          const agB = await novo({
            fetchSei: async (input: string | URL | Request, init?: RequestInit) => {
              const corpo = typeof init?.body === "string" ? init.body : "";
              if (!feito && corpo.includes("gerarProcedimento") && corpo.includes("doc=jc_x2]")) {
                feito = true;
                const ra = await clienteA.ack([{
                  evento_uuid: seiA.evento_uuid,
                  tentativa: seiA.tentativa, // a entrega de A (1); B recebeu a 2
                  status: "ADIAR",
                  codigo: "SEI_ACESSO_NEGADO",
                  motivo: "lote interrompido (agente A)",
                  adiar_segundos: 30,
                }]);
                await b.q(`update public.dfp_eventos_saida set proxima_tentativa_em = now() where evento_uuid = '${seiA.evento_uuid}'`);
                const agC = await novo();
                const rc = await agC.agente.cicloSei();
                linha(`DEFEITO-J-3: ADIAR atrasado de A durante a chamada de B → ${ra.itens[0]?.resultado}; agente C executou ${rc.executados}`);
                await agC.fechar();
              }
              return await fetch(input, init);
            },
          });
          await agB.agente.cicloSei();
          await agB.fechar();
          // (iii) sem ADIAR: o ack ENTREGUE ATRASADO de A (reserva vencida) chega enquanto B executa → JA_REGISTRADO → A também executa
          await b.q(`select teste_j.auto('jc_x3', 9953, 'Comercio de Teste DFP Ltda', '99000001000101', 'PJ', 77, 70)`);
          const pdf3 = pdfFicticio(1998, 9953);
          b.arquivos.set("niteroi-rj/fj/jc_x3-assinado.pdf", pdf3);
          await b.q(sqlAssinar("jc_x3", "niteroi-rj/fj/jc_x3-assinado.pdf", await sha256(pdf3), 70));
          const bEmVoo = barreira(), aTerminou = barreira();
          let segurarAck = true;
          const agB3 = await novo({
            fetchSei: async (input: string | URL | Request, init?: RequestInit) => {
              const corpo = typeof init?.body === "string" ? init.body : "";
              if (corpo.includes("gerarProcedimento") && corpo.includes("doc=jc_x3]")) {
                bEmVoo.abre();
                await aTerminou.aguardar; // a chamada de B está "no ar" (SEI lento)
              }
              return await fetch(input, init);
            },
          });
          let pB: Promise<unknown> | null = null;
          let resAck3 = "";
          ic.antes = async (rota, _q, corpo) => {
            if (segurarAck && rota === "/integracao-fila/ack" && corpo.includes('"ENTREGUE"')) {
              const uu = await b.q(`select evento_uuid from public.dfp_eventos_saida where entidade_id = 'jc_x3' and evento_tipo = 'sei.documento_registrar'`);
              if (!corpo.includes(uu)) return null;
              segurarAck = false;
              // o ack de A demorou mais de 10 min: a reserva venceu e B recebeu o mesmo evento, confirmou e está gravando no SEI
              await b.q(`update public.dfp_eventos_saida set reservado_em = now() - interval '11 minutes' where evento_uuid = '${uu}'`);
              pB = agB3.agente.cicloSei();
              await bEmVoo.aguardar;
            }
            return null;
          };
          const agA3 = await novo();
          const rA3 = await agA3.agente.cicloSei();
          ic.antes = undefined;
          resAck3 = JSON.stringify(agA3.linhas.filter((l) => l.includes("não confirmou")).length ? "ACK recusado" : `A executou ${rA3.executados}`);
          aTerminou.abre();
          await pB;
          await agA3.fechar();
          await agB3.fechar();
          const procs = Object.values(sim.estado.processos).filter((p) => p.observacoes.some((o) => o.Descricao.includes("doc=jc_x2]")));
          const procs3 = Object.values(sim.estado.processos).filter((p) => p.observacoes.some((o) => o.Descricao.includes("doc=jc_x3]")));
          linha(
            `DEFEITO-J-3: (i) ack atrasado REJEITADO → ${resA}; (ii) processos no SEI para jc_x2 (ADIAR atrasado): ${procs.length}; (iii) processos para jc_x3 (ENTREGUE atrasado, ${resAck3}): ${procs3.length}`,
          );
          assertEquals(procs.length, 1, "escrita do SEI repetida por causa do ADIAR atrasado");
          assertEquals(procs3.length, 1, "escrita do SEI repetida por causa do ENTREGUE atrasado (JA_REGISTRADO)");
          assertEquals(resA, "IGNORADO", "ack de uma entrega vencida não pode recusar a entrega atual");
        },
      });

      await t.step("privacidade das saídas sob concorrência", () => {
        const r = conferirPrivacidade(cap.envelopes);
        assert(r.envelopes >= 40, String(r.envelopes));
      });
    } finally {
      for (const x of agentes) await x.fechar().catch(() => {});
      for (const s of [s1, s2, obs]) await s.end({ timeout: 5 }).catch(() => {});
      await pararSim();
      await srv.parar();
      await droparDfp(b);
      await ec.dropar();
      linha(`concorrência: ${((Date.now() - t0) / 1000).toFixed(1)} s`);
    }
  },
});
