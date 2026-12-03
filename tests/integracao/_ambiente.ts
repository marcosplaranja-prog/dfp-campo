// Ambiente do teste PONTA A PONTA da 2.14 (lote J). Dados e segredos FICTÍCIOS.
//
// Junta, na mesma máquina e sem dublês de lógica:
//   - DFP: clone descartável do banco-modelo (migrações 2.14 + suíte SQL) com as Edge Functions REAIS integracao-fila,
//     integracao-retorno e integracao-pdf servidas por HTTP (reaproveita agente/testes/_ambiente.test.ts; o cliente de
//     serviço do Supabase é o dublê que chama as RPCs como service_role no PostgreSQL de verdade);
//   - agente do município (agente/src) com diário cifrado em disco;
//   - cópia descartável do e-Cidade REAL (dump oficial, variante 2024) com o pacote dfp_integracao, o papel dfp_agente e a
//     seed de homologação — clonada de um modelo preparado pelo rodar.sh (nunca do banco "ecidade" original);
//   - simulador SOAP do SEI (ferramentas/sei-simulador, fiel ao WSDL 5.x).
// Portas do lote J: 8831 (funções do DFP), 8832 (armazenamento/URL assinada), 8833 (SEI), 8836-8837 (push/PHP).
// Variáveis (o rodar.sh define):
//   DFP_AGENTE_TESTE_DFP_MODELO  banco-modelo do DFP (dfp_int_j)
//   DFP_INT_J_EC_MODELO          cópia preparada do e-Cidade (dfp_ec_j_modelo)
//   DFP_INT_J_MANTER=1           não apaga os clones no fim (depuração)
import { assert, assertEquals } from "@std/assert";
import postgres from "postgres";
import * as Ag from "../../agente/testes/_ambiente.test.ts";
import { criarSimulador } from "../../ferramentas/sei-simulador/simulador.ts";

export { lit, pdfFicticio, SEGREDOS_CONECTORES, SENHA_AGENTE_EC, sha256 } from "../../agente/testes/_ambiente.test.ts";
export type { AgenteTeste, BancoDfp, Interceptador } from "../../agente/testes/_ambiente.test.ts";

// deno-lint-ignore no-explicit-any
export type J = Record<string, any>;

// ------------------------------------------------------------------------------------------------ portas (8831-8839)
Ag.PORTAS.dfp = 8831;
Ag.PORTAS.arquivos = 8832;
Ag.PORTAS.sei = 8833;
Ag.PORTAS.intercepta = 8834;
export const PORTAS = { dfp: 8831, arquivos: 8832, sei: 8833, tls: 8836, php: 8837 } as const;

const env = (k: string, p = "") => Deno.env.get(k) ?? p;
export const DFP_MODELO = Ag.DFP_MODELO;
export const EC_MODELO = env("DFP_INT_J_EC_MODELO");
export const MANTER = env("DFP_INT_J_MANTER") === "1";
/** os testes de ponta a ponta só rodam com o ambiente montado pelo rodar.sh */
export const LIGADO = !!DFP_MODELO && !!EC_MODELO;
export const RAIZ = Ag.RAIZ;
export const PG = Ag.PG;
export const EC = Ag.EC;

export const UID = {
  admin: "11111111-1111-1111-1111-111111111111",
  coord: "22222222-2222-2222-2222-222222222222",
  fa: "33333333-3333-3333-3333-333333333333",
  dir: "d1d1d1d1-0000-4000-8000-000000000006",
  mAdm: "66666666-6666-6666-6666-666666666666",
};

/** chaves que NUNCA saem do DFP num envelope (lista fechada: §8.7 da síntese, L-01/L-08) */
export const CHAVES_PROIBIDAS = ["telefone", "email", "whatsapp", "recebedor", "ip", "geo", "fotos", "relato", "latitude", "longitude"];
/** valores pessoais fictícios gravados no DFP que nunca podem aparecer num envelope, num pedido SOAP ou num log */
export const VALORES_PROIBIDOS = ["21987654321", "autuada@exemplo.test", "relato sigiloso que nunca sai", "Recebedor Ficticio do AR"];

