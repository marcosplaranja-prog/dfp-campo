// Integração do agente com o DFP LOCAL (banco real com as migrações da 2.14 + Edge Functions reais por HTTP) e com uma
// cópia do e-Cidade REAL (dump oficial + pacote dfp_integracao do lote E). Casos F1-F13 (síntese §8.6, CRITICA §D), do
// ponto de vista do agente: ciclo pull/ack/retorno ponta a ponta, simulação → lançamento real (E3), reentrega sem duplicar
// débito, queda depois do COMMIT e no meio da transação, diário perdido, 100 eventos na mesma conexão, agente desligado,
// relógio adiantado, rotação de segredo, replay e resposta adulterada, isolamento entre municípios, vínculo manual e logs sem
// dados pessoais. Ignorado sem DFP_AGENTE_TESTE_DFP_MODELO e DFP_AGENTE_TESTE_EC=1 (ver _ambiente.test.ts e o README).
import { assert, assertEquals, assertFalse, assertMatch, assertNotMatch } from "@std/assert";
import { validarEnvelopeSaida, validarRetorno } from "../../supabase/functions/_shared/integracao/contrato.ts";
import { QuedaSimulada } from "../src/ciclo.ts";
import { ClienteDfp } from "../src/dfp_cliente.ts";
import {
  agenteCli,
  type AgenteTeste,
  CHAVE_DIARIO_TESTE,
  clonarDfp,
  DFP_MODELO,
  droparDfp,
  EC,
  type Interceptador,
  novoAgente,
  prepararEcidade,
  SEGREDOS_CONECTORES,
  SENHA_AGENTE_EC,
  servirDfp,
  UID_ADMIN,
} from "./_ambiente.test.ts";

// deno-lint-ignore no-explicit-any
type J = Record<string, any>;

/** dados pessoais fictícios que NUNCA podem aparecer nos logs do agente */
const PII = [
  "99000001000101",
  "99.000.001/0001-01",
  "Comercio de Teste",
  "COMERCIO DE TESTE",
  "99000002000148",
  "Outra Empresa",
  "OUTRA EMPRESA",
  "99000000130",
  "990.000.001-30",
  "Joana",
  "JOANA",
  "autuada@exemplo",
  "21987654321",
  "relato que nunca sai",
  "Rua do Teste Agente",
];

