// PONTA A PONTA — F10 (síntese §8.6): município no "dia 1", SEM agente. e-Cidade em modo MANUAL: lançar devolve a orientação,
// a guia de implantação traz os campos da tela Diversos > Inclusão, a Fazenda lança pela tela (com o marcador [DFP:…]), a chefia
// informa o numpre (vínculo MANUAL + LANCADO) e a situação seguinte é lida no e-Cidade e registrada à mão (PAGO). SEI também em
// MANUAL: pacote para protocolar à mão (sem CPF/nome de PF), número do processo e do documento informados pelo fiscal,
// checklist dos andamentos. Depois o município instala o agente (MANUAL → PULL): o auto lançado à mão e ainda não informado NÃO
// é lançado de novo (marcador → DUPLICIDADE_SUSPEITA), o numpre informado vira vínculo pelo agente e as situações passam a ser
// lidas no e-Cidade real (varredura e "Atualizar situação").
import { assert, assertEquals, assertMatch, assertNotMatch } from "@std/assert";
import {
  type AgenteTeste,
  captura,
  ciclos,
  cienciaAR,
  clonarDfp,
  clonarEcidade,
  comoUsuario,
  CON_EC,
  conferirPrivacidade,
  configSei,
  droparDfp,
  type J,
  liberarEcidade,
  LIGADO,
  linha,
  lit,
  novoAgente,
  novoSimulador,
  pdfFicticio,
  servirDfp,
  sha256,
  sqlAssinar,
  UID,
  VALORES_PROIBIDOS,
} from "./_ambiente.ts";

