// Linha de comando e instalação (síntese §6.11): o agente roda com AS MESMAS permissões do binário (deno compile), recusa
// configuração com segredo, e o instalar.sh deixa segredos 0600 do root, config sem segredo, diário 0700, unidade endurecida
// com LoadCredential — idempotente.
import { assert, assertEquals, assertFalse, assertMatch } from "@std/assert";
import { lerArgs } from "../src/main.ts";

import { agenteCli } from "./_ambiente.test.ts";

const AGENTE = new URL("../", import.meta.url).pathname;

Deno.test("lerArgs: comando, --opção valor, --opção=valor, sinalizadores", () => {
  assertEquals(lerArgs(["executar", "--config", "/x.toml", "--uma-vez"]), { comando: "executar", opcoes: { config: "/x.toml", "uma-vez": true } });
  assertEquals(lerArgs(["simular", "--arquivo=ev.json"]).opcoes.arquivo, "ev.json");
  assertEquals(lerArgs([]).comando, "ajuda");
});

Deno.test("CLI com as permissões do binário: versao, ajuda, gerar-chave; comando desconhecido = 2", async () => {
  const v = await agenteCli(["versao"]);
  assertEquals(v.code, 0, v.err);
  const j = JSON.parse(v.out);
  assertEquals([j.agente, j.contrato, j.pacote_ecidade_maior], ["1.0.0", 2, 1]);
  const a = await agenteCli(["ajuda"]);
  assertMatch(a.out, /executar \[--uma-vez\]/);
  const k = await agenteCli(["gerar-chave"]);
  assertEquals(atob(k.out.trim()).length, 32);
  assertEquals((await agenteCli(["voar"])).code, 2);
});

Deno.test("CLI: configuração com segredo ou inválida → sai com 1 e diz o que corrigir, sem ecoar o valor", async () => {
  const dir = await Deno.makeTempDir();
  const cfg = `${dir}/config.toml`;
  const ex = await Deno.readTextFile(`${AGENTE}config.exemplo.toml`);
  await Deno.writeTextFile(cfg, ex.replace("[ecidade]", '[ecidade]\nsenha = "senha-ficticia-que-nao-pode-aparecer"'));
  const r = await agenteCli(["verificar", "--config", cfg]);
  assertEquals(r.code, 1);
  assertMatch(r.out + r.err, /segredo no arquivo de configuração/);
  assertFalse((r.out + r.err).includes("senha-ficticia-que-nao-pode-aparecer"));
  const s = await agenteCli(["executar", "--config", `${dir}/nao-existe.toml`]);
  assertEquals(s.code, 1);
});

Deno.test("CLI verificar: segredo ausente aponta a origem esperada; DFP inacessível vira relatório (ok=false), nunca exceção", async () => {
  const dir = await Deno.makeTempDir();
  const cfg = `${dir}/config.toml`;
  const ex = await Deno.readTextFile(`${AGENTE}config.exemplo.toml`);
  await Deno.writeTextFile(
    cfg,
    ex.replace("https://exemplo-projeto.supabase.co/functions/v1", "http://127.0.0.1:9/functions/v1")
      .replace("tempo_limite_s = 30", "tempo_limite_s = 5\npermitir_http = true").replace('host = "ecidade-db.prefeitura.exemplo"', 'host = "127.0.0.1"')
      .replace('sslmode = "verify-full"', 'sslmode = "disable"').replace("porta = 5432", "porta = 9").replace("/var/lib/dfp-agente", `${dir}/diario`)
      .replace("/etc/dfp-agente/segredos", `${dir}/segredos`),
  );
  const semSegredo = await agenteCli(["verificar", "--config", cfg]);
  assertEquals(semSegredo.code, 1);
  assertMatch(semSegredo.out, /dfp_segredo_ecidade não encontrado/);
  const env = { DFP_AGENTE_DFP_SEGREDO_ECIDADE: "segredo-ficticio-cli-000000000000000000000000000000000001", DFP_AGENTE_DIARIO_CHAVE: btoa("x".repeat(32)) };
  const r = await agenteCli(["verificar", "--config", cfg], env);
  assertEquals(r.code, 1, r.err);
  const j = JSON.parse(r.out);
  assertEquals([j.ok, j.configuracao.ok, j.ecidade.dfp.ok], [false, true, false]);
  assertEquals(j.configuracao.segredos.dfp_segredo_ecidade, "ambiente", "a origem aparece; o valor nunca");
  assertFalse(r.out.includes(env.DFP_AGENTE_DFP_SEGREDO_ECIDADE));
});