Deno.test({
  name: "agente × DFP local × e-Cidade real: F1-F13, E3, E11, E14, E18, logs sem dados pessoais",
  ignore: !DFP_MODELO || !EC.ligado,
  sanitizeOps: false,
  sanitizeResources: false,
  async fn(t) {
    const b = await clonarDfp("dfp_int_f_agente");
    const ec = await prepararEcidade("dfp_ag_teste");
    // interceptação programável (F8 e quedas de rede)
    const ic: Interceptador & { antesF?: Interceptador["antes"]; depoisF?: Interceptador["depois"] } = {};
    const srv = servirDfp(b, { antes: (r, q, c) => ic.antesF?.(r, q, c) ?? null, depois: (r, s, x) => ic.depoisF?.(r, s, x) ?? null });
    const agentes: AgenteTeste[] = [];
    const novo = async (o: Partial<Parameters<typeof novoAgente>[0]> = {}) => {
      const a = await novoAgente({ dfpUrl: srv.url, ecidadeDb: ec.db, ...o });
      agentes.push(a);
      return a;
    };
    const auto = (id: string, seq: number, razao = "Comercio de Teste DFP Ltda", cnpj = "99000001000101", valor = 1234.56) =>
      b.q(`select teste_agente.auto('${id}', ${seq}, '${razao}', '${cnpj}', ${valor})`);
    const constituir = (id: string) =>
      b.q(`select app.constituir_definitivo_det(d, 'teste', true)->>'status' from public.dfp_documentos d where d.id = '${id}'`);
    const rotina = () => b.q(`select app.cobranca_rotina('niteroi-rj')::text`);
    const cobranca = (id: string) =>
      b.q(`select coalesce((select situacao || '|' || coalesce(numpre::text, '') from public.dfp_auto_cobranca where documento_id = '${id}'), 'SEM')`);
    const evento = (id: string, tipo: string) =>
      b.json<J>(
        `select to_jsonb(e) - 'payload' - 'resposta' from public.dfp_eventos_saida e where e.entidade_id = '${id}' and e.evento_tipo = '${tipo}' order by e.id desc limit 1`,
      );
    const diversos = async (id: string) => Number(await ec.q(`select count(*) from diversos.diversos where strpos(dv05_obs, '[DFP:${id}]') > 0`));
    const vinculoEc = (id: string) =>
      ec.q(`select coalesce(string_agg(numpre::text, ','), '') from dfp_integracao.vinculo where documento_id = '${id}' and ativo`);
    const comoAdmin = (chamada: string) => b.comoUsuario<J>(UID_ADMIN, chamada);
    /** roda ciclos até não haver mais trabalho (ou n vezes) */
    const ciclos = async (a: AgenteTeste, n = 4) => {
      const rs = [];
      for (let i = 0; i < n; i++) {
        const r = await a.agente.cicloEcidade();
        rs.push(r);
        if (r.falhaDfp || (r.puxados === 0 && r.executados === 0 && a.diario.retornosPendentes("con_ag_ec").length === 0)) break;
      }
      return rs;
    };

    try {
      let a1!: AgenteTeste;
      // ------------------------------------------------------------------ E3: simulação antes da homologação
      await t.step(
        "E3 simulação: auto.simular puxado, confirmado, executado em dry-run no e-Cidade REAL e respondido; nada gravado nem vinculado",
        async () => {
          await auto("ag1", 8001);
          assertEquals(await constituir("ag1"), "CONSTITUIDO");
          await rotina();
          const ev = await evento("ag1", "auto.simular");
          assertEquals(ev?.status, "PENDENTE");
          a1 = await novo();
          const rs = await ciclos(a1);
          assertEquals(rs[0].falhaDfp, null, JSON.stringify(rs));
          assert(rs[0].puxados >= 1 && rs[0].executados >= 1, JSON.stringify(rs));
          assertEquals((await evento("ag1", "auto.simular"))?.status, "CONCLUIDO");
          assertEquals(await cobranca("ag1"), "AGUARDANDO|", "a simulação não muda a cobrança");
          assertEquals(await diversos("ag1"), 0, "dry-run: nenhum diverso no e-Cidade");
          assertEquals(await vinculoEc("ag1"), "", "dry-run: nenhum vínculo no pacote");
          const ent = await b.q(
            `select string_agg(evento_tipo || ':' || resultado, ',' order by id) from public.dfp_eventos_entrada where conector_id = 'con_ag_ec'`,
          );
          assertMatch(ent, /ecidade\.diagnostico:APLICADO/);
          assertMatch(ent, /ecidade\.lancamento_simulado:APLICADO/);
          // o diagnóstico do agente traz versão, relógio e contadores (CRITICA E18)
          const d = await b.json<J>(`select resultado from public.dfp_integracao_diagnosticos where conector_id = 'con_ag_ec' order by id desc limit 1`);
          assertEquals([d.ok, d.versao_agente, typeof d.desvio_relogio_s], [true, "1.0.0", "number"]);
          // diário: concluído, envelope apagado (LGPD)
          const e = a1.diario.obter(ev.evento_uuid)!;
          assertEquals([e.fase, e.ack, e.cifra], ["CONCLUIDO", "ENTREGUE", null]);
        },
      );

      await t.step("homologação + simulação desligada: a MESMA entidade recebe auto.definitivo v1 e o agente lança de verdade (F1, 17-x)", async () => {
        const h = await comoAdmin(
          `public.dfp_admin_homologar_conector('con_ag_ec', jsonb_build_object('referencia', 'Ata ficticia 1/2026', 'data', (app.hoje('niteroi-rj') - 1)::text, 'participantes', 'Fazenda, Procuradoria, TI'))`,
        );
        assert(h.homologado === true || h.status, JSON.stringify(h));
        const s = await comoAdmin(
          `public.dfp_admin_salvar_conector(jsonb_build_object('id', 'con_ag_ec', 'config', (select config - 'homologado_em' - 'homologacao' from public.dfp_conectores where id = 'con_ag_ec') || '{"dry_run": false}'))`,
        );
        assertEquals(s.bloqueios_operacao, [], JSON.stringify(s));
        await rotina();
        const ev = await evento("ag1", "auto.definitivo");
        assertEquals([ev?.status, ev?.chave_idempotencia], ["PENDENTE", "niteroi-rj:ag1:auto.definitivo:v1"]);
        const rs = await ciclos(a1);
        assertEquals(rs[0].falhaDfp, null);
        assertEquals((await evento("ag1", "auto.definitivo"))?.status, "CONCLUIDO");
        const [sit, numpre] = (await cobranca("ag1")).split("|");
        assertEquals(sit, "LANCADO");
        assertEquals(await vinculoEc("ag1"), numpre, "numpre do DFP = numpre do vínculo no e-Cidade");
        assertEquals(await diversos("ag1"), 1, "um único diverso com o marcador [DFP:ag1]");
        assertEquals(
          await ec.q(`select round(sum(k00_valor)::numeric, 2) from caixa.arrecad where k00_numpre = ${numpre}`),
          "1234.56",
          "valor lançado = valor definitivo do DFP",
        );
        assertEquals(
          await ec.q(`select count(*) from caixa.arrecad a join caixa.arreinstit i using (k00_numpre) where a.k00_numpre = ${numpre} and i.k00_instit = 1`),
          "1",
        );
      });

      await t.step(
        "simulação LOCAL do agente (ecidade.dry_run = true): lançamento real recusado sem tocar no e-Cidade (LANCAMENTO_REAL_DESABILITADO, não definitivo); reenviado depois, lança uma vez",
        async () => {
          await auto("ag2", 8002);
          await constituir("ag2");
          await rotina();
          const a2 = await novo({ dryRunLocal: true });
          await ciclos(a2);
          const ev = await evento("ag2", "auto.definitivo");
          assertEquals(ev?.status, "REJEITADO");
          assertEquals(await diversos("ag2"), 0);
          const rej = await b.json<J>(
            `select payload->'dados' from public.dfp_eventos_entrada where conector_id = 'con_ag_ec' and evento_tipo = 'ecidade.lancamento_rejeitado' and entidade_id = 'ag2' order by id desc limit 1`,
          );
          assertEquals([rej?.codigo, rej?.definitivo], ["LANCAMENTO_REAL_DESABILITADO", false]);
          // a pendência é aberta pelo código (o diagnóstico do agente avisa AGENTE_EM_SIMULACAO)
          assertEquals(
            await b.q(`select count(*) from public.dfp_integracao_pendencias where documento_id = 'ag2' and codigo = 'LANCAMENTO_REAL_DESABILITADO'`),
            "1",
          );
          const diag = await b.json<J>(`select resultado from public.dfp_integracao_diagnosticos where conector_id = 'con_ag_ec' order by id desc limit 1`);
          assert(JSON.stringify(diag.avisos).includes("AGENTE_EM_SIMULACAO") && diag.dry_run_agente === true, JSON.stringify(diag.avisos));
          await a2.fechar();
          const re = await comoAdmin(`public.dfp_admin_reprocessar_evento(${ev.id})`);
          assert(re, "reprocessado");
          await ciclos(a1);
          assertEquals((await cobranca("ag2")).split("|")[0], "LANCADO");
          assertEquals(await diversos("ag2"), 1);
        },
      );

      await t.step("F1 (cont.) Fazenda recebe o pagamento → varredura do agente → PAGO no DFP; terminal sai da varredura", async () => {
        const numpre = (await cobranca("ag1")).split("|")[1];
        await ec.q(`select dfp_integracao_teste.fc_teste_pagar(${numpre})`);
        a1.agente.agendarVarredura();
        await ciclos(a1);
        assertEquals((await cobranca("ag1")).split("|")[0], "PAGO");
        a1.agente.agendarVarredura();
        const antes = await b.q(
          `select count(*) from public.dfp_eventos_entrada where conector_id = 'con_ag_ec' and evento_tipo = 'ecidade.situacao_atualizada'`,
        );
        await ciclos(a1);
        assertEquals(
          await b.q(`select count(*) from public.dfp_eventos_entrada where conector_id = 'con_ag_ec' and evento_tipo = 'ecidade.situacao_atualizada'`),
          antes,
          "sem mudança, nada é reenviado",
        );
      });

      await t.step("F2 dívida ativa + CDA → execução fiscal, pela varredura (só mudanças, versão externa crescente)", async () => {
        await auto("ag3", 8003);
        await constituir("ag3");
        await rotina();
        await ciclos(a1);
        const numpre = (await cobranca("ag3")).split("|")[1];
        assert(numpre, "ag3 lançado");
        const coddiv = await ec.q(`select dfp_integracao_teste.fc_teste_inscrever_divida(${numpre})`);
        await ec.q(`select dfp_integracao_teste.fc_teste_emitir_cda(${coddiv})`);
        a1.agente.agendarVarredura();
        await ciclos(a1);
        assertEquals((await cobranca("ag3")).split("|")[0], "DIVIDA_ATIVA");
        await ec.q(`select dfp_integracao_teste.fc_teste_ajuizar(${coddiv}, '0001234-56.2026.8.19.0002')`);
        a1.agente.agendarVarredura();
        await ciclos(a1);
        assertEquals((await cobranca("ag3")).split("|")[0], "EXECUCAO_FISCAL");
      });

      await t.step(
        "F4 recurso provido depois do lançamento: auto.cancelamento_solicitado → cancelamento oficial no e-Cidade → EXTINTO; diverso preservado",
        async () => {
          await auto("ag4", 8004);
          await constituir("ag4");
          await rotina();
          await ciclos(a1);
          const numpre = (await cobranca("ag4")).split("|")[1];
          const r = await b.json<J>(
            `select app.cobranca_cancelar(d, 'RECURSO_PROCEDENTE', null, 'Decisão ficticia de 2ª instância nº 1/2026', '0001234', 'teste') from public.dfp_documentos d where d.id = 'ag4'`,
          );
          assertEquals(r.acao, "SOLICITADO", JSON.stringify(r));
          await ciclos(a1);
          assertEquals((await evento("ag4", "auto.cancelamento_solicitado"))?.status, "CONCLUIDO");
          assertEquals((await cobranca("ag4")).split("|")[0], "EXTINTO");
          assertEquals(await ec.q(`select count(*) from caixa.arrecant where k00_numpre = ${numpre}`), "1");
          assertEquals(await ec.q(`select count(*) from caixa.arrecad where k00_numpre = ${numpre}`), "0");
          assertEquals(await ec.q(`select count(*) from caixa.cancdebitosreg where k21_numpre = ${numpre}`), "1");
          assertEquals(await diversos("ag4"), 1, "o diverso não é apagado");
        },
      );

      await t.step(
        "F6 queda DEPOIS do COMMIT no e-Cidade e antes do retorno: na volta o agente reexecuta, o pacote devolve ja_existia=true com o MESMO numpre — sem duplicar",
        async () => {
          await auto("ag5", 8005);
          await constituir("ag5");
          await rotina();
          const dir = await Deno.makeTempDir({ prefix: "dfp-agente-f6-" });
          const q = await novo({
            dir,
            ganchos: {
              aposExecutar: (_u, ev) => {
                if (ev === "auto.definitivo") throw new QuedaSimulada();
              },
            },
          });
          let caiu = false;
          try {
            await q.agente.cicloEcidade();
          } catch (e) {
            caiu = e instanceof QuedaSimulada;
          }
          assert(caiu, "queda simulada");
          await q.abortar();
          assertEquals(await diversos("ag5"), 1, "o COMMIT aconteceu antes da queda");
          assertEquals((await evento("ag5", "auto.definitivo"))?.status, "ENTREGUE");
          const v1 = await vinculoEc("ag5");
          const volta = await novo({ dir });
          const e = volta.diario.vivos("con_ag_ec").find((x) => x.entidade === "ag5");
          assertEquals(e?.fase, "EXECUTANDO", "o diário guardou que a execução começou");
          await ciclos(volta);
          assertEquals(await diversos("ag5"), 1, "nenhum débito duplicado");
          assertEquals((await cobranca("ag5")).split("|"), ["LANCADO", v1]);
          assert(volta.linhas.some((l) => l.includes("retomando evento interrompido")));
          assert(volta.linhas.some((l) => /"ja_existia":true/.test(l)), "o pacote respondeu ja_existia=true");
          await volta.fechar();
        },
      );

      await t.step(
        "queda NO MEIO da transação (conexão derrubada antes do COMMIT): nada fica no e-Cidade; o agente tenta de novo e lança uma vez",
        async () => {
          await auto("ag6", 8006);
          await constituir("ag6");
          await rotina();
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
          await ciclos(q, 2);
          assertEquals(await diversos("ag6"), 0, "transação desfeita pelo servidor");
          const e = q.diario.vivos("con_ag_ec").find((x) => x.entidade === "ag6")!;
          assertEquals([e.fase, e.codigo], ["AGUARDANDO", "ECIDADE_INDISPONIVEL"]);
          assertEquals((await evento("ag6", "auto.definitivo"))?.status, "ENTREGUE", "nada foi devolvido ao DFP: tentativa local");
          relogio = Date.now() + 120_000; // a nova tentativa venceu
          await ciclos(q);
          assertEquals(await diversos("ag6"), 1);
          assertEquals((await cobranca("ag6")).split("|")[0], "LANCADO");
          await q.fechar();
        },
      );

      await t.step("F11 agente perde o diário depois do ack (E11): ENTREGUE vencido volta à fila, reentrega sem duplicar o débito", async () => {
        await auto("ag7", 8007);
        await constituir("ag7");
        await rotina();
        const dir = await Deno.makeTempDir({ prefix: "dfp-agente-f11-" });
        const q = await novo({
          dir,
          ganchos: {
            aposExecutar: () => {
              throw new QuedaSimulada();
            },
          },
        });
        await q.agente.cicloEcidade().catch(() => {});
        await q.abortar();
        await Deno.remove(dir, { recursive: true });
        assertEquals(await diversos("ag7"), 1);
        const ev = await evento("ag7", "auto.definitivo");
        assertEquals(ev.status, "ENTREGUE");
        await b.q(`update public.dfp_eventos_saida set entregue_em = now() - interval '27 hours' where id = ${ev.id}`);
        await b.q(`select public.dfp_srv_integracao_rotina()::text`);
        assertEquals((await evento("ag7", "auto.definitivo"))?.status, "PENDENTE", "E11: ENTREGUE vencido volta à fila no e-Cidade");
        const v1 = await vinculoEc("ag7");
        const novoA = await novo();
        await ciclos(novoA);
        assertEquals(await diversos("ag7"), 1, "reentrega sem duplicidade");
        assertEquals((await cobranca("ag7")).split("|"), ["LANCADO", v1]);
        await novoA.fechar();
      });

      await t.step("F5 agente desligado: CONECTOR_SEM_CONTATO aberta; na volta processa a fila e a pendência fecha", async () => {
        await b.q(`update public.dfp_conectores set ultimo_contato_em = now() - interval '3 hours' where id = 'con_ag_ec'`);
        await b.q(`select public.dfp_srv_integracao_rotina()::text`);
        assertEquals(
          await b.q(
            `select count(*) from public.dfp_integracao_pendencias where conector_id = 'con_ag_ec' and tipo = 'CONECTOR_SEM_CONTATO' and status = 'ABERTA'`,
          ),
          "1",
        );
        await ciclos(a1, 1);
        assertEquals(
          await b.q(
            `select count(*) from public.dfp_integracao_pendencias where conector_id = 'con_ag_ec' and tipo = 'CONECTOR_SEM_CONTATO' and status = 'ABERTA'`,
          ),
          "0",
        );
      });

      await t.step(
        "F12 (E14) 100 lançamentos seguidos na MESMA conexão (prepare:false, sem DISCARD): 100 débitos distintos, sessão limpa, uma conexão",
        async () => {
          await b.q(
            `select teste_agente.auto('ag1' || lpad(g::text, 2, '0') || 'x', 8100 + g, 'Comercio de Teste DFP Ltda', '99000001000101', 100 + g) from generate_series(0, 99) g`,
          );
          await b.q(`select count(app.constituir_definitivo_det(d, 'teste', true)) from public.dfp_documentos d where d.id like 'ag1__x'`);
          await rotina();
          assertEquals(
            await b.q(
              `select count(*) from public.dfp_eventos_saida where entidade_id like 'ag1__x' and evento_tipo = 'auto.definitivo' and status = 'PENDENTE'`,
            ),
            "100",
          );
          const pids = new Set<number>();
          // a cada 10 chamadas a conexão "perde" os prepared statements (o que um pooler em modo transação ou um DISCARD faz):
          // com prepare:false o agente não depende deles (E14)
          let n = 0;
          const q = await novo({
            limitePull: 100,
            ganchos: {
              antesDoCommit: async (f, tx) => {
                if (f !== "fc_implantar_documento") return;
                pids.add((await tx`select pg_backend_pid() as p`)[0].p);
                if (++n % 10 === 0) await tx`deallocate all`;
              },
            },
          });
          const t0 = Date.now();
          await ciclos(q, 6);
          assertEquals(await b.q(`select count(*) from public.dfp_auto_cobranca where documento_id like 'ag1__x' and situacao = 'LANCADO'`), "100");
          assertEquals(await ec.q(`select count(distinct numpre) from dfp_integracao.vinculo where documento_id like 'ag1__x'`), "100");
          assertEquals(await ec.q(`select count(*) from diversos.diversos where dv05_obs ~ '[[]DFP:ag1[0-9][0-9]x[]]'`), "100", "sem duplicidade");
          assertEquals(pids.size, 1, `uma única conexão ao e-Cidade (pids: ${[...pids]})`);
          assertFalse(q.linhas.some((l) => /prepared statement/i.test(l)));
          console.log(`  F12: 100 lançamentos em ${Date.now() - t0} ms`);
          await q.fechar();
        },
      );

      await t.step(
        "F13 (E18) relógio do agente 10 min adiantado: 401 FORA_DA_JANELA com agora_servidor, desvio medido nos dois lados, pendência; acertado, o diagnóstico leva o desvio",
        async () => {
          await auto("ag8", 8008);
          await constituir("ag8");
          await rotina();
          const q = await novo({ agora: () => Date.now() + 600_000 });
          const [r] = await ciclos(q, 1);
          assertEquals(r.falhaDfp, "401 FORA_DA_JANELA");
          assertEquals(r.puxados, 0, "nada é puxado com o relógio errado");
          const d = q.agente.dfpEc!.desvio!;
          assert(d.s >= 595 && d.s <= 605 && d.autenticado === false, JSON.stringify(d));
          assert(q.linhas.some((l) => l.includes('"codigo":"RELOGIO_DESSINCRONIZADO"')), "alerta no log");
          assertEquals(await b.q(`select (desvio_relogio_s between 595 and 605)::text from public.dfp_conectores where id = 'con_ag_ec'`), "true");
          assertEquals(
            await b.q(
              `select count(*) from public.dfp_integracao_pendencias where conector_id = 'con_ag_ec' and tipo = 'RELOGIO_DESSINCRONIZADO' and status = 'ABERTA'`,
            ),
            "1",
          );
          assertEquals((await evento("ag8", "auto.definitivo"))?.status, "PENDENTE");
          await q.fechar();
          // relógio acertado (NTP): o próximo pedido fecha a pendência; o diagnóstico pedido pelo admin leva o desvio medido
          await comoAdmin(`public.dfp_admin_solicitar_diagnostico('con_ag_ec')`);
          await ciclos(a1);
          assertEquals(
            await b.q(
              `select count(*) from public.dfp_integracao_pendencias where conector_id = 'con_ag_ec' and tipo = 'RELOGIO_DESSINCRONIZADO' and status = 'ABERTA'`,
            ),
            "0",
          );
          assertEquals(
            await b.q(
              `select (abs(desvio_relogio_s) <= 5)::text from public.dfp_integracao_diagnosticos where conector_id = 'con_ag_ec' order by id desc limit 1`,
            ),
            "true",
          );
          assertEquals((await cobranca("ag8")).split("|")[0], "LANCADO");
        },
      );

      await t.step(
        "F7 rotação do segredo (E18): o anterior vale 24 h; o agente recarrega o novo (SIGHUP); vencido, o antigo é recusado e nada é processado",
        async () => {
          const rot = await comoAdmin(`public.dfp_admin_rotacionar_segredo('con_ag_ec')`);
          const novoSeg = String(rot.segredo);
          assert(novoSeg.length >= 32 && novoSeg !== SEGREDOS_CONECTORES.con_ag_ec);
          let [r] = await ciclos(a1, 1);
          assertEquals(r.falhaDfp, null, "segredo anterior ainda vale");
          await a1.agente.recarregar(a1.agente.cfg, { ...a1.agente.segredos, dfp_segredo_ecidade: novoSeg });
          [r] = await ciclos(a1, 1);
          assertEquals(r.falhaDfp, null, "segredo novo");
          await b.q(`update public.dfp_conectores_segredos set anterior_expira_em = now() - interval '1 minute' where conector_id = 'con_ag_ec'`);
          const velho = await novo();
          const [rv] = await ciclos(velho, 1);
          assertEquals(
            rv.falhaDfp,
            "401 ASSINATURA_INVALIDA",
            velho.linhas.join("\n") +
              await b.q(`select to_jsonb(s) - 'hmac_secret' - 'hmac_secret_anterior' from public.dfp_conectores_segredos s where conector_id = 'con_ag_ec'`),
          );
          assert(velho.linhas.some((l) => l.includes("o DFP recusou o conector")));
          await velho.fechar();
          // os testes seguintes usam o segredo novo
          SEGREDOS_CONECTORES.con_ag_ec = novoSeg;
        },
      );

      await t.step(
        "F8 replay e intermediário: pedido repetido → 401 NONCE_REPETIDO; resposta do pull adulterada ou sem assinatura → descartada (nenhum evento executado)",
        async () => {
          await auto("ag9", 8009);
          await constituir("ag9");
          await rotina();
          // (a) replay byte a byte de um pedido assinado
          let capturado: { cab: Record<string, string>; corpo: string } | null = null;
          ic.antesF = (rota, req, corpo) => {
            if (rota === "/integracao-fila/ack" && !capturado) capturado = { cab: Object.fromEntries(req.headers), corpo };
            return null;
          };
          // (b) resposta do pull adulterada por um "proxy" (corpo trocado, assinatura original)
          ic.depoisF = (rota, resp, texto) => {
            if (rota !== "/integracao-fila/pull") return null;
            const j = JSON.parse(texto);
            for (const e of j.eventos ?? []) if (e.dados?.valor) e.dados.valor.definitivo = 1.0;
            return new Response(JSON.stringify(j), { status: resp.status, headers: resp.headers });
          };
          const [r1] = await ciclos(a1, 1);
          assertEquals(r1.falhaDfp, "200 RESPOSTA_NAO_ASSINADA");
          assertEquals(r1.executados, 0);
          assertEquals(await diversos("ag9"), 0, "evento adulterado nunca chega ao e-Cidade");
          // (c) resposta sem assinatura nenhuma
          ic.depoisF = (rota, resp, texto) => {
            if (rota !== "/integracao-fila/pull") return null;
            const h = new Headers(resp.headers);
            h.delete("X-DFP-Assinatura");
            return new Response(texto, { status: resp.status, headers: h });
          };
          await b.q(`update public.dfp_eventos_saida set status = 'PENDENTE', reservado_em = null where entidade_id = 'ag9' and status = 'RESERVADO'`);
          const [r2] = await ciclos(a1, 1);
          assertEquals([r2.falhaDfp, r2.executados], ["200 RESPOSTA_NAO_ASSINADA", 0]);
          ic.depoisF = undefined;
          await b.q(`update public.dfp_eventos_saida set status = 'PENDENTE', reservado_em = null where entidade_id = 'ag9' and status = 'RESERVADO'`);
          await ciclos(a1);
          assertEquals((await cobranca("ag9")).split("|")[0], "LANCADO");
          assertEquals(
            await ec.q(
              `select round(sum(k00_valor)::numeric, 2) from caixa.arrecad a join dfp_integracao.vinculo v on v.numpre = a.k00_numpre where v.documento_id = 'ag9'`,
            ),
            "1234.56",
            "valor íntegro",
          );
          ic.antesF = undefined;
          // nonces do agente nunca se repetem
          const nonces = srv.pedidos.map((p) => p.cab["x-dfp-nonce"]).filter(Boolean);
          assertEquals(new Set(nonces).size, nonces.length);
          assert(capturado, "pedido capturado");
          const c = capturado as unknown as { cab: Record<string, string>; corpo: string };
          const rr = await fetch(`${srv.url}/integracao-fila/ack`, { method: "POST", headers: c.cab, body: c.corpo });
          const jj = await rr.json();
          assertEquals([rr.status, jj.codigo], [401, "NONCE_REPETIDO"]);
        },
      );

      await t.step("F9 conector de OUTRO município não alcança documento de Niterói: retorno recusado (403) e não reenviado em laço", async () => {
        const man = new ClienteDfp({ url: srv.url, conector: "con_ag_man", segredo: () => SEGREDOS_CONECTORES.con_ag_man, permitirHttp: true });
        let st = 0;
        try {
          await man.retorno({
            versao: 2,
            evento_uuid: crypto.randomUUID(),
            evento: "ecidade.situacao_atualizada",
            entidade: { tipo: "documento", id: "ag1" },
            versao_externa: 99,
            dados: { numpre: 1, situacao: "PAGO" },
          });
        } catch (e) {
          st = (e as { status: number }).status;
        }
        assertEquals(st, 403);
        assertEquals((await cobranca("ag1")).split("|")[0], "PAGO", "nada muda em Niterói");
      });

      await t.step(
        "F10 vínculo manual: a Fazenda lança pela tela (com o marcador), a chefia informa o numpre, o agente vincula e a situação passa a ser lida",
        async () => {
          await auto("ag10", 8010);
          await constituir("ag10");
          // lançamento pela tela oficial (dvr3_diversos005) com o marcador do documento
          const np = await ec.q(`select dfp_integracao_teste.sessao(); select nextval('caixa.numpref_k03_numpre_seq')`);
          await ec.q(`select dfp_integracao_teste.sessao();
          insert into diversos.diversos (dv05_coddiver, dv05_numcgm, dv05_dtinsc, dv05_exerc, dv05_numpre, dv05_vlrhis, dv05_procdiver, dv05_numtot,
                 dv05_privenc, dv05_provenc, dv05_diaprox, dv05_oper, dv05_valor, dv05_obs, dv05_instit)
          values (nextval('diversos.diversos_dv05_coddiver_seq'), 990001, current_date, 2026, ${np}, 1234.56, 9901, 1, current_date + 30, current_date + 30, 1,
                  current_date, 1234.56, 'GUIA DE IMPLANTACAO AI 2026-8010 [DFP:ag10]', 1);
          select fc_geraarrecad(7, ${np}, true, 2)`);
          await b.q(
            `select set_config('request.jwt.claim.sub', '${UID_ADMIN}', false); set role authenticated; select public.dfp_cobranca_registrar('ag10', '{"situacao": "LANCADO", "numpre": ${np}, "processo": "LANC-2026/0010"}')::text`,
          );
          assertEquals((await evento("ag10", "ecidade.vinculo_manual_solicitado"))?.status, "PENDENTE");
          await ciclos(a1);
          assertEquals((await evento("ag10", "ecidade.vinculo_manual_solicitado"))?.status, "CONCLUIDO");
          assertEquals(await cobranca("ag10"), `LANCADO|${np}`);
          assertEquals(await ec.q(`select modo from dfp_integracao.vinculo where documento_id = 'ag10'`), "MANUAL");
          await ec.q(`select dfp_integracao_teste.fc_teste_pagar(${np})`);
          a1.agente.agendarVarredura();
          await ciclos(a1);
          assertEquals((await cobranca("ag10")).split("|")[0], "PAGO");
        },
      );

      await t.step(
        "contribuinte.verificar: só identificação vai ao e-Cidade; limite de consultas (não definitivo) é repetido pelo agente, não devolvido",
        async () => {
          await auto("ag11", 8011, "Outra Empresa Ficticia SA", "99000002000148");
          await b.q(`select (app.auto_sujeito_garantir(d)).documento_id from public.dfp_documentos d where d.id = 'ag11'`); // sujeito passivo do auto
          const id = await b.q(
            `select app.integracao_enfileirar_conector('con_ag_ec', 'contribuinte.verificar', 'ag11', 'niteroi-rj:ag11:contribuinte.verificar:v1', app.payload_contribuinte_verificar(d))
                               from public.dfp_documentos d where d.id = 'ag11'`,
          );
          assert(/^[0-9]+$/.test(id), id);
          await ciclos(a1);
          assertEquals((await evento("ag11", "contribuinte.verificar"))?.status, "CONCLUIDO");
          assertEquals(
            await b.q(`select situacao || '|' || numcgm from public.dfp_ecidade_contribuinte where documento = '99000002000148'`),
            "VINCULADO|990005",
          );
          // limite por hora (E2): o pacote recusa sem ser definitivo → o agente adia e tenta de novo, sem devolver ao DFP
          await ec.q(`select dfp_integracao.fc_configurar('{"limite_consultas_hora": 1}')`);
          await b.q(
            `select app.integracao_enfileirar_conector('con_ag_ec', 'contribuinte.verificar', 'ag11', 'niteroi-rj:ag11:contribuinte.verificar:v2', app.payload_contribuinte_verificar(d)) from public.dfp_documentos d where d.id = 'ag11'`,
          );
          await ciclos(a1, 2);
          const e = a1.diario.vivos("con_ag_ec").find((x) => x.entidade === "ag11");
          assertEquals([e?.fase, e?.codigo], ["AGUARDANDO", "LIMITE_CONSULTAS"]);
          assertEquals((await evento("ag11", "contribuinte.verificar"))?.status, "ENTREGUE");
          await ec.q(`select dfp_integracao_teste.configurar_padrao()`);
        },
      );

      await t.step(
        "§6.7/§6.10 funções oficiais do e-Cidade alteradas: o agente detecta no diagnóstico, adia lançamentos até avisar o DFP; o DFP bloqueia até a aprovação",
        async () => {
          // o administrador aprovou as impressões digitais atuais no DFP
          await comoAdmin(`public.dfp_admin_aprovar_fingerprints('con_ag_ec', 'bateria de homologação ficticia ok')`);
          await auto("ag12", 8012);
          await constituir("ag12");
          await rotina();
          // atualização do e-Cidade muda fc_geraarrecad (só um comentário no corpo: muda a impressão digital)
          await ec.q(`do $x$ declare d text; p integer; begin
                       d := pg_get_functiondef('public.fc_geraarrecad(integer,integer,boolean,integer,boolean)'::regprocedure);
                       p := position('$function$' in d);
                       execute overlay(d placing '$function$' || chr(10) || '-- atualizacao ficticia do e-Cidade' from p for 10);
                     end $x$`);
          await a1.agente.agendarDiagnostico();
          const [r] = await ciclos(a1, 1);
          assertEquals(r.adiados >= 1, true, JSON.stringify(r));
          assertEquals(await diversos("ag12"), 0, "nenhum lançamento com as funções alteradas");
          assertEquals(
            await b.q(
              `select count(*) from public.dfp_integracao_pendencias where conector_id = 'con_ag_ec' and tipo = 'FINGERPRINT_DIVERGENTE' and status = 'ABERTA'`,
            ),
            "1",
          );
          assertMatch(await b.q(`select array_to_string(app.integracao_bloqueios_operacao('con_ag_ec'), ' | ')`), /impressões digitais/);
          assertFalse(a1.agente.escritaSuspensa(), "o DFP soube: a trava passa a ser a do DFP");
          // aprovação depois da bateria de homologação na versão nova + "Testar" (novo diagnóstico sem falhas) → libera
          await comoAdmin(`public.dfp_admin_aprovar_fingerprints('con_ag_ec', 'nova bateria ficticia ok')`);
          await comoAdmin(`public.dfp_admin_solicitar_diagnostico('con_ag_ec')`);
          await ciclos(a1, 2);
          assertEquals(await b.q(`select array_to_string(app.integracao_bloqueios_operacao('con_ag_ec'), ' | ')`), "");
          // o ADIAR do agente vale 1 h; o teste antecipa o horário (o DFP reentrega o MESMO evento)
          assertEquals(
            await b.q(`select status || '|' || adiamentos from public.dfp_eventos_saida where entidade_id = 'ag12' and evento_tipo = 'auto.definitivo'`),
            "PENDENTE|1",
          );
          await b.q(`update public.dfp_eventos_saida set proxima_tentativa_em = now() where entidade_id = 'ag12' and status = 'PENDENTE'`);
          await b.q(`select public.dfp_srv_integracao_rotina()::text`);
          await rotina();
          await ciclos(a1);
          assertEquals((await cobranca("ag12")).split("|")[0], "LANCADO");
        },
      );

      await t.step(
        "binário (MESMAS permissões do deno compile, processo separado, segredos por variável de ambiente): verificar ok e executar --uma-vez lança",
        async () => {
          await auto("ag13", 8013);
          await constituir("ag13");
          await rotina();
          const dir = await Deno.makeTempDir({ prefix: "dfp-agente-cli-" });
          const cfg = `${dir}/config.toml`;
          await Deno.writeTextFile(
            cfg,
            `
[dfp]
url = "${srv.url}"
permitir_http = true
[ecidade]
ativo = true
conector = "con_ag_ec"
host = "${EC.host}"
porta = ${EC.porta}
banco = "${ec.db}"
usuario = "dfp_agente"
dry_run = false
[diario]
diretorio = "${dir}/diario"
[segredos]
diretorio = "${dir}/segredos"
`,
          );
          const env = {
            DFP_AGENTE_DFP_SEGREDO_ECIDADE: SEGREDOS_CONECTORES.con_ag_ec,
            DFP_AGENTE_ECIDADE_SENHA: SENHA_AGENTE_EC,
            DFP_AGENTE_DIARIO_CHAVE: btoa(String.fromCharCode(...CHAVE_DIARIO_TESTE)),
          };
          const v = await agenteCli(["verificar", "--config", cfg], env);
          const rel = JSON.parse(v.out);
          assertEquals(
            [v.code, rel.ok, rel.ecidade.dfp.ok, rel.ecidade.diagnostico.ok, rel.ecidade.versao_pacote],
            [0, true, true, true, "1.0.0"],
            v.out + v.err,
          );
          const x = await agenteCli(["executar", "--uma-vez", "--config", cfg], env);
          assertEquals(x.code, 0, x.err);
          assertEquals((await cobranca("ag13")).split("|")[0], "LANCADO", x.out);
          for (const pii of PII) assertFalse((x.out + v.out).includes(pii), pii);
          assertFalse((x.out + v.out + x.err).includes(SENHA_AGENTE_EC));
          for (const l of x.out.trim().split("\n")) JSON.parse(l); // stdout = JSON por linha (journald)
          // "simular" (para o DBA): executa o envelope REAL do DFP no e-Cidade em simulação — nada fica gravado
          await auto("ag14", 8014);
          await constituir("ag14");
          await rotina();
          const id = await b.q(`select id from public.dfp_eventos_saida where entidade_id = 'ag14' and evento_tipo = 'auto.definitivo'`);
          const envAg14 = await b.json<J>(`select public.dfp_srv_integracao_envelope(${id})`);
          await Deno.writeTextFile(`${dir}/ag14.json`, JSON.stringify(envAg14));
          const sm = await agenteCli(["simular", "--arquivo", `${dir}/ag14.json`, "--config", cfg], env);
          assertEquals(sm.code, 0, sm.out + sm.err);
          const js = JSON.parse(sm.out);
          assertEquals([js.simulado, js.retornos[0].evento, js.retornos[0].dados.simulado], [true, "ecidade.lancamento_simulado", true], sm.out);
          assertEquals(await diversos("ag14"), 0, "simular não grava nada");
          assertEquals(await vinculoEc("ag14"), "");
          await Deno.remove(dir, { recursive: true });
        },
      );

      await t.step(
        "contrato v2 nos dois sentidos e privacidade: envelopes recebidos válidos, retornos válidos, nada proibido; nenhum dado pessoal nos logs nem em claro no diário",
        async () => {
          let retornos = 0;
          for (const p of srv.pedidos.filter((x) => x.rota === "/integracao-retorno")) {
            const env = JSON.parse(p.corpo);
            validarRetorno("ECIDADE", env);
            retornos++;
            assertNotMatch(p.corpo, /telefone|autuada@exemplo|relato que nunca sai|21987654321/);
          }
          assert(retornos > 100, `retornos conferidos: ${retornos}`);
          const evs = await b.json<J[]>(
            `select coalesce(jsonb_agg(public.dfp_srv_integracao_envelope(id)), '[]') from public.dfp_eventos_saida where conector_id = 'con_ag_ec' and evento_tipo in ('auto.definitivo', 'auto.simular') and expurgado_em is null`,
          );
          for (const e of evs ?? []) if (e) assert(validarEnvelopeSaida(e).ok, JSON.stringify(validarEnvelopeSaida(e).erros));
          const logs = agentes.flatMap((a) => a.linhas);
          assert(logs.length > 200, `linhas de log: ${logs.length}`);
          for (const l of logs) {
            JSON.parse(l);
            for (const pii of PII) assertFalse(l.includes(pii), `dado pessoal no log: ${pii} em ${l.slice(0, 200)}`);
            for (const s of Object.values(SEGREDOS_CONECTORES)) assertFalse(l.includes(s), "segredo no log");
            assertFalse(l.includes("senha-ficticia-agente"), "senha no log");
          }
          // diário cifrado: nenhum dado pessoal em claro no disco
          const txt = await Deno.readTextFile(`${a1.dir}/diario.jsonl`);
          for (const pii of PII) assertFalse(txt.includes(pii), `dado pessoal em claro no diário: ${pii}`);
        },
      );
    } finally {
      for (const a of agentes) await a.fechar().catch(() => {});
      await srv.parar();
      await droparDfp(b);
      await ec.dropar();
    }
  },
});