// ------------------------------------------------------------------------------------------------ cenário do lote J (SQL)
export const CENARIO_J = `
create schema if not exists teste_j;
grant usage on schema teste_j to authenticated, service_role;
-- auto EMITIDO (data retroagida na carga — "data controlada", síntese §8.6 —, sem gatilhos), ainda sem assinatura conferida.
-- O payload traz telefone, e-mail e relato DE PROPÓSITO: o teste confere que nada disso sai do DFP (L-01/L-08).
create or replace function teste_j.auto(p_id text, p_seq int, p_razao text, p_doc text, p_nat text, p_valor numeric, p_dias int,
                                        p_demanda text default null, p_tenant text default 'niteroi-rj') returns text
language plpgsql as $f$
begin
  perform set_config('session_replication_role', 'replica', true);
  insert into public.dfp_documentos (id, tenant_id, tipo, ano, seq_num, numero_doc, codigo_verificacao, status_doc, fiscal_id, fiscal_nome,
       fiscal_matricula, razao_social, cnpj, inscricao, endereco, data_fato, emitido_em, payload, entrega_situacao, pdf_path, hash_pdf_sha256,
       sujeito_natureza, prazo_dias, demanda_id)
  values (p_id, p_tenant, 'AUTO DE INFRAÇÃO', 2026, p_seq, 'AI-2026-' || p_seq, 'PJ' || p_seq, 'EMITIDO',
       case when p_tenant = 'niteroi-rj' then 'u_fa' else 'm_fis' end, 'FISCAL A', '1001', p_razao, p_doc, '',
       'Rua Ficticia do Ponta a Ponta, ' || p_seq || ' - Centro', current_date - p_dias, now() - make_interval(days => p_dias),
       jsonb_build_object('multa', 'R$ ' || p_valor, 'multa_valor', p_valor, 'infringencia', 'Art. 121 da Lei ficticia 2.624/2008',
         'sancao', 'Art. 150 da Lei ficticia 2.624/2008', 'baseLegal', 'Lei ficticia 2.624/2008', 'bairro', 'Centro',
         'telefone', '21987654321', 'email', 'autuada@exemplo.test', 'relato', 'relato sigiloso que nunca sai'),
       'AGUARDANDO_ASSINATURA', p_tenant || '/fj/AI-2026-' || p_seq || '.pdf', encode(sha256(convert_to(p_id || '-original', 'UTF8')), 'hex'),
       p_nat, 30, p_demanda)
  on conflict (id) do nothing;
  perform set_config('session_replication_role', 'origin', true);
  return p_id;
end $f$;
-- demanda (fiscalização) com vários atos
create or replace function teste_j.demanda(p_id text, p_razao text) returns text language sql as $f$
  insert into public.dfp_demandas (id, tenant_id, numero_ficha, status, fiscal_id, razao_social, referencia_sei, payload)
  values (p_id, 'niteroi-rj', 'TESTE-' || p_id, 'Em campo', 'u_fa', p_razao, '', '{}') on conflict (id) do nothing returning id $f$;
`;

/** a assinatura conferida pelo verificador (gov.br) — COM os gatilhos: o SEI recebe o ato */
export function sqlAssinar(id: string, path: string, hash: string, diasAtras: number): string {
  return `update public.dfp_documentos set pdf_assinado_path = '${path}', hash_pdf_assinado_sha256 = '${hash}', assinatura_status = 'VALIDA',
            assinatura_meio = 'GOVBR', assinatura_assinante = 'FISCAL A', assinatura_data = now() - make_interval(days => ${diasAtras}) + interval '2 hours',
            status_doc = 'ASSINADO', entrega_situacao = 'PRONTO_PARA_ENTREGA' where id = '${id}'`;
}

// ------------------------------------------------------------------------------------------------ DFP
export async function clonarDfp(nome: string, extra = ""): Promise<Ag.BancoDfp> {
  if (!/^dfp_int_j_[a-z0-9_]+$/.test(nome)) throw new Error("banco do DFP do lote J deve começar por dfp_int_j_");
  return await Ag.clonarDfp(nome, CENARIO_J + "\n" + extra);
}

export async function droparDfp(b: Ag.BancoDfp): Promise<void> {
  await b.fechar();
  if (!MANTER) await Ag.psql("postgres", `drop database if exists ${b.db} with (force)`).catch(() => {});
}

export const servirDfp = Ag.servirDfp;
export const psql = Ag.psql;