Deno.test("instalar.sh (prefixo de teste): segredos 0600 em diretório 0700, chave do diário gerada, config sem segredo, LoadCredential, idempotente", async () => {
  const raiz = await Deno.makeTempDir({ prefix: "dfp-instalar-" });
  const bin = `${raiz}/dfp-agente-binario`;
  await Deno.writeTextFile(bin, '#!/bin/sh\necho \'{"agente":"1.0.0"}\'\n');
  await Deno.chmod(bin, 0o755);
  const rodar = async (args: string[], entrada?: string) => {
    const p = new Deno.Command("bash", {
      args: [`${AGENTE}instalar.sh`, "--raiz", raiz, "--sem-usuario", "--sem-systemd", ...args],
      stdin: entrada === undefined ? "null" : "piped",
      stdout: "piped",
      stderr: "piped",
    }).spawn();
    if (entrada !== undefined) {
      const w = p.stdin.getWriter();
      await w.write(new TextEncoder().encode(entrada));
      await w.close();
    }
    const r = await p.output();
    return { code: r.code, out: new TextDecoder().decode(r.stdout), err: new TextDecoder().decode(r.stderr) };
  };
  const r1 = await rodar(["--binario", bin]);
  assertEquals(r1.code, 0, r1.err);
  const modo = async (p: string) => ((await Deno.stat(p)).mode! & 0o777).toString(8);
  assertEquals(await modo(`${raiz}/etc/dfp-agente/segredos`), "700");
  assertEquals(await modo(`${raiz}/etc/dfp-agente/segredos/diario_chave`), "600");
  assertEquals(atob((await Deno.readTextFile(`${raiz}/etc/dfp-agente/segredos/diario_chave`)).trim()).length, 32);
  assertEquals(await modo(`${raiz}/var/lib/dfp-agente`), "700");
  assertEquals(await modo(`${raiz}/usr/local/bin/dfp-agente`), "755");
  assertEquals(await Deno.readTextFile(`${raiz}/etc/dfp-agente/config.toml`), await Deno.readTextFile(`${AGENTE}config.exemplo.toml`));
  const unidade = await Deno.readTextFile(`${raiz}/etc/systemd/system/dfp-agente.service`);
  for (const k of ["User=dfp-agente", "NoNewPrivileges=true", "ProtectSystem=strict", "CapabilityBoundingSet=", "ReadWritePaths=/var/lib/dfp-agente"]) {
    assert(unidade.includes(k), k);
  }
  // segredo lido da entrada padrão (nunca da linha de comando)
  const r2 = await rodar(["--segredo", "dfp_segredo_ecidade"], "segredo-ficticio-instalar-00000000000000000000000000000000001\n");
  assertEquals(r2.code, 0, r2.err);
  assertFalse((r2.out + r2.err).includes("segredo-ficticio-instalar"), "o valor não é ecoado");
  assertEquals(await Deno.readTextFile(`${raiz}/etc/dfp-agente/segredos/dfp_segredo_ecidade`), "segredo-ficticio-instalar-00000000000000000000000000000000001");
  assertEquals(await modo(`${raiz}/etc/dfp-agente/segredos/dfp_segredo_ecidade`), "600");
  const dropin = await Deno.readTextFile(`${raiz}/etc/systemd/system/dfp-agente.service.d/credenciais.conf`);
  assertMatch(dropin, /LoadCredential=dfp_segredo_ecidade:\/etc\/dfp-agente\/segredos\/dfp_segredo_ecidade/);
  assertMatch(dropin, /LoadCredential=diario_chave:/);
  assertFalse(dropin.includes("ecidade_senha"), "só os segredos que existem");
  assertEquals((await rodar(["--segredo", "nome_inventado"], "x")).code, 1);
  // idempotente: rodar de novo não troca a chave do diário nem a configuração editada
  const chave = await Deno.readTextFile(`${raiz}/etc/dfp-agente/segredos/diario_chave`);
  await Deno.writeTextFile(`${raiz}/etc/dfp-agente/config.toml`, "# editado pelo município\n", { append: true });
  await Deno.chmod(`${raiz}/etc/dfp-agente/segredos/dfp_segredo_ecidade`, 0o644);
  const r3 = await rodar(["--binario", bin]);
  assertEquals(r3.code, 0, r3.err);
  assertEquals(await Deno.readTextFile(`${raiz}/etc/dfp-agente/segredos/diario_chave`), chave);
  assertMatch(await Deno.readTextFile(`${raiz}/etc/dfp-agente/config.toml`), /editado pelo município/);
  assertEquals(await modo(`${raiz}/etc/dfp-agente/segredos/dfp_segredo_ecidade`), "600", "permissão corrigida");
  await Deno.remove(raiz, { recursive: true });
});
