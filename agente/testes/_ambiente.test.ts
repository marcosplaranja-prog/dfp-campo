// Ambiente dos testes de integração do agente (sem testes próprios: só apoio). Dados e segredos FICTÍCIOS.
//
// Monta, na máquina de teste:
//   - DFP local: clone descartável do banco gerado pela suíte SQL (migrações da 2.14) + as Edge Functions REAIS
//     integracao-fila, integracao-retorno e integracao-pdf servidas por HTTP em 127.0.0.1:8811 (o cliente de serviço do
//     Supabase é um dublê que chama as RPCs como service_role no PostgreSQL de verdade);
//   - armazenamento de PDFs (URL assinada de 5 min) em 127.0.0.1:8812;
//   - simulador SOAP do SEI (lote G) em 127.0.0.1:8813;
//   - cópia descartável do e-Cidade (dump oficial) com o pacote dfp_integracao (lote E), o papel dfp_agente e a seed de
//     homologação.
// Variáveis:
//   DFP_AGENTE_TESTE_DFP_MODELO   banco-modelo do DFP (ex.: dfp_int_f, gerado por DFP_TEST_DB=dfp_int_f bash supabase/tests/rodar_testes.sh)
//   PGHOST/PGPORT/PGUSER          cluster do DFP (padrão /tmp, 5433, postgres)
//   DFP_AGENTE_TESTE_EC           "1" liga os testes com o e-Cidade real
//   DFP_AGENTE_TESTE_EC_HOST/_PORTA/_USUARIO  cluster do e-Cidade (padrão: socket do cluster de teste, 55433, ecidade)
//   DFP_AGENTE_TESTE_EC_ORIGEM    banco com o dump oficial (padrão ecidade; NUNCA é alterado: só serve de modelo)
//   DFP_AGENTE_TESTE_EC_MODELO    (opcional) cópia já preparada (pacote + papéis + seed) para acelerar
//   DFP_AGENTE_TESTE_MANTER=1     não apaga os bancos de teste no fim
import postgres from "postgres";
import { Agente, type GanchosAgente } from "../src/ciclo.ts";
import { configDeTexto, type SegredosAgente } from "../src/config.ts";
import { Diario } from "../src/diario.ts";
import { Log } from "../src/log.ts";
import { tratar as fila } from "../../supabase/functions/integracao-fila/index.ts";
import { tratar as retorno } from "../../supabase/functions/integracao-retorno/index.ts";
import { tratar as pdf } from "../../supabase/functions/integracao-pdf/index.ts";

const env = (k: string, p = "") => Deno.env.get(k) ?? p;
export const DFP_MODELO = env("DFP_AGENTE_TESTE_DFP_MODELO");
export const PG = { host: env("PGHOST", "/tmp"), porta: Number(env("PGPORT", "5433")), usuario: env("PGUSER", "postgres") };
export const EC = {
  ligado: env("DFP_AGENTE_TESTE_EC") === "1",
  host: env("DFP_AGENTE_TESTE_EC_HOST", "/var/lib/postgresql/ecidade_cgm/sock"),
  porta: Number(env("DFP_AGENTE_TESTE_EC_PORTA", "55433")),
  usuario: env("DFP_AGENTE_TESTE_EC_USUARIO", "ecidade"),
  origem: env("DFP_AGENTE_TESTE_EC_ORIGEM", "ecidade"),
  modelo: env("DFP_AGENTE_TESTE_EC_MODELO"),
};
export const MANTER = env("DFP_AGENTE_TESTE_MANTER") === "1";
export const PORTAS = { dfp: 8811, arquivos: 8812, sei: 8813, intercepta: 8814 };
export const RAIZ = new URL("../../", import.meta.url).pathname.replace(/\/$/, "");
export const UID_ADMIN = "11111111-1111-1111-1111-111111111111";

