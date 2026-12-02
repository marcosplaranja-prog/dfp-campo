// Dublê do cliente de serviço do Supabase para os testes de integração das Edge Functions: as RPCs e as consultas vão ao
// BANCO REAL de teste (PostgreSQL local, migrações da 2.14 aplicadas) por psql, COMO o papel service_role (igual ao PostgREST:
// confere os GRANTs de verdade). Erros voltam como no supabase-js: {message, code = SQLSTATE}. Storage: URL assinada fictícia
// (o teste confere o caminho pedido). Variáveis: PGHOST/PGPORT/PGUSER e DFP_INT_EDGE_DB (banco do teste). Dados fictícios.
export const BANCO = Deno.env.get("DFP_INT_EDGE_DB") ?? "";

/** Funções que devolvem SETOF (o PostgREST devolve uma lista JSON). */
const CONJUNTOS = new Set(["dfp_srv_fila_pull", "dfp_fila_reservar_eventos"]);

export function lit(v: unknown): string {
  if (v === null || v === undefined) return "null";
  if (typeof v === "boolean") return v ? "true" : "false";
  if (typeof v === "number") return String(v);
  if (typeof v === "object") return `$J$${JSON.stringify(v)}$J$::jsonb`;
  return `$T$${String(v)}$T$`;
}
function litCol(v: unknown): string {
  if (v !== null && typeof v === "object") return `$J$${JSON.stringify(v)}$J$`;
  return lit(v);
}

export interface ResultadoSql {
  out: string;
  err: string;
  ok: boolean;
}

/** Executa SQL no banco do teste (superusuário, salvo "como" = papel). */
export async function sql(q: string, como?: string): Promise<ResultadoSql> {
  const pre = como ? `set role ${como}; ` : "";
  const c = new Deno.Command("psql", {
    args: ["-X", "-q", "-tA", "-v", "ON_ERROR_STOP=1", "-v", "VERBOSITY=verbose", "-d", BANCO, "-c", pre + q],
    stdout: "piped",
    stderr: "piped",
    env: { PGTZ: "America/Sao_Paulo", PGOPTIONS: "-c client_min_messages=warning" },
  });
  const r = await c.output();
  return { out: new TextDecoder().decode(r.stdout).trim(), err: new TextDecoder().decode(r.stderr).trim(), ok: r.success };
}

/** Uma linha (a última) do resultado; lança se falhar. */
export async function q1(s: string): Promise<string> {
  const r = await sql(s);
  if (!r.ok) throw new Error(r.err);
  return r.out.split("\n").pop() ?? "";
}

export async function qjson<T = unknown>(s: string): Promise<T> {
  const t = await q1(s);
  return (t ? JSON.parse(t) : null) as T;
}

function erroPg(err: string): { message: string; code?: string } {
  // VERBOSITY verbose: "ERROR:  42501: DFP: mensagem\nLOCATION: …"
  const m = /ERROR:\s+([0-9A-Z]{5}):\s*([^\n]*)/.exec(err);
  if (m) return { code: m[1], message: m[2] };
  return { message: err.replace(/^.*ERROR:\s*/s, "").split("\n")[0] };
}

type Res = { data: unknown; error: { message: string; code?: string } | null; count?: number | null };

/** Construtor de consulta mínimo (select/eq, insert/update, maybeSingle/single) — o suficiente para despachar-webhooks. */
class Consulta implements PromiseLike<Res> {
  private filtros: string[] = [];
  private cols = "*";
  private modo: "select" | "insert" | "update" = "select";
  private linha: Record<string, unknown> = {};
  constructor(private tabela: string) {}
  select(c = "*") {
    if (this.modo === "select") this.cols = c;
    return this;
  }
  eq(c: string, v: unknown) {
    this.filtros.push(`${c} = ${lit(v)}`);
    return this;
  }
  insert(l: Record<string, unknown>) {
    this.modo = "insert";
    this.linha = l;
    return this;
  }
  update(l: Record<string, unknown>) {
    this.modo = "update";
    this.linha = l;
    return this;
  }
  private onde() {
    return this.filtros.join(" and ") || "true";
  }
  private async exec(unico: boolean): Promise<Res> {
    let s: string;
    if (this.modo === "insert") {
      const ks = Object.keys(this.linha);
      s = `with x as (insert into public.${this.tabela} (${ks.join(", ")}) values (${ks.map((k) => litCol(this.linha[k])).join(", ")}) returning *) select row_to_json(x)::text from x`;
    } else if (this.modo === "update") {
      const sets = Object.entries(this.linha).map(([k, v]) => `${k} = ${litCol(v)}`).join(", ");
      s = `with x as (update public.${this.tabela} set ${sets} where ${this.onde()} returning 1 as ok) select row_to_json(x)::text from x`;
    } else {
      s = `select row_to_json(x)::text from (select ${this.cols} from public.${this.tabela} where ${this.onde()}${unico ? " limit 1" : ""}) x`;
    }
    const r = await sql(s, "service_role");
    if (!r.ok) return { data: null, error: erroPg(r.err) };
    const linhas = r.out ? r.out.split("\n").filter(Boolean).map((l) => JSON.parse(l)) : [];
    return { data: unico ? (linhas[0] ?? null) : linhas, error: null };
  }
  maybeSingle() {
    return this.exec(true);
  }
  single() {
    return this.exec(true);
  }
  then<A = Res, B = never>(ok?: ((v: Res) => A | PromiseLike<A>) | null, falha?: ((e: unknown) => B | PromiseLike<B>) | null): PromiseLike<A | B> {
    return this.exec(false).then(ok, falha);
  }
}

export const chamadas: string[] = [];
export const urlsAssinadas: { bucket: string; path: string; segundos: number }[] = [];

export const admin = {
  async rpc(nome: string, args: Record<string, unknown> = {}): Promise<Res> {
    chamadas.push(nome);
    const lista = Object.entries(args).map(([k, v]) => `${k} := ${lit(v)}`).join(", ");
    const s = CONJUNTOS.has(nome)
      ? `select coalesce(jsonb_agg(to_jsonb(x)), '[]'::jsonb)::text from public.${nome}(${lista}) x`
      : `select to_jsonb(public.${nome}(${lista}))::text`;
    const r = await sql(s, "service_role");
    if (!r.ok) return { data: null, error: erroPg(r.err) };
    // setof jsonb: to_jsonb(x) de um valor jsonb é o próprio valor; setof tabela: a linha como objeto
    return { data: r.out ? JSON.parse(r.out) : null, error: null };
  },
  from(t: string) {
    return new Consulta(t);
  },
  storage: {
    from(bucket: string) {
      return {
        createSignedUrl(path: string, segundos: number) {
          urlsAssinadas.push({ bucket, path, segundos });
          return Promise.resolve({ data: { signedUrl: `https://armazenamento.exemplo.test/object/sign/${bucket}/${path}?token=ficticio&expira=${segundos}` }, error: null });
        },
      };
    },
  },
};
