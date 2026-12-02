// Executor e-Cidade (CRITICA E3, E7, E14): função certa para cada evento, envelope como parâmetro (nunca SQL), simulação
// pelo mais restritivo, simulação local nunca vira "simulação silenciosa" de um lançamento real, Latin-1, classificação de erro.
import { assert, assertEquals, assertFalse } from "@std/assert";
import { validarRetorno } from "../../supabase/functions/_shared/integracao/contrato.ts";
import { configDeTexto } from "../src/config.ts";
import { classificarErroPg, type ConexaoEcidade } from "../src/ecidade/conexao.ts";
import { ExecutorEcidade } from "../src/ecidade/executor.ts";
import { Log } from "../src/log.ts";
import { CONECTOR, ConexaoFalsa, envelopeExemplo, type J, tomlUnidade } from "./_dubles.test.ts";

function executor(o: { dryRun?: boolean; ec?: ConexaoFalsa } = {}) {
  const ec = o.ec ?? new ConexaoFalsa();
  const cfg = configDeTexto(tomlUnidade("http://127.0.0.1:1/functions/v1", { dir: "/tmp/x", dryRun: o.dryRun }));
  return { ec, ex: new ExecutorEcidade({ conector: CONECTOR, cfg: cfg.ecidade, conexao: ec as unknown as ConexaoEcidade, log: new Log({ saida: () => {} }) }) };
}

const pgErro = (code: string, message = "erro") => Object.assign(new Error(message), { code });

Deno.test("validar (antes do ack): versão do contrato, evento desconhecido, versão do esquema dos dados, envelope fora do contrato, outro conector", () => {
  const { ex } = executor();
  assertEquals(ex.validar(envelopeExemplo("auto.definitivo")), null);
  assertEquals(ex.validar(envelopeExemplo("auto.definitivo", { mudar: (e) => (e.versao = 3) }))?.codigo, "CONTRATO_VERSAO_NAO_SUPORTADA");
  assertEquals(ex.validar(envelopeExemplo("auto.definitivo", { mudar: (e) => (e.evento = "auto.novo_evento") }))?.codigo, "CONTRATO_VERSAO_NAO_SUPORTADA");
  assertEquals(
    ex.validar(envelopeExemplo("auto.definitivo", { mudar: (e) => (e.dados.schema = "dfp.auto.definitivo/3") }))?.codigo,
    "CONTRATO_VERSAO_NAO_SUPORTADA",
  );
  assertEquals(
    ex.validar(envelopeExemplo("auto.definitivo", { mudar: (e) => (e.dados.sujeito_passivo.telefone = "21999999999") }))?.codigo,
    "ESQUEMA_INVALIDO",
    "dado proibido (L-08)",
  );
  assertEquals(ex.validar(envelopeExemplo("auto.definitivo", { conector: "con_outro" }))?.codigo, "ESQUEMA_INVALIDO");
});

Deno.test("E3: auto.simular simula; auto.definitivo real passa execucao.dry_run=false; dry_run do envelope (vigente no pull) vence o payload", async () => {
  const { ec, ex } = executor();
  let r = await ex.executar(envelopeExemplo("auto.simular") as never);
  assertEquals(ec.chamadas.at(-1)?.arg.execucao, { dry_run: true });
  assertEquals(r.tipo === "RETORNOS" && r.retornos[0].evento, "ecidade.lancamento_simulado");
  r = await ex.executar(envelopeExemplo("auto.definitivo") as never);
  assertEquals(ec.chamadas.at(-1)?.arg.execucao, { dry_run: false });
  assertEquals(ec.chamadas.at(-1)?.arg.chave_idempotencia, "niteroi-rj:doc-exemplo-0001:auto.definitivo:v1", "envelope enviado sem alteração");
  assertEquals(r.tipo === "RETORNOS" && r.retornos[0].evento, "ecidade.debito_lancado");
  await ex.executar(envelopeExemplo("auto.definitivo", { mudar: (e) => (e.dry_run = true) }) as never);
  assertEquals(ec.chamadas.at(-1)?.arg.execucao, { dry_run: true }, "o mais restritivo vence");
  await ex.executar(envelopeExemplo("auto.definitivo", { mudar: (e) => delete e.dry_run }) as never);
  assertEquals(ec.chamadas.at(-1)?.arg.execucao, { dry_run: true }, "na dúvida (campo ausente), simula");
});

Deno.test("simulação LOCAL (ecidade.dry_run=true): lançamento e cancelamento reais recusados SEM chamar o e-Cidade (não consome a chave — E3)", async () => {
  const { ec, ex } = executor({ dryRun: true });
  const r = await ex.executar(envelopeExemplo("auto.definitivo") as never);
  assertEquals(ec.chamadas.length, 0);
  assert(r.tipo === "RETORNOS");
  assertEquals([r.retornos[0].evento, r.retornos[0].dados.codigo, r.retornos[0].dados.definitivo], [
    "ecidade.lancamento_rejeitado",
    "LANCAMENTO_REAL_DESABILITADO",
    false,
  ]);
  const c = await ex.executar(envelopeExemplo("auto.cancelamento_solicitado") as never);
  assertEquals(ec.chamadas.length, 0);
  assertEquals(c.tipo === "RETORNOS" && c.retornos[0].evento, "ecidade.cancelamento_rejeitado");
  // simulação continua funcionando
  await ex.executar(envelopeExemplo("auto.simular") as never);
  assertEquals(ec.chamadas.length, 1);
});