// ------------------------------------------------------------------------------------------------ e-Cidade
export interface Ecidade {
  db: string;
  q: (s: string) => Promise<string>;
  dropar: () => Promise<void>;
}
const optsEc = () => ({ host: EC.host, porta: EC.porta, usuario: EC.usuario });

/** cópia descartável do e-Cidade a partir do modelo do lote J (o banco "ecidade" original nunca é tocado) */
export async function clonarEcidade(nome: string): Promise<Ecidade> {
  if (!/^dfp_ec_j_[a-z0-9_]+$/.test(nome) || nome === EC_MODELO) throw new Error("cópia do e-Cidade do lote J deve começar por dfp_ec_j_");
  await Ag.psql("postgres", `drop database if exists ${nome}`, optsEc());
  await Ag.psql("postgres", `create database ${nome} template ${EC_MODELO}`, optsEc());
  // CREATE DATABASE … TEMPLATE não copia o ALTER DATABASE … SET (search_path dos módulos, standard_conforming_strings = off)
  const cfgs = await Ag.psql(
    "postgres",
    `select coalesce(string_agg(c, '|'), '') from pg_db_role_setting s join pg_database d on d.oid = s.setdatabase cross join unnest(s.setconfig) c
      where d.datname = '${EC_MODELO}' and s.setrole = 0`,
    optsEc(),
  );
  for (const c of cfgs.split("|").filter(Boolean)) {
    const i = c.indexOf("=");
    const k = c.slice(0, i), v = c.slice(i + 1);
    await Ag.psql(
      "postgres",
      k === "search_path" ? `alter database ${nome} set search_path = ${v}` : `alter database ${nome} set ${k} = ${Ag.lit(v)}`,
      optsEc(),
    );
  }
  // as configurações do papel dfp_agente NESTE banco (statement_timeout, standard_conforming_strings…) são por banco
  await Ag.psql(nome, "", { ...optsEc(), arquivo: `${RAIZ}/agente/sql/papeis.sql`, vars: { senha_agente: Ag.SENHA_AGENTE_EC } });
  const q = (s: string) => Ag.psql(nome, s, optsEc());
  return {
    db: nome,
    q,
    dropar: async () => {
      if (!MANTER) await Ag.psql("postgres", `drop database if exists ${nome} with (force)`, optsEc()).catch(() => {});
    },
  };
}

// ------------------------------------------------------------------------------------------------ conectores
export const CON_EC = "con_ag_ec";
export const CON_SEI = "con_ag_sei";

/** configuração do conector SEI (SEI LESTE simulado; catch-up desde um ano atrás porque as datas da carga são retroagidas) */
export function configSei(granularidade: unknown = { "*": "por_auto" }): J {
  const desde = new Date(Date.now() - 365 * 86_400_000).toISOString().slice(0, 10);
  return {
    instancia_nome: "SEI LESTE (simulado)",
    instancia_operador: "ESTADO_RJ_SETD_PRODERJ",
    url_ws: "https://sei-leste.exemplo.test/sei/ws/SeiWS.php",
    url_wsdl: "https://sei-leste.exemplo.test/sei/controlador_ws.php?servico=sei",
    orgao: { sigla: "NIT", id_orgao: "11" },
    servico: "DFP_NIT",
    sigla_sistema: "DFP",
    numeracao: { preset: "SEI_LESTE" },
    unidade_geradora: { id: "110000001", sigla: "NIT/SMF/FIPO" },
    unidades_destino: { julgamento_1a: { id: "110000002" }, recurso_2a: { id: "110000003" } },
    series: { "AUTO DE INFRAÇÃO": "501", "INTIMAÇÃO": "502", "NOTIFICAÇÃO": "503", "TERMO DE ORIENTAÇÃO": "504", "COMPROVANTE_CIENCIA": "505" },
    tipos_procedimento: { "AUTO DE INFRAÇÃO": "100", "INTIMAÇÃO": "101", "NOTIFICAÇÃO": "102", "TERMO DE ORIENTAÇÃO": "103" },
    assuntos: [{ codigo: "01.02" }],
    hipoteses: { PF: { id: "4", nome: "Informação Pessoal" }, PJ: { id: "30", nome: "Documento Preparatório" } },
    granularidade_processo: granularidade,
    enviar_desde: desde,
  };
}