export const SEGREDOS_CONECTORES: Record<string, string> = {
  con_ag_ec: "segredo-ficticio-agente-ecidade-000000000000000000000000000000001",
  con_ag_sei: "segredo-ficticio-agente-sei-0000000000000000000000000000000000002",
  con_ag_man: "segredo-ficticio-agente-manaus-0000000000000000000000000000000003",
};
export const SENHA_AGENTE_EC = "senha-ficticia-agente-teste-0001";
export const CHAVE_SEI = "chave-ficticia-simulador-nit-0001";

// ------------------------------------------------------------------------------------------------ psql
export async function psql(
  db: string,
  q: string,
  o: { host?: string; porta?: number; usuario?: string; arquivo?: string; vars?: Record<string, string> } = {},
): Promise<string> {
  const args = [
    "-X",
    "-q",
    "-tA",
    "-v",
    "ON_ERROR_STOP=1",
    "-h",
    o.host ?? PG.host,
    "-p",
    String(o.porta ?? PG.porta),
    "-U",
    o.usuario ?? PG.usuario,
    "-d",
    db,
  ];
  for (const [k, v] of Object.entries(o.vars ?? {})) args.push("-v", `${k}=${v}`);
  if (o.arquivo) args.push("-f", o.arquivo);
  else args.push("-c", q);
  const r = await new Deno.Command("psql", {
    args,
    stdout: "piped",
    stderr: "piped",
    env: { PGTZ: "America/Sao_Paulo", PGCLIENTENCODING: "UTF8", PGOPTIONS: "-c client_min_messages=warning" },
  }).output();
  const out = new TextDecoder().decode(r.stdout).trim();
  if (!r.success) throw new Error(`psql ${db}: ${new TextDecoder().decode(r.stderr).trim().slice(0, 800)}`);
  return out.split("\n").filter(Boolean).pop() ?? "";
}

export function lit(v: unknown): string {
  if (v === null || v === undefined) return "null";
  if (typeof v === "boolean") return v ? "true" : "false";
  if (typeof v === "number") return String(v);
  const tag = `q${crypto.randomUUID().replace(/-/g, "").slice(0, 10)}`;
  if (typeof v === "object") return `$${tag}$${JSON.stringify(v)}$${tag}$::jsonb`;
  return `$${tag}$${String(v)}$${tag}$`;
}

// ------------------------------------------------------------------------------------------------ DFP
type Res = { data: unknown; error: { message: string; code?: string } | null };

/** Banco do DFP de teste + o "cliente de serviço" que as Edge Functions usam (RPCs como service_role, de verdade). */
export class BancoDfp {
  readonly sql: ReturnType<typeof postgres>;
  /** PDFs do armazenamento (caminho → bytes) */
  readonly arquivos = new Map<string, Uint8Array>();
  private readonly tokens = new Map<string, { path: string; expira: number }>();
  readonly rpcs: string[] = [];

  constructor(readonly db: string) {
    // deno-lint-ignore no-explicit-any
    this.sql = postgres(
      { host: PG.host, port: PG.porta, username: PG.usuario, database: db, max: 4, onnotice: () => {}, connection: { TimeZone: "America/Sao_Paulo" } } as any,
    );
  }

  async q(q: string): Promise<string> {
    return await psql(this.db, q);
  }

  async json<T = unknown>(q: string): Promise<T> {
    const o = await this.q(q);
    return (o ? JSON.parse(o) : null) as T;
  }

  /** como usuário do app (authenticated) */
  async comoUsuario<T = unknown>(uid: string, chamada: string): Promise<T> {
    return await this.json<T>(`select set_config('request.jwt.claim.sub', '${uid}', false); set role authenticated; select to_jsonb(${chamada})::text`);
  }