Deno.test("Latin-1: texto que o banco do e-Cidade não aceita é recusado antes (campo apontado); 22P05 do servidor também vira CARACTERE_INVALIDO", async () => {
  const { ec, ex } = executor();
  const r = await ex.executar(envelopeExemplo("auto.definitivo", { mudar: (e) => (e.dados.sujeito_passivo.nome = "Bar do Zé – Filial 😀") }) as never);
  assertEquals(ec.chamadas.length, 0);
  assert(r.tipo === "RETORNOS");
  assertEquals([r.retornos[0].dados.codigo, r.retornos[0].dados.definitivo, r.retornos[0].dados.campo], [
    "CARACTERE_INVALIDO",
    true,
    "/dados/sujeito_passivo/nome",
  ]);
  // acentos do Latin-1 passam
  await ex.executar(envelopeExemplo("auto.definitivo", { mudar: (e) => (e.dados.sujeito_passivo.nome = "Açaí do João Ltda") }) as never);
  assertEquals(ec.chamadas.length, 1);
  ec.programado.push({ funcao: "fc_implantar_documento", erro: pgErro("22P05", "character with byte sequence") });
  const r2 = await ex.executar(envelopeExemplo("auto.definitivo") as never);
  assertEquals(r2.tipo === "RETORNOS" && r2.retornos[0].dados.codigo, "CARACTERE_INVALIDO");
});

Deno.test("erros: transitório → REPETIR (tentar de novo); configuração → REPETIR devagar; LIMITE_CONSULTAS não definitivo → REPETIR 15 min; rejeição de negócio → retorno", async () => {
  const { ec, ex } = executor();
  ec.programado.push({ funcao: "fc_implantar_documento", erro: pgErro("55P03", "lock") });
  let r = await ex.executar(envelopeExemplo("auto.definitivo") as never);
  assertEquals([r.tipo, r.tipo === "REPETIR" && r.codigo], ["REPETIR", "ECIDADE_INDISPONIVEL"]);
  ec.programado.push({ funcao: "fc_implantar_documento", erro: pgErro("42501", "permission denied") });
  r = await ex.executar(envelopeExemplo("auto.definitivo") as never);
  assertEquals([r.tipo, r.tipo === "REPETIR" && r.codigo], ["REPETIR", "PRIVILEGIO_INSUFICIENTE"]);
  ec.programado.push({
    funcao: "fc_verificar_contribuinte",
    resposta: { ok: false, evento: "ecidade.contribuinte_rejeitado", dados: { codigo: "LIMITE_CONSULTAS", mensagem: "limite", definitivo: false } },
  });
  r = await ex.executar(envelopeExemplo("contribuinte.verificar") as never);
  assertEquals([r.tipo, r.tipo === "REPETIR" && r.espera_s], ["REPETIR", 900]);
  ec.programado.push({
    funcao: "fc_implantar_documento",
    resposta: { ok: false, evento: "ecidade.lancamento_rejeitado", dados: { codigo: "CGM_AMBIGUO", mensagem: "dois CGMs", definitivo: true } },
  });
  r = await ex.executar(envelopeExemplo("auto.definitivo") as never);
  assert(r.tipo === "RETORNOS");
  assertEquals([r.retornos[0].evento, r.retornos[0].dados.codigo], ["ecidade.lancamento_rejeitado", "CGM_AMBIGUO"]);
  // diagnóstico pedido responde na hora com a falha (não espera 24 h de novas tentativas)
  ec.programado.push({ funcao: "fc_diagnostico", erro: pgErro("42883", "function dfp_integracao.fc_diagnostico does not exist") });
  r = await ex.executar(envelopeExemplo("ecidade.diagnostico_solicitado") as never);
  assert(r.tipo === "RETORNOS");
  assertEquals([r.retornos[0].evento, r.retornos[0].dados.ok, r.retornos[0].dados.falhas], ["ecidade.diagnostico", false, ["PACOTE_AUSENTE"]]);
});

Deno.test("classificarErroPg: classes 08/40/53/57/58/55P03 e rede = transitório; 22P05/22021 = caractere; privilégio/função ausente = configuração", () => {
  for (const c of ["08006", "40001", "40P01", "53300", "57014", "57P01", "58030", "55P03", "CONNECTION_CLOSED", "ECONNREFUSED", "CONNECT_TIMEOUT"]) {
    assertEquals(classificarErroPg({ code: c }).tipo, "TRANSITORIO", c);
  }
  assertEquals(classificarErroPg({ code: "22P05" }).tipo, "CARACTERE");
  assertEquals(classificarErroPg({ code: "22021" }).tipo, "CARACTERE");
  for (const c of ["42501", "42883", "3F000", "28P01", "3D000"]) assertEquals(classificarErroPg({ code: c }).tipo, "CONFIG", c);
  assertEquals(classificarErroPg({ code: "23505" }).tipo, "OUTRO");
});

Deno.test("retornos: válidos no contrato v2, uuid determinístico (reenvio idempotente), em_resposta_a e entidade do evento de origem", async () => {
  const { ex } = executor();
  const env = envelopeExemplo("auto.definitivo");
  const a = await ex.executar(env as never);
  const b = await ex.executar(env as never);
  assert(a.tipo === "RETORNOS" && b.tipo === "RETORNOS");
  const r = a.retornos[0];
  validarRetorno("ECIDADE", r);
  assertEquals(r.evento_uuid, b.retornos[0].evento_uuid);
  assertEquals([r.em_resposta_a, r.entidade?.id, r.chave_idempotencia], [env.evento_uuid, env.entidade.id, env.chave_idempotencia]);
  assertFalse(JSON.stringify(r).includes("telefone"));
  const sit = await ex.executar(envelopeExemplo("ecidade.situacao_solicitada") as never);
  assert(sit.tipo === "RETORNOS");
  validarRetorno("ECIDADE", sit.retornos[0]);
  const j = sit.retornos[0] as J;
  assertEquals(j.evento, "ecidade.situacao_atualizada");
});
