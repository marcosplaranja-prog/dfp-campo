// PONTA A PONTA — fluxos jurídicos completos (síntese §8.6: F1, F2, F3, F4) com TUDO real: banco do DFP (migrações 2.14),
// Edge Functions por HTTP, agente do município (diário em disco), cópia do e-Cidade (dump oficial, variante 2024, pacote
// dfp_integracao) e simulador SOAP do SEI. Cada fluxo sai da emissão do auto e passa por assinatura → SEI (processo +
// ato) → ciência por AR (RPCs do app) → comprovante no SEI → [defesa → decisão → ciência da decisão → prazo recursal] →
// constituição definitiva (rotina) → lançamento no e-Cidade → situação lida pela varredura (pago / dívida / execução) →
// cancelamento; e confere estados, vínculos, pendências, andamentos e conclusão no SEI, idempotência da reentrega e a
// privacidade de tudo o que saiu do DFP. Só roda com o ambiente do tests/integracao/rodar.sh.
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
  CON_SEI,
  conferirPrivacidade,
  dataLocal,
  droparDfp,
  fetchSeiGravando,
  type Interceptador,
  type J,
  liberarEcidade,
  LIGADO,
  linha,
  novoAgente,
  novoSimulador,
  pdfFicticio,
  prepararSei,
  servirDfp,
  sha256,
  sqlAssinar,
  UID,
  VALORES_PROIBIDOS,
} from "./_ambiente.ts";

/** dados pessoais do cenário que nunca vão ao SEI (CPF e nome de pessoa física; domicílio) */
const PF_NOME = "JOANA FICTICIA DA SILVA";
const PF_CPF = "99000000130";
const SO_SEI = [PF_NOME, "Joana Ficticia", PF_CPF, "990.000.001-30", "Rua Ficticia do Ponta a Ponta"];

