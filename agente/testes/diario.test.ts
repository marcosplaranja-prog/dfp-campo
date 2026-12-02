// Diário local (síntese §6.3/§6.6 camada 2): cifrado em repouso, resistente a queda, uma instância por diretório, LGPD.
import { assert, assertEquals, assertFalse, assertRejects } from "@std/assert";
import { Diario, ErroDiario } from "../src/diario.ts";
import { CHAVE_DIARIO, envelopeExemplo } from "./_dubles.test.ts";

const CPF_NOME = ["18000042000198", "Comércio Exemplo"];

async function novo(dir?: string, o: { agora?: () => number; chave?: Uint8Array } = {}) {
  const d = dir ?? await Deno.makeTempDir({ prefix: "dfp-diario-" });
  return { dir: d, diario: await Diario.abrir(d, o.chave ?? CHAVE_DIARIO, { agora: o.agora }) };
}

Deno.test("cifra em repouso (AES-GCM): o envelope não aparece em claro no disco; reabrir recupera tudo", async () => {
  const { dir, diario } = await novo();
  const env = envelopeExemplo("auto.definitivo", { doc: "d1" });
  const r = await diario.registrarEventos([{ envelope: env, conector: "c1", sistema: "ECIDADE" }]);
  assertEquals(r.get(env.evento_uuid), "NOVO");
  const disco = await Deno.readTextFile(`${dir}/diario.jsonl`);
  for (const p of CPF_NOME) assertFalse(disco.includes(p), `${p} em claro no diário`);
  assertEquals((await Deno.stat(`${dir}/diario.jsonl`)).mode! & 0o077, 0, "arquivo só do dono (0600)");
  diario.fechar();
  const { diario: d2 } = await novo(dir);
  assertEquals((await d2.envelope(env.evento_uuid))?.dados, env.dados);
  assertEquals(d2.obter(env.evento_uuid)?.fase, "RECEBIDO");
  d2.fechar();
});

Deno.test("um agente por diário: a segunda abertura do mesmo diretório é recusada", async () => {
  const { dir, diario } = await novo();
  await assertRejects(() => Diario.abrir(dir, CHAVE_DIARIO), ErroDiario, "outro dfp-agente");
  diario.fechar();
  const { diario: d2 } = await novo(dir);
  d2.fechar();
});

Deno.test("queda durante a gravação: linha cortada e linha adulterada são ignoradas; o resto é lido", async () => {
  const { dir, diario } = await novo();
  const a = envelopeExemplo("auto.definitivo", { doc: "a" });
  const b = envelopeExemplo("auto.definitivo", { doc: "b" });
  await diario.registrarEventos([{ envelope: a, conector: "c1", sistema: "ECIDADE" }]);
  await diario.registrarEventos([{ envelope: b, conector: "c1", sistema: "ECIDADE" }]);
  await diario.marcar(a.evento_uuid, { fase: "EXECUTANDO" });
  diario.fechar();
  const caminho = `${dir}/diario.jsonl`;
  let txt = await Deno.readTextFile(caminho);
  const linhas = txt.trimEnd().split("\n");
  // adultera a 2ª linha (evento b) e acrescenta uma linha cortada
  linhas[1] = linhas[1].replace('"fase":"RECEBIDO"', '"fase":"CONCLUIDO"');
  txt = linhas.join("\n") + "\n" + linhas[2].slice(0, 25);
  await Deno.writeTextFile(caminho, txt);
  const { diario: d2 } = await novo(dir);
  assertEquals(d2.linhasIgnoradas, 2);
  assertEquals(d2.obter(a.evento_uuid)?.fase, "EXECUTANDO");
  assertEquals(d2.obter(b.evento_uuid), undefined, "registro adulterado não vale");
  d2.fechar();
});

Deno.test("chave do diário trocada: metadados legíveis, payload ilegível (o agente aguarda a reentrega do DFP)", async () => {
  const { dir, diario } = await novo();
  const a = envelopeExemplo("auto.definitivo", { doc: "a" });
  await diario.registrarEventos([{ envelope: a, conector: "c1", sistema: "ECIDADE" }]);
  diario.fechar();
  const { diario: d2 } = await novo(dir, { chave: new Uint8Array(32).fill(9) });
  assertEquals(d2.obter(a.evento_uuid)?.evento, "auto.definitivo");
  assertEquals(await d2.envelope(a.evento_uuid), null);
  assertEquals(d2.cifrasIlegiveis, 1);
  // reentrega do DFP: o payload é regravado com a chave atual
  const r = await d2.registrarEventos([{ envelope: a, conector: "c1", sistema: "ECIDADE" }]);
  assertEquals(r.get(a.evento_uuid), "EXISTENTE");
  d2.fechar();
});

Deno.test("conclusão: retornos entregues concluem o evento e apagam o envelope; compactação descarta metadados vencidos (LGPD)", async () => {
  let agora = Date.now();
  const { dir, diario } = await novo(undefined, { agora: () => agora });
  const a = envelopeExemplo("auto.definitivo", { doc: "a" });
  await diario.registrarEventos([{ envelope: a, conector: "c1", sistema: "ECIDADE" }]);
  const ru = crypto.randomUUID();
  await diario.registrarRetornos(a.evento_uuid, "c1", [{ evento_uuid: ru, evento: "ecidade.debito_lancado" }]);
  assertEquals(diario.obter(a.evento_uuid)?.fase, "EXECUTADO");
  assertEquals(diario.retornosPendentes("c1").map((x) => x.ru), [ru]);
  await diario.marcarRetorno(ru, { entregue: true, resultado: "APLICADO" });
  const e = diario.obter(a.evento_uuid)!;
  assertEquals([e.fase, e.cifra], ["CONCLUIDO", null]);
  assertEquals(diario.retornosPendentes("c1"), []);
  await diario.compactar();
  let disco = await Deno.readTextFile(`${dir}/diario.jsonl`);
  assert(disco.includes(a.evento_uuid), "metadados mantidos durante a retenção");
  agora += 8 * 86_400_000;
  await diario.compactar();
  disco = await Deno.readTextFile(`${dir}/diario.jsonl`);
  assertFalse(disco.includes(a.evento_uuid), "metadados descartados depois da retenção");
  diario.fechar();
});

Deno.test("registrarEventos: reentrega do mesmo evento não duplica; descartado no ack é reaberto; concluído só reabre se o chamador aceitar", async () => {
  const { diario } = await novo();
  const a = envelopeExemplo("auto.definitivo", { doc: "a" });
  await diario.registrarEventos([{ envelope: a, conector: "c1", sistema: "ECIDADE" }]);
  assertEquals((await diario.registrarEventos([{ envelope: a, conector: "c1", sistema: "ECIDADE" }])).get(a.evento_uuid), "EXISTENTE");
  await diario.marcarAck([{ uuid: a.evento_uuid, ack: "ADIAR", fase: "DESCARTADO" }]);
  assertEquals((await diario.registrarEventos([{ envelope: a, conector: "c1", sistema: "ECIDADE" }])).get(a.evento_uuid), "REABERTO");
  await diario.registrarRetornos(a.evento_uuid, "c1", [], "CONCLUIDO");
  assertEquals((await diario.registrarEventos([{ envelope: a, conector: "c1", sistema: "SEI" }], () => false)).get(a.evento_uuid), "EXISTENTE");
  assertEquals((await diario.registrarEventos([{ envelope: a, conector: "c1", sistema: "ECIDADE" }], () => true)).get(a.evento_uuid), "REABERTO");
  assertEquals(diario.vivos("c1").length, 1);
  diario.fechar();
});