export const comoUsuario = <T = J>(b: Ag.BancoDfp, uid: string, chamada: string) => b.comoUsuario<T>(uid, chamada);

/** e-Cidade: primeiro diagnóstico do agente (sem falhas) + homologação (ata) + simulação desligada → lançamento real (E3/17-x) */
export async function liberarEcidade(b: Ag.BancoDfp, a: Ag.AgenteTeste): Promise<void> {
  const r = await a.agente.cicloEcidade();
  assertEquals(r.falhaDfp, null, JSON.stringify(r));
  const d = await b.json<J>(`select to_jsonb(x) from public.dfp_integracao_diagnosticos x where conector_id = '${CON_EC}' order by id desc limit 1`);
  assertEquals(d?.ok, true, `diagnóstico do agente no e-Cidade: ${JSON.stringify(d?.falhas)}`);
  const h = await comoUsuario(
    b,
    UID.admin,
    `public.dfp_admin_homologar_conector('${CON_EC}', jsonb_build_object('referencia', 'Ata ficticia J-1/2026', 'data', (app.hoje('niteroi-rj') - 1)::text, 'participantes', 'Fazenda, Procuradoria, TI'))`,
  );
  assert(h.homologado === true || h.status, JSON.stringify(h));
  const s = await comoUsuario(
    b,
    UID.admin,
    `public.dfp_admin_salvar_conector(jsonb_build_object('id', '${CON_EC}', 'config', (select config - 'homologado_em' - 'homologacao' from public.dfp_conectores where id = '${CON_EC}') || '{"dry_run": false}'))`,
  );
  assertEquals(s.bloqueios_operacao, [], JSON.stringify(s));
}

/** SEI PULL: cadastro pelo admin, segredo, ativação, "Testar e descobrir" pelo agente (contrato do WSDL) e homologação */
export async function prepararSei(b: Ag.BancoDfp, a: Ag.AgenteTeste, granularidade?: unknown): Promise<void> {
  await b.q(`update public.dfp_conectores set ativo = false where sistema = 'SEI' and ativo`);
  const r = await comoUsuario(
    b,
    UID.admin,
    `public.dfp_admin_salvar_conector(${
      Ag.lit({ id: CON_SEI, sistema: "SEI", modo: "PULL", nome: "SEI LESTE (PULL, agente)", config: configSei(granularidade) })
    })`,
  );
  assertEquals(r.modo, "PULL", JSON.stringify(r));
  await b.q(`insert into public.dfp_conectores_segredos (conector_id, hmac_secret) values ('${CON_SEI}', '${Ag.SEGREDOS_CONECTORES[CON_SEI]}')
             on conflict (conector_id) do update set hmac_secret = excluded.hmac_secret`);
  const at = await comoUsuario(b, UID.admin, `public.dfp_admin_salvar_conector('{"id": "${CON_SEI}", "ativo": true}')`);
  assert(at.ativo === true, JSON.stringify(at));
  await comoUsuario(b, UID.admin, `public.dfp_admin_solicitar_diagnostico('${CON_SEI}')`);
  for (let i = 0; i < 3; i++) {
    const rs = await a.agente.cicloSei();
    assertEquals(rs.falhaDfp, null, JSON.stringify(rs));
    if (rs.puxados === 0) break;
  }
  const h = await comoUsuario(
    b,
    UID.admin,
    `public.dfp_admin_homologar_conector('${CON_SEI}', jsonb_build_object('referencia', 'Ata ficticia SEI J-1/2026', 'data', (app.hoje('niteroi-rj') - 1)::text, 'participantes', 'SMF, PGM, Controladoria, TI'))`,
  );
  assertEquals(h.homologado, true, JSON.stringify(h));
  assertEquals(await b.q(`select app.sei_escrita_liberada(c)::text from public.dfp_conectores c where id = '${CON_SEI}'`), "true");
}

// ------------------------------------------------------------------------------------------------ ciclos do agente
export interface Totais {
  puxados: number;
  executados: number;
  falhas: string[];
  voltas: number;
}

