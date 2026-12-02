// Ponta a ponta do modo DIRETO com o BANCO REAL (migrações A + B + C) + Edge Function sei-direto + simulador do SEI:
// o banco monta os comandos (gatilhos da C), a função executa no "SEI" e os retornos voltam pelas RPCs de serviço.
// Só roda com DFP_SEI_TEST_DB (banco clonado do gerado por supabase/tests/rodar_testes.sh):
//   bash tests/sei/rodar_integracao_banco.sh
// Porta 8825. A URL do conector é https fictícia (o modo DIRETO exige https); o fetch do teste a desvia para o simulador.
import { assert, assertEquals, assertMatch, assertNotMatch } from "jsr:@std/assert@1";
import { REFERENCIA_USADO_SHA256 } from "../../supabase/functions/_shared/sei/mod.ts";
import { tratar } from "../../supabase/functions/sei-direto/index.ts";
import { BancoTeste } from "./_banco.ts";
import { CHAVE, comSimulador, pdfFicticio, sha256 } from "./_apoio.ts";

const DB = Deno.env.get("DFP_SEI_TEST_DB") ?? "";
const P = 8825;
const HOST = "https://sei-leste.exemplo.test";
const ADMIN = "11111111-1111-1111-1111-111111111111";
const FISCAL = "33333333-3333-3333-3333-333333333333";
const SEGREDO = "segredo-cron-ficticio-integracao-0001";
const CON = "con_g_sei";

const CONFIG = {
  instancia_nome: "SEI LESTE (simulado)", instancia_operador: "ESTADO_RJ_SETD_PRODERJ",
  url_ws: `${HOST}/sei/ws/SeiWS.php`, url_wsdl: `${HOST}/sei/controlador_ws.php?servico=sei`,
  orgao: { sigla: "NIT", id_orgao: "11" }, servico: "DFP_NIT", sigla_sistema: "DFP",
  numeracao: { preset: "SEI_LESTE" },
  unidade_geradora: { id: "110000001", sigla: "NIT/SMF/FIPO" }, unidades_destino: { julgamento_1a: { id: "110000002" } },
  series: { "AUTO DE INFRAÇÃO": "501", "INTIMAÇÃO": "502", "NOTIFICAÇÃO": "503", "TERMO DE ORIENTAÇÃO": "504", "COMPROVANTE_CIENCIA": "505" },
  tipos_procedimento: { "AUTO DE INFRAÇÃO": "100", "INTIMAÇÃO": "101", "NOTIFICAÇÃO": "102", "TERMO DE ORIENTAÇÃO": "103" },
  assuntos: [{ codigo: "01.02" }],
  hipoteses: { PF: { id: "4", nome: "Informação Pessoal" }, PJ: { id: "30", nome: "Documento Preparatório" } },
  granularidade_processo: "processo_da_demanda_ou_novo",
};