Deno.test({
  name: "ponta a ponta F1-F4: emissão → SEI → ciência → contencioso → constituição → e-Cidade → situação → cancelamento",
  ignore: !LIGADO,
  sanitizeOps: false,
  sanitizeResources: false,
  async fn(t) {
    const t0 = Date.now();
    const b = await clonarDfp("dfp_int_j_fluxos");
    const ec = await clonarEcidade("dfp_ec_j_fluxos");
    // interceptação programável (retorno perdido na rede) + captura de tudo o que o pull entregou
    const ic: Interceptador = {};
    const cap = captura({ antes: (r, q, c) => ic.antes?.(r, q, c) ?? null });
    const srv = servirDfp(b, cap.interceptador);
    const { sim, parar: pararSim } = novoSimulador();
    const soap: string[] = [];
    const agentes: AgenteTeste[] = [];
    const a = await novoAgente({ dfpUrl: srv.url, ecidadeDb: ec.db, sei: true, fetchSei: fetchSeiGravando(soap) });
    agentes.push(a);

    // ------------------------------------------------------------------ consultas
    const evento = (id: string, tipo: string) =>
      b.json<J>(
        `select to_jsonb(e) - 'payload' - 'resposta' from public.dfp_eventos_saida e where e.entidade_id = '${id}' and e.evento_tipo = '${tipo}' order by e.id desc limit 1`,
      );
    const cobranca = (id: string) =>
      b.json<J>(`select coalesce((select to_jsonb(c) from public.dfp_auto_cobranca c where c.documento_id = '${id}'), '{}'::jsonb)`);
    const situacao = (id: string) => comoUsuario(b, UID.coord, `public.dfp_auto_situacao('${id}')`);
    const integracoes = (id: string) => comoUsuario(b, UID.coord, `public.dfp_documento_integracoes('${id}')`);
    const seiDoc = (id: string) => comoUsuario(b, UID.coord, `public.dfp_sei_documento('${id}')`);
    const diversos = async (id: string) => Number(await ec.q(`select count(*) from diversos.diversos where strpos(dv05_obs, '[DFP:${id}]') > 0`));
    const vinculoEc = (id: string) =>
      ec.q(`select coalesce(string_agg(numpre::text, ',' order by versao), '') from dfp_integracao.vinculo where documento_id = '${id}'`);
    const valorArrecad = (numpre: string) =>
      ec.q(`select coalesce(round(sum(k00_valor)::numeric, 2)::text, '0') from caixa.arrecad where k00_numpre = ${numpre}`);
    const processoSei = async (id: string) => {
      const p = (await seiDoc(id)).processo;
      return { protocolo: p?.protocolo as string, sim: sim.estado.processos[p?.protocolo] };
    };
    /** descrições dos andamentos (tarefa 65) e tarefas do processo no simulador */
    let pendE11: J | null = null;
    const andamentos = (prot: string) => (sim.estado.processos[prot]?.andamentos ?? []).map((x) => `${x.IdTarefa}:${x.Descricao}`);
    const chamadas = (op: string) => sim.estado.chamadas.filter((c) => c.operacao === op && c.resultado === "OK").length;

    // ------------------------------------------------------------------ auto emitido, assinado e cientificado por AR
    /** emissão (retroagida) + assinatura conferida (gatilhos: ato ao SEI) + ciência por AR + comprovante no SEI */
    const lavrar = async (
      id: string,
      seq: number,
      o: { razao?: string; doc?: string; nat?: "PJ" | "PF"; valor?: number; emitido?: number; ciencia?: number; demanda?: string } = {},
    ) => {
      const razao = o.razao ?? "Comercio de Teste DFP Ltda", doc = o.doc ?? "99000001000101", nat = o.nat ?? "PJ";
      const emitido = o.emitido ?? 70, cien = o.ciencia ?? 60;
      await b.q(
        `select teste_j.auto('${id}', ${seq}, '${razao}', '${doc}', '${nat}', ${o.valor ?? 1234.56}, ${emitido}, ${o.demanda ? `'${o.demanda}'` : "null"})`,
      );
      const pdf = pdfFicticio(2600 + seq % 97, seq);
      const path = `niteroi-rj/fj/${id}-assinado.pdf`;
      b.arquivos.set(path, pdf);
      await b.q(sqlAssinar(id, path, await sha256(pdf), emitido));
      await cienciaAR(b, id, cien, nat === "PF" ? { titular: razao, pf: true } : {});
      return { pdf };
    };

    try {
      // ================================================================== preparação: conectores (o que a TI e o admin fazem)
      await t.step("preparação: e-Cidade homologado (lançamento real) e SEI LESTE em PULL com contrato do WSDL conferido e homologado", async () => {
        await liberarEcidade(b, a);
        await prepararSei(b, a, "processo_da_demanda_ou_novo"); // padrão do SEI LESTE: processo da demanda, senão um novo
        const cs = await b.json<J[]>(
          `select jsonb_agg(jsonb_build_object('id', id, 'modo', modo, 'ativo', ativo) order by id) from public.dfp_conectores where ativo and tenant_id = 'niteroi-rj' and sistema in ('ECIDADE', 'SEI')`,
        );
        assertEquals(cs, [{ id: CON_EC, modo: "PULL", ativo: true }, { id: CON_SEI, modo: "PULL", ativo: true }]);
      });

      // ================================================================== F1
      let f1Numpre = "";
      let f1Prot = "";
      await t.step(
        "F1 (a) auto PF assinado → SEI: processo novo (restrito + Informação Pessoal), ato com o PDF exato; AR → andamento de ciência e comprovante",
        async () => {
          const { pdf } = await lavrar("j_f1", 9101, { razao: PF_NOME, doc: PF_CPF, nat: "PF" });
          const tt = await ciclos(b, a);
          assertEquals(tt.falhas, []);
          const sd = await seiDoc("j_f1");
          const ato = sd.documentos.find((d: J) => d.papel === "ATO");
          const cc = sd.documentos.find((d: J) => d.papel === "COMPROVANTE_CIENCIA");
          assertEquals([ato?.situacao, cc?.situacao], ["INCLUIDO", "INCLUIDO"], JSON.stringify(sd));
          f1Prot = sd.processo.protocolo;
          assertMatch(f1Prot, /^NIT-050133\/\d{6}\/2026$/);
          const p = sim.estado.processos[f1Prot];
          assertEquals([p.NivelAcesso, p.IdHipoteseLegal, p.interessados.length], ["1", "4", 0], "PF: restrito, Informação Pessoal, sem interessado");
          assertEquals(sim.estado.documentos[ato.documento_formatado].md5 !== null, true);
          const { md5Hex } = await import("../../supabase/functions/_shared/sei/md5.ts");
          assertEquals(sim.estado.documentos[ato.documento_formatado].md5, md5Hex(pdf), "o SEI recebeu exatamente o PDF assinado");
          assert(andamentos(f1Prot).some((x) => /^65:DFP Campo: ciência do autuado em .* \(AR \(Correios\)\)/.test(x)), andamentos(f1Prot).join("\n"));
          assertEquals(p.documentos.length, 2, "ato + comprovante de ciência no mesmo processo");
          assertNotMatch(p.Especificacao + JSON.stringify(p.observacoes), /JOANA|Joana|99000000130|990\.000/);
        },
      );

      await t.step(
        "F1 (b) prazo de defesa vence sem defesa → rotina constitui (REVELIA) → auto.definitivo → agente lança no e-Cidade → LANCADO + andamento",
        async () => {
          const s = await situacao("j_f1");
          assertEquals([s.processo.situacao, s.processo.fundamento], ["DEFINITIVO", "REVELIA"], JSON.stringify(s.processo));
          const tt = await ciclos(b, a);
          assertEquals(tt.falhas, []);
          const ev = await evento("j_f1", "auto.definitivo");
          assertEquals([ev?.status, ev?.chave_idempotencia, ev?.sequencia_entidade], ["CONCLUIDO", "niteroi-rj:j_f1:auto.definitivo:v1", 1]);
          const c = await cobranca("j_f1");
          assertEquals([c.situacao, c.origem_atualizacao, Number(c.valor_lancado)], ["LANCADO", "INTEGRACAO", 1234.56]);
          f1Numpre = String(c.numpre);
          assertEquals(await vinculoEc("j_f1"), f1Numpre, "numpre do DFP = vínculo do pacote no e-Cidade");
          assertEquals(await diversos("j_f1"), 1);
          assertEquals(await valorArrecad(f1Numpre), "1234.56");
          assertEquals(
            await ec.q(`select z.z01_cgccpf from caixa.arrenumcgm n join protocolo.cgm z on z.z01_numcgm = n.k00_numcgm where n.k00_numpre = ${f1Numpre}`),
            PF_CPF,
            "débito no CGM do autuado",
          );
          const vi = (await integracoes("j_f1")).vinculos.find((x: J) => x.sistema === "ECIDADE");
          assertEquals([vi?.chave_externa, vi?.situacao_externa, vi?.ativo], [f1Numpre, "LANCADO", true]);
          assert(andamentos(f1Prot).some((x) => x.includes(`lançado no tributário (débito nº ${f1Numpre}`)), andamentos(f1Prot).join("\n"));
          assertEquals((await integracoes("j_f1")).pendencias, [], "nenhuma pendência aberta");
        },
      );

      await t.step("F1 (c) Fazenda recebe o pagamento → varredura do agente → PAGO no DFP → andamento 'pago' e concluirProcesso no SEI", async () => {
        await ec.q(`select dfp_integracao_teste.fc_teste_pagar(${f1Numpre})`);
        a.agente.agendarVarredura();
        await ciclos(b, a);
        const c = await cobranca("j_f1");
        assertEquals([c.situacao, c.pagamento?.data], ["PAGO", dataLocal(0)], JSON.stringify(c));
        const and = andamentos(f1Prot);
        assert(and.some((x) => /^65:DFP Campo: pago em /.test(x)), and.join("\n"));
        assert(and.some((x) => x.startsWith("28:")), "conclusão do processo (tarefa 28)");
        assertEquals(sim.estado.processos[f1Prot].abertoEm, [], "processo concluído na unidade");
        const cmd = await b.json<J>(`select to_jsonb(c) from public.dfp_sei_comandos c where documento_id = 'j_f1' and acao = 'processo_concluir'`);
        assertEquals(cmd?.situacao, "CONCLUIDO", JSON.stringify(cmd));
        // varredura de novo: sem mudança, nada é reenviado (PAGO é terminal)
        const n = await b.q(`select count(*) from public.dfp_eventos_entrada where entidade_id = 'j_f1'`);
        a.agente.agendarVarredura();
        await ciclos(b, a);
        assertEquals(await b.q(`select count(*) from public.dfp_eventos_entrada where entidade_id = 'j_f1'`), n);
        linha(`F1: ${f1Prot}, numpre ${f1Numpre}, ${and.length} andamentos no SEI`);
      });

      await t.step(
        "F1 (d) anexação: auto de uma fiscalização que já tem processo no SEI (denúncia da Ouvidoria) → incluirDocumento no processo da demanda, sem abrir outro; pago, o processo compartilhado NÃO é concluído",
        async () => {
          const den = sim.criarProcesso({
            especificacao: "Denúncia de ocupação irregular do passeio (fictícia)",
            interessados: [{ Nome: "MARIA RECLAMANTE FICTICIA", Cpf: "52998224725", Cnpj: null }],
          });
          await b.q(
            `select teste_j.demanda('dem_jf1d', 'Comercio de Teste DFP Ltda'); update public.dfp_demandas set referencia_sei = '${den.protocolo}' where id = 'dem_jf1d'`,
          );
          const ger = chamadas("gerarProcedimento");
          await lavrar("j_f1d", 9106, { demanda: "dem_jf1d" });
          await ciclos(b, a);
          assertEquals(chamadas("gerarProcedimento"), ger, "nenhum processo novo");
          const sd = await seiDoc("j_f1d");
          assertEquals([sd.processo?.protocolo, sd.processo?.origem], [den.protocolo, "DEMANDA"], JSON.stringify(sd.processo));
          assertEquals(sd.documentos.map((d: J) => `${d.papel}:${d.situacao}`), ["ATO:INCLUIDO", "COMPROVANTE_CIENCIA:INCLUIDO"]);
          assertEquals(sim.estado.processos[den.protocolo].documentos.length, 2, "ato e comprovante anexados ao processo da denúncia");
          const np = String((await cobranca("j_f1d")).numpre);
          assertEquals((await cobranca("j_f1d")).situacao, "LANCADO");
          await ec.q(`select dfp_integracao_teste.fc_teste_pagar(${np})`);
          a.agente.agendarVarredura();
          await ciclos(b, a);
          assertEquals((await cobranca("j_f1d")).situacao, "PAGO");
          const and = andamentos(den.protocolo);
          assert(and.some((x) => /pago em/.test(x)), and.join("\n"));
          assert(!and.some((x) => x.startsWith("28:")), "processo da demanda (compartilhado) não é concluído pelo DFP");
          assert(sim.estado.processos[den.protocolo].abertoEm.includes("110000001"));
          assertEquals(await b.q(`select count(*) from public.dfp_sei_comandos where documento_id = 'j_f1d' and acao = 'processo_concluir'`), "0");
          linha(`F1d: anexado a ${den.protocolo} (Ouvidoria); pago sem concluir o processo compartilhado`);
        },
      );

      // ================================================================== idempotência fiel (E11 + §7.9)
      await t.step(
        "idempotência: retornos perdidos na rede + agente reinstalado (diário perdido) → e-Cidade reentregue sem duplicar; SEI vira INCERTO e não repete",
        async () => {
          await lavrar("j_e11", 9111, { razao: "Outra Empresa Ficticia SA", doc: "99000002000148" });
          // a rede da prefeitura perde TODOS os retornos deste auto (o DFP nunca os recebe)
          ic.antes = (rota, _q, corpo) => rota === "/integracao-retorno" && corpo.includes('"id":"j_e11"') ? new Response("gateway", { status: 503 }) : null;
          const dir = await Deno.makeTempDir({ prefix: "dfp-j-e11-" });
          const perdido = await novoAgente({ dfpUrl: srv.url, ecidadeDb: ec.db, sei: true, dir, fetchSei: fetchSeiGravando(soap) });
          await ciclos(b, perdido, { n: 3 });
          const ger = sim.estado.chamadas.filter((c) => c.operacao === "gerarProcedimento" && c.resultado === "OK").length;
          assertEquals(await diversos("j_e11"), 1, "o e-Cidade gravou o débito");
          const procs = () => Object.values(sim.estado.processos).filter((p) => p.observacoes.some((o) => o.Descricao.includes("doc=j_e11]")));
          assertEquals(procs().length, 1, "o SEI criou o processo");
          assertEquals([(await evento("j_e11", "auto.definitivo"))?.status, (await evento("j_e11", "sei.documento_registrar"))?.status], [
            "ENTREGUE",
            "ENTREGUE",
          ]);
          const numpre1 = await vinculoEc("j_e11");
          // o servidor do agente é reinstalado: diário perdido
          await perdido.abortar();
          await Deno.remove(dir, { recursive: true });
          ic.antes = undefined;
          // 27 h depois a rotina do DFP (E11): o lançamento volta à fila (e-Cidade é idempotente pela chave); o SEI vira INCERTO
          await b.q(`update public.dfp_eventos_saida set entregue_em = now() - interval '27 hours' where entidade_id = 'j_e11' and status = 'ENTREGUE'`);
          await b.q(`select public.dfp_srv_integracao_rotina()::text`);
          assertEquals([(await evento("j_e11", "auto.definitivo"))?.status, (await evento("j_e11", "sei.documento_registrar"))?.status], [
            "PENDENTE",
            "INCERTO",
          ]);
          const pend = (await integracoes("j_e11")).pendencias.map((p: J) => p.tipo);
          assert(pend.includes("SEI_INCERTO"), JSON.stringify(pend));
          await ciclos(b, a);
          assertEquals((await evento("j_e11", "auto.definitivo"))?.status, "CONCLUIDO");
          assertEquals(await diversos("j_e11"), 1, "reentrega sem duplicar o débito");
          const c = await cobranca("j_e11");
          assertEquals([c.situacao, String(c.numpre)], ["LANCADO", numpre1], "mesmo numpre (ja_existia)");
          assert(a.linhas.some((l) => /"ja_existia":true/.test(l)), "o pacote respondeu ja_existia=true");
          assertEquals(procs().length, 1, "SEI: a escrita incerta nunca é repetida sozinha");
          assertEquals(sim.estado.chamadas.filter((x) => x.operacao === "gerarProcedimento" && x.resultado === "OK").length, ger);
          // a chefia localiza o processo no SEI e informa o protocolo (sem o marcador na pendência — DEFEITO-J-1 —, pelo número do
          // auto na especificação do processo); o resto do SEI anda
          const p = (await b.json<J[]>(
            `select jsonb_agg(to_jsonb(p)) from public.dfp_integracao_pendencias p where documento_id = 'j_e11' and tipo = 'SEI_INCERTO' and status = 'ABERTA'`,
          ))[0];
          pendE11 = { mensagem: p.mensagem, detalhe: p.detalhe, sei: (await seiDoc("j_e11")).documentos.find((d: J) => d.papel === "ATO")?.situacao };
          assertEquals(procs().filter((x) => x.Especificacao.includes("AI-2026-9111")).length, 1, "o número do auto está na especificação do processo");
          const r = await comoUsuario(
            b,
            UID.admin,
            `public.dfp_admin_resolver_pendencia(${p.id}, 'INFORMAR_PROTOCOLO_SEI', '{"protocolo": "${procs()[0].ProcedimentoFormatado}"}')`,
          );
          assertEquals(r.status, "RESOLVIDA", JSON.stringify(r));
          await ciclos(b, a);
          const sd = await seiDoc("j_e11");
          assertEquals(
            sd.documentos.map((d: J) => `${d.papel}:${d.situacao}`).sort(),
            ["ATO:INCLUIDO", "COMPROVANTE_CIENCIA:INCLUIDO"],
            JSON.stringify(sd.documentos),
          );
          assertEquals(procs().length, 1);
          assertEquals(procs()[0].documentos.length, 2, "ato (1x) + comprovante (1x) no único processo");
          assert(andamentos(procs()[0].ProcedimentoFormatado).some((x) => x.includes("lançado no tributário")), "o andamento do lançamento chegou ao processo");
          linha(`idempotência: numpre ${numpre1} reentregue sem duplicar; ${procs()[0].ProcedimentoFormatado} único`);
        },
      );

      await t.step({
        name:
          "DEFEITO-J-1 (P3, corrigido) SEI_INCERTO aberto pela rotina (E11: agente sem retorno em 26 h) traz o marcador [DFP tenant=… doc=…] na mensagem e no detalhe",
        fn() {
          // esperado (RETAGUARDA §2.1, pedido G → A; síntese §7.9): mensagem e detalhe com o marcador gravado na Observacao do
          // processo — o mesmo texto do caminho do retorno sei.operacao_incerta (app.integracao_aplicar_sei)
          assertEquals(pendE11?.sei, "INCERTO");
          assertMatch(String(pendE11?.mensagem), /\[DFP tenant=niteroi-rj doc=j_e11\]/, JSON.stringify(pendE11));
          assertEquals(pendE11?.detalhe?.marcador, "[DFP tenant=niteroi-rj doc=j_e11]", JSON.stringify(pendE11));
        },
      });

      // ================================================================== F2
      let f2Numpre = "";
      let f2Prot = "";
      await t.step(
        "F2 (a) defesa tempestiva (suspende) → SEI: andamento + envio à unidade julgadora; IMPROCEDENTE → ciência da decisão → prazo recursal → DEFINITIVO (SEM_RECURSO)",
        async () => {
          await lavrar("j_f2", 9102, { valor: 2000 });
          const d = await comoUsuario(b, UID.coord, `public.dfp_contencioso_registrar('j_f2', 'DEF-J2/2026', '${dataLocal(-45)}'::date)`);
          assertEquals([d.tempestiva, d.exigibilidade_suspensa], [true, true], JSON.stringify(d));
          await ciclos(b, a);
          assertEquals((await situacao("j_f2")).processo.situacao, "SUSPENSO");
          assertEquals((await cobranca("j_f2")).situacao, undefined, "nada constituído com a defesa em análise");
          f2Prot = (await processoSei("j_f2")).protocolo;
          const and = andamentos(f2Prot);
          assert(and.some((x) => /^65:DFP Campo: defesa \(1ª instância\) protocolada em .* sob o nº DEF-J2\/2026/.test(x)), and.join("\n"));
          assert(and.some((x) => x.startsWith("32:")) && and.some((x) => x.startsWith("48:")), "processo remetido e recebido na unidade julgadora");
          assert(sim.estado.processos[f2Prot].abertoEm.includes("110000002"), "aberto na Junta de 1ª instância");
          // decisão (autoridade de 1ª instância) e ciência da decisão por AR (datas retroagidas na carga)
          const dec = await comoUsuario(
            b,
            UID.coord,
            `public.dfp_contencioso_decidir('${d.id}'::uuid, 'IMPROCEDENTE', 'Defesa improcedente: infração comprovada por fotos e relatório (ficticio).', null, null)`,
          );
          assertEquals(dec.status, "IMPROCEDENTE");
          await b.q(`update public.dfp_contencioso set decidido_em = now() - interval '40 days' where id = '${d.id}'`);
          assertEquals((await situacao("j_f2")).processo.situacao, "DECIDIDO_1A", "sem ciência da decisão nunca é definitivo (A1)");
          const cd = await comoUsuario(b, UID.coord, `public.dfp_contencioso_ciencia_decisao('${d.id}'::uuid, '${dataLocal(-35)}'::date, 'AR')`);
          assert(cd.prazo_recurso_vencimento < dataLocal(0), JSON.stringify(cd));
          const s = await situacao("j_f2");
          assertEquals([s.processo.situacao, s.processo.fundamento], ["DEFINITIVO", "SEM_RECURSO"], JSON.stringify(s.processo));
        },
      );

      await t.step(
        "F2 (b) rotina → lançado no e-Cidade → inscrição em dívida + CDA → DIVIDA_ATIVA → ajuizamento → EXECUCAO_FISCAL (processo do foro); andamentos no SEI",
        async () => {
          await ciclos(b, a);
          let c = await cobranca("j_f2");
          assertEquals([c.situacao, Number(c.valor_lancado)], ["LANCADO", 2000], JSON.stringify(c));
          f2Numpre = String(c.numpre);
          assertEquals(await valorArrecad(f2Numpre), "2000.00");
          const k = (await situacao("j_f2")).constituicoes;
          assertEquals([k.length, k[0].fundamento, Number(k[0].valor)], [1, "SEM_RECURSO", 2000]);
          const coddiv = await ec.q(`select dfp_integracao_teste.fc_teste_inscrever_divida(${f2Numpre})`);
          const cda = await ec.q(`select dfp_integracao_teste.fc_teste_emitir_cda(${coddiv})`);
          a.agente.agendarVarredura();
          await ciclos(b, a);
          c = await cobranca("j_f2");
          assertEquals([c.situacao, String(c.divida?.coddiv), String(c.numero_cda)], ["DIVIDA_ATIVA", coddiv, cda], JSON.stringify(c));
          await ec.q(`select dfp_integracao_teste.fc_teste_ajuizar(${coddiv}, '0001234-56.2026.8.19.0002')`);
          a.agente.agendarVarredura();
          await ciclos(b, a);
          c = await cobranca("j_f2");
          assertEquals([c.situacao, c.execucao?.processo_foro], ["EXECUCAO_FISCAL", "0001234-56.2026.8.19.0002"], JSON.stringify(c));
          const and = andamentos(f2Prot);
          for (
            const re of [
              /decisão de 1ª instância \(improcedente\)/,
              /ciência da decisão de 1ª instância/,
              /lançado no tributário/,
              /inscrito em dívida ativa — CDA nº/,
              /ajuizada execução fiscal — processo 0001234-56/,
            ]
          ) {
            assert(and.some((x) => re.test(x)), `${re} em\n${and.join("\n")}`);
          }
          assert(!and.some((x) => x.startsWith("28:")), "dívida em execução: o processo continua aberto");
          linha(`F2: ${f2Prot}, numpre ${f2Numpre} → dívida ${coddiv}, CDA ${cda} → execução fiscal`);
        },
      );

      // ================================================================== F3
      await t.step(
        "F3 decisão PARCIAL (valor reduzido) → ciência → definitivo → débito lançado com o valor resultante → parcelado → todas as parcelas pagas → PAGO + conclusão",
        async () => {
          await lavrar("j_f3", 9103, { razao: "Outra Empresa Ficticia SA", doc: "99000002000148", valor: 1800 });
          const d = await comoUsuario(b, UID.coord, `public.dfp_contencioso_registrar('j_f3', 'DEF-J3/2026', '${dataLocal(-45)}'::date)`);
          assertEquals(d.tempestiva, true);
          const dec = await comoUsuario(
            b,
            UID.coord,
            `public.dfp_contencioso_decidir('${d.id}'::uuid, 'PARCIAL', 'Parcialmente procedente: reduz a multa pela metade (ficticio).', 900.00, null)`,
          );
          assertEquals([dec.status, Number(dec.valor_resultante)], ["PARCIAL", 900]);
          await b.q(`update public.dfp_contencioso set decidido_em = now() - interval '40 days' where id = '${d.id}'`);
          await comoUsuario(b, UID.coord, `public.dfp_contencioso_ciencia_decisao('${d.id}'::uuid, '${dataLocal(-35)}'::date, 'PESSOAL')`);
          await ciclos(b, a);
          let c = await cobranca("j_f3");
          assertEquals([c.situacao, Number(c.valor_lancado)], ["LANCADO", 900], JSON.stringify(c));
          const np = String(c.numpre);
          assertEquals(await valorArrecad(np), "900.00", "e-Cidade: débito com o valor da decisão");
          const ev = await b.json<J>(`select payload from public.dfp_eventos_saida where entidade_id = 'j_f3' and evento_tipo = 'auto.definitivo'`);
          assertEquals(Number(ev.valor?.definitivo), 900);
          const parcel = await ec.q(`select dfp_integracao_teste.fc_teste_parcelar(${np}, 3)`);
          a.agente.agendarVarredura();
          await ciclos(b, a);
          assertEquals((await cobranca("j_f3")).situacao, "PARCELADO");
          const npTermo = await ec.q(`select v07_numpre from divida.termo where v07_parcel = ${parcel}`);
          await ec.q(`select dfp_integracao_teste.fc_teste_pagar(${npTermo})`);
          a.agente.agendarVarredura();
          await ciclos(b, a);
          c = await cobranca("j_f3");
          assertEquals(c.situacao, "PAGO", JSON.stringify(c));
          const prot = (await processoSei("j_f3")).protocolo;
          const and = andamentos(prot);
          assert(
            and.some((x) => x.includes("decisão de 1ª instância (parcialmente procedente)")) && and.some((x) => x.includes("débito parcelado")) &&
              and.some((x) => /pago/.test(x)) && and.some((x) => x.startsWith("28:")),
            and.join("\n"),
          );
          linha(`F3: valor 1800,00 → decisão 900,00 → numpre ${np} → termo ${parcel} → PAGO; ${prot} concluído`);
        },
      );

      // ================================================================== F4
      await t.step(
        "F4 recurso conhecido de ofício e PROVIDO depois do lançamento → auto.cancelamento_solicitado → cancelamento oficial no e-Cidade (cancdebitos) → EXTINTO; SEI concluído",
        async () => {
          await lavrar("j_f4", 9104);
          await ciclos(b, a);
          assertEquals((await cobranca("j_f4")).situacao, "LANCADO");
          const np = String((await cobranca("j_f4")).numpre);
          const d = await comoUsuario(b, UID.coord, `public.dfp_contencioso_registrar('j_f4', 'REC-J4/2026', '${dataLocal(0)}'::date)`);
          assertEquals(d.tempestiva, false, "depois do lançamento a defesa é intempestiva por construção");
          const dec = await comoUsuario(
            b,
            UID.coord,
            `public.dfp_contencioso_decidir('${d.id}'::uuid, 'PROCEDENTE', 'Conhecido de ofício: auto nulo por erro de enquadramento (ficticio).', null, null)`,
          );
          assertEquals(dec.cobranca?.acao, "SOLICITADO", JSON.stringify(dec));
          await ciclos(b, a);
          const ev = await evento("j_f4", "auto.cancelamento_solicitado");
          assertEquals([ev?.status, ev?.sequencia_entidade], ["CONCLUIDO", 2], "cancelamento depois do lançamento, na ordem do documento");
          const c = await cobranca("j_f4");
          assertEquals([c.situacao, c.extinto_motivo, c.cancelamento?.estado], ["EXTINTO", "CANCELADO", "CONCLUIDO"], JSON.stringify(c));
          assertEquals(await ec.q(`select count(*) from caixa.arrecad where k00_numpre = ${np}`), "0");
          assertEquals(await ec.q(`select count(*) from caixa.arrecant where k00_numpre = ${np}`), "1");
          assertEquals(await ec.q(`select count(*) from caixa.cancdebitosreg where k21_numpre = ${np}`), "1", "trilha oficial cancdebitos");
          assertEquals(await diversos("j_f4"), 1, "o diverso é preservado");
          const vi = (await integracoes("j_f4")).vinculos.find((x: J) => x.sistema === "ECIDADE");
          assertEquals(vi?.ativo, false, "vínculo inativo");
          assertEquals((await situacao("j_f4")).constituicoes[0].anulada_em !== null, true, "constituição anulada");
          const prot = (await processoSei("j_f4")).protocolo;
          const and = andamentos(prot);
          assert(
            and.some((x) => x.includes("decisão de 1ª instância (procedente)")) && and.some((x) => x.includes("crédito extinto (cancelado)")) &&
              and.some((x) => x.startsWith("28:")),
            and.join("\n"),
          );
          linha(`F4: numpre ${np} cancelado (cancdebitos) → EXTINTO; ${prot} concluído`);
        },
      );

      await t.step(
        "F4 (b) decisão PARCIAL de ofício depois do lançamento → cancelamento por substituição + auto.definitivo v2 com o valor novo (§3.6)",
        async () => {
          await lavrar("j_f4b", 9105, { razao: "Outra Empresa Ficticia SA", doc: "99000002000148", valor: 1500 });
          await ciclos(b, a);
          const np1 = String((await cobranca("j_f4b")).numpre);
          const d = await comoUsuario(b, UID.coord, `public.dfp_contencioso_registrar('j_f4b', 'REC-J4B/2026', '${dataLocal(0)}'::date)`);
          const dec = await comoUsuario(
            b,
            UID.coord,
            `public.dfp_contencioso_decidir('${d.id}'::uuid, 'PARCIAL', 'Conhecido de ofício: multa reduzida por atenuante (ficticio).', 600.00, null)`,
          );
          assertEquals(dec.cobranca?.acao, "SOLICITADO", JSON.stringify(dec));
          await ciclos(b, a);
          const c = await cobranca("j_f4b");
          assertEquals([c.situacao, c.versao_constituicao, Number(c.valor_lancado)], ["LANCADO", 2, 600], JSON.stringify(c));
          const np2 = String(c.numpre);
          assert(np2 !== np1, "débito novo");
          assertEquals(await vinculoEc("j_f4b"), `${np1},${np2}`, "dois vínculos no pacote (v1 cancelado, v2 ativo)");
          assertEquals([await valorArrecad(np1), await valorArrecad(np2)], ["0", "600.00"]);
          assertEquals(await ec.q(`select count(*) from caixa.cancdebitosreg where k21_numpre = ${np1}`), "1");
          assertEquals(await diversos("j_f4b"), 2, "um diverso por versão (o cancelado é preservado)");
          const evs = await b.json<string[]>(
            `select jsonb_agg(evento_tipo || ':' || sequencia_entidade || ':' || status order by sequencia_entidade) from public.dfp_eventos_saida
                                        where entidade_id = 'j_f4b' and evento_tipo in ('auto.definitivo', 'auto.cancelamento_solicitado')`,
          );
          assertEquals(evs, ["auto.definitivo:1:CONCLUIDO", "auto.cancelamento_solicitado:2:CONCLUIDO", "auto.definitivo:3:CONCLUIDO"]);
          linha(`F4b: numpre ${np1} (1500,00) cancelado → v2 numpre ${np2} (600,00)`);
        },
      );

      // ================================================================== privacidade e contrato
      await t.step(
        "privacidade: nenhum envelope, pedido SOAP ou log leva dado pessoal proibido; SEI sem CPF/nome de PF/domicílio; envelopes e retornos no contrato v2",
        async () => {
          const { validarEnvelopeSaida, validarRetorno } = await import("../../supabase/functions/_shared/integracao/contrato.ts");
          const r = conferirPrivacidade(cap.envelopes, [], SO_SEI);
          assert(r.envelopes >= 30, `envelopes conferidos: ${r.envelopes}`);
          for (const e of cap.envelopes) assert(validarEnvelopeSaida(e).ok, `${e.evento}: ${JSON.stringify(validarEnvelopeSaida(e).erros)}`);
          // o e-Cidade recebe identificação do sujeito passivo (necessária ao CGM), nunca contatos nem relato
          const ecs = cap.envelopes.filter((e) => e.evento === "auto.definitivo");
          assert(ecs.some((e) => e.dados?.sujeito_passivo?.cpf_cnpj === PF_CPF), "o lançamento leva o CPF do autuado (necessário ao CGM)");
          let n = 0;
          for (const x of srv.pedidos.filter((p) => p.rota === "/integracao-retorno")) {
            const env = JSON.parse(x.corpo);
            validarRetorno(String(env.evento).startsWith("sei.") ? "SEI" : "ECIDADE", env);
            for (const v of VALORES_PROIBIDOS) assert(!x.corpo.includes(v), `retorno com ${v}`);
            n++;
          }
          assert(n >= 30, `retornos: ${n}`);
          assert(soap.length >= 20, `pedidos SOAP: ${soap.length}`);
          for (const x of soap) {
            for (const v of [...VALORES_PROIBIDOS, ...SO_SEI]) assert(!x.includes(v), `pedido SOAP com "${v}"`);
          }
          for (const l of agentes.flatMap((x) => x.linhas)) {
            for (const v of [...VALORES_PROIBIDOS, PF_CPF, PF_NOME, "99000001000101", "99000002000148"]) {
              assert(!l.includes(v), `log com "${v}": ${l.slice(0, 160)}`);
            }
          }
          linha(
            `privacidade: ${r.envelopes} envelopes, ${n} retornos, ${soap.length} pedidos SOAP, ${
              agentes.flatMap((x) => x.linhas).length
            } linhas de log conferidos`,
          );
        },
      );
    } finally {
      for (const x of agentes) await x.fechar().catch(() => {});
      await pararSim();
      await srv.parar();
      await droparDfp(b);
      await ec.dropar();
      linha(`fluxos: ${((Date.now() - t0) / 1000).toFixed(1)} s`);
    }
  },
});
