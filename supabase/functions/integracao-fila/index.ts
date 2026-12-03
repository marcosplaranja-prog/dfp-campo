// Edge Function "integracao-fila" (verify_jwt = false; autenticação própria do conector — contrato v2, síntese §2.3/§5.5).
// O agente do município (dfp-agente, modelo pull: só HTTPS de SAÍDA da rede da prefeitura) busca os eventos e confirma:
//   POST /integracao-fila/pull {limite?: 1..100}  → {ok, eventos: [envelope v2…], pausado, motivo_pausa, retidos, agora}
//   POST /integracao-fila/ack  {itens: [{evento_uuid, tentativa, status: ENTREGUE|REJEITADO|ADIAR, codigo?, motivo?, adiar_segundos?}]}
//                                                  → {ok, itens: [{evento_uuid, resultado, codigo?, status}], aplicados}
// Só conectores e-Cidade/SEI no modo PULL (o DIRETO é atendido pelo sei-direto por RPC interna; PUSH pelo despachar-webhooks).
// Idempotente: o banco reserva com FOR UPDATE SKIP LOCKED, um evento por documento e em ordem (sequencia_entidade); reserva
// sem ack volta à fila em 10 min; ack repetido = JA_REGISTRADO. O ack é amarrado à entrega pela `tentativa` do envelope
// (DEFEITO-J-3): o de uma entrega vencida volta IGNORADO/ENTREGA_VENCIDA. Antes de entregar, cada envelope é conferido contra o
// contrato (contratos/integracao/v2): o que estiver fora (inclusive dado proibido ao tributário) NÃO sai — vira REJEITADO
// com pendência ESQUEMA_INVALIDO (defesa em profundidade da lista fechada L-01/L-08). Resposta assinada (o agente confere).
import { clienteServico } from "../_shared/comum.ts";
import { autenticarConector, type ClienteRpc, erroDoBanco, lerJsonObjeto, respostaErro, responder, responderErro } from "../_shared/integracao/auth.ts";
import { LIMITES, resumoErros, validarEnvelopeSaida, validarEsquema } from "../_shared/integracao/contrato.ts";
import { caminhoCanonico } from "../_shared/integracao/assinatura.ts";

const ROTAS = new Set(["/integracao-fila/pull", "/integracao-fila/ack"]);

export async function tratar(req: Request, admin: ClienteRpc): Promise<Response> {
  const caminho = caminhoCanonico(new URL(req.url));
  if (!ROTAS.has(caminho)) return respostaErro(404, "ROTA_DESCONHECIDA", "Rotas: POST /integracao-fila/pull e POST /integracao-fila/ack.");
  const auth = await autenticarConector(req, admin, { corpoMax: LIMITES.pedido_fila, modos: ["PULL"] });
  if (!auth.ok) return auth.resposta;
  const ctx = auth.ctx;
  try {
    const corpo = lerJsonObjeto(ctx.corpo);
    if (corpo === null) return await responderErro(ctx, 400, "JSON_INVALIDO", "O corpo deve ser um objeto JSON.");

    if (caminho.endsWith("/ack")) {
      const v = validarEsquema("transporte.schema.json#/$defs/pedido_ack", corpo);
      if (!v.ok) return await responderErro(ctx, 400, "ESQUEMA_INVALIDO", `Confirmação fora do contrato: ${resumoErros(v.erros)}`, { detalhes: v.erros });
      const { data, error } = await admin.rpc("dfp_srv_fila_ack", { p_conector: ctx.conector_id, p_itens: corpo.itens });
      if (error) {
        const e = erroDoBanco(error);
        return await responderErro(ctx, e.status, e.codigo, e.mensagem);
      }
      return await responder(ctx, 200, { ok: true, ...(data as Record<string, unknown>) });
    }

    // pull
    const v = validarEsquema("transporte.schema.json#/$defs/pedido_pull", corpo);
    if (!v.ok) return await responderErro(ctx, 400, "ESQUEMA_INVALIDO", `Pedido fora do contrato: ${resumoErros(v.erros)}`, { detalhes: v.erros });
    const limite = Number(corpo.limite ?? LIMITES.limite_pull_padrao);
    const { data, error } = await admin.rpc("dfp_srv_fila_pull", { p_conector: ctx.conector_id, p_limite: limite });
    if (error) {
      const e = erroDoBanco(error, "MODO_NAO_PERMITIDO");
      return await responderErro(ctx, e.status, e.codigo, e.mensagem);
    }
    const eventos: Record<string, unknown>[] = [];
    const retidos: { evento_uuid: string; tentativa?: number; status: "REJEITADO"; codigo: "ESQUEMA_INVALIDO"; motivo: string }[] = [];
    for (const ev of (Array.isArray(data) ? data : []) as Record<string, unknown>[]) {
      const r = validarEnvelopeSaida(ev);
      // o envelope é do próprio conector e do município dele (o banco garante; conferido de novo antes de sair)
      if (ev.conector_id !== ctx.conector_id || ev.tenant_id !== ctx.tenant_id) {
        r.ok = false;
        r.erros.push({ caminho: "/conector_id", mensagem: "evento de outro conector/município" });
      }
      if (r.ok) eventos.push(ev);
      else if (typeof ev.evento_uuid === "string") {
        console.error(JSON.stringify({ nivel: "erro", msg: "evento fora do contrato retido", conector: ctx.conector_id, evento: ev.evento, evento_uuid: ev.evento_uuid, erros: r.erros.slice(0, 10) }));
        retidos.push({
          evento_uuid: ev.evento_uuid,
          ...(Number.isInteger(ev.tentativa) ? { tentativa: ev.tentativa as number } : {}),
          status: "REJEITADO",
          codigo: "ESQUEMA_INVALIDO",
          motivo: `retido pelo DFP (fora do contrato v2): ${resumoErros(r.erros, 3)}`.slice(0, 500),
        });
      }
    }
    if (retidos.length) {
      const { error: e2 } = await admin.rpc("dfp_srv_fila_ack", { p_conector: ctx.conector_id, p_itens: retidos });
      if (e2) console.error(JSON.stringify({ nivel: "erro", msg: "falha ao recusar eventos retidos", conector: ctx.conector_id, erro: e2.message }));
    }
    return await responder(ctx, 200, {
      ok: true,
      eventos,
      pausado: ctx.pausado_motivo !== null,
      motivo_pausa: ctx.pausado_motivo,
      retidos: retidos.length,
      agora: new Date().toISOString(),
    });
  } catch (e) {
    console.error(JSON.stringify({ nivel: "erro", msg: "integracao-fila", conector: ctx.conector_id, erro: String((e as Error)?.message ?? e).slice(0, 300) }));
    return await responderErro(ctx, 500, "ERRO_INTERNO", "Erro interno.");
  }
}

if (import.meta.main) Deno.serve((req: Request) => tratar(req, clienteServico() as unknown as ClienteRpc));