/** roda a rotina do DFP (pg_cron, 15 em 15 min) e os ciclos do agente até não haver mais trabalho */
export async function ciclos(b: Ag.BancoDfp, a: Ag.AgenteTeste, o: { n?: number; rotina?: boolean; so?: "ECIDADE" | "SEI" } = {}): Promise<Totais> {
  const t: Totais = { puxados: 0, executados: 0, falhas: [], voltas: 0 };
  for (let i = 0; i < (o.n ?? 10); i++) {
    t.voltas++;
    if (o.rotina !== false) await b.q(`select public.dfp_srv_integracao_rotina()::text`);
    let trabalho = false;
    const sistemas: ("ECIDADE" | "SEI")[] = [];
    if (a.agente.cfg.ecidade.ativo && o.so !== "SEI") sistemas.push("ECIDADE");
    if (a.agente.cfg.sei.ativo && o.so !== "ECIDADE") sistemas.push("SEI");
    for (const s of sistemas) {
      const r = s === "ECIDADE" ? await a.agente.cicloEcidade() : await a.agente.cicloSei();
      if (r.falhaDfp) t.falhas.push(`${s}: ${r.falhaDfp}`);
      t.puxados += r.puxados;
      t.executados += r.executados;
      if (r.puxados || r.executados || a.diario.retornosPendentes(r.conector).length) trabalho = true;
    }
    if (!trabalho) break;
  }
  return t;
}

// ------------------------------------------------------------------------------------------------ simulador do SEI
export function novoSimulador() {
  const sim = criarSimulador({ sistemas: [{ sigla: "DFP", chave: Ag.CHAVE_SEI, servico: "DFP_NIT" }] });
  const s = sim.iniciar(PORTAS.sei);
  return { sim, parar: () => s.parar() };
}

/** fetch do agente para o SEI que guarda cada pedido SOAP (para conferir que nenhum dado pessoal proibido saiu) */
export function fetchSeiGravando(pedidos: string[]): typeof fetch {
  return async (input: string | URL | Request, init?: RequestInit) => {
    if (init?.body && typeof init.body === "string") pedidos.push(init.body);
    else if (input instanceof Request) pedidos.push(await input.clone().text());
    return await fetch(input, init);
  };
}

// ------------------------------------------------------------------------------------------------ captura das saídas do DFP
export interface Captura {
  /** envelopes v2 entregues pelo pull (integracao-fila), como saíram do DFP */
  envelopes: J[];
  interceptador: Ag.Interceptador;
}

export function captura(extra: Ag.Interceptador = {}): Captura {
  const envelopes: J[] = [];
  return {
    envelopes,
    interceptador: {
      antes: (r, q, c) => extra.antes?.(r, q, c) ?? null,
      depois: async (rota, resp, texto) => {
        if (rota === "/integracao-fila/pull" && resp.status === 200) {
          try {
            for (const e of JSON.parse(texto).eventos ?? []) envelopes.push(e);
          } catch { /* resposta não JSON: o agente recusa */ }
        }
        return (await extra.depois?.(rota, resp, texto)) ?? null;
      },
    },
  };
}

/** todas as chaves de um JSON (em qualquer nível) */
export function chaves(v: unknown, out: Set<string> = new Set()): Set<string> {
  if (Array.isArray(v)) v.forEach((x) => chaves(x, out));
  else if (v && typeof v === "object") {
    for (const [k, x] of Object.entries(v)) {
      out.add(k);
      chaves(x, out);
    }
  }
  return out;
}

/** confere que nenhum envelope leva chave proibida nem valor pessoal proibido; extras = valores proibidos do cenário */
export function conferirPrivacidade(envelopes: J[], extras: string[] = [], soSei: string[] = []): { envelopes: number } {
  for (const e of envelopes) {
    const ks = chaves(e);
    for (const k of CHAVES_PROIBIDAS) assert(!ks.has(k), `chave proibida "${k}" no envelope ${e.evento}`);
    const t = JSON.stringify(e);
    for (const v of [...VALORES_PROIBIDOS, ...extras]) assert(!t.includes(v), `valor proibido "${v}" no envelope ${e.evento}`);
    if (String(e.evento).startsWith("sei.")) {
      for (const v of soSei) assert(!t.includes(v), `dado pessoal "${v}" no envelope do SEI ${e.evento}`);
      assert(!ks.has("domicilio") && !ks.has("cpf"), `domicílio/CPF no envelope do SEI ${e.evento}`);
    }
  }
  return { envelopes: envelopes.length };
}