Deno.test({
  name: "integração DIRETO (banco A+B+C + sei-direto + simulador): descoberta S1/S13, envio §7.5, ciência, consulta D7, S05, S04, S06 e WSDL alterado",
  ignore: !DB,
  sanitizeOps: false,
  sanitizeResources: false,
  fn: async (t) => {
    Deno.env.set("DFP_CRON_SECRET", SEGREDO);
    const b = new BancoTeste(DB);
    const armazenamento = new Map<string, Uint8Array>();
    await comSimulador(P, async (a) => {
      const fetchSim: typeof fetch = (u, init) => fetch(String(u).replace(HOST, a.url), init);
      let tempoLimite = 4000;
      const avisos: Record<string, unknown>[] = [];
      const rodar = async () => {
        const r = await tratar(new Request("http://localhost/sei-direto", { method: "POST", headers: { "x-dfp-cron-secret": SEGREDO }, body: "" }),
          b.admin(armazenamento), { fetch: fetchSim, esperaReconciliacaoMs: 0, tempoLimiteSeiMs: tempoLimite, log: (l) => { if (l.aviso) avisos.push(l); } });
        assertEquals(r.status, 200);
        const j = await r.json();
        // contrato v2 nos dois lados: nenhum comando do banco recusado pelo esquema e nenhum retorno fora do esquema
        assertEquals(j.resumos.reduce((n: number, x: Record<string, number>) => n + x.recusados, 0), 0, `envelope do banco recusado: ${JSON.stringify(j)}`);
        assertEquals(avisos.filter((x) => x.aviso === "retorno fora do esquema v2"), [], "retorno do executor fora do esquema v2");
        return j;
      };
      const assinar = async (id: string, pdf: Uint8Array) => {
        const path = `niteroi-rj/g/${id}-assinado.pdf`;
        armazenamento.set(path, pdf);
        await b.sql(`update public.dfp_documentos set pdf_assinado_path = '${path}', hash_pdf_assinado_sha256 = '${await sha256(pdf)}', assinatura_status = 'VALIDA',
          assinatura_meio = 'ICP', assinatura_assinante = 'FISCAL A', assinatura_data = now(), status_doc = 'ASSINADO', entrega_situacao = 'PRONTO_PARA_ENTREGA' where id = '${id}'`);
      };
      const evento = (doc: string, tipo: string) =>
        b.json<Record<string, unknown>>(`select to_jsonb(e) - 'payload' from public.dfp_eventos_saida e where e.entidade_id = '${doc}' and e.evento_tipo = '${tipo}' order by e.id desc limit 1`);

      let processoPrevio = "";
      await t.step("preparação: documentos de teste e conector SEI DIRETO (escrita bloqueada até o teste de contrato — S1)", async () => {
        processoPrevio = a.sim.criarProcesso({ especificacao: "Denúncia de ocupação do passeio (fictícia)" }).protocolo;
        await b.sql(`update public.dfp_conectores set ativo = false where sistema = 'SEI' and ativo`);
        await b.sql(`set session_replication_role = replica;
          insert into public.dfp_documentos (id, tenant_id, tipo, ano, seq_num, numero_doc, codigo_verificacao, status_doc, fiscal_id, fiscal_nome, fiscal_matricula,
                 razao_social, cnpj, inscricao, endereco, data_fato, emitido_em, payload, entrega_situacao, pdf_path, hash_pdf_sha256, sujeito_natureza, prazo_dias)
          select x.id, 'niteroi-rj', x.tipo, 2026, x.seq, x.num, 'GSEI' || x.seq, 'EMITIDO', 'u_fa', 'FISCAL', '1001', x.razao, x.doc, '', 'Rua do Simulador, ' || x.seq,
                 current_date - 3, now() - interval '3 days', x.payload::jsonb, 'AGUARDANDO_ASSINATURA', 'niteroi-rj/g/' || x.num || '.pdf',
                 encode(sha256(convert_to(x.id, 'UTF8')), 'hex'), x.nat, 30
            from (values ('g_pf', 'AUTO DE INFRAÇÃO', 7101, 'AI-2026-7101', 'Jose Ficticio da Silva', '11144477735', 'PF', '{}'),
                         ('g_inc', 'AUTO DE INFRAÇÃO', 7102, 'AI-2026-7102', 'Incerto Ltda', '71020000000172', 'PJ', '{}'),
                         ('g_rec', 'AUTO DE INFRAÇÃO', 7103, 'AI-2026-7103', 'Reconcilia Ltda', '71030000000173', 'PJ', '{"processo": "${processoPrevio}"}'),
                         ('g_antes', 'AUTO DE INFRAÇÃO', 7106, 'AI-2026-7106', 'Antes Ltda', '71060000000176', 'PJ', '{}'),
                         ('g_g1', 'AUTO DE INFRAÇÃO', 7107, 'AI-2026-7107', 'Bloco Ltda', '71070000000177', 'PJ', '{"relato": "Mesas e cadeiras no passeio (fictício)", "multa": "R$ 1.000,00"}'),
                         ('g_ace', 'AUTO DE INFRAÇÃO', 7104, 'AI-2026-7104', 'Acesso Ltda', '71040000000174', 'PJ', '{}'),
                         ('g_wsdl', 'AUTO DE INFRAÇÃO', 7105, 'AI-2026-7105', 'Wsdl Ltda', '71050000000175', 'PJ', '{}')) x(id, tipo, seq, num, razao, doc, nat, payload)
           on conflict (id) do nothing;
          set session_replication_role = origin; select 1`);
        const r = await b.comoUsuario<Record<string, unknown>>(ADMIN, `select public.dfp_admin_salvar_conector(${BancoTeste.lit({ id: CON, sistema: "SEI", modo: "DIRETO", nome: "SEI LESTE (direto, simulado)", config: CONFIG })})`);
        assertEquals(r.modo, "DIRETO");
        await b.comoUsuario(ADMIN, `select public.dfp_admin_salvar_chave_sei('${CON}', '${CHAVE}')`);
        const at = await b.comoUsuario<Record<string, unknown>>(ADMIN, `select public.dfp_admin_salvar_conector('{"id": "${CON}", "ativo": true}')`);
        assert(at.ativo === true && JSON.stringify(at.bloqueios_operacao).includes("WSDL"), `escrita bloqueada até o contrato do WSDL: ${JSON.stringify(at)}`);
        await assinar("g_antes", pdfFicticio(2600, 41));
        assertEquals(await b.sql(`select count(*) from public.dfp_eventos_saida where conector_id = '${CON}'`), "0", "antes do contrato: nada na fila (E3/S1)");
        const chave = await b.sql(`select count(*) from public.dfp_conectores where config::text like '%${CHAVE}%'`);
        assertEquals(chave, "0", "a chave nunca fica na config");
      });

      await t.step("Testar e descobrir no SEI real (simulado): WSDL conferido, contrato gravado; só as unidades do órgão NIT (S13)", async () => {
        await b.comoUsuario(ADMIN, `select public.dfp_admin_solicitar_diagnostico('${CON}')`);
        const j = await rodar();
        assertEquals(j.resumos[0].retornos, 1, JSON.stringify(j));
        const cfg = await b.json<Record<string, unknown>>(`select config from public.dfp_conectores where id = '${CON}'`);
        assertEquals(cfg.contrato_wsdl_sha256, REFERENCIA_USADO_SHA256);
        assertEquals(await b.sql(`select app.sei_leitura_liberada(c) from public.dfp_conectores c where id = '${CON}'`), "t");
        const d = await b.comoUsuario<Record<string, unknown>>(ADMIN, `select public.dfp_admin_sei_descoberta('${CON}')`);
        const un = (d.unidades_do_orgao as Record<string, string>[]).map((u) => u.sigla).sort();
        assertEquals(un, ["NIT/PGM/DAT", "NIT/SMF/CRF", "NIT/SMF/FIPO", "NIT/SMF/JUR"]);
        assertEquals(d.outras_unidades, 2, "as de Maricá ficam de fora");
        assertNotMatch(JSON.stringify(d.unidades_do_orgao), /MAR\//);
      });

      await t.step("homologação: escrita liberada; o ato assinado ANTES da homologação não vai sozinho", async () => {
        const h = await b.comoUsuario<Record<string, unknown>>(ADMIN, `select public.dfp_admin_homologar_conector('${CON}', '{"referencia": "Ata 99/2026 (fictícia)", "data": "2026-12-01", "participantes": "SMF, PGM, Controladoria, TI"}')`);
        assertEquals(h.homologado, true, JSON.stringify(h));
        assertEquals(await b.sql(`select app.sei_escrita_liberada(c) from public.dfp_conectores c where id = '${CON}'`), "t");
        assertEquals(await b.sql(`select count(*) from public.dfp_sei_documentos where documento_id = 'g_antes'`), "0");
      });

      let protocolo = "";
      await t.step("S01 ponta a ponta: assinatura → sei.documento_registrar → gerarProcedimento no SEI → processo e documento registrados no DFP", async () => {
        const pdf = pdfFicticio(2900, 42);
        await assinar("g_pf", pdf);
        const ev = await evento("g_pf", "sei.documento_registrar");
        assert(ev && ev.status === "PENDENTE", `comando na fila: ${JSON.stringify(ev)}`);
        const j = await rodar();
        assertEquals(j.resumos[0].erros, []);
        protocolo = await b.sql(`select p.protocolo_formatado || '|' || p.origem || '|' || s.situacao || '|' || s.documento_formatado
          from public.dfp_sei_documentos s join public.dfp_sei_processos p on p.id = s.processo_id where s.documento_id = 'g_pf' and s.papel = 'ATO'`);
        const [prot, origem, sit, df] = protocolo.split("|");
        protocolo = prot;
        assertMatch(prot, /^NIT-050133\/\d{6}\/2026$/);
        assertEquals([origem, sit], ["CRIADO_PELO_DFP", "INCLUIDO"]);
        const sp = a.sim.estado.processos[prot];
        assertEquals([sp.NivelAcesso, sp.IdHipoteseLegal, sp.interessados.length], ["1", "4", 0], "PF: restrito + Informação Pessoal, sem interessado");
        assertNotMatch(sp.Especificacao + JSON.stringify(sp.observacoes), /Jose|111\.?444\.?777/);
        assertEquals(a.sim.estado.documentos[df].md5 !== null, true);
        assertEquals((await evento("g_pf", "sei.documento_registrar"))?.status, "CONCLUIDO");
        assertEquals(await b.sql(`select chave_externa from public.dfp_integracao_vinculos where documento_id = 'g_pf' and sistema = 'SEI' and ativo`), df);
      });

      await t.step("ciência registrada → andamento (tarefa 65, IdOrigem = evento) no processo do SEI; comando concluído", async () => {
        await b.sql(`select teste.dar_ciencia('g_pf', current_date)`);
        const ev = await evento("g_pf", "sei.andamento_lancar");
        assert(ev, "andamento na fila");
        await rodar();
        const and = a.sim.estado.processos[protocolo].andamentos.find((x) => x.IdTarefa === "65");
        assert(and, "andamento no SEI");
        assertEquals(and!.atributos[0].IdOrigem, ev!.evento_uuid);
        assertMatch(and!.Descricao, /ciência do autuado/);
        assertNotMatch(and!.Descricao, /Jose|111\.?444/);
        assertEquals(await b.sql(`select situacao from public.dfp_sei_comandos where documento_id = 'g_pf' and tipo = 'CIENCIA'`), "CONCLUIDO");
      });

      await t.step("D7 importação: o fiscal busca o processo no SEI pelo número; resultado minimizado (só PJ, sem CPF)", async () => {
        const { protocolo: p2 } = a.sim.criarProcesso({
          especificacao: "Denúncia (fictícia) — reclamante CPF 529.982.247-25",
          interessados: [{ Nome: "MARIA RECLAMANTE FICTICIA", Cpf: "52998224725", Cnpj: null }, { Nome: "BAR DO TESTE LTDA", Cpf: null, Cnpj: "11222333000181" }],
        });
        const c = await b.comoUsuario<Record<string, unknown>>(FISCAL, `select public.dfp_sei_consultar_processo('${p2}')`);
        assertEquals(c.status, "PENDENTE");
        await rodar();
        const r = await b.comoUsuario<Record<string, unknown>>(FISCAL, `select public.dfp_sei_consulta_resultado('${c.consulta_id}')`);
        assertEquals(r.status, "CONCLUIDA", JSON.stringify(r));
        const res = r.resultado as Record<string, unknown>;
        assertEquals(res.interessados, [{ nome: "BAR DO TESTE LTDA", cnpj: "11222333000181" }]);
        assertNotMatch(JSON.stringify(r), /529\.?982\.?247|MARIA RECLAMANTE/);
      });

      await t.step("S05 ponta a ponta: gerarProcedimento sem resposta → INCERTO + pendência com o marcador; o operador informa o protocolo", async () => {
        a.sim.falhas.push({ operacao: "gerarProcedimento", tipo: "TIMEOUT_APOS_COMMIT", vezes: 1, atraso_ms: 3000 });
        tempoLimite = 700;
        await assinar("g_inc", pdfFicticio(2100, 43));
        await rodar();
        tempoLimite = 4000;
        const ev = await evento("g_inc", "sei.documento_registrar");
        assertEquals(ev?.status, "INCERTO");
        const pend = await b.json<Record<string, unknown>>(`select to_jsonb(p) from public.dfp_integracao_pendencias p where p.documento_id = 'g_inc' and p.tipo = 'SEI_INCERTO' and p.status = 'ABERTA' limit 1`);
        assert(pend && JSON.stringify(pend).includes("[DFP tenant=niteroi-rj doc=g_inc]"), `pendência com o marcador para o operador localizar o processo: ${JSON.stringify(pend)}`);
        assertEquals(await b.sql(`select situacao from public.dfp_sei_documentos where documento_id = 'g_inc'`), "INCERTO");
        const criado = Object.values(a.sim.estado.processos).find((p) => p.observacoes.some((o) => o.Descricao.includes("doc=g_inc")))!;
        assert(criado, "o SEI criou o processo (commit antes do tempo esgotado)");
        await rodar();
        assertEquals(Object.values(a.sim.estado.processos).filter((p) => p.observacoes.some((o) => o.Descricao.includes("doc=g_inc"))).length, 1, "sem repetição automática");
        await b.comoUsuario(ADMIN, `select public.dfp_admin_resolver_pendencia(${pend.id}, 'INFORMAR_PROTOCOLO_SEI', '{"protocolo": "${criado.ProcedimentoFormatado}"}')`);
        assertEquals(await b.sql(`select situacao from public.dfp_sei_documentos where documento_id = 'g_inc'`), "INCLUIDO");
        assertEquals((await evento("g_inc", "sei.documento_registrar"))?.status, "CONCLUIDO");
      });

      await t.step("S04 ponta a ponta: incluirDocumento sem resposta em processo conhecido → reconciliado na hora (Série/Número/Data), sem INCERTO", async () => {
        a.sim.falhas.push({ operacao: "incluirDocumento", tipo: "TIMEOUT_APOS_COMMIT", vezes: 1, atraso_ms: 3000 });
        tempoLimite = 700;
        await assinar("g_rec", pdfFicticio(2200, 44));
        await rodar();
        tempoLimite = 4000;
        assertEquals((await evento("g_rec", "sei.documento_registrar"))?.status, "CONCLUIDO");
        assertEquals(await b.sql(`select s.situacao || '|' || p.protocolo_formatado from public.dfp_sei_documentos s join public.dfp_sei_processos p on p.id = s.processo_id where s.documento_id = 'g_rec'`),
          `INCLUIDO|${processoPrevio}`);
        assertEquals(a.sim.estado.processos[processoPrevio].documentos.length, 1, "um só documento no processo (nada repetido)");
      });

      await t.step("S09 ponta a ponta (estratégia G, L-05): documento gerado + bloco no SEI; o fiscal assina no SEI; o polling traz a assinatura e o DFP marca autoria", async () => {
        await b.sql(`update public.dfp_conectores set config = config || '{"estrategia_assinatura": "gerado_bloco_sei"}' where id = '${CON}'`);
        await b.comoUsuario(ADMIN, `select public.dfp_admin_servidor_sei('u_fa', 'fiscal.a', '9001')`);
        const sol = await b.comoUsuario<Record<string, unknown>>(FISCAL, `select public.dfp_sei_solicitar_assinatura('g_g1')`);
        assertEquals(sol.estrategia, "gerado_bloco_sei");
        await rodar();
        const sd = await b.json<Record<string, string>>(`select to_jsonb(s) from public.dfp_sei_documentos s where s.documento_id = 'g_g1' and s.tipo_sei = 'G'`);
        assertEquals(sd.situacao, "EM_BLOCO", JSON.stringify(sd));
        const doc = a.sim.estado.documentos[sd.documento_formatado];
        assertEquals([doc.Tipo, a.sim.estado.blocos[sd.id_bloco]?.Tipo], ["G", "A"]);
        assertMatch(doc.html!, /Mesas e cadeiras no passeio/);
        a.sim.assinar({ documento: sd.documento_formatado, sigla: "fiscal.a" });
        await b.sql(`set role service_role; select public.dfp_srv_integracao_rotina()`);
        await rodar();
        const fim = await b.json<Record<string, string>>(`select jsonb_build_object('sei', s.situacao, 'meio', d.assinatura_meio, 'status', d.assinatura_status)
          from public.dfp_sei_documentos s join public.dfp_documentos d on d.id = s.documento_id where s.documento_id = 'g_g1' and s.tipo_sei = 'G'`);
        assertEquals([fim.sei, fim.meio, fim.status], ["ASSINADO", "SEI", "VALIDA"], "assinado no SEI pelo fiscal emitente (sigla) → autoria reconhecida");
        await b.sql(`update public.dfp_conectores set config = config || '{"estrategia_assinatura": "externo_assinado_dfp"}' where id = '${CON}'`);
      });

      await t.step("S06 ponta a ponta: acesso negado pelo SEI → conector pausado + pendência; retomado pelo admin", async () => {
        a.sim.falhas.push({ operacao: "gerarProcedimento", tipo: "FAULT_ACESSO", vezes: 1 });
        await assinar("g_ace", pdfFicticio(1900, 45));
        await rodar();
        assertMatch(await b.sql(`select coalesce(pausado_motivo, '') from public.dfp_conectores where id = '${CON}'`), /SEI recusou o acesso/);
        assertEquals((await evento("g_ace", "sei.documento_registrar"))?.status, "REJEITADO");
        assertEquals(await b.sql(`select count(*) from public.dfp_integracao_pendencias where documento_id = 'g_ace' and status = 'ABERTA' and codigo = 'SEI_ACESSO_NEGADO'`), "1");
        const j = await rodar();
        assertEquals(j.resumos.length === 0 || j.resumos[0].puxados === 0, true, "pausado: nada é puxado");
        await b.comoUsuario(ADMIN, `select public.dfp_admin_retomar_conector('${CON}')`);
        assertEquals(await b.sql(`select pausado_motivo is null from public.dfp_conectores where id = '${CON}'`), "t");
      });

      await t.step("S1 ponta a ponta: WSDL da instância muda depois da homologação → escrita adiada, homologação revogada, pendência; nada gravado no SEI", async () => {
        a.sim.definirVariante("campo_opcional_novo");
        const antes = Object.keys(a.sim.estado.processos).length;
        await assinar("g_wsdl", pdfFicticio(1700, 46));
        const ev0 = await evento("g_wsdl", "sei.documento_registrar");
        assertEquals(ev0?.status, "PENDENTE");
        await rodar();
        assertEquals(Object.keys(a.sim.estado.processos).length, antes, "nada gravado no SEI");
        const ev = await b.json<Record<string, unknown>>(`select jsonb_build_object('status', status, 'adiado', proxima_tentativa_em > now(), 'erro', ultimo_erro) from public.dfp_eventos_saida where id = ${ev0!.id}`);
        assertEquals([ev.status, ev.adiado], ["PENDENTE", true]);
        assertMatch(String(ev.erro), /SEI_CONTRATO_DIVERGENTE/);
        const cfg = await b.json<Record<string, unknown>>(`select config from public.dfp_conectores where id = '${CON}'`);
        assert(!cfg.homologado_em && cfg.contrato_wsdl_sha256 !== REFERENCIA_USADO_SHA256, "homologação revogada; nova impressão do WSDL gravada");
        assertEquals(await b.sql(`select app.sei_escrita_liberada(c) from public.dfp_conectores c where id = '${CON}'`), "f");
        assertMatch(await b.sql(`select string_agg(acao, ',') from public.dfp_auditoria where entidade_id = '${CON}' and acao = 'CONECTOR_HOMOLOGACAO_REVOGADA'`), /CONECTOR_HOMOLOGACAO_REVOGADA/);
      });

      await t.step("segredos e LGPD: a chave não está em nenhum payload, retorno ou auditoria; nenhum CPF do autuado saiu nos comandos", async () => {
        assertEquals(await b.sql(`select count(*) from public.dfp_eventos_saida where payload::text like '%${CHAVE}%' or coalesce(resposta::text, '') like '%${CHAVE}%'`), "0");
        assertEquals(await b.sql(`select count(*) from public.dfp_eventos_entrada where payload::text like '%${CHAVE}%'`), "0");
        assertEquals(await b.sql(`select count(*) from public.dfp_auditoria where detalhes::text like '%${CHAVE}%'`), "0");
        assertEquals(await b.sql(`select count(*) from public.dfp_eventos_saida where conector_id = '${CON}' and payload::text ~ '111\\.?444\\.?777-?35'`), "0");
      });
    });
  },
});
