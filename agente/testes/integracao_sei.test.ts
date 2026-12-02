// Integração do agente no modo PULL do SEI: DFP LOCAL (banco real A+B+C + Edge Functions reais por HTTP, PDF por URL
// assinada) × agente × simulador SOAP do SEI (lote G, fiel ao WSDL 5.x). Mesmo executor da Edge Function sei-direto.
// Prova: descoberta (S1) e homologação, inclusão do ato com o PDF conferido (§7.5), andamento com IdOrigem, consulta sem
// confirmação (D7), escrita confirmada ANTES de gravar, queda no meio de uma escrita → incerta sem repetir (§7.9), tempo
// esgotado depois do commit → incerta sem repetir (S05), WSDL alterado → escrita adiada (S1), acesso negado → lote parado e
// conector pausado (S06), logs sem dados pessoais. Ignorado sem DFP_AGENTE_TESTE_DFP_MODELO.
import { assert, assertEquals, assertFalse, assertMatch, assertNotMatch } from "@std/assert";
import { criarSimulador } from "../../ferramentas/sei-simulador/simulador.ts";
import { md5Hex, REFERENCIA_USADO_SHA256 } from "../../supabase/functions/_shared/sei/mod.ts";
import { validarRetorno } from "../../supabase/functions/_shared/integracao/contrato.ts";
import { QuedaSimulada } from "../src/ciclo.ts";
import {
  type AgenteTeste,
  CHAVE_SEI,
  clonarDfp,
  DFP_MODELO,
  droparDfp,
  lit,
  novoAgente,
  pdfFicticio,
  PORTAS,
  SEGREDOS_CONECTORES,
  servirDfp,
  sha256,
  UID_ADMIN,
} from "./_ambiente.test.ts";

// deno-lint-ignore no-explicit-any
type J = Record<string, any>;
const CON = "con_ag_sei";
const FISCAL = "33333333-3333-3333-3333-333333333333";
const CONFIG = {
  instancia_nome: "SEI LESTE (simulado)",
  instancia_operador: "ESTADO_RJ_SETD_PRODERJ",
  url_ws: "https://sei-leste.exemplo.test/sei/ws/SeiWS.php",
  url_wsdl: "https://sei-leste.exemplo.test/sei/controlador_ws.php?servico=sei",
  orgao: { sigla: "NIT", id_orgao: "11" },
  servico: "DFP_NIT",
  sigla_sistema: "DFP",
  numeracao: { preset: "SEI_LESTE" },
  unidade_geradora: { id: "110000001", sigla: "NIT/SMF/FIPO" },
  unidades_destino: { julgamento_1a: { id: "110000002" } },
  series: { "AUTO DE INFRAÇÃO": "501", "INTIMAÇÃO": "502", "NOTIFICAÇÃO": "503", "TERMO DE ORIENTAÇÃO": "504", "COMPROVANTE_CIENCIA": "505" },
  tipos_procedimento: { "AUTO DE INFRAÇÃO": "100", "INTIMAÇÃO": "101", "NOTIFICAÇÃO": "102", "TERMO DE ORIENTAÇÃO": "103" },
  assuntos: [{ codigo: "01.02" }],
  hipoteses: { PF: { id: "4", nome: "Informação Pessoal" }, PJ: { id: "30", nome: "Documento Preparatório" } },
  granularidade_processo: { "*": "por_auto" },
};
const PII = ["Jose Ficticio", "JOSE FICTICIO", "11144477735", "111.444.777-35", "Pessoa Ficticia", "Incerto Ltda", "Queda Ltda", "71020000000172"];

