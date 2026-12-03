// Integração das Edge Functions da 2.14 com o BANCO REAL (migrações A/B/C aplicadas) e HTTP de verdade: integracao-fila,
// integracao-retorno, integracao-pdf, sei-retorno e despachar-webhooks servidas em portas locais (8801-8806), o agente
// simulado assina cada pedido e confere cada resposta. Dados e segredos FICTÍCIOS.
// Roda pelo tests/integracao_edge/rodar.sh (prepara o banco DFP_INT_EDGE_DB e o certificado do receptor HTTPS). Sem o banco,
// o teste é ignorado (a bateria padrão `deno test tests/` continua sem dependências).
import { assert, assertEquals, assertFalse } from "jsr:@std/assert@1";
import { admin, q1, qjson, sql, urlsAssinadas } from "./_banco.ts";
import { assinarPedido, hmacHex, verificarPush, verificarResposta } from "../../supabase/functions/_shared/integracao/assinatura.ts";
import { validarEnvelopeSaida, validarRetorno } from "../../supabase/functions/_shared/integracao/contrato.ts";
import { tratar as fila } from "../../supabase/functions/integracao-fila/index.ts";
import { tratar as retorno } from "../../supabase/functions/integracao-retorno/index.ts";
import { tratar as pdf } from "../../supabase/functions/integracao-pdf/index.ts";
import { tratar as seiRetorno } from "../../supabase/functions/sei-retorno/index.ts";
import { tratar as despachar } from "../../supabase/functions/despachar-webhooks/index.ts";

const BANCO = Deno.env.get("DFP_INT_EDGE_DB") ?? "";
const CERT = Deno.env.get("DFP_INT_EDGE_CERT") ?? "";
const CHAVE = Deno.env.get("DFP_INT_EDGE_KEY") ?? "";
// deno-lint-ignore no-explicit-any
type J = Record<string, any>;

const SEG: Record<string, string> = {
  con_e_ec: "segredo-ficticio-edge-ecidade-0000000000000000000000000000000001",
  con_e_sei: "segredo-ficticio-edge-sei-000000000000000000000000000000000000002",
  con_e_gen: "segredo-ficticio-edge-generico-0000000000000000000000000000000003",
  con_e_man_ec: "segredo-ficticio-edge-manaus-ecidade-00000000000000000000000004",
  con_e_man_sei: "segredo-ficticio-edge-manaus-sei-0000000000000000000000000000005",
};
const UID_ADMIN = "11111111-1111-1111-1111-111111111111";
const PORTAS = { fila: 8801, retorno: 8802, pdf: 8803, sei: 8804, despachar: 8805, receptor: 8806 };
const ROTA: Record<number, string> = { 8801: "integracao-fila", 8802: "integracao-retorno", 8803: "integracao-pdf", 8804: "sei-retorno" };

interface Resp {
  status: number;
  j: J;
  assinada: boolean;
  texto: string;
}
/** O agente: assina o pedido (E18), envia por HTTP e confere a assinatura da resposta. */
async function chamar(porta: number, sub: string, conector: string, corpo: unknown, o: { segredo?: string; t?: number; nonce?: string; reaproveitar?: Record<string, string> } = {}): Promise<Resp & { cab: Record<string, string> }> {
  const caminho = `/functions/v1/${ROTA[porta]}${sub}`;
  const texto = typeof corpo === "string" ? corpo : JSON.stringify(corpo);
  const cab = o.reaproveitar ?? await assinarPedido({ conector, segredo: o.segredo ?? SEG[conector], metodo: "POST", caminho, corpo: texto, t: o.t, nonce: o.nonce });
  const r = await fetch(`http://127.0.0.1:${porta}${caminho}`, { method: "POST", headers: { ...cab, "content-type": "application/json" }, body: texto });
  const t = await r.text();
  const v = await verificarResposta({ segredos: [o.segredo ?? SEG[conector]], nonce: cab["X-DFP-Nonce"], status: r.status, caminho, corpo: t, cabecalho: r.headers.get("X-DFP-Assinatura") });
  return { status: r.status, j: JSON.parse(t), assinada: v.ok, texto: t, cab };
}
const puxar = (con: string, limite = 50) => chamar(PORTAS.fila, "/pull", con, { limite });
const ack = (con: string, itens: J[]) => chamar(PORTAS.fila, "/ack", con, { itens });
const ret = (con: string, env: J) => chamar(PORTAS.retorno, "", con, env);
function env(evento: string, dados: J, o: { doc?: string; resp?: string; vext?: number } = {}): J {
  const e: J = { versao: 2, evento_uuid: crypto.randomUUID(), evento, ocorrido_em: new Date().toISOString(), tenant_id: "municipio-mentiroso", dados };
  if (o.doc) e.entidade = { tipo: "documento", id: o.doc };
  if (o.resp) e.em_resposta_a = o.resp;
  if (o.vext !== undefined) e.versao_externa = o.vext;
  return e;
}
async function comoAdmin(chamada: string, uid = UID_ADMIN): Promise<J> {
  const r = await sql(`select set_config('request.jwt.claim.sub', '${uid}', false); set role authenticated; select to_jsonb(${chamada})::text`);
  if (!r.ok) throw new Error(r.err);
  return JSON.parse(r.out.split("\n").pop()!);
}
const status = (uuid: string) => q1(`select status from public.dfp_eventos_saida where evento_uuid = '${uuid}'`);

