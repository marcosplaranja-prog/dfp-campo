// Banco de teste do DFP (PostgreSQL local com as migrações A+B+C) visto como o cliente de serviço do Supabase: RPCs e
// leituras como service_role, por psql. Só para tests/sei/integracao_banco_test.ts (DFP_SEI_TEST_DB).
import type { AdminSei } from "../../supabase/functions/sei-direto/index.ts";

export class BancoTeste {
  chamadas: string[] = [];
  constructor(readonly db: string) {}

  /** executa SQL como postgres; devolve a última linha (ou lança com a mensagem do ERROR) */
  async sql(q: string): Promise<string> {
    const c = new Deno.Command("psql", { args: ["-X", "-q", "-tA", "-v", "ON_ERROR_STOP=1", "-d", this.db, "-c", q], stdout: "piped", stderr: "piped" });
    const r = await c.output();
    const out = new TextDecoder().decode(r.stdout).trim();
    if (!r.success) {
      const err = new TextDecoder().decode(r.stderr);
      throw new Error((/ERROR:\s+(.*)/.exec(err)?.[1] ?? err).trim());
    }
    return out.split("\n").filter(Boolean).pop() ?? "";
  }

  /** consulta que devolve um único jsonb */
  async json<T = unknown>(q: string): Promise<T> {
    const o = await this.sql(q);
    return (o ? JSON.parse(o) : null) as T;
  }

  /** como usuário do app (authenticated, com o JWT do servidor) */
  async comoUsuario<T = unknown>(uid: string, q: string): Promise<T> {
    return await this.json<T>(`select set_config('request.jwt.claim.sub', '${uid}', false); set role authenticated; ${q}`);
  }

  static lit(v: unknown): string {
    if (v === null || v === undefined) return "null";
    if (typeof v === "boolean") return v ? "true" : "false";
    if (typeof v === "number") return String(v);
    const tag = `q${crypto.randomUUID().replace(/-/g, "").slice(0, 10)}`;
    if (typeof v === "object") return `$${tag}$${JSON.stringify(v)}$${tag}$::jsonb`;
    return `$${tag}$${String(v)}$${tag}$`;
  }

  /** o cliente de serviço (service_role) que a Edge Function usa */
  admin(armazenamento: Map<string, Uint8Array>): AdminSei {
    const setof = new Set(["dfp_srv_fila_pull"]);
    return {
      rpc: async (nome, args) => {
        this.chamadas.push(nome);
        const lista = Object.entries(args).map(([k, v]) => `${k} := ${BancoTeste.lit(v)}`).join(", ");
        const q = setof.has(nome)
          ? `set role service_role; select coalesce(jsonb_agg(x), '[]'::jsonb) from public.${nome}(${lista}) x`
          : `set role service_role; select to_jsonb(public.${nome}(${lista}))`;
        try {
          return { data: await this.json(q), error: null };
        } catch (e) {
          return { data: null, error: { message: (e as Error).message } };
        }
      },
      from: (tabela: string) => ({
        select: (colunas: string) => {
          const filtros: string[] = [];
          const q = {
            eq: (c: string, v: unknown) => {
              filtros.push(`${c} = ${BancoTeste.lit(v)}`);
              return q;
            },
            then: (ok: (r: { data: unknown; error: { message: string } | null }) => unknown, falha?: (e: unknown) => unknown) =>
              this.json(`set role service_role; select coalesce(jsonb_agg(row_to_json(x)), '[]'::jsonb) from (select ${colunas} from public.${tabela} where ${filtros.join(" and ") || "true"}) x`)
                .then((data) => ok({ data, error: null }), (e) => falha ? falha(e) : ok({ data: null, error: { message: String(e) } })),
          };
          return q;
        },
      }),
      storage: {
        from: (_b: string) => ({
          download: (path: string) => {
            const b = armazenamento.get(path);
            return Promise.resolve(b ? { data: new Blob([b as BlobPart]), error: null } : { data: null, error: { message: "Object not found" } });
          },
        }),
      },
    };
  }
}