// ------------------------------------------------------------------------------------------------ ciência por AR (RPCs reais do app)
/** postagem e recebimento do AR pelo fiscal (public.dfp_entrega_ar) + comprovante de ciência gerado pelo serviço */
export async function cienciaAR(b: Ag.BancoDfp, id: string, dias: number, o: { titular?: string; pf?: boolean } = {}): Promise<J> {
  const foto = `niteroi-rj/ciencia/${id}-ar-frente.jpg`;
  const shaFoto = await Ag.sha256(new TextEncoder().encode(`ar ${id}`));
  await b.q(`insert into storage.objects (bucket_id, name, owner_id) values ('dfp-documentos', '${foto}', '${UID.fa}') on conflict do nothing`);
  const post = await comoUsuario(
    b,
    UID.fa,
    `public.dfp_entrega_ar('${id}', 'POSTADO', ${
      Ag.lit({ codigo_ar: "JA123456785BR", data_postagem: dataLocal(-(dias + 3)), servico: o.pf ? "AR_MAO_PROPRIA" : "AR", endereco_origem: "ATO" })
    })`,
  );
  assertEquals(post.situacao, "AGUARDANDO_AR", JSON.stringify(post));
  const rec = await comoUsuario(
    b,
    UID.fa,
    `public.dfp_entrega_ar('${id}', 'RECEBIDO', ${
      Ag.lit({
        data_ar: dataLocal(-dias),
        recebedor: o.titular ?? "Recebedor Ficticio do AR",
        eh_titular: !!o.titular,
        comprovante_path: foto,
        comprovante_sha256: shaFoto,
      })
    })`,
  );
  assertEquals(rec.situacao, "CIENTE", JSON.stringify(rec));
  // comprovante de ciência (PDF gerado pelo DFP) → o SEI recebe como documento externo (série própria)
  const cc = Ag.pdfFicticio(1500, id.length + 31);
  const ccPath = `niteroi-rj/ciencia/${id}-comprovante.pdf`;
  b.arquivos.set(ccPath, cc);
  await b.q(`insert into storage.objects (bucket_id, name, owner_id) values ('dfp-documentos', '${ccPath}', null) on conflict do nothing`);
  await b.json(
    `select public.dfp_srv_comprovante_registrar(d.ciencia_registro_id, '${ccPath}', '${await Ag.sha256(
      cc,
    )}', 'CC_V1') from public.dfp_documentos d where d.id = '${id}'`,
  );
  return rec;
}

/** data local (America/Sao_Paulo) deslocada em dias, AAAA-MM-DD */
export function dataLocal(delta = 0): string {
  const f = new Intl.DateTimeFormat("en-CA", { timeZone: "America/Sao_Paulo", year: "numeric", month: "2-digit", day: "2-digit" });
  return f.format(new Date(Date.now() + delta * 86_400_000));
}

// ------------------------------------------------------------------------------------------------ sessões distintas (concorrência)
/** uma sessão própria no PostgreSQL do DFP (conexão única: backend próprio) */
export function sessaoDfp(db: string) {
  const o = { host: PG.host, port: PG.porta, username: PG.usuario, database: db, max: 1, onnotice: () => {}, connection: { TimeZone: "America/Sao_Paulo" } };
  return postgres(o as unknown as postgres.Options<Record<string, postgres.PostgresType>>);
}

export async function esperar(cond: () => Promise<boolean>, ms = 10_000, passo = 50): Promise<boolean> {
  const fim = Date.now() + ms;
  while (Date.now() < fim) {
    if (await cond()) return true;
    await new Promise((r) => setTimeout(r, passo));
  }
  return false;
}

// ------------------------------------------------------------------------------------------------ saída legível
export function linha(msg: string): void {
  console.log(`    · ${msg}`);
}

export const novoAgente = Ag.novoAgente;

/**
 * DFP_INT_J_DEFEITOS=1 era o interruptor dos passos que reproduziam os defeitos achados (DEFEITO-J-1/2/3). Corrigidos na retaguarda
 * 2.14 (ack amarrado à entrega, marcador no SEI_INCERTO da rotina, recusa superada pelo vínculo manual), os passos rodam SEMPRE;
 * a variável continua aceita para quem chama o roteiro com ela.
 */
export const MOSTRAR_DEFEITOS = env("DFP_INT_J_DEFEITOS") === "1";