  private async rpc(nome: string, args: Record<string, unknown>): Promise<Res> {
    this.rpcs.push(nome);
    if (!/^[a-z_0-9]+$/.test(nome)) return { data: null, error: { message: "nome inválido" } };
    const params: unknown[] = [];
    const lista = Object.entries(args).map(([k, v]) => {
      if (v === null || v === undefined) return `${k} := null`;
      if (typeof v === "object") {
        // o driver descreve o parâmetro (jsonb) e serializa o objeto; um texto JSON viraria uma string JSON
        params.push(v);
        return `${k} := $${params.length}::jsonb`;
      }
      params.push(typeof v === "boolean" ? String(v) : v);
      return `${k} := $${params.length}`;
    }).join(", ");
    const setof = nome === "dfp_srv_fila_pull";
    try {
      const r = await this.sql.begin(async (tx) => {
        await tx`set local role service_role`;
        return setof
          ? await tx.unsafe(`select coalesce(jsonb_agg(x), '[]'::jsonb) as r from public.${nome}(${lista}) x`, params as never[])
          : await tx.unsafe(`select to_jsonb(public.${nome}(${lista})) as r`, params as never[]);
      });
      return { data: (r as unknown as { r: unknown }[])[0]?.r ?? null, error: null };
    } catch (e) {
      const x = e as { message?: string; code?: string };
      return { data: null, error: { message: String(x.message ?? e), code: x.code } };
    }
  }

  /** dublê do supabase-js de serviço (rpc + storage.createSignedUrl) */
  admin() {
    return {
      rpc: (nome: string, args: Record<string, unknown> = {}) => this.rpc(nome, args),
      storage: {
        from: (bucket: string) => ({
          createSignedUrl: (path: string, segundos: number) => {
            const token = crypto.randomUUID();
            this.tokens.set(token, { path: `${bucket}/${path}`, expira: Date.now() + segundos * 1000 });
            return Promise.resolve({ data: { signedUrl: `http://127.0.0.1:${PORTAS.arquivos}/object/sign/${bucket}/${path}?token=${token}` }, error: null });
          },
        }),
      },
    };
  }

