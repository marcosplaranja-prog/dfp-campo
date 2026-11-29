// Edge Function "monitorar-leis" (verify_jwt = false; protegida por DFP_CRON_SECRET, como despachar-webhooks).
// Para cada fonte oficial cadastrada em dfp_leis_monitoradas: baixa a página, extrai o texto, calcula SHA-256
// e compara com a última leitura. Mudou → status ALTERADA (o admin revisa). Nunca altera a base jurídica sozinha.
// Proteções: só https, sem IP/host interno, tempo limite, tamanho máximo e no máximo 3 redirecionamentos.
import { clienteServico, iguaisTempoConstante, sha256Hex } from "../_shared/comum.ts";

const LOTE = 40;
const TEMPO_MS = 15000;
const MAX_BYTES = 5 * 1024 * 1024;

/** Bloqueia endereços internos (evita usar a função para sondar a rede do servidor). */
export function urlPermitida(bruta: string): URL | null {
  let u: URL;
  try { u = new URL(bruta); } catch { return null; }
  if (u.protocol !== "https:" || u.username || u.password) return null;
  const h = u.hostname.toLowerCase().replace(/^\[|\]$/g, "");
  if (!h.includes(".") || /^(localhost|.*\.local|.*\.internal|.*\.lan|metadata\..*)$/.test(h)) return null;
  if (/^\d{1,3}(\.\d{1,3}){3}$/.test(h) || h.includes(":")) return null; // IP literal (v4/v6): nunca
  return u;
}

/** Texto "estável" da página: sem scripts, estilos, tags e espaços repetidos (reduz falso alarme). */
export function textoEstavel(html: string): string {
  return html
    .replace(/<script[\s\S]*?<\/script>/gi, " ").replace(/<style[\s\S]*?<\/style>/gi, " ")
    .replace(/<!--[\s\S]*?-->/g, " ").replace(/<[^>]+>/g, " ")
    .replace(/&nbsp;/g, " ").replace(/\s+/g, " ").trim();
}

async function baixar(url: URL): Promise<{ texto: string; bytes: number }> {
  let atual = url;
  for (let salto = 0; salto <= 3; salto++) {
    const ctrl = new AbortController();
    const timer = setTimeout(() => ctrl.abort(), TEMPO_MS);
    try {
      const r = await fetch(atual, { redirect: "manual", signal: ctrl.signal, headers: { "User-Agent": "DFP-Campo-monitor-leis/2.2" } });
      if (r.status >= 300 && r.status < 400) {
        const prox = urlPermitida(new URL(r.headers.get("location") ?? "", atual).toString());
        if (!prox) throw new Error("redirecionamento para endereço não permitido");
        atual = prox;
        continue;
      }
      if (!r.ok) throw new Error(`HTTP ${r.status}`);
      const buf = new Uint8Array(await r.arrayBuffer());
      if (buf.length > MAX_BYTES) throw new Error("página maior que 5 MB");
      const tipo = r.headers.get("content-type") ?? "";
      const bruto = new TextDecoder().decode(buf);
      // PDF ou outro binário: compara os bytes; HTML/texto: compara o texto limpo
      return { texto: /html|text|xml|json/i.test(tipo) ? textoEstavel(bruto) : bruto, bytes: buf.length };
    } finally {
      clearTimeout(timer);
    }
  }
  throw new Error("redirecionamentos demais");
}

Deno.serve(async (req: Request) => {
  const segredoCron = Deno.env.get("DFP_CRON_SECRET") ?? "";
  if (!segredoCron || !iguaisTempoConstante(req.headers.get("x-dfp-cron-secret") ?? "", segredoCron)) {
    return new Response(JSON.stringify({ error: "não autorizado" }), { status: 401 });
  }
  const admin = clienteServico();
  const { data: fontes, error } = await admin.from("dfp_leis_monitoradas")
    .select("id, url_fonte, ultimo_hash, status")
    .order("verificado_em", { ascending: true, nullsFirst: true }).limit(LOTE);
  if (error) return new Response(JSON.stringify({ error: error.message }), { status: 500 });

  let ok = 0, alteradas = 0, erros = 0;
  for (const f of fontes ?? []) {
    const agora = new Date().toISOString();
    const url = urlPermitida(f.url_fonte);
    if (!url) {
      await admin.from("dfp_leis_monitoradas").update({ status: "ERRO", detalhe: "Endereço não permitido (use https de site público).", verificado_em: agora }).eq("id", f.id);
      erros++; continue;
    }
    try {
      const { texto, bytes } = await baixar(url);
      const hash = await sha256Hex(texto);
      if (!f.ultimo_hash) {
        await admin.from("dfp_leis_monitoradas").update({ ultimo_hash: hash, ultimo_tamanho: bytes, status: "OK", detalhe: "Primeira leitura registrada.", verificado_em: agora }).eq("id", f.id);
        ok++;
      } else if (hash !== f.ultimo_hash) {
        await admin.from("dfp_leis_monitoradas").update({ ultimo_hash: hash, ultimo_tamanho: bytes, status: "ALTERADA", alterado_em: agora,
          detalhe: "O conteúdo da página mudou. Confira a norma e publique a nova versão na base jurídica, se for o caso.", verificado_em: agora }).eq("id", f.id);
        alteradas++;
      } else {
        // mantém ALTERADA até alguém revisar; ERRO/NOVA voltam para OK
        const status = f.status === "ALTERADA" ? "ALTERADA" : (f.status === "REVISADA" ? "REVISADA" : "OK");
        await admin.from("dfp_leis_monitoradas").update({ status, verificado_em: agora, ultimo_tamanho: bytes }).eq("id", f.id);
        ok++;
      }
    } catch (e) {
      const msg = (e as Error).name === "AbortError" ? "tempo limite" : String((e as Error).message ?? e).slice(0, 160);
      await admin.from("dfp_leis_monitoradas").update({ status: f.status === "ALTERADA" ? "ALTERADA" : "ERRO", detalhe: `Falha ao ler a fonte: ${msg}`, verificado_em: agora }).eq("id", f.id);
      erros++;
    }
  }
  return new Response(JSON.stringify({ verificadas: (fontes ?? []).length, ok, alteradas, erros }), { headers: { "Content-Type": "application/json" } });
});