Deno.test({
  name: "ponta a ponta F10: modo MANUAL (e-Cidade e SEI) → guia → numpre informado → situação; depois o agente assume sem duplicar",
  ignore: !LIGADO,
  sanitizeOps: false,
  sanitizeResources: false,
  async fn(t) {
    const t0 = Date.now();
    const b = await clonarDfp("dfp_int_j_manual");
    const ec = await clonarEcidade("dfp_ec_j_manual");
    const cap = captura();
    const srv = servirDfp(b, cap.interceptador);
    const { sim, parar: pararSim } = novoSimulador();
    const agentes: AgenteTeste[] = [];
    const evento = (id: string, tipo: string) =>
      b.json<J>(
        `select to_jsonb(e) - 'payload' - 'resposta' from public.dfp_eventos_saida e where e.entidade_id = '${id}' and e.evento_tipo = '${tipo}' order by e.id desc limit 1`,
      );
    const fila = (id: string) => b.q(`select count(*) from public.dfp_eventos_saida where entidade_id = '${id}'`);
    const cobranca = (id: string) =>
      b.json<J>(`select coalesce((select to_jsonb(c) from public.dfp_auto_cobranca c where c.documento_id = '${id}'), '{}'::jsonb)`);
    const diversos = async (id: string) => Number(await ec.q(`select count(*) from diversos.diversos where strpos(dv05_obs, '[DFP:${id}]') > 0`));
    const integracoes = (id: string) => comoUsuario(b, UID.coord, `public.dfp_documento_integracoes('${id}')`);
    const lavrar = async (id: string, seq: number, razao = "Comercio de Teste DFP Ltda", doc = "99000001000101") => {
      await b.q(`select teste_j.auto('${id}', ${seq}, '${razao}', '${doc}', 'PJ', 1234.56, 70)`);
      const pdf = pdfFicticio(2300 + seq % 50, seq);
      const path = `niteroi-rj/fj/${id}-assinado.pdf`;
      b.arquivos.set(path, pdf);
      await b.q(sqlAssinar(id, path, await sha256(pdf), 70));
      await cienciaAR(b, id, 60);
    };
    /** a Fazenda lança pela tela oficial (Diversos > Inclusão) com os campos da guia de implantação — fc_geraarrecad real */
    const lancarPelaTela = async (item: J): Promise<string> => {
      const cgm = await ec.q(`select z01_numcgm from protocolo.cgm where z01_cgccpf = '${item.cpf_cnpj}' order by z01_numcgm limit 1`);
      const np = await ec.q(`select dfp_integracao_teste.sessao(); select nextval('caixa.numpref_k03_numpre_seq')`);
      await ec.q(`select dfp_integracao_teste.sessao();
        insert into diversos.diversos (dv05_coddiver, dv05_numcgm, dv05_dtinsc, dv05_exerc, dv05_numpre, dv05_vlrhis, dv05_procdiver, dv05_numtot,
               dv05_privenc, dv05_provenc, dv05_diaprox, dv05_oper, dv05_valor, dv05_obs, dv05_instit)
        values (nextval('diversos.diversos_dv05_coddiver_seq'), ${cgm}, current_date, ${item.exercicio}, ${np}, ${item.valor}, ${item.procdiver}, 1,
                '${item.vencimento}', '${item.vencimento}', 1, '${item.data_operacao}', ${item.valor}, ${lit(item.observacao)}, 1);
        select fc_geraarrecad(7, ${np}, true, 2)`);
      return np;
    };
    let conMan = "";
    let a!: AgenteTeste;
    const guia: Record<string, J> = {};
    const numpre: Record<string, string> = {};

    try {
      await t.step("dia 1: o admin cadastra e-Cidade e SEI em modo MANUAL (nada de agente, nada de fila) e o de-para da infração", async () => {
        await b.q(`update public.dfp_conectores set ativo = false where tenant_id = 'niteroi-rj' and sistema in ('ECIDADE', 'SEI') and ativo`);
        const e = await comoUsuario(
          b,
          UID.admin,
          `public.dfp_admin_salvar_conector(${
            lit({
              sistema: "ECIDADE",
              modo: "MANUAL",
              nome: "e-Cidade Niterói (manual)",
              ativo: true,
              config: { instit: 1, usuario_integracao: { id_usuario: 9901, login: "dfp.integracao" }, coddepto: 9901 },
            })
          })`,
        );
        assertEquals([e.modo, e.ativo], ["MANUAL", true], JSON.stringify(e));
        conMan = e.id;
        const m = await comoUsuario(
          b,
          UID.admin,
          `public.dfp_admin_ecidade_mapa_salvar(${
            lit({
              conector_id: conMan,
              chave_infracao: "*",
              procdiver: 9901,
              receita_esperada: 9901,
              tipo_debito_esperado: 9901,
              historico_esperado: 9901,
              proced_divida_esperada: 9901,
            })
          })`,
        );
        assert(m, JSON.stringify(m));
        const s = await comoUsuario(
          b,
          UID.admin,
          `public.dfp_admin_salvar_conector(${
            lit({ id: "con_j_sei_man", sistema: "SEI", modo: "MANUAL", nome: "SEI LESTE (manual)", ativo: true, config: configSei() })
          })`,
        );
        assertEquals([s.modo, s.ativo], ["MANUAL", true], JSON.stringify(s));
      });

      await t.step(
        "SEI MANUAL: ato assinado e ciência por AR geram o pacote (processo a abrir, ato + comprovante, andamento) — nada vai à fila; pacote sem dado pessoal proibido",
        async () => {
          await lavrar("j_m1", 9201);
          await lavrar("j_m2", 9202, "Outra Empresa Ficticia SA", "99000002000148");
          await lavrar("j_m3", 9203);
          assertEquals([await fila("j_m1"), await fila("j_m2"), await fila("j_m3")], ["0", "0", "0"], "modo manual: nada na fila de integração");
          const pac = await comoUsuario(b, UID.fa, `public.dfp_sei_pacote('j_m1')`);
          assertEquals([pac.modo, pac.processo.estado], ["MANUAL", "ABRIR"], JSON.stringify(pac));
          assertEquals(pac.documentos.map((d: J) => `${d.papel}:${d.situacao}`), ["ATO:PENDENTE", "COMPROVANTE_CIENCIA:PENDENTE"]);
          assert(pac.comandos.some((c: J) => c.situacao === "MANUAL" && /ciência do autuado/.test(c.texto)), JSON.stringify(pac.comandos));
          assert(pac.passos.length >= 4, JSON.stringify(pac.passos));
          const txt = JSON.stringify(pac);
          for (const v of [...VALORES_PROIBIDOS, "Rua Ficticia do Ponta a Ponta"]) assertNotMatch(txt, new RegExp(v.replace(/[.*+?^${}()|[\]\\]/g, "\\$&")), v);
          // o fiscal protocola no SEI à mão (processo novo com a especificação do pacote) e informa os números
          const { protocolo } = sim.criarProcesso({
            unidade: "110000001",
            especificacao: pac.processo.abrir.especificacao,
            tipo: "100",
            nivel: "1",
            hipotese: "30",
          });
          let r = await comoUsuario(
            b,
            UID.fa,
            `public.dfp_sei_informar_processo('j_m1', '${protocolo}', '{"documento_formatado": "0000101", "papel": "ATO"}')`,
          );
          r = await comoUsuario(
            b,
            UID.fa,
            `public.dfp_sei_informar_processo('j_m1', '${protocolo}', '{"documento_formatado": "0000102", "papel": "COMPROVANTE_CIENCIA"}')`,
          );
          const sd = await comoUsuario(b, UID.fa, `public.dfp_sei_documento('j_m1')`);
          assertEquals([sd.processo?.protocolo, sd.processo?.origem], [protocolo, "INFORMADO_MANUAL"], JSON.stringify(sd));
          assertEquals(sd.documentos.map((d: J) => `${d.papel}:${d.situacao}:${d.documento_formatado}`), [
            "ATO:INCLUIDO:0000101",
            "COMPROVANTE_CIENCIA:INCLUIDO:0000102",
          ]);
          // checklist: o andamento da ciência é lançado à mão e marcado como feito
          const pend = await comoUsuario<J[]>(b, UID.fa, `public.dfp_sei_pendentes()`);
          const and = pend.find((p) => p.documento_id === "j_m1" && p.pendencia === "ANDAMENTO_MANUAL");
          assert(and, JSON.stringify(pend));
          r = await comoUsuario(b, UID.fa, `public.dfp_sei_manual_concluir(${and.comando_id}, 'lançado no SEI à mão')`);
          assertEquals(r.status, "CONCLUIDO_MANUAL");
          assertEquals(await fila("j_m1"), "0");
          linha(`SEI manual: ${protocolo} informado pelo fiscal (ato 0000101 + comprovante 0000102)`);
        },
      );

      await t.step(
        "e-Cidade MANUAL: auto definitivo → 'Lançar' devolve a orientação; guia de implantação com CPF/CNPJ, procedência, valor, vencimento e o marcador",
        async () => {
          for (const id of ["j_m1", "j_m2", "j_m3"]) {
            const r = await comoUsuario(b, UID.coord, `public.dfp_contencioso_lancar('${id}')`);
            assertEquals(r.status, "MANUAL", JSON.stringify(r));
            assertEquals((await cobranca(id)).situacao, "AGUARDANDO");
          }
          const g = await comoUsuario(b, UID.coord, `public.dfp_ecidade_guia_implantacao(null)`);
          assertEquals(g.modo, "MANUAL");
          for (const id of ["j_m1", "j_m2", "j_m3"]) {
            const it = g.itens.find((x: J) => x.documento_id === id);
            assert(it && !it.erro, JSON.stringify(it));
            assertEquals([Number(it.valor), Number(it.procdiver)], [1234.56, 9901]);
            assertMatch(it.observacao, new RegExp(`\\[DFP:${id}\\]$`));
            assert(it.observacao.length <= 150);
            guia[id] = it;
          }
          assertEquals([await fila("j_m1"), await fila("j_m2"), await fila("j_m3")], ["0", "0", "0"]);
        },
      );

      await t.step(
        "a Fazenda lança pela tela; a chefia informa o numpre → vínculo MANUAL + LANCADO (G-05); checklist do SEI ganha o andamento do lançamento",
        async () => {
          for (const id of ["j_m1", "j_m2", "j_m3"]) numpre[id] = await lancarPelaTela(guia[id]);
          for (const id of ["j_m1", "j_m2"]) {
            const r = await comoUsuario(b, UID.coord, `public.dfp_cobranca_registrar('${id}', '{"situacao": "LANCADO", "numpre": ${numpre[id]}}')`);
            assertEquals(r.situacao, "LANCADO", JSON.stringify(r));
            const c = await cobranca(id);
            assertEquals([c.situacao, String(c.numpre), c.origem_atualizacao], ["LANCADO", numpre[id], "MANUAL"]);
            const vi = (await integracoes(id)).vinculos.find((x: J) => x.sistema === "ECIDADE");
            assertEquals([vi?.chave_externa, vi?.dados?.modo, vi?.ativo], [numpre[id], "MANUAL", true]);
          }
          // o mesmo numpre não serve a dois autos
          let erro = "";
          try {
            await comoUsuario(b, UID.coord, `public.dfp_cobranca_registrar('j_m3', '{"situacao": "LANCADO", "numpre": ${numpre.j_m1}}')`);
          } catch (e) {
            erro = String(e);
          }
          assertMatch(erro, /já está vinculado a outro auto/);
          const pac = await comoUsuario(b, UID.fa, `public.dfp_sei_pacote('j_m1')`);
          assert(
            pac.comandos.some((c: J) => c.situacao === "MANUAL" && c.texto.includes(`lançado no tributário (débito nº ${numpre.j_m1}`)),
            JSON.stringify(pac.comandos),
          );
        },
      );

      await t.step(
        "leitura da situação no modo MANUAL: a Fazenda baixa o pagamento no e-Cidade; a chefia lê e registra PAGO (com a data); SEI: andamento + conclusão no checklist",
        async () => {
          await ec.q(`select dfp_integracao_teste.fc_teste_pagar(${numpre.j_m1})`);
          const pago = await ec.q(
            `select max(k00_dtpaga)::text || '|' || round(sum(k00_valor)::numeric, 2) from caixa.arrepaga where k00_numpre = ${numpre.j_m1}`,
          );
          const [data, valor] = pago.split("|");
          assertEquals(valor, "1234.56");
          const r = await comoUsuario(b, UID.coord, `public.dfp_cobranca_registrar('j_m1', ${lit({ situacao: "PAGO", data_referencia: data, valor })})`);
          assertEquals(r.situacao, "PAGO");
          const c = await cobranca("j_m1");
          assertEquals([c.situacao, c.pagamento?.data, c.origem_atualizacao], ["PAGO", data, "MANUAL"]);
          const pend = await comoUsuario<J[]>(b, UID.coord, `public.dfp_sei_pendentes()`);
          const doM1 = pend.filter((p) => p.documento_id === "j_m1" && p.pendencia === "ANDAMENTO_MANUAL");
          assert(
            doM1.some((p) => p.acao === "andamento_lancar" && /pago em/.test(p.texto)) && doM1.some((p) => p.acao === "processo_concluir"),
            JSON.stringify(doM1),
          );
          for (const p of doM1) await comoUsuario(b, UID.coord, `public.dfp_sei_manual_concluir(${p.comando_id})`);
          const sd = await comoUsuario(b, UID.coord, `public.dfp_sei_documento('j_m1')`);
          assert(sd.processo?.concluido_em, "processo marcado como concluído");
          assertEquals(await fila("j_m1"), "0", "nada foi à fila em todo o fluxo manual");
        },
      );

      await t.step(
        "o município instala o agente (MANUAL → PULL, homologado): o auto lançado à mão e ainda sem numpre NÃO é lançado de novo (marcador → recusa)",
        async () => {
          await comoUsuario(b, UID.admin, `public.dfp_admin_salvar_conector('{"id": "${conMan}", "ativo": false}')`);
          await b.q(`update public.dfp_conectores set ativo = true where id = '${CON_EC}'`);
          a = await novoAgente({ dfpUrl: srv.url, ecidadeDb: ec.db, sei: false });
          agentes.push(a);
          await liberarEcidade(b, a);
          await ciclos(b, a);
          // j_m3: a rotina manda o lançamento (o DFP não sabe do lançamento à mão); o pacote acha o marcador e recusa
          const ev = await evento("j_m3", "auto.definitivo");
          const ent = await b.json<J>(
            `select payload->'dados' from public.dfp_eventos_entrada where entidade_id = 'j_m3' and evento_tipo = 'ecidade.lancamento_rejeitado' order by id desc limit 1`,
          );
          assertEquals(await diversos("j_m3"), 1, "nenhum débito em duplicidade");
          linha(`F10: j_m3 lançado à mão e sem numpre informado → lançamento automático recusado pelo pacote (${ent?.codigo}); um débito só`);
          assertEquals(ev?.status, "REJEITADO", JSON.stringify(ev));
          assertEquals(ent?.codigo, "DUPLICIDADE_SUSPEITA", JSON.stringify(ent));
          // j_m1/j_m2 têm vínculo (manual): a rotina não os lança de novo
          assertEquals([await diversos("j_m1"), await diversos("j_m2")], [1, 1]);
          assertEquals(await evento("j_m2", "auto.definitivo"), null, "auto com vínculo manual não é lançado pela rotina");
        },
      );

      await t.step(
        "a chefia informa o numpre do lançamento à mão: o agente confere o marcador e vincula (vínculo MANUAL no pacote) → LANCADO; pagamento lido pela varredura → PAGO",
        async () => {
          const r = await comoUsuario(b, UID.coord, `public.dfp_cobranca_registrar('j_m3', '{"situacao": "LANCADO", "numpre": ${numpre.j_m3}}')`);
          assertEquals(r.status, "VINCULO_SOLICITADO", JSON.stringify(r));
          await ciclos(b, a);
          assertEquals((await evento("j_m3", "ecidade.vinculo_manual_solicitado"))?.status, "CONCLUIDO");
          assertEquals([(await cobranca("j_m3")).situacao, String((await cobranca("j_m3")).numpre)], ["LANCADO", numpre.j_m3]);
          assertEquals(await ec.q(`select modo from dfp_integracao.vinculo where documento_id = 'j_m3'`), "MANUAL");
          await ec.q(`select dfp_integracao_teste.fc_teste_pagar(${numpre.j_m3})`);
          a.agente.agendarVarredura();
          await ciclos(b, a);
          assertEquals((await cobranca("j_m3")).situacao, "PAGO");
          linha(`F10: j_m3 numpre ${numpre.j_m3} vinculado pelo agente (marcador conferido) → LANCADO → PAGO pela varredura`);
        },
      );

      await t.step({
        name: "DEFEITO-J-2 (P3, corrigido) débito lançado à mão e vinculado pelo agente (LANCADO → PAGO): a pendência DUPLICIDADE_SUSPEITA é resolvida e a recusa sai dos problemas",
        async fn() {
          // esperado: o vínculo manual confirmado pelo agente (ecidade.situacao_atualizada em resposta a ecidade.vinculo_manual_solicitado,
          // com o MESMO numpre da recusa) resolve a pendência da recusa do lançamento automático (e o evento recusado deixa de ser "problema")
          const c = await cobranca("j_m3");
          assertEquals([c.situacao, String(c.numpre)], ["PAGO", numpre.j_m3]);
          const abertas = (await integracoes("j_m3")).pendencias.map((x: J) => `${x.tipo}: ${x.mensagem}`);
          assertEquals(abertas, [], "pendências abertas de um auto já vinculado e pago");
        },
      });

      await t.step(
        "auto lançado no modo MANUAL (vínculo do DFP): 'Atualizar situação' pede a leitura ao agente → situação do e-Cidade real (parcelado)",
        async () => {
          await ec.q(`select dfp_integracao_teste.fc_teste_parcelar(${numpre.j_m2}, 2)`);
          const r = await comoUsuario(b, UID.coord, `public.dfp_cobranca_atualizar('j_m2')`);
          assertEquals(r.status, "SOLICITADO", JSON.stringify(r));
          await ciclos(b, a);
          const ev = await evento("j_m2", "ecidade.situacao_solicitada");
          const ent = await b.json<J>(
            `select jsonb_build_object('evento', evento_tipo, 'resultado', resultado, 'erro', erro, 'dados', payload->'dados') from public.dfp_eventos_entrada
                                      where entidade_id = 'j_m2' order by id desc limit 1`,
          );
          linha(`F10: j_m2 (vínculo do modo manual) lido no e-Cidade pelo agente: ${ent?.dados?.situacao} (termo ${ent?.dados?.parcelamento?.termo})`);
          assertEquals(ev?.status, "CONCLUIDO", JSON.stringify(ev));
          assertEquals((await cobranca("j_m2")).situacao, "PARCELADO", JSON.stringify(await cobranca("j_m2")));
        },
      );

      await t.step("privacidade das saídas depois da migração para o agente", () => {
        const r = conferirPrivacidade(cap.envelopes);
        assert(r.envelopes >= 3, String(r.envelopes));
        linha(`F10: ${r.envelopes} envelopes conferidos`);
      });
    } finally {
      for (const x of agentes) await x.fechar().catch(() => {});
      await pararSim();
      await srv.parar();
      await droparDfp(b);
      await ec.dropar();
      linha(`manual: ${((Date.now() - t0) / 1000).toFixed(1)} s`);
    }
  },
});