  /** servidor de arquivos (URL assinada) */
  servirArquivo(req: Request): Response {
    const u = new URL(req.url);
    const t = this.tokens.get(u.searchParams.get("token") ?? "");
    const p = decodeURIComponent(u.pathname.replace(/^\/object\/sign\//, ""));
    if (!t || t.path !== p || t.expira < Date.now()) return new Response("token inválido", { status: 400 });
    const b = this.arquivos.get(p.replace(/^dfp-documentos\//, ""));
    if (!b) return new Response("não encontrado", { status: 404 });
    return new Response(b as BodyInit, { status: 200, headers: { "Content-Type": "application/pdf" } });
  }

  async fechar(): Promise<void> {
    await this.sql.end({ timeout: 5 }).catch(() => {});
  }
}

export const CENARIO_DFP = `
\\set ON_ERROR_STOP 1
create schema if not exists teste_agente;
create or replace function teste_agente.mod(p_slug text, p_key text, p_on boolean) returns void language sql as $$
  insert into public.tenant_feature_overrides (tenant_id, feature_key, enabled, reason)
  select t.id, p_key, p_on, 'teste agente' from public.tenants t where t.slug = p_slug
  on conflict (tenant_id, feature_key) do update set enabled = excluded.enabled, expires_at = null $$;
select teste_agente.mod('niteroi-rj', k, true) from unnest(array['integracao_ecidade', 'integracao_sei', 'campo_core', 'contencioso']) k;
select teste_agente.mod('manaus-am', k, true) from unnest(array['integracao_ecidade', 'integracao_sei', 'campo_core']) k;
update public.dfp_conectores set ativo = false where ativo;
update public.dfp_eventos_saida set status = 'DESCARTADO', reservado_em = null where status in ('PENDENTE', 'ENVIANDO', 'RESERVADO', 'ENTREGUE', 'INCERTO');
update public.tenants set settings = jsonb_set(coalesce(settings, '{}'::jsonb), '{cobranca}', coalesce(settings->'cobranca', '{}'::jsonb)
  || '{"fundamento": {"lei_encargos": "Lei Municipal ficticia 9.999/2026 (encargos)", "lei_posturas": "Lei ficticia 2.624/2008"}}'::jsonb)
 where slug = 'niteroi-rj';
insert into public.dfp_conectores (id, tenant_id, tipo, nome, sistema, modo, ativo, endpoint_url, eventos, config) values
  ('con_ag_ec', 'niteroi-rj', 'ECIDADE', 'e-Cidade Niteroi (teste agente)', 'ECIDADE', 'PULL', true, null, '{}',
   '{"instit": 1, "usuario_integracao": {"id_usuario": 9901, "login": "dfp.integracao"}, "coddepto": 9901, "modo_lancamento": "DIVERSOS",
     "origem_preferida": "CGM", "cgm": {"criar_se_ausente": false, "desempate": "MANUAL", "enviar_contatos": false, "tipo_empresa_pf": 31, "tipo_empresa_pj": 36},
     "dry_run": true, "lancamento_automatico": true, "reconciliacao_hora": "23:59", "fiscal": {"historico_arrehist": 9901}}'),
  ('con_ag_man', 'manaus-am', 'ECIDADE', 'e-Cidade Manaus (teste agente)', 'ECIDADE', 'PULL', true, null, '{}',
   '{"instit": 1, "usuario_integracao": {"id_usuario": 9901, "login": "dfp.integracao"}, "coddepto": 9901, "dry_run": true}')
on conflict (id) do nothing;
insert into public.dfp_conectores_segredos (conector_id, hmac_secret) values
  ('con_ag_ec', '${SEGREDOS_CONECTORES.con_ag_ec}'),
  ('con_ag_man', '${SEGREDOS_CONECTORES.con_ag_man}')
on conflict (conector_id) do nothing;
insert into public.dfp_ecidade_mapa_infracao (tenant_id, conector_id, chave_infracao, descricao, procdiver, receita_esperada, tipo_debito_esperado,
                                              historico_esperado, proced_divida_esperada, vigencia_inicio)
values ('niteroi-rj', 'con_ag_ec', '*', 'Padrao posturas (teste agente)', 9901, 9901, 9901, 9901, 9901, date '2000-01-01');
-- gerador de autos (sem gatilhos na carga): ciência há 60 dias, prazo de defesa vencido há 30, assinatura válida.
-- O payload traz contato e relato DE PROPÓSITO: o teste confere que nada disso sai do DFP nem aparece nos logs (L-08).
create or replace function teste_agente.auto(p_id text, p_seq int, p_razao text, p_doc text, p_valor numeric default 1234.56, p_nat text default 'PJ',
                                             p_tenant text default 'niteroi-rj') returns text language plpgsql as $$
begin
  set local session_replication_role = replica;
  insert into public.dfp_documentos (id, tenant_id, tipo, ano, seq_num, numero_doc, codigo_verificacao, status_doc, fiscal_id, fiscal_nome, razao_social, cnpj,
       inscricao, endereco, data_fato, emitido_em, payload, assinatura_meio, assinatura_status, entrega_situacao, ciencia_em, prazo_vencimento,
       pdf_path, hash_pdf_sha256, pdf_assinado_path, hash_pdf_assinado_sha256, fiscal_matricula, sujeito_natureza)
  values (p_id, p_tenant, 'AUTO DE INFRAÇÃO', 2026, p_seq, 'AI-2026-' || p_seq, 'AGT' || p_seq, 'ASSINADO',
       case when p_tenant = 'niteroi-rj' then 'u_fa' else 'm_fis' end, 'FISCAL', p_razao, p_doc,
       '', 'Rua do Teste Agente, ' || p_seq || ' - Centro', current_date - 120, now() - interval '120 days',
       jsonb_build_object('multa', 'R$ ' || p_valor, 'multa_valor', p_valor, 'infringencia', 'Art. 121 da Lei ficticia 2.624/2008',
         'sancao', 'Art. 150 da Lei ficticia 2.624/2008', 'baseLegal', 'Lei ficticia 2.624/2008', 'bairro', 'Centro',
         'telefone', '21987654321', 'email', 'autuada@exemplo.test', 'relato', 'relato que nunca sai'),
       'GOVBR', 'VALIDA', 'CIENTE', current_date - 60, current_date - 30,
       p_tenant || '/fag/AI-2026-' || p_seq || '.pdf', encode(sha256(convert_to(p_id || '-original', 'UTF8')), 'hex'),
       p_tenant || '/fag/AI-2026-' || p_seq || '-assinado.pdf', repeat('d', 64), '7000', p_nat)
  on conflict (id) do nothing;
  return p_id;
end $$;
`;

/** clona o banco-modelo do DFP e aplica o cenário do agente */
export async function clonarDfp(nome: string, cenarioExtra = ""): Promise<BancoDfp> {
  if (!DFP_MODELO) throw new Error("defina DFP_AGENTE_TESTE_DFP_MODELO");
  await psql("postgres", `drop database if exists ${nome}`);
  await psql("postgres", `create database ${nome} template ${DFP_MODELO}`);
  const arq = await Deno.makeTempFile({ suffix: ".sql" });
  try {
    await Deno.writeTextFile(arq, CENARIO_DFP + "\n" + cenarioExtra);
    await psql(nome, "", { arquivo: arq });
  } finally {
    await Deno.remove(arq).catch(() => {});
  }
  return new BancoDfp(nome);
}

export async function droparDfp(b: BancoDfp): Promise<void> {
  await b.fechar();
  if (!MANTER) await psql("postgres", `drop database if exists ${b.db}`).catch(() => {});
}

/** interceptação programável das respostas do DFP (falhas de rede, adulteração por intermediário) */
export interface Interceptador {
  /** chamado antes de entregar o pedido ao DFP; devolver Response = o DFP nem recebe */
  antes?: (rota: string, req: Request, corpo: string) => Response | null | Promise<Response | null>;
  /** chamado com a resposta do DFP; devolver Response = substitui (ex.: corta a resposta depois de o DFP gravar) */
  depois?: (rota: string, resp: Response, texto: string) => Response | null | Promise<Response | null>;
}

/** sobe as Edge Functions reais do DFP + o armazenamento de PDFs */
export function servirDfp(b: BancoDfp, interceptar: Interceptador = {}) {
  const ac = new AbortController();
  const admin = b.admin() as never;
  const pedidos: { rota: string; corpo: string; cab: Record<string, string> }[] = [];
  const s1 = Deno.serve({ port: PORTAS.dfp, hostname: "127.0.0.1", signal: ac.signal, onListen() {} }, async (req) => {
    const u = new URL(req.url);
    const rota = u.pathname.replace(/^\/functions\/v1/, "");
    const corpo = await req.clone().text();
    pedidos.push({ rota, corpo, cab: Object.fromEntries(req.headers) });
    const antes = await interceptar.antes?.(rota, req, corpo);
    if (antes) return antes;
    let resp: Response;
    if (rota.startsWith("/integracao-fila")) resp = await fila(req, admin);
    else if (rota === "/integracao-retorno") resp = await retorno(req, admin);
    else if (rota === "/integracao-pdf") resp = await pdf(req, admin);
    else resp = new Response("rota", { status: 404 });
    if (interceptar.depois) {
      const texto = await resp.clone().text();
      const x = await interceptar.depois(rota, resp, texto);
      if (x) return x;
    }
    return resp;
  });
  const s2 = Deno.serve({ port: PORTAS.arquivos, hostname: "127.0.0.1", signal: ac.signal, onListen() {} }, (req) => b.servirArquivo(req));
  return {
    url: `http://127.0.0.1:${PORTAS.dfp}/functions/v1`,
    pedidos,
    async parar() {
      ac.abort();
      await Promise.allSettled([s1.finished, s2.finished]);
    },
  };
}

// ------------------------------------------------------------------------------------------------ e-Cidade
const optsEc = () => ({ host: EC.host, porta: EC.porta, usuario: EC.usuario });

/** cópia descartável do e-Cidade com o pacote do lote E instalado (o banco de origem NUNCA é alterado) */
export async function prepararEcidade(nome: string): Promise<{ db: string; q: (s: string) => Promise<string>; dropar: () => Promise<void> }> {
  if (!/^dfp_ag_[a-z0-9_]+$/.test(nome)) throw new Error("nome de banco de teste inválido");
  const q = (s: string) => psql(nome, s, optsEc());
  await psql("postgres", `drop database if exists ${nome}`, optsEc());
  if (EC.modelo) {
    await psql("postgres", `create database ${nome} template ${EC.modelo}`, optsEc());
    // CREATE DATABASE … TEMPLATE não copia o ALTER DATABASE … SET (search_path, standard_conforming_strings do e-Cidade)
    const cfgs = await psql(
      "postgres",
      `select coalesce(string_agg(c, '|'), '') from pg_db_role_setting s join pg_database d on d.oid = s.setdatabase cross join unnest(s.setconfig) c where d.datname = '${EC.modelo}' and s.setrole = 0`,
      optsEc(),
    );
    for (const c of cfgs.split("|").filter(Boolean)) {
      const i = c.indexOf("=");
      const k = c.slice(0, i), v = c.slice(i + 1);
      await psql("postgres", k === "search_path" ? `alter database ${nome} set search_path = ${v}` : `alter database ${nome} set ${k} = ${lit(v)}`, optsEc());
    }
  } else {
    const dir = `${RAIZ}/agente/testes/ecidade`;
    const r = await new Deno.Command("bash", {
      args: [`${dir}/preparar_banco.sh`, nome],
      env: { PGHOST: EC.host, PGPORT: String(EC.porta), PGUSER: EC.usuario, ECIDADE_ORIGEM: EC.origem, PGCLIENTENCODING: "UTF8" },
      stdout: "piped",
      stderr: "piped",
    }).output();
    if (!r.success) throw new Error(`preparar_banco.sh: ${new TextDecoder().decode(r.stderr).slice(0, 800)}`);
    for (
      const [arq, vars] of [[`${RAIZ}/agente/sql/dfp_integracao_ecidade.sql`, {}], [`${RAIZ}/agente/sql/papeis.sql`, { senha_agente: SENHA_AGENTE_EC }], [
        `${dir}/seed_homologacao.sql`,
        {},
      ], [`${dir}/simulacoes.sql`, {}]] as [string, Record<string, string>][]
    ) {
      await psql(nome, "", { ...optsEc(), arquivo: arq, vars });
    }
  }
  return {
    db: nome,
    q,
    dropar: async () => {
      if (!MANTER) await psql("postgres", `drop database if exists ${nome}`, optsEc()).catch(() => {});
    },
  };
}

// ------------------------------------------------------------------------------------------------ agente
export interface AgenteTeste {
  agente: Agente;
  diario: Diario;
  linhas: string[];
  dir: string;
  /** fecha normalmente (diário e conexão) */
  fechar(): Promise<void>;
  /** "queda": fecha os recursos sem gravar nada (o diário fica como estava no disco) */
  abortar(): Promise<void>;
}

export interface OpcoesAgenteTeste {
  dfpUrl: string;
  dir?: string;
  ecidadeDb?: string | null;
  sei?: boolean;
  toml?: string;
  dryRunLocal?: boolean;
  segredos?: Partial<SegredosAgente>;
  agora?: () => number;
  ganchos?: GanchosAgente;
  chaveDiario?: Uint8Array<ArrayBuffer>;
  limitePull?: number;
  fetchSei?: typeof fetch;
}

export const CHAVE_DIARIO_TESTE = new Uint8Array(32).map((_, i) => (i * 7 + 3) & 0xff);

export function tomlTeste(o: OpcoesAgenteTeste): string {
  return `
[dfp]
url = "${o.dfpUrl}"
permitir_http = true
tempo_limite_s = 20
intervalo_s = 1
limite_pull = ${o.limitePull ?? 20}

[ecidade]
ativo = ${o.ecidadeDb ? "true" : "false"}
conector = "con_ag_ec"
host = "${EC.host}"
porta = ${EC.porta}
banco = "${o.ecidadeDb ?? "nenhum"}"
usuario = "dfp_agente"
dry_run = ${o.dryRunLocal ?? false}
varredura_min = 60

[sei]
ativo = ${o.sei ? "true" : "false"}
conector = "con_ag_sei"
url_ws = "http://127.0.0.1:${PORTAS.sei}/sei/ws/SeiWS.php"
sigla_sistema = "DFP"
orgao_sigla = "NIT"
id_orgao = "11"
unidade_geradora = "110000001"
permitir_http = true
tempo_limite_s = 10
espera_reconciliacao_s = 0

[diario]
diretorio = "${o.dir ?? "/nao-usado"}"

[log]
nivel = "debug"
${o.toml ?? ""}`;
}

export async function novoAgente(o: OpcoesAgenteTeste): Promise<AgenteTeste> {
  const dir = o.dir ?? await Deno.makeTempDir({ prefix: "dfp-agente-teste-" });
  const cfg = configDeTexto(tomlTeste({ ...o, dir }));
  const segredos: SegredosAgente = {
    dfp_segredo_ecidade: SEGREDOS_CONECTORES.con_ag_ec,
    dfp_segredo_sei: SEGREDOS_CONECTORES.con_ag_sei,
    ecidade_senha: SENHA_AGENTE_EC,
    sei_chave_acesso: CHAVE_SEI,
    diario_chave: o.chaveDiario ?? CHAVE_DIARIO_TESTE,
    origens: {},
    ...o.segredos,
  };
  const linhas: string[] = [];
  const log = new Log({ nivel: "debug", saida: (l) => linhas.push(l) });
  const diario = await Diario.abrir(dir, segredos.diario_chave, { aviso: (m, c) => log.aviso(m, c) });
  const agente = new Agente({ cfg, segredos, log, diario, agora: o.agora, ganchos: o.ganchos, fetchSei: o.fetchSei });
  return {
    agente,
    diario,
    linhas,
    dir,
    async fechar() {
      await agente.encerrar();
      diario.fechar();
    },
    async abortar() {
      agente.parar();
      await agente.conexao?.encerrar();
      diario.fechar();
    },
  };
}

/** as permissões do "deno task compilar" (deno.json): o teste roda o agente com EXATAMENTE estas, em outro processo */
export const PERMISSOES_BINARIO = ["--allow-env", "--allow-read", "--allow-write", "--allow-net", "--allow-sys=hostname,osRelease,networkInterfaces"];

export async function agenteCli(args: string[], env: Record<string, string> = {}): Promise<{ code: number; out: string; err: string }> {
  const agente = new URL("../", import.meta.url).pathname;
  const r = await new Deno.Command(Deno.execPath(), {
    args: ["run", "--quiet", "--no-prompt", ...PERMISSOES_BINARIO, `${agente}src/main.ts`, ...args],
    cwd: agente,
    env: { NO_COLOR: "1", ...env },
    stdout: "piped",
    stderr: "piped",
  }).output();
  return { code: r.code, out: new TextDecoder().decode(r.stdout), err: new TextDecoder().decode(r.stderr) };
}

/** PDF fictício determinístico */
export function pdfFicticio(n = 2048, semente = 7): Uint8Array {
  const cab = new TextEncoder().encode("%PDF-1.4\n% documento ficticio de teste do agente\n");
  const fim = new TextEncoder().encode("\n%%EOF\n");
  const b = new Uint8Array(Math.max(n, cab.length + fim.length));
  b.set(cab, 0);
  for (let i = cab.length; i < b.length - fim.length; i++) b[i] = (i * 31 + semente * 17) & 0xff;
  b.set(fim, b.length - fim.length);
  return b;
}

export async function sha256(b: Uint8Array): Promise<string> {
  const d = await crypto.subtle.digest("SHA-256", b as BufferSource);
  return Array.from(new Uint8Array(d)).map((x) => x.toString(16).padStart(2, "0")).join("");
}
