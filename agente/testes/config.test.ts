// Configuração e segredos (síntese §6.8; CRITICA E18): segredos nunca no arquivo; https; papel sem superusuário.
import { assert, assertEquals, assertMatch, assertRejects, assertThrows } from "@std/assert";
import { carregarSegredos, configDeTexto, ErroConfig } from "../src/config.ts";
import { decodificarChaveDiario, gerarChave, lerSegredo } from "../src/segredos.ts";

const EXEMPLO = new URL("../config.exemplo.toml", import.meta.url);

function problemas(f: () => unknown): string {
  try {
    f();
  } catch (e) {
    if (e instanceof ErroConfig) return e.problemas.join(" | ");
    throw e;
  }
  return "";
}

Deno.test("config.exemplo.toml é válido e seguro por padrão (simulação local ligada, TLS verify-full)", () => {
  const cfg = configDeTexto(Deno.readTextFileSync(EXEMPLO), "config.exemplo.toml");
  assertEquals(cfg.ecidade.dry_run, true);
  assertEquals(cfg.ecidade.sslmode, "verify-full");
  assertEquals(cfg.ecidade.usuario, "dfp_agente");
  assert(cfg.dfp.url.startsWith("https://"));
  assertEquals(cfg.sei.ativo, false);
});

Deno.test("segredo colado no config.toml é recusado (qualquer seção, qualquer nome de segredo)", () => {
  const base = Deno.readTextFileSync(EXEMPLO);
  for (const linha of ['segredo_ecidade = "abc"', 'senha = "x"', 'password = "x"', 'token = "x"', 'chave_acesso = "x"', 'hmac = "x"']) {
    const p = problemas(() => configDeTexto(base.replace("[ecidade]", `[ecidade]\n${linha}`)));
    assertMatch(p, /segredo no arquivo de configuração/, linha);
  }
  assertMatch(problemas(() => configDeTexto(base.replace("[sei]", '[sei]\nchave_acesso = "chave-ficticia"'))), /sei\.chave_acesso: segredo/);
});

Deno.test("validações: https obrigatório, chave desconhecida, superusuário, nenhum conector ativo, conectores iguais", () => {
  const base = Deno.readTextFileSync(EXEMPLO);
  assertMatch(problemas(() => configDeTexto(base.replace('url = "https://exemplo-projeto', 'url = "http://exemplo-projeto'))), /dfp\.url: use https/);
  assertEquals(
    problemas(() =>
      configDeTexto(
        base.replace('url = "https://exemplo-projeto', 'url = "http://exemplo-projeto').replace(
          "tempo_limite_s = 30",
          "tempo_limite_s = 30\npermitir_http = true",
        ),
      )
    ),
    "",
  );
  assertMatch(problemas(() => configDeTexto(base.replace("[dfp]", "[dfp]\nintervalo = 3"))), /chave desconhecida: dfp\.intervalo/);
  assertMatch(problemas(() => configDeTexto(base.replace('usuario = "dfp_agente"', 'usuario = "postgres"'))), /nunca um superusuário/);
  assertMatch(problemas(() => configDeTexto(base.replace("[ecidade]\nativo = true", "[ecidade]\nativo = false"))), /nenhum conector ativo/);
  assertMatch(
    problemas(() => configDeTexto(base.replace('ativo = false\nconector = "con_exemplo_sei"', 'ativo = true\nconector = "con_exemplo_ecidade"'))),
    /diferentes/,
  );
  assertMatch(problemas(() => configDeTexto("[dfp]\nurl = 3\n[ecidade]\nativo = true")), /dfp\.url/);
  assertMatch(problemas(() => configDeTexto("isto não é toml = = =")), /TOML inválido/);
  assertMatch(
    problemas(() =>
      configDeTexto(base.replace('url = "https://exemplo-projeto.supabase.co/functions/v1"', 'url = "https://usuario:senha@exemplo.test/functions/v1"'))
    ),
    /usuário\/senha na URL/,
  );
});

Deno.test("segredos: systemd (LoadCredential) > variável de ambiente > arquivo 0600; arquivo legível por outros é recusado", async () => {
  const cred = await Deno.makeTempDir();
  const dir = await Deno.makeTempDir();
  const env = new Map<string, string>();
  const f = { diretorioCredenciais: cred, diretorioSegredos: dir, env: (k: string) => env.get(k), uid: Deno.uid() };
  assertEquals(await lerSegredo("dfp_segredo_ecidade", f), null);
  await Deno.writeTextFile(`${dir}/dfp_segredo_ecidade`, "do-arquivo\n", { mode: 0o600 });
  await Deno.chmod(`${dir}/dfp_segredo_ecidade`, 0o600);
  assertEquals(await lerSegredo("dfp_segredo_ecidade", f), { valor: "do-arquivo", origem: "arquivo" });
  env.set("DFP_AGENTE_DFP_SEGREDO_ECIDADE", "do-ambiente");
  assertEquals((await lerSegredo("dfp_segredo_ecidade", f))?.origem, "ambiente");
  await Deno.writeTextFile(`${cred}/dfp_segredo_ecidade`, "do-systemd");
  assertEquals(await lerSegredo("dfp_segredo_ecidade", f), { valor: "do-systemd", origem: "systemd" });
  // arquivo com permissão aberta: recusado mesmo que exista
  env.clear();
  await Deno.remove(`${cred}/dfp_segredo_ecidade`);
  await Deno.chmod(`${dir}/dfp_segredo_ecidade`, 0o644);
  await assertRejects(() => lerSegredo("dfp_segredo_ecidade", f), Error, "chmod 600");
});

Deno.test("carregarSegredos: obrigatórios por conector ativo, chave do diário de 32 bytes, segredo curto recusado, origem informada sem o valor", async () => {
  const cfg = configDeTexto(Deno.readTextFileSync(EXEMPLO));
  const env = new Map<string, string>();
  const fonte = { diretorioCredenciais: null, diretorioSegredos: null, env: (k: string) => env.get(k) };
  await assertRejects(() => carregarSegredos(cfg, fonte), ErroConfig, "dfp_segredo_ecidade não encontrado");
  env.set("DFP_AGENTE_DFP_SEGREDO_ECIDADE", "curto");
  env.set("DFP_AGENTE_DIARIO_CHAVE", "não é base64 de 32 bytes");
  const e = await assertRejects(() => carregarSegredos(cfg, fonte), ErroConfig);
  assertMatch(e.message, /curto demais/);
  assertMatch(e.message, /diario_chave deve ter 32 bytes/);
  env.set("DFP_AGENTE_DFP_SEGREDO_ECIDADE", "segredo-ficticio-0000000000000000000000000000000000000001");
  env.set("DFP_AGENTE_DIARIO_CHAVE", gerarChave());
  const s = await carregarSegredos(cfg, fonte);
  assertEquals(s.diario_chave.length, 32);
  assertEquals(s.origens.dfp_segredo_ecidade, "ambiente");
  assertEquals(s.dfp_segredo_sei, null, "SEI desligado: segredo do SEI não é exigido");
});

Deno.test("chave do diário: base64 ou hexadecimal de 32 bytes; gerarChave produz 32 bytes aleatórios", () => {
  assertEquals(decodificarChaveDiario("00".repeat(32)).length, 32);
  assertThrows(() => decodificarChaveDiario(btoa("curta")));
  const a = gerarChave(), b = gerarChave();
  assert(a !== b);
  assertEquals(decodificarChaveDiario(a).length, 32);
});