// receptor HTTPS dos webhooks (despachar-webhooks)
const recebidos: { path: string; cab: Map<string, string>; corpo: string }[] = [];
function receptor(req: Request): Response | Promise<Response> {
  const p = new URL(req.url).pathname;
  return req.text().then((corpo) => {
    recebidos.push({ path: p, cab: new Map([...req.headers]), corpo });
    if (p.endsWith("/r400")) return new Response(JSON.stringify({ erro: "campo x inválido no receptor" }), { status: 400 });
    if (p.endsWith("/r401")) return new Response("credencial recusada", { status: 401 });
    if (p.endsWith("/r409")) return new Response("já recebido", { status: 409 });
    if (p.endsWith("/r503")) return new Response("manutenção", { status: 503, headers: { "retry-after": "7200" } });
    if (p.endsWith("/r302")) return new Response(null, { status: 302, headers: { location: "https://outro.exemplo.test/" } });
    return new Response(JSON.stringify({ ok: true }), { status: 200 });
  });
}

Deno.test({
  name: "Edge Functions da integração v2 com o banco real (fila, retorno, PDF, sei-retorno, despachante)",
  ignore: !BANCO,
  sanitizeOps: false,
  sanitizeResources: false,
  async fn(t) {
    Deno.env.set("DFP_CRON_SECRET", "cron-ficticio-edge-0001");
    Deno.env.set("DFP_SEI_SEGREDO", "segredo-global-legado-ficticio-0001");
    Deno.env.delete("DFP_SEI_LEGADO_ATE");
    Deno.env.set("DFP_WEBHOOK_REDE_INTERNA", "sim");
    const ac = new AbortController();
    const serv = [
      Deno.serve({ port: PORTAS.fila, hostname: "127.0.0.1", signal: ac.signal, onListen() {} }, (r) => fila(r, admin)),
      Deno.serve({ port: PORTAS.retorno, hostname: "127.0.0.1", signal: ac.signal, onListen() {} }, (r) => retorno(r, admin)),
      Deno.serve({ port: PORTAS.pdf, hostname: "127.0.0.1", signal: ac.signal, onListen() {} }, (r) => pdf(r, admin)),
      Deno.serve({ port: PORTAS.sei, hostname: "127.0.0.1", signal: ac.signal, onListen() {} }, (r) => seiRetorno(r, admin)),
      Deno.serve({ port: PORTAS.despachar, hostname: "127.0.0.1", signal: ac.signal, onListen() {} }, (r) => despachar(r, admin as never)),
      Deno.serve({ port: PORTAS.receptor, hostname: "127.0.0.1", signal: ac.signal, cert: Deno.readTextFileSync(CERT), key: Deno.readTextFileSync(CHAVE), onListen() {} }, receptor),
    ];
    try {
      // ------------------------------------------------------------------------ e-Cidade: simulação (E3)
      let uSim = "";
      let tSim = 0;
      await t.step("rotina gera auto.simular; o agente puxa por HTTP: envelope no contrato, dry_run vigente, sem dado proibido, resposta assinada", async () => {
        await q1(`select app.constituir_definitivo_det(d, 'teste-edge', true)::text from public.dfp_documentos d where d.id = 'te_ec1'`);
        await q1(`select app.cobranca_rotina('niteroi-rj')::text`);
        const r = await puxar("con_e_ec");
        assertEquals(r.status, 200, r.texto);
        assert(r.assinada, "resposta do pull assinada com o segredo do conector");
        const ev = (r.j.eventos as J[]).find((e) => e.entidade?.id === "te_ec1");
        assert(ev, r.texto);
        assertEquals([ev.evento, ev.dry_run, ev.dados.ecidade.dry_run, ev.sequencia_entidade], ["auto.simular", true, true, null]);
        for (const e of r.j.eventos as J[]) assert(validarEnvelopeSaida(e).ok, JSON.stringify(validarEnvelopeSaida(e).erros));
        assertFalse(/telefone|autuada@exemplo|relato que nunca sai|21900000000/.test(JSON.stringify(ev)), "L-08: contato e relato do auto nunca saem");
        assertEquals(r.j.pausado, false);
        uSim = ev.evento_uuid;
        tSim = ev.tentativa;
        assertEquals(tSim, 1, "1ª entrega");
        assertEquals(await status(uSim), "RESERVADO");
      });
      await t.step("replay do mesmo pedido (mesmo nonce e carimbo) → 401 NONCE_REPETIDO; janela: relógio 7 min atrasado → 401 + desvio gravado", async () => {
        const corpo = JSON.stringify({ limite: 1 });
        const cab = await assinarPedido({ conector: "con_e_ec", segredo: SEG.con_e_ec, metodo: "POST", caminho: "/integracao-fila/pull", corpo });
        const a = await chamar(PORTAS.fila, "/pull", "con_e_ec", corpo, { reaproveitar: cab });
        assertEquals(a.status, 200);
        const b = await chamar(PORTAS.fila, "/pull", "con_e_ec", corpo, { reaproveitar: cab });
        assertEquals([b.status, b.j.codigo, b.assinada], [401, "NONCE_REPETIDO", false]);
        const c = await chamar(PORTAS.fila, "/pull", "con_e_ec", { limite: 1 }, { t: Math.floor(Date.now() / 1000) - 420 });
        assertEquals([c.status, c.j.codigo], [401, "FORA_DA_JANELA"]);
        assert(Math.abs(c.j.agora_servidor - Date.now() / 1000) < 5 && c.j.desvio_s <= -418, c.texto);
        assertEquals(await q1(`select (desvio_relogio_s between -425 and -415)::text || '|' || exists (select 1 from public.dfp_integracao_pendencias where conector_id = 'con_e_ec' and tipo = 'RELOGIO_DESSINCRONIZADO' and status = 'ABERTA')::text from public.dfp_conectores where id = 'con_e_ec'`), "true|true");
        // relógio acertado: o próximo pedido normal fecha a pendência
        assertEquals((await puxar("con_e_ec", 1)).status, 200);
        assertEquals(await q1(`select exists (select 1 from public.dfp_integracao_pendencias where conector_id = 'con_e_ec' and tipo = 'RELOGIO_DESSINCRONIZADO' and status = 'ABERTA')::text`), "false");
        // assinatura forjada fora da janela: 401 genérico, nada medido
        const antes = await q1(`select desvio_medido_em::text from public.dfp_conectores where id = 'con_e_ec'`);
        const f = await chamar(PORTAS.fila, "/pull", "con_e_ec", { limite: 1 }, { t: Math.floor(Date.now() / 1000) - 5000, segredo: "forjado" });
        assertEquals([f.status, f.j.codigo], [401, "ASSINATURA_INVALIDA"]);
        assertEquals(await q1(`select desvio_medido_em::text from public.dfp_conectores where id = 'con_e_ec'`), antes);
      });
      await t.step("ack idempotente; retorno da simulação aplicado (CONCLUIDO, sem vínculo); retorno repetido = IGNORADO_DUPLICADO", async () => {
        let r = await ack("con_e_ec", [{ evento_uuid: uSim, status: "ENTREGUE" }]);
        assertEquals([r.status, r.j.itens[0].resultado, r.j.aplicados, r.assinada], [200, "ENTREGUE", 1, true]);
        r = await ack("con_e_ec", [{ evento_uuid: uSim, status: "ENTREGUE" }, { evento_uuid: crypto.randomUUID(), status: "ENTREGUE" }]);
        assertEquals(r.j.itens.map((x: J) => x.resultado), ["JA_REGISTRADO", "NAO_ENCONTRADO"]);
        // DEFEITO-J-3: o ack leva a tentativa do envelope; a de outra entrega é ignorada (contrato v2: campo opcional na leitura)
        r = await ack("con_e_ec", [{ evento_uuid: uSim, tentativa: tSim - 1, status: "ENTREGUE" }, { evento_uuid: uSim, tentativa: tSim, status: "ENTREGUE" }]);
        assertEquals([r.status, r.assinada], [200, true]);
        assertEquals(r.j.itens.map((x: J) => `${x.resultado}/${x.codigo ?? ""}`), ["IGNORADO/ENTREGA_VENCIDA", "JA_REGISTRADO/"]);
        const inval = await ack("con_e_ec", [{ evento_uuid: uSim, tentativa: "1", status: "ENTREGUE" }]);
        assertEquals([inval.status, inval.j.codigo], [400, "ESQUEMA_INVALIDO"], inval.texto);
        const e = env("ecidade.lancamento_simulado", { modo: "DIVERSOS", numpre: 777001, numcgm: 5001, origem: "CGM", valor_lancado: 1234.56, simulado: true, avisos: [] }, { doc: "te_ec1", resp: uSim });
        r = await ret("con_e_ec", e);
        assertEquals([r.status, r.j.resultado, r.assinada], [200, "APLICADO", true], r.texto);
        assertEquals(await status(uSim), "CONCLUIDO");
        assertEquals(await q1(`select situacao || '|' || (simulacao->>'situacao') || '|' || (select count(*) from public.dfp_integracao_vinculos where documento_id = 'te_ec1') from public.dfp_auto_cobranca where documento_id = 'te_ec1'`), "AGUARDANDO|OK|0");
        const d = await ret("con_e_ec", e);
        assertEquals([d.status, d.j.resultado, d.j.resultado_original], [200, "IGNORADO_DUPLICADO", "APLICADO"]);
        assertEquals(await q1(`select tenant_id from public.dfp_eventos_entrada where evento_uuid = '${e.evento_uuid}'`), "niteroi-rj", "B8: município do conector, nunca do corpo");
      });
      // ------------------------------------------------------------------------ e-Cidade: lançamento real (17-x)
      let uDef = "";
      await t.step("homologação + dry_run desligado: a MESMA entidade simulada recebe auto.definitivo v1 (a simulação não consumiu a chave)", async () => {
        await sql(`insert into public.dfp_integracao_diagnosticos (tenant_id, conector_id, ok, resultado) values ('niteroi-rj', 'con_e_ec', true, '{"ok": true}')`);
        await comoAdmin(`public.dfp_admin_homologar_conector('con_e_ec', jsonb_build_object('referencia', 'Ata fictícia 1/2026', 'data', (app.hoje('niteroi-rj') - 1)::text, 'participantes', 'Fazenda, Procuradoria, TI'))`);
        const s = await comoAdmin(`public.dfp_admin_salvar_conector(jsonb_build_object('id', 'con_e_ec', 'config', (select config - 'homologado_em' - 'homologacao' from public.dfp_conectores where id = 'con_e_ec') || '{"dry_run": false}'))`);
        assertEquals(s.bloqueios_operacao, [], JSON.stringify(s));
        await q1(`select app.cobranca_rotina('niteroi-rj')::text`);
        const r = await puxar("con_e_ec");
        const ev = (r.j.eventos as J[]).find((e) => e.entidade?.id === "te_ec1");
        assert(ev, r.texto);
        assertEquals([ev.evento, ev.dry_run, ev.dados.ecidade.dry_run, ev.chave_idempotencia, ev.sequencia_entidade],
          ["auto.definitivo", false, false, "niteroi-rj:te_ec1:auto.definitivo:v1", 1]);
        assert(validarEnvelopeSaida(ev).ok);
        uDef = ev.evento_uuid;
        assertEquals((await ack("con_e_ec", [{ evento_uuid: uDef, status: "ENTREGUE" }])).j.aplicados, 1);
        const d = await ret("con_e_ec", env("ecidade.debito_lancado", {
          modo: "DIVERSOS", numpre: 900701, numpar: [1], numtot: 1, coddiver: 4701, numcgm: 5001, origem: "CGM", receita: 9901, tipo_debito: 9901,
          historico: 9901, valor_lancado: 1234.56, vencimento: ev.dados.cobranca.vencimento_pagamento, data_lancamento: ev.dados.cobranca.data_lancamento,
          ja_existia: false, cgm_criado: false, avisos: [],
        }, { doc: "te_ec1", resp: uDef, vext: 1 }));
        assertEquals([d.status, d.j.resultado], [200, "APLICADO"], d.texto);
        assertEquals(await q1(`select situacao || '|' || numpre from public.dfp_auto_cobranca where documento_id = 'te_ec1'`), "LANCADO|900701");
        assertEquals(await status(uDef), "CONCLUIDO");
      });
      await t.step("defesa em profundidade: evento fora do contrato (dado proibido) não sai — fica REJEITADO com pendência ESQUEMA_INVALIDO", async () => {
        const id = await q1(`select app.integracao_enfileirar_conector('con_e_ec', 'ecidade.situacao_solicitada', 'te_ec1', 'niteroi-rj:te_ec1:ecidade.situacao_solicitada:edge1',
                              '{"numpre": 900701, "telefone": "21900000000"}'::jsonb)`);
        assert(/^[0-9]+$/.test(id), id);
        const r = await puxar("con_e_ec");
        assertEquals(r.status, 200);
        assertEquals(r.j.retidos, 1);
        assertFalse((r.j.eventos as J[]).some((e) => e.chave_idempotencia?.endsWith(":edge1")));
        assertEquals(await q1(`select status || '|' || (ultimo_erro like 'ESQUEMA_INVALIDO%')::text from public.dfp_eventos_saida where id = ${id}`), "REJEITADO|true");
        assertEquals(await q1(`select count(*) from public.dfp_integracao_pendencias where evento_saida_id = ${id} and status = 'ABERTA' and codigo = 'ESQUEMA_INVALIDO'`), "1");
      });
      await t.step("retorno fora do contrato → 400 com o código padronizado (§2.12), nada gravado; evento desconhecido fica guardado (REJEITADO)", async () => {
        const antes = await q1(`select count(*) from public.dfp_eventos_entrada`);
        let r = await ret("con_e_ec", { ...env("ecidade.debito_lancado", { numpre: 1 }, { doc: "te_ec1" }), versao: 1 });
        assertEquals([r.status, r.j.codigo, r.assinada], [400, "CONTRATO_VERSAO_NAO_SUPORTADA", true]);
        r = await ret("con_e_ec", env("ecidade.debito_lancado", { valor_lancado: 1 }, { doc: "te_ec1" }));
        assertEquals([r.status, r.j.codigo], [400, "ESQUEMA_INVALIDO"]);
        assert(JSON.stringify(r.j.detalhes).includes("/dados/numpre"), r.texto);
        r = await ret("con_e_ec", env("sei.documento_registrado", { id_documento: "1" }, { doc: "te_ec1" }));
        assertEquals([r.status, r.j.codigo], [400, "ESQUEMA_INVALIDO"]);
        r = await chamar(PORTAS.retorno, "", "con_e_ec", "{nao é json");
        assertEquals([r.status, r.j.codigo], [400, "JSON_INVALIDO"]);
        assertEquals(await q1(`select count(*) from public.dfp_eventos_entrada`), antes);
        r = await ret("con_e_ec", env("ecidade.evento_futuro", { x: 1 }));
        assertEquals([r.status, r.j.resultado], [200, "REJEITADO"]);
        assertEquals(await q1(`select count(*) from public.dfp_eventos_entrada`), String(Number(antes) + 1));
      });
      await t.step("F9: conector de outro município não alcança documento nem evento de Niterói (403)", async () => {
        let r = await ret("con_e_man_ec", env("ecidade.situacao_atualizada", { numpre: 900701, situacao: "PAGO" }, { doc: "te_ec1" }));
        assertEquals([r.status, r.j.codigo, r.assinada], [403, "PROIBIDO", true]);
        r = await ret("con_e_man_ec", env("ecidade.situacao_atualizada", { numpre: 900701, situacao: "PAGO" }, { resp: uDef }));
        assertEquals([r.status, r.j.codigo], [403, "PROIBIDO"]);
        assertEquals(await q1(`select situacao from public.dfp_auto_cobranca where documento_id = 'te_ec1'`), "LANCADO");
        const a = await ack("con_e_man_ec", [{ evento_uuid: uDef, status: "REJEITADO" }]);
        assertEquals([a.status, a.j.codigo], [403, "MODO_NAO_PERMITIDO"], "fila só para PULL");
      });
      await t.step("rotação do segredo (E18): o anterior vale 24 h e depois é recusado; a resposta sai com o segredo que conferiu", async () => {
        const rot = await comoAdmin(`public.dfp_admin_rotacionar_segredo('con_e_ec')`);
        const novo = String(rot.segredo);
        assert(novo.length >= 32 && novo !== SEG.con_e_ec);
        const velho = await chamar(PORTAS.fila, "/pull", "con_e_ec", { limite: 1 }, { segredo: SEG.con_e_ec });
        assertEquals([velho.status, velho.assinada], [200, true]);
        const nv = await chamar(PORTAS.fila, "/pull", "con_e_ec", { limite: 1 }, { segredo: novo });
        assertEquals([nv.status, nv.assinada], [200, true]);
        await sql(`update public.dfp_conectores_segredos set anterior_expira_em = now() - interval '1 minute' where conector_id = 'con_e_ec'`);
        const exp = await chamar(PORTAS.fila, "/pull", "con_e_ec", { limite: 1 }, { segredo: SEG.con_e_ec });
        assertEquals([exp.status, exp.j.codigo], [401, "ASSINATURA_INVALIDA"]);
        SEG.con_e_ec = novo;
      });
      await t.step("403 por estado: módulo fora do plano, conector inativo ou fora do modo PULL; pausa = lista vazia com o motivo", async () => {
        await sql(`select teste_edge.mod('niteroi-rj', 'integracao_ecidade', false)`);
        let r = await puxar("con_e_ec");
        assertEquals([r.status, r.j.codigo], [403, "MODULO_INATIVO"]);
        await sql(`select teste_edge.mod('niteroi-rj', 'integracao_ecidade', true)`);
        await sql(`update public.dfp_conectores set ativo = false where id = 'con_e_ec'`);
        r = await puxar("con_e_ec");
        assertEquals([r.status, r.j.codigo], [403, "CONECTOR_INATIVO"]);
        await sql(`update public.dfp_conectores set ativo = true where id = 'con_e_ec'`);
        const eSit = await q1(`select app.integracao_enfileirar_conector('con_e_ec', 'ecidade.situacao_solicitada', 'te_ec1', 'niteroi-rj:te_ec1:ecidade.situacao_solicitada:edge2', '{"numpre": 900701}'::jsonb)`);
        await q1(`select public.dfp_srv_conector_pausar('con_e_ec', 'teste de pausa')::text`);
        r = await puxar("con_e_ec");
        assertEquals([r.status, r.j.pausado, r.j.motivo_pausa, r.j.eventos.length], [200, true, "teste de pausa", 0]);
        assertEquals(await q1(`select status from public.dfp_eventos_saida where id = ${eSit}`), "PENDENTE");
        await comoAdmin(`public.dfp_admin_retomar_conector('con_e_ec')`);
        r = await puxar("con_e_ec");
        assert((r.j.eventos as J[]).some((e) => e.chave_idempotencia.endsWith(":edge2")), r.texto);
      });
      // ------------------------------------------------------------------------ SEI (PULL): descoberta, registro e PDF
      let uDoc = "";
      await t.step("SEI: descoberta pedida pelo admin chega ao agente; o retorno com o contrato do WSDL verificado é aplicado (S1)", async () => {
        await comoAdmin(`public.dfp_admin_solicitar_diagnostico('con_e_sei')`);
        const r = await puxar("con_e_sei");
        const ev = (r.j.eventos as J[]).find((e) => e.evento === "sei.descoberta_solicitada");
        assert(ev && validarEnvelopeSaida(ev).ok, r.texto);
        await ack("con_e_sei", [{ evento_uuid: ev.evento_uuid, status: "ENTREGUE" }]);
        const d = env("sei.descoberta", {
          contrato_ok: true, wsdl_sha256: "e".repeat(64), versao_sei: "5.0.6", divergencias: [],
          unidades: [{ id: "110000001", sigla: "NIT/SMF/FIPO", descricao: "Fiscalização de Posturas" }, { id: "110000002", sigla: "NIT/SMF/JUR", descricao: "Julgamento" },
            { id: "220000001", sigla: "RSD/SEMFAZ", descricao: "Outro órgão" }],
          tipos_procedimento: [{ id: "100", nome: "Auto de Infração" }], series: [{ id: "501", nome: "Auto de Infração" }],
          hipoteses_legais: [{ id: "4", nome: "Informação Pessoal" }, { id: "18", nome: "Documento preparatório" }], feriados: [], extensoes: ["pdf"],
          usuarios: [{ id: "9001", sigla: "fiscal.a", nome: "Fiscal A" }],
        }, { resp: ev.evento_uuid });
        validarRetorno("SEI", d);
        const x = await ret("con_e_sei", d);
        assertEquals([x.status, x.j.resultado, x.assinada], [200, "APLICADO", true], x.texto);
        assertEquals(await q1(`select config->>'contrato_wsdl_sha256' from public.dfp_conectores where id = 'con_e_sei'`), "e".repeat(64));
        await comoAdmin(`public.dfp_admin_homologar_conector('con_e_sei', '{"referencia": "Ata fictícia 2/2026", "data": "2026-11-30", "participantes": "SMF, PGM, Controladoria, TI"}'::jsonb)`);
        assertEquals(await q1(`select app.sei_escrita_liberada(c)::text from public.dfp_conectores c where id = 'con_e_sei'`), "true");
      });
      await t.step("SEI: ato assinado vira sei.documento_registrar no contrato (sem CPF, sem domicílio); PDF só com o evento em andamento", async () => {
        await sql(`update public.dfp_documentos set pdf_assinado_path = tenant_id || '/fedge/' || numero_doc || '-assinado.pdf',
                   hash_pdf_assinado_sha256 = encode(sha256(convert_to(id, 'UTF8')), 'hex'), assinatura_status = 'VALIDA', assinatura_meio = 'ICP',
                   assinatura_assinante = 'FISCAL A', assinatura_data = now(), status_doc = 'ASSINADO', entrega_situacao = 'PRONTO_PARA_ENTREGA' where id = 'te_sei1'`);
        // antes do pull (PENDENTE) o PDF ainda não sai
        let p = await chamar(PORTAS.pdf, "", "con_e_sei", { documento_id: "te_sei1" });
        assertEquals([p.status, p.j.codigo, p.assinada], [403, "PDF_INDISPONIVEL", true]);
        const r = await puxar("con_e_sei");
        const ev = (r.j.eventos as J[]).find((e) => e.evento === "sei.documento_registrar" && e.entidade?.id === "te_sei1");
        assert(ev, r.texto);
        assert(validarEnvelopeSaida(ev).ok, JSON.stringify(validarEnvelopeSaida(ev).erros));
        assertFalse(/19000071000171|Rua do Teste Edge|autuada@exemplo|telefone/.test(JSON.stringify(ev.dados.processo.abrir.especificacao) + JSON.stringify(ev.dados.documento)));
        uDoc = ev.evento_uuid;
        urlsAssinadas.length = 0;
        p = await chamar(PORTAS.pdf, "", "con_e_sei", { documento_id: "te_sei1" });
        assertEquals([p.status, p.assinada, p.j.sha256, p.j.nome, p.j.assinado, p.j.papel], [200, true, await sha256Txt("te_sei1"), "AI-2026-7101.pdf", true, "ATO"], p.texto);
        assertEquals(urlsAssinadas, [{ bucket: "dfp-documentos", path: "niteroi-rj/fedge/AI-2026-7101-assinado.pdf", segundos: 300 }]);
        const exp = Date.parse(p.j.expira_em) - Date.now();
        assert(exp > 290_000 && exp <= 300_000, String(exp));
        // documento sem evento deste conector, documento de outro município, comprovante inexistente
        p = await chamar(PORTAS.pdf, "", "con_e_sei", { documento_id: "te_sei2" });
        assertEquals([p.status, p.j.codigo], [403, "PDF_INDISPONIVEL"]);
        p = await chamar(PORTAS.pdf, "", "con_e_sei", { documento_id: "te_man1" });
        assertEquals([p.status, p.j.codigo], [403, "PDF_INDISPONIVEL"]);
        // o envio em andamento é o do ATO: o comprovante de ciência (dados de quem recebeu) não sai junto
        p = await chamar(PORTAS.pdf, "", "con_e_sei", { documento_id: "te_sei1", papel: "COMPROVANTE_CIENCIA" });
        assertEquals([p.status, p.j.codigo], [403, "PDF_INDISPONIVEL"]);
        p = await chamar(PORTAS.pdf, "", "con_e_sei", { documento_id: "te_sei1", papel: "OUTRO" });
        assertEquals([p.status, p.j.codigo], [400, "ESQUEMA_INVALIDO"]);
        // o conector do e-Cidade NUNCA recebe PDF (lista fechada do tributário), nem com evento do documento em andamento
        p = await chamar(PORTAS.pdf, "", "con_e_ec", { documento_id: "te_sei1" });
        assertEquals([p.status, p.j.codigo], [403, "MODO_NAO_PERMITIDO"], "o PDF é só do executor do SEI");
        const emAndamento = await q1(`select e.entidade_id from public.dfp_eventos_saida e where e.conector_id = 'con_e_ec' and e.entidade_id is not null
                                          and e.status in ('RESERVADO', 'ENTREGUE', 'INCERTO') limit 1`);
        if (emAndamento) {
          p = await chamar(PORTAS.pdf, "", "con_e_ec", { documento_id: emAndamento });
          assertEquals([p.status, p.j.codigo], [403, "MODO_NAO_PERMITIDO"], "e-Cidade com evento do documento em andamento também não recebe");
        }
        assertEquals(urlsAssinadas.length, 1, "nenhuma URL assinada além da do ATO do SEI");
      });
      await t.step("SEI: ack + processo e documento registrados → CONCLUIDO; depois disso a URL do PDF não sai mais", async () => {
        await ack("con_e_sei", [{ evento_uuid: uDoc, status: "ENTREGUE" }]);
        assertEquals((await chamar(PORTAS.pdf, "", "con_e_sei", { documento_id: "te_sei1" })).status, 200, "ENTREGUE ainda é andamento");
        let x = await ret("con_e_sei", env("sei.processo_registrado", { protocolo_formatado: "NIT-050133/007101/2026", id_procedimento: "77101",
          link_acesso: "https://sei-leste.exemplo.test/sei/processo/77101", origem: "CRIADO_PELO_DFP" }, { doc: "te_sei1", resp: uDoc }));
        assertEquals([x.status, x.j.resultado], [200, "APLICADO"], x.texto);
        x = await ret("con_e_sei", env("sei.documento_registrado", { protocolo_processo: "NIT-050133/007101/2026", id_documento: "88101", documento_formatado: "0088101",
          tipo_sei: "R", hash_pdf_enviado: await sha256Txt("te_sei1") }, { doc: "te_sei1", resp: uDoc }));
        assertEquals([x.status, x.j.resultado], [200, "APLICADO"], x.texto);
        assertEquals(await status(uDoc), "CONCLUIDO");
        const p = await chamar(PORTAS.pdf, "", "con_e_sei", { documento_id: "te_sei1" });
        assertEquals([p.status, p.j.codigo], [403, "PDF_INDISPONIVEL"]);
        assertEquals(await q1(`select situacao from public.dfp_sei_documentos where documento_id = 'te_sei1' and papel = 'ATO'`), "INCLUIDO");
      });
      // ------------------------------------------------------------------------ sei-retorno (middleware PUSH): v2 e legado
      await t.step("sei-retorno v2: corpo antigo do middleware convertido em sei.documento_assinado (município do conector; repetição idempotente)", async () => {
        const corpo = { tenant_id: "niteroi-rj", documento_id: "te_man2", protocolo: "0099201", assinante: "Fiscal de Manaus", assinante_sigla: "fiscal.m", assinado_em: "2026-12-01T10:00:00-04:00" };
        const a = await chamar(PORTAS.sei, "", "con_e_man_sei", corpo);
        assertEquals([a.status, a.assinada], [200, true], a.texto);
        assert(["APLICADO", "PENDENCIA"].includes(a.j.resultado), "assinatura pedida pelo fluxo legado: aplicada ou à chefia pela L-05: " + a.texto);
        const b = await chamar(PORTAS.sei, "", "con_e_man_sei", corpo);
        assertEquals([b.j.resultado, b.j.resultado_original], ["IGNORADO_DUPLICADO", a.j.resultado], "o mesmo aviso repetido não é aplicado de novo");
        assertEquals(await q1(`select tenant_id || '|' || evento_tipo || '|' || (payload->'dados'->>'legado') || '|' || entidade_id from public.dfp_eventos_entrada where id = ${a.j.entrada_id}`),
          "manaus-am|sei.documento_assinado|true|te_man2", "B8: o município é o do conector (o corpo dizia niteroi-rj)");
        // documento cuja assinatura NÃO foi pedida ao SEI (PDF assinado no DFP): guardado como REJEITADO, nunca vira assinatura
        const c = await chamar(PORTAS.sei, "", "con_e_man_sei", { ...corpo, documento_id: "te_man1" });
        assertEquals([c.status, c.j.resultado], [200, "REJEITADO"], c.texto);
        assertEquals(await q1(`select assinatura_meio from public.dfp_documentos where id = 'te_man1'`), "GOVBR");
        const e2 = await chamar(PORTAS.sei, "", "con_e_man_sei", env("sei.documento_assinado", { documento_formatado: "0099202", acao: "AUTENTICACAO",
          assinaturas: [{ nome: "Servidor", sigla: "serv.m", data_hora: "01/12/2026 10:00:00" }] }, { doc: "te_man2" }));
        assertEquals([e2.status, e2.assinada], [200, true], e2.texto);
        const f = await chamar(PORTAS.sei, "", "con_e_man_sei", env("sei.documento_assinado", { acao: "ASSINATURA", assinaturas: [] }, { doc: "te_man2" }));
        assertEquals([f.status, f.j.codigo], [400, "ESQUEMA_INVALIDO"]);
        const d = await chamar(PORTAS.sei, "", "con_e_man_sei", { ...corpo, documento_id: "te_ec1" });
        assertEquals([d.status, d.j.codigo], [403, "PROIBIDO"], "documento de outro município");
        const g = await chamar(PORTAS.sei, "", "con_e_sei", corpo);
        assertEquals([g.status, g.j.codigo], [403, "MODO_NAO_PERMITIDO"], "sei-retorno é do middleware PUSH");
      });
      await t.step("sei-retorno legado: desligado por padrão; liberado só até DFP_SEI_LEGADO_ATE (≤ 30 dias); recusado com conector v2", async () => {
        const corpo = JSON.stringify({ tenant_id: "niteroi-rj", documento_id: "te_sei2", protocolo: "0099203", assinante: "Fiscal", assinado_em: "2026-12-01T10:00:00-03:00" });
        const sig = await hmacHex("segredo-global-legado-ficticio-0001", corpo);
        const legado = () => fetch(`http://127.0.0.1:${PORTAS.sei}/functions/v1/sei-retorno`, { method: "POST", headers: { "x-dfp-assinatura": sig, "content-type": "application/json" }, body: corpo });
        assertEquals((await legado()).status, 401, "sem DFP_SEI_LEGADO_ATE");
        const dia = (n: number) => new Date(Date.now() + n * 86400_000).toISOString().slice(0, 10);
        Deno.env.set("DFP_SEI_LEGADO_ATE", dia(60));
        assertEquals((await legado()).status, 401, "data além de 30 dias");
        Deno.env.set("DFP_SEI_LEGADO_ATE", dia(-2));
        assertEquals((await legado()).status, 401, "data vencida");
        Deno.env.set("DFP_SEI_LEGADO_ATE", dia(10));
        const r = await legado();
        const j = await r.json();
        assertEquals(r.status, 403, JSON.stringify(j));
        assert(/conector|v2/i.test(j.error), "o banco recusa o legado no município com conector SEI v2 ativo");
        const f = await fetch(`http://127.0.0.1:${PORTAS.sei}/functions/v1/sei-retorno`, { method: "POST", headers: { "x-dfp-assinatura": "0".repeat(64) }, body: corpo });
        assertEquals(f.status, 401);
        Deno.env.delete("DFP_SEI_LEGADO_ATE");
      });
      // ------------------------------------------------------------------------ despachar-webhooks (PUSH)
      const cron = () => fetch(`http://127.0.0.1:${PORTAS.despachar}/functions/v1/despachar-webhooks`, { method: "POST", headers: { "x-dfp-cron-secret": "cron-ficticio-edge-0001" } }).then((r) => r.json());
      const evGen = async (nome: string) =>
        await q1(`insert into public.dfp_eventos_saida (tenant_id, conector_id, evento_tipo, entidade_id, payload, chave_idempotencia, versao)
                  values ('niteroi-rj', 'con_e_gen', 'documento.emitido', 'te_sei2', '{"evento": "documento.emitido", "numero": "AI-2026-7102"}', 'niteroi-rj:te_sei2:documento.emitido:${nome}', 1) returning id`);
      const ev = (id: string) => qjson<J>(`select to_jsonb(e) - 'payload' from public.dfp_eventos_saida e where id = ${id}`);
      await t.step("despachante: v1 (genérico) e v2 (e-Cidade PUSH) entregues com HMAC; PULL nunca é reservado (E6)", async () => {
        const g = await evGen("v1");
        const v2 = await q1(`select app.integracao_enfileirar_conector('con_e_man_ec', 'ecidade.situacao_solicitada', 'te_man1', 'manaus-am:te_man1:ecidade.situacao_solicitada:edge', '{"numpre": 123456}'::jsonb)`);
        const pull = await q1(`select app.integracao_enfileirar_conector('con_e_ec', 'ecidade.situacao_solicitada', 'te_ec1', 'niteroi-rj:te_ec1:ecidade.situacao_solicitada:edge3', '{"numpre": 900701}'::jsonb)`);
        // evento v2 para o middleware SEI que declarou a versão 1 do contrato: não sai (DEAD_LETTER com o código)
        const v1sei = await q1(`select app.integracao_enfileirar_conector('con_e_man_sei', 'sei.processo_verificar', null, 'manaus-am::sei.processo_verificar:edge',
                                  '{"schema": "dfp.sei.processo_verificar/2", "motivo": "INFORMADO", "protocolo": "00000.000001/2026-00"}'::jsonb)`);
        recebidos.length = 0;
        const r = await cron();
        assert(r.enviados >= 2, JSON.stringify(r));
        const eg = await ev(g), e2 = await ev(v2), ep = await ev(pull);
        assertEquals([eg.status, eg.tentativas, eg.http_status], ["SUCESSO", 1, 200]);
        assertEquals([e2.status, !!e2.entregue_em], ["ENTREGUE", true], "e-Cidade/SEI v2: a conclusão vem pelo retorno");
        assertEquals([ep.status, ep.tentativas, ep.reservado_em], ["PENDENTE", 0, null], "E6: evento do conector PULL intocado");
        const ev1 = await ev(v1sei);
        assertEquals(ev1.status, "DEAD_LETTER");
        assert(String(ev1.ultimo_erro).startsWith("CONTRATO_VERSAO_NAO_SUPORTADA"), ev1.ultimo_erro);
        assertFalse(recebidos.some((x) => x.path === "/sei"), "nada enviado ao middleware v1");
        const rg = recebidos.find((x) => x.path === "/gen" && JSON.parse(x.corpo).id === Number(g))!, re = recebidos.find((x) => x.path === "/ecidade")!;
        assert(await verificarPush(SEG.con_e_gen, rg.cab.get("x-dfp-assinatura") ?? null, rg.corpo), "HMAC do push v1");
        assertEquals([rg.cab.get("x-dfp-versao"), JSON.parse(rg.corpo).evento, JSON.parse(rg.corpo).id], ["1", "documento.emitido", Number(g)]);
        assert(await verificarPush(SEG.con_e_man_ec, re.cab.get("x-dfp-assinatura") ?? null, re.corpo), "HMAC do push v2");
        const corpo2 = JSON.parse(re.corpo);
        assert(validarEnvelopeSaida(corpo2).ok, re.corpo);
        assertEquals([re.cab.get("x-dfp-versao"), re.cab.get("x-dfp-evento-id"), re.cab.get("idempotency-key"), corpo2.tentativa],
          ["2", corpo2.evento_uuid, "manaus-am:te_man1:ecidade.situacao_solicitada:edge", 1]);
      });
      await t.step("despachante: 400 → DEAD_LETTER na hora (com a resposta); 409 = entregue; 503 + Retry-After → nova tentativa; 302 não é seguido", async () => {
        const casos: [string, string, (e: J) => void][] = [
          ["r400", "DEAD_LETTER", (e) => assert(e.tentativas === 1 && e.resposta?.http_status === 400 && String(e.resposta?.corpo).includes("campo x inválido"), JSON.stringify(e))],
          ["r409", "SUCESSO", (e) => assertEquals(e.http_status, 409)],
          ["r503", "PENDENTE", (e) => {
            assertEquals(e.tentativas, 1);
            const espera = Date.parse(e.proxima_tentativa_em) - Date.now();
            assert(espera > 7000_000 && espera <= 7200_000, "Retry-After de 2 h respeitado: " + espera);
          }],
          ["r302", "DEAD_LETTER", (e) => assertEquals(e.http_status, 302)],
        ];
        for (const [rota, esperado, conf] of casos) {
          await sql(`update public.dfp_conectores set endpoint_url = 'https://127.0.0.1:${PORTAS.receptor}/${rota}' where id = 'con_e_gen'`);
          const id = await evGen(rota);
          await cron();
          const e = await ev(id);
          assertEquals(e.status, esperado, `${rota}: ${JSON.stringify(e)}`);
          conf(e);
        }
      });
      await t.step("despachante: 401 do endpoint pausa o conector (pendência) e devolve SEM gastar tentativa; pausado não é reservado", async () => {
        await sql(`update public.dfp_conectores set endpoint_url = 'https://127.0.0.1:${PORTAS.receptor}/r401' where id = 'con_e_gen'`);
        const id = await evGen("r401");
        await cron();
        let e = await ev(id);
        assertEquals([e.status, e.tentativas, e.http_status], ["PENDENTE", 0, 401]);
        assert(/HTTP 401/.test(await q1(`select pausado_motivo from public.dfp_conectores where id = 'con_e_gen'`)));
        assertEquals(await q1(`select count(*) from public.dfp_integracao_pendencias where conector_id = 'con_e_gen' and tipo = 'CONECTOR_PAUSADO' and status = 'ABERTA'`), "1");
        recebidos.length = 0;
        await cron();
        e = await ev(id);
        assertEquals([e.status, e.tentativas, recebidos.length], ["PENDENTE", 0, 0]);
      });
      await t.step("despachante: sem DFP_WEBHOOK_REDE_INTERNA, endpoint em rede local/privada é recusado (SSRF) e nada é enviado", async () => {
        await comoAdmin(`public.dfp_admin_retomar_conector('con_e_gen')`);
        await sql(`update public.dfp_conectores set endpoint_url = 'https://127.0.0.1:${PORTAS.receptor}/gen' where id = 'con_e_gen'`);
        Deno.env.delete("DFP_WEBHOOK_REDE_INTERNA");
        recebidos.length = 0;
        const id = await evGen("ssrf");
        await cron();
        const e = await ev(id);
        assertEquals(e.status, "DEAD_LETTER");
        assert(/endpoint recusado/.test(e.ultimo_erro), e.ultimo_erro);
        assertEquals(recebidos.filter((x) => x.path === "/gen").length, 0);
        Deno.env.set("DFP_WEBHOOK_REDE_INTERNA", "sim");
      });
      await t.step("catálogo do banco × contrato: todo evento de saída e-Cidade/SEI tem esquema no envelope v2", async () => {
        const evs = await qjson<string[]>(`select jsonb_agg(evento order by evento) from public.dfp_integracao_eventos where sentido = 'SAIDA' and sistema in ('ECIDADE', 'SEI')`);
        const { EVENTOS_SAIDA } = await import("../../supabase/functions/_shared/integracao/contrato.ts");
        assertEquals(evs, Object.keys(EVENTOS_SAIDA).sort());
        const ent = await qjson<string[]>(`select jsonb_agg(evento order by evento) from public.dfp_integracao_eventos where sentido = 'ENTRADA'`);
        const { RETORNOS_CONHECIDOS } = await import("../../supabase/functions/_shared/integracao/contrato.ts");
        assertEquals(ent, Object.keys(RETORNOS_CONHECIDOS).sort());
      });
    } finally {
      ac.abort();
      await Promise.allSettled(serv.map((s) => s.finished));
    }
  },
});

async function sha256Txt(s: string): Promise<string> {
  const d = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(s));
  return Array.from(new Uint8Array(d)).map((b) => b.toString(16).padStart(2, "0")).join("");
}