Deno.test({
  name: "agente × DFP local × simulador do SEI (modo PULL): descoberta, inclusão, andamento, consulta, quedas e incertezas, WSDL, acesso negado",
  ignore: !DFP_MODELO,
  sanitizeOps: false,
  sanitizeResources: false,
  async fn(t) {
    const b = await clonarDfp("dfp_int_f_agsei");
    const srv = servirDfp(b);
    const sim = criarSimulador({ sistemas: [{ sigla: "DFP", chave: CHAVE_SEI, servico: "DFP_NIT" }] });
    const s = sim.iniciar(PORTAS.sei);
    const agentes: AgenteTeste[] = [];
    const novo = async (o: Partial<Parameters<typeof novoAgente>[0]> = {}) => {
      const a = await novoAgente({ dfpUrl: srv.url, ecidadeDb: null, sei: true, ...o });
      agentes.push(a);
      return a;
    };
    const evento = (doc: string, tipo: string) =>
      b.json<J>(
        `select to_jsonb(e) - 'payload' - 'resposta' from public.dfp_eventos_saida e where e.entidade_id = '${doc}' and e.evento_tipo = '${tipo}' order by e.id desc limit 1`,
      );
    const comoAdmin = (chamada: string) => b.comoUsuario<J>(UID_ADMIN, chamada);
    const assinar = async (id: string, pdf: Uint8Array) => {
      const path = `niteroi-rj/fag/${id}-assinado.pdf`;
      b.arquivos.set(path, pdf);
      await b.q(
        `update public.dfp_documentos set pdf_assinado_path = '${path}', hash_pdf_assinado_sha256 = '${await sha256(pdf)}', assinatura_status = 'VALIDA',
        assinatura_meio = 'ICP', assinatura_assinante = 'FISCAL A', assinatura_data = now(), status_doc = 'ASSINADO', entrega_situacao = 'PRONTO_PARA_ENTREGA' where id = '${id}'`,
      );
    };
    const ciclos = async (a: AgenteTeste, n = 3) => {
      const rs = [];
      for (let i = 0; i < n; i++) {
        const r = await a.agente.cicloSei();
        rs.push(r);
        if (r.falhaDfp || (r.puxados === 0 && a.diario.retornosPendentes(CON).length === 0)) break;
      }
      return rs;
    };
    const processos = () => Object.keys(sim.estado.processos).length;
    try {
      let a1!: AgenteTeste;
      await t.step("preparação: documentos e conector SEI PULL (escrita bloqueada até o contrato do WSDL e a homologação — S1/E3)", async () => {
        await b.q(`update public.dfp_conectores set ativo = false where sistema = 'SEI' and ativo`);
        await b.q(`set session_replication_role = replica;
          insert into public.dfp_documentos (id, tenant_id, tipo, ano, seq_num, numero_doc, codigo_verificacao, status_doc, fiscal_id, fiscal_nome, fiscal_matricula,
                 razao_social, cnpj, inscricao, endereco, data_fato, emitido_em, payload, entrega_situacao, pdf_path, hash_pdf_sha256, sujeito_natureza, prazo_dias)
          select x.id, 'niteroi-rj', 'AUTO DE INFRAÇÃO', 2026, x.seq, 'AI-2026-' || x.seq, 'SAG' || x.seq, 'EMITIDO', 'u_fa', 'FISCAL', '1001', x.razao, x.doc, '',
                 'Rua do Agente SEI, ' || x.seq, current_date - 3, now() - interval '3 days', '{}'::jsonb, 'AGUARDANDO_ASSINATURA',
                 'niteroi-rj/fag/AI-2026-' || x.seq || '.pdf', encode(sha256(convert_to(x.id, 'UTF8')), 'hex'), x.nat, 30
            from (values ('s_pf', 7201, 'Jose Ficticio da Silva', '11144477735', 'PF'),
                         ('s_queda', 7202, 'Queda Ltda', '72020000000172', 'PJ'),
                         ('s_queda2', 7203, 'Queda Dois Ltda', '72030000000173', 'PJ'),
                         ('s_inc', 7204, 'Incerto Ltda', '71020000000172', 'PJ'),
                         ('s_wsdl', 7205, 'Wsdl Ltda', '72050000000175', 'PJ'),
                         ('s_ace', 7206, 'Acesso Ltda', '72060000000176', 'PJ'),
                         ('s_ace2', 7207, 'Acesso Dois Ltda', '72070000000177', 'PJ')) x(id, seq, razao, doc, nat)
           on conflict (id) do nothing;
          set session_replication_role = origin; select 1`);
        const r = await comoAdmin(
          `public.dfp_admin_salvar_conector(${lit({ id: CON, sistema: "SEI", modo: "PULL", nome: "SEI LESTE (PULL, agente)", config: CONFIG })})`,
        );
        assertEquals(r.modo, "PULL", JSON.stringify(r));
        await b.q(`insert into public.dfp_conectores_segredos (conector_id, hmac_secret) values ('${CON}', '${SEGREDOS_CONECTORES[CON]}')
                   on conflict (conector_id) do update set hmac_secret = excluded.hmac_secret`);
        const at = await comoAdmin(`public.dfp_admin_salvar_conector('{"id": "${CON}", "ativo": true}')`);
        assert(at.ativo === true, JSON.stringify(at));
        assertMatch(JSON.stringify(at.bloqueios_operacao), /WSDL/);
        a1 = await novo();
      });

      await t.step("S1 'Testar e descobrir' pelo agente: WSDL da instância conferido, contrato gravado no DFP e lembrado no diário", async () => {
        await comoAdmin(`public.dfp_admin_solicitar_diagnostico('${CON}')`);
        const rs = await ciclos(a1);
        assertEquals(rs[0].falhaDfp, null, JSON.stringify(rs));
        const cfg = await b.json<J>(`select config from public.dfp_conectores where id = '${CON}'`);
        assertEquals(cfg.contrato_wsdl_sha256, REFERENCIA_USADO_SHA256);
        assertEquals(a1.diario.estado(`sei_wsdl_sha256:${CON}`), REFERENCIA_USADO_SHA256, "impressão homologada guardada para conferir antes de cada escrita");
        const h = await comoAdmin(
          `public.dfp_admin_homologar_conector('${CON}', '{"referencia": "Ata ficticia 9/2026", "data": "2026-12-01", "participantes": "SMF, PGM, Controladoria, TI"}')`,
        );
        assertEquals(h.homologado, true, JSON.stringify(h));
        assertEquals(await b.q(`select app.sei_escrita_liberada(c)::text from public.dfp_conectores c where id = '${CON}'`), "true");
      });

      let protocolo = "";
      await t.step(
        "§7.5 ato assinado → sei.documento_registrar: ack ENTREGUE ANTES de gravar, PDF da integracao-pdf com SHA-256 conferido, processo e documento no SEI",
        async () => {
          const pdf = pdfFicticio(3100, 51);
          await assinar("s_pf", pdf);
          const ev = await evento("s_pf", "sei.documento_registrar");
          assertEquals(ev?.status, "PENDENTE");
          let ackAntes = false;
          const q = a1.agente;
          const orig = q.dfpSei!.ack.bind(q.dfpSei!);
          q.dfpSei!.ack = async (itens) => {
            if (itens.some((i) => i.evento_uuid === ev.evento_uuid && i.status === "ENTREGUE") && processos() === 0) ackAntes = true;
            return await orig(itens);
          };
          await ciclos(a1);
          q.dfpSei!.ack = orig;
          assert(ackAntes, "confirmação de entrega antes de chamar o SEI");
          const sd = await b.json<J>(
            `select to_jsonb(s) || jsonb_build_object('protocolo', p.protocolo_formatado) from public.dfp_sei_documentos s join public.dfp_sei_processos p on p.id = s.processo_id where s.documento_id = 's_pf' and s.papel = 'ATO'`,
          );
          assertEquals(sd?.situacao, "INCLUIDO", JSON.stringify(sd));
          protocolo = sd.protocolo;
          assertMatch(protocolo, /^NIT-050133\/\d{6}\/2026$/);
          assertEquals((await evento("s_pf", "sei.documento_registrar"))?.status, "CONCLUIDO");
          const sp = sim.estado.processos[protocolo];
          assertEquals([sp.NivelAcesso, sp.IdHipoteseLegal], ["1", "4"], "PF: restrito + Informação Pessoal");
          const doc = sim.estado.documentos[sd.documento_formatado];
          assertEquals(doc.md5, md5Hex(pdf), "o SEI recebeu exatamente o PDF assinado do DFP (MD5 do upload)");
          assertNotMatch(sp.Especificacao + JSON.stringify(sp.observacoes), /Jose|111\.?444\.?777/);
        },
      );

      await t.step("§7.9 escrita já executada e REENTREGUE pelo DFP (mesmo evento_uuid): o agente não repete no SEI; reenvia os mesmos retornos", async () => {
        const ev = await evento("s_pf", "sei.documento_registrar");
        const docs = Object.keys(sim.estado.documentos).length;
        const antesRet = srv.pedidos.filter((p) => p.rota === "/integracao-retorno").length;
        await b.q(`update public.dfp_eventos_saida set status = 'PENDENTE', reservado_em = null, entregue_em = null, concluido_em = null where id = ${ev.id}`);
        await ciclos(a1);
        assertEquals(Object.keys(sim.estado.documentos).length, docs, "nenhum documento novo no SEI");
        assertEquals(processos(), 1);
        const reenviados = srv.pedidos.filter((p) => p.rota === "/integracao-retorno").slice(antesRet).map((p) => JSON.parse(p.corpo));
        assert(reenviados.some((x) => x.evento === "sei.documento_registrado" && x.em_resposta_a === ev.evento_uuid), "mesmos retornos reenviados");
        assert(a1.linhas.some((l) => l.includes("reentregue")));
        // o DFP já tinha o retorno (IGNORADO_DUPLICADO): o teste devolve o evento ao estado real (CONCLUIDO) para seguir
        await b.q(`update public.dfp_eventos_saida set status = 'CONCLUIDO', concluido_em = now() where id = ${ev.id}`);
      });

      await t.step("ciência → sei.andamento_lancar (tarefa 65, IdOrigem = evento_uuid); comando concluído", async () => {
        await b.q(`select teste.dar_ciencia('s_pf', current_date)`);
        const ev = await evento("s_pf", "sei.andamento_lancar");
        assert(ev, "andamento na fila");
        await ciclos(a1);
        const and = sim.estado.processos[protocolo].andamentos.find((x) => x.IdTarefa === "65");
        assertEquals(and?.atributos[0].IdOrigem, ev.evento_uuid);
        assertEquals((await evento("s_pf", "sei.andamento_lancar"))?.status, "CONCLUIDO");
      });

      await t.step("D7 consulta de processo (leitura): executada sem confirmação de entrega; resultado minimizado (só PJ, sem CPF)", async () => {
        const { protocolo: p2 } = sim.criarProcesso({
          especificacao: "Denúncia (ficticia) — reclamante CPF 529.982.247-25",
          interessados: [{ Nome: "MARIA RECLAMANTE FICTICIA", Cpf: "52998224725", Cnpj: null }, {
            Nome: "BAR DO AGENTE LTDA",
            Cpf: null,
            Cnpj: "11222333000181",
          }],
        });
        const c = await b.comoUsuario<J>(FISCAL, `public.dfp_sei_consultar_processo('${p2}')`);
        assertEquals(c.status, "PENDENTE");
        await ciclos(a1);
        const r = await b.comoUsuario<J>(FISCAL, `public.dfp_sei_consulta_resultado('${c.consulta_id}')`);
        assertEquals(r.status, "CONCLUIDA", JSON.stringify(r));
        assertEquals(r.resultado.interessados, [{ nome: "BAR DO AGENTE LTDA", cnpj: "11222333000181" }]);
        assertNotMatch(JSON.stringify(r), /529\.?982\.?247|MARIA RECLAMANTE/);
        const e = a1.diario.obter(c.evento_uuid);
        assertEquals([e?.ack, e?.fase], [null, "CONCLUIDO"], "leitura: sem ack, concluída pelo retorno");
      });

      await t.step(
        "§7.9 queda do agente no MEIO de uma escrita (depois da confirmação): na volta, sei.operacao_incerta — nunca repete; DFP abre SEI_INCERTO com o marcador",
        async () => {
          // (a) caiu antes de a chamada chegar ao SEI: o agente não tem como saber — informa incerta (o DFP reconcilia)
          await assinar("s_queda", pdfFicticio(2200, 52));
          const dir = await Deno.makeTempDir({ prefix: "dfp-agente-sei-queda-" });
          const q = await novo({
            dir,
            ganchos: {
              antesDeExecutarSei: (_u, ev) => {
                if (ev === "sei.documento_registrar") throw new QuedaSimulada();
              },
            },
          });
          const antes = processos();
          await q.agente.cicloSei().catch((e) => assert(e instanceof QuedaSimulada));
          await q.abortar();
          assertEquals((await evento("s_queda", "sei.documento_registrar"))?.status, "ENTREGUE");
          const volta = await novo({ dir });
          await ciclos(volta);
          assertEquals((await evento("s_queda", "sei.documento_registrar"))?.status, "INCERTO");
          const pend = await b.json<J>(
            `select to_jsonb(p) from public.dfp_integracao_pendencias p where p.documento_id = 's_queda' and p.tipo = 'SEI_INCERTO' and p.status = 'ABERTA' limit 1`,
          );
          assert(pend && JSON.stringify(pend).includes("[DFP tenant=niteroi-rj doc=s_queda]"), `pendência com o marcador: ${JSON.stringify(pend)}`);
          await ciclos(volta);
          assertEquals(processos(), antes, "nada foi (nem será) gravado no SEI pelo agente sozinho");
          await volta.fechar();
          // (b) caiu DEPOIS de o SEI gravar: incerta também, e o agente não repete (um único processo)
          await assinar("s_queda2", pdfFicticio(2300, 53));
          const dir2 = await Deno.makeTempDir({ prefix: "dfp-agente-sei-queda2-" });
          const q2 = await novo({
            dir: dir2,
            ganchos: {
              aposExecutar: (_u, ev) => {
                if (ev === "sei.documento_registrar") throw new QuedaSimulada();
              },
            },
          });
          const antes2 = processos();
          await q2.agente.cicloSei().catch((e) => assert(e instanceof QuedaSimulada));
          await q2.abortar();
          assertEquals(processos(), antes2 + 1, "o SEI gravou antes da queda");
          const volta2 = await novo({ dir: dir2 });
          await ciclos(volta2);
          await ciclos(volta2);
          assertEquals(processos(), antes2 + 1, "sem repetição automática");
          assertEquals((await evento("s_queda2", "sei.documento_registrar"))?.status, "INCERTO");
          await volta2.fechar();
        },
      );

      await t.step(
        "S05 tempo esgotado DEPOIS do commit no SEI (gerarProcedimento): incerta com o marcador; o operador informa o protocolo; sem repetição",
        async () => {
          sim.falhas.push({ operacao: "gerarProcedimento", tipo: "TIMEOUT_APOS_COMMIT", vezes: 1, atraso_ms: 3000 });
          const q = await novo();
          // o executor desiste antes da resposta (o simulador grava e demora 3 s para responder)
          await q.agente.recarregar({ ...q.agente.cfg, sei: { ...q.agente.cfg.sei, tempo_limite_s: 1 } }, q.agente.segredos);
          await assinar("s_inc", pdfFicticio(2100, 54));
          await ciclos(q);
          assertEquals((await evento("s_inc", "sei.documento_registrar"))?.status, "INCERTO");
          const criado = Object.values(sim.estado.processos).find((p) => p.observacoes.some((o) => o.Descricao.includes("doc=s_inc")))!;
          assert(criado, "o SEI criou o processo");
          await ciclos(q);
          assertEquals(Object.values(sim.estado.processos).filter((p) => p.observacoes.some((o) => o.Descricao.includes("doc=s_inc"))).length, 1);
          const pend = await b.json<J>(
            `select to_jsonb(p) from public.dfp_integracao_pendencias p where p.documento_id = 's_inc' and p.tipo = 'SEI_INCERTO' and p.status = 'ABERTA' limit 1`,
          );
          await comoAdmin(`public.dfp_admin_resolver_pendencia(${pend.id}, 'INFORMAR_PROTOCOLO_SEI', '{"protocolo": "${criado.ProcedimentoFormatado}"}')`);
          assertEquals(await b.q(`select situacao from public.dfp_sei_documentos where documento_id = 's_inc'`), "INCLUIDO");
          await q.fechar();
        },
      );

      await t.step("S06 acesso negado pelo SEI: o agente para o lote (ADIAR o resto); o DFP pausa o conector; pausado, nada é executado", async () => {
        sim.falhas.push({ operacao: "gerarProcedimento", tipo: "FAULT_ACESSO", vezes: 2 });
        await assinar("s_ace", pdfFicticio(1900, 55));
        await assinar("s_ace2", pdfFicticio(1950, 56));
        const antes = processos();
        await ciclos(a1, 2);
        assertMatch(await b.q(`select coalesce(pausado_motivo, '') from public.dfp_conectores where id = '${CON}'`), /SEI recusou o acesso/);
        assertEquals(processos(), antes);
        assert(a1.linhas.some((l) => l.includes("lote interrompido")), "lote interrompido");
        assertEquals(sim.falhas.find((f) => f.tipo === "FAULT_ACESSO")?.vezes, 1, "o segundo ato NÃO foi tentado no SEI depois do acesso negado");
        assertEquals((await evento("s_ace2", "sei.documento_registrar"))?.status, "PENDENTE", "o resto do lote volta à fila (ADIAR)");
        const [r] = await ciclos(a1, 1);
        assertEquals([r.pausado, r.executados], [true, 0]);
        await comoAdmin(`public.dfp_admin_retomar_conector('${CON}')`);
        sim.falhas.length = 0;
      });

      await t.step(
        "S1 WSDL da instância muda depois da homologação — e o agente foi REINSTALADO (diário novo): a impressão homologada vem do DFP no envelope; escrita ADIADA (sem confirmação de entrega), descoberta não solicitada; homologação revogada; nada gravado",
        async () => {
          sim.definirVariante("campo_opcional_novo");
          const antes = processos();
          await assinar("s_wsdl", pdfFicticio(1700, 57));
          const ev0 = await evento("s_wsdl", "sei.documento_registrar");
          assertEquals(ev0?.status, "PENDENTE");
          // agente novo: nunca fez a descoberta nesta máquina — sem a impressão no envelope ele não saberia qual WSDL foi homologado
          const a2 = await novo();
          assertEquals(a2.diario.estado(`sei_wsdl_sha256:${CON}`), undefined);
          await ciclos(a2, 2);
          assertEquals(a2.diario.estado(`sei_wsdl_sha256:${CON}`), REFERENCIA_USADO_SHA256, "impressão homologada informada pelo DFP no envelope (vigente no pull)");
          assert(srv.pedidos.some((x) => x.rota === "/integracao-fila/ack" && x.corpo.includes(ev0.evento_uuid) && x.corpo.includes("SEI_CONTRATO_DIVERGENTE")), "ADIAR com o código");
          assertEquals(processos(), antes);
          const ev = await b.json<J>(
            `select jsonb_build_object('status', status, 'adiado', proxima_tentativa_em > now(), 'entregas', entregas) from public.dfp_eventos_saida where id = ${ev0.id}`,
          );
          assertEquals([ev.status, ev.adiado], ["PENDENTE", true]);
          const cfg = await b.json<J>(`select config from public.dfp_conectores where id = '${CON}'`);
          assert(!cfg.homologado_em && cfg.contrato_wsdl_sha256 !== REFERENCIA_USADO_SHA256, "homologação revogada; nova impressão gravada");
          assertEquals(a1.diario.estado(`sei_wsdl_sha256:${CON}`), REFERENCIA_USADO_SHA256, "descoberta não solicitada não substitui a impressão homologada");
        },
      );

      await t.step("contrato e privacidade: retornos válidos (v2), nenhum dado pessoal nos logs, a chave do SEI nunca aparece", async () => {
        let n = 0;
        for (const p of srv.pedidos.filter((x) => x.rota === "/integracao-retorno")) {
          validarRetorno("SEI", JSON.parse(p.corpo));
          n++;
        }
        assert(n >= 8, `retornos: ${n}`);
        const logs = agentes.flatMap((a) => a.linhas);
        for (const l of logs) {
          for (const pii of PII) assertFalse(l.includes(pii), `dado pessoal no log: ${pii}`);
          assertFalse(l.includes(CHAVE_SEI), "chave do SEI no log");
          assertFalse(l.includes(SEGREDOS_CONECTORES[CON]), "segredo no log");
        }
        assertEquals(await b.q(`select count(*) from public.dfp_eventos_entrada where payload::text like '%${CHAVE_SEI}%'`), "0");
      });
    } finally {
      for (const a of agentes) await a.fechar().catch(() => {});
      await s.parar();
      await srv.parar();
      await droparDfp(b);
    }
  },
});
