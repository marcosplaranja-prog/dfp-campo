// Gera supabase/functions/_shared/integracao/esquemas_gerado.ts a partir dos *.schema.json desta pasta.
// As Edge Functions (e o binário do agente) não leem arquivos fora do próprio pacote: os esquemas vão embutidos.
//   deno run --allow-read --allow-write contratos/integracao/v2/gerar_ts.ts            → (re)gera
//   deno run --allow-read contratos/integracao/v2/gerar_ts.ts --conferir                → só confere (sai com 1 se diferente)
// O teste tests/integracao_edge/contrato_test.ts também confere que a cópia embutida é igual aos arquivos.
const AQUI = new URL(".", import.meta.url);
const DESTINO = new URL("../../../supabase/functions/_shared/integracao/esquemas_gerado.ts", AQUI);

export async function gerarTexto(): Promise<string> {
  const nomes: string[] = [];
  for await (const e of Deno.readDir(AQUI)) if (e.isFile && e.name.endsWith(".schema.json")) nomes.push(e.name);
  nomes.sort();
  const partes: string[] = [];
  for (const n of nomes) {
    const obj = JSON.parse(await Deno.readTextFile(new URL(n, AQUI)));
    if (obj.$id !== n) throw new Error(`${n}: $id deve ser igual ao nome do arquivo (veio ${obj.$id})`);
    partes.push(`  ${JSON.stringify(n)}: ${JSON.stringify(obj)},`);
  }
  return [
    "// ARQUIVO GERADO — não edite. Fonte: contratos/integracao/v2/*.schema.json",
    "// Regerar: deno run --allow-read --allow-write contratos/integracao/v2/gerar_ts.ts",
    "// deno-fmt-ignore-file",
    "export const ESQUEMAS: Record<string, Record<string, unknown>> = {",
    ...partes,
    "};",
    "",
  ].join("\n");
}

if (import.meta.main) {
  const novo = await gerarTexto();
  if (Deno.args.includes("--conferir")) {
    let atual = "";
    try {
      atual = await Deno.readTextFile(DESTINO);
    } catch { /* ausente */ }
    if (atual !== novo) {
      console.error("esquemas_gerado.ts desatualizado: rode contratos/integracao/v2/gerar_ts.ts");
      Deno.exit(1);
    }
    console.log("esquemas_gerado.ts em dia");
  } else {
    await Deno.writeTextFile(DESTINO, novo);
    console.log(`gerado: ${DESTINO.pathname}`);
  }
}
