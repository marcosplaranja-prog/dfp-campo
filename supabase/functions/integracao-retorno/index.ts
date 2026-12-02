// Edge Function "integracao-retorno" (verify_jwt = false; autenticação própria do conector — contrato v2, síntese §2.3/§2.9/§2.11).
// O executor (agente PULL ou middleware PUSH v2 do município) devolve o resultado de cada evento e as leituras espontâneas:
//   POST /integracao-retorno  {versao: 2, evento_uuid, em_resposta_a?, evento: "ecidade.*" | "sei.*", entidade?, versao_externa?, dados}
//   → 200 {ok, resultado: APLICADO | IGNORADO_ANTIGO | IGNORADO_DUPLICADO | REJEITADO | PENDENCIA, entrada_id, …}
//   → 400 {ok:false, codigo: ESQUEMA_INVALIDO | CONTRATO_VERSAO_NAO_SUPORTADA | JSON_INVALIDO}   (não adianta repetir)
//   → 401/403 autenticação (ver _shared/integracao/auth.ts); 503 banco indisponível (repetir: é idempotente pelo evento_uuid)
// O envelope é validado contra contratos/integracao/v2/retorno.{ecidade,sei}.schema.json ANTES de ir ao banco (até 256 KB).
// O município vem SEMPRE do conector autenticado (o tenant_id do corpo é ignorado — corrige o B8); documento de outro
// município ou em_resposta_a de outro conector → 403. Evento desconhecido do sistema do conector fica guardado como REJEITADO
// (reaplicável depois de atualizar o DFP) — não volta 400. Resposta assinada.
import { clienteServico } from "../_shared/comum.ts";
import { autenticarConector, type ClienteRpc, erroDoBanco, lerJsonObjeto, respostaErro, responder, responderErro } from "../_shared/integracao/auth.ts";
import { ErroContrato, LIMITES, validarRetorno } from "../_shared/integracao/contrato.ts";
import { caminhoCanonico } from "../_shared/integracao/assinatura.ts";

export async function tratar(req: Request, admin: ClienteRpc): Promise<Response> {
  const caminho = caminhoCanonico(new URL(req.url));
  if (caminho !== "/integracao-retorno") return respostaErro(404, "ROTA_DESCONHECIDA", "Rota: POST /integracao-retorno.");
  const auth = await autenticarConector(req, admin, { corpoMax: LIMITES.retorno, modos: ["PULL", "PUSH"] });
  if (!auth.ok) return auth.resposta;
  const ctx = auth.ctx;
  try {
    const env = lerJsonObjeto(ctx.corpo);
    if (env === null || !ctx.corpo.trim()) return await responderErro(ctx, 400, "JSON_INVALIDO", "O corpo deve ser o envelope v2 (objeto JSON).");
    try {
      validarRetorno(ctx.sistema, env);
    } catch (e) {
      if (e instanceof ErroContrato) return await responderErro(ctx, 400, e.codigo, e.message, { detalhes: e.erros.slice(0, 25) });
      throw e;
    }
    const { data, error } = await admin.rpc("dfp_srv_integracao_retorno", { p_conector: ctx.conector_id, p_envelope: env });
    if (error) {
      const e = erroDoBanco(error);
      return await responderErro(ctx, e.status, e.codigo, e.mensagem);
    }
    return await responder(ctx, 200, { ok: true, ...(data as Record<string, unknown>) });
  } catch (e) {
    console.error(JSON.stringify({ nivel: "erro", msg: "integracao-retorno", conector: ctx.conector_id, erro: String((e as Error)?.message ?? e).slice(0, 300) }));
    return await responderErro(ctx, 500, "ERRO_INTERNO", "Erro interno.");
  }
}

if (import.meta.main) Deno.serve((req: Request) => tratar(req, clienteServico() as unknown as ClienteRpc));
