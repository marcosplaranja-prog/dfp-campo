// dfp-agente — agente de integração do DFP Campo instalado na rede do município (síntese §6).
// Liga o DFP (HTTPS de SAÍDA: pull/ack/retorno/PDF) ao e-Cidade (PostgreSQL, só por funções do esquema dfp_integracao) e ao
// SEI (SOAP SeiWS.php, modo PULL). Nenhuma porta de entrada.
//
//   dfp-agente executar   [--config /etc/dfp-agente/config.toml] [--uma-vez]   serviço (systemd/Docker)
//   dfp-agente verificar  [--config …]                                         pré-requisitos (preflight), sem gravar nada
//   dfp-agente simular    --arquivo evento.json [--config …]                    executa um evento no e-Cidade SEM gravar (DBA)
//   dfp-agente instalar-sql --usuario <dba> [--host …] [--porta …] [--banco …] aplica agente/sql/dfp_integracao_ecidade.sql
//   dfp-agente gerar-chave                                                     chave do diário (32 bytes, base64)
//   dfp-agente diario     [--config …]                                         contagens do diário local (sem dados)
//   dfp-agente versao
// Sinais: SIGTERM/SIGINT param com segurança (termina o evento em andamento); SIGHUP relê config.toml e os segredos
// (rotação do segredo do conector sem reiniciar).
import { baixarWsdl, urlDoWsdl, verificarContrato } from "../../supabase/functions/_shared/sei/mod.ts";
import { Agente } from "./ciclo.ts";
import { carregarConfig, carregarSegredos, type ConfigAgente, descreverConfig, ErroConfig, type SegredosAgente } from "./config.ts";
import { ClienteDfp, ErroDfp } from "./dfp_cliente.ts";
import { Diario } from "./diario.ts";
import { ConexaoEcidade } from "./ecidade/conexao.ts";
import { ExecutorEcidade } from "./ecidade/executor.ts";
import { erroSeguro, Log } from "./log.ts";
import { gerarChave } from "./segredos.ts";
import { PACOTE_ECIDADE_MAIOR, VERSAO_AGENTE, VERSAO_CONTRATO } from "./versao.ts";

const CONFIG_PADRAO = "/etc/dfp-agente/config.toml";

interface Args {
  comando: string;
  opcoes: Record<string, string | boolean>;
}

export function lerArgs(argv: string[]): Args {
  const opcoes: Record<string, string | boolean> = {};
  let comando = "";
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i];
    if (a.startsWith("--")) {
      const [k, v] = a.slice(2).split("=", 2);
      if (v !== undefined) opcoes[k] = v;
      else if (i + 1 < argv.length && !argv[i + 1].startsWith("--") && !["uma-vez", "json"].includes(k)) opcoes[k] = argv[++i];
      else opcoes[k] = true;
    } else if (!comando) comando = a;
  }
  return { comando: comando || "ajuda", opcoes };
}

function arquivoConfig(o: Args["opcoes"]): string {
  if (typeof o.config === "string") return o.config;
  try {
    return Deno.env.get("DFP_AGENTE_CONFIG") || CONFIG_PADRAO;
  } catch {
    return CONFIG_PADRAO;
  }
}

function saida(o: unknown) {
  console.log(JSON.stringify(o, null, 2));
}

async function carregar(o: Args["opcoes"]): Promise<{ cfg: ConfigAgente; seg: SegredosAgente }> {
  const cfg = await carregarConfig(arquivoConfig(o));
  const seg = await carregarSegredos(cfg);
  return { cfg, seg };
}

// ------------------------------------------------------------------------------------------------ executar
async function executar(o: Args["opcoes"]): Promise<number> {
  const { cfg, seg } = await carregar(o);
  const log = new Log({ nivel: cfg.log.nivel });
  const diario = await Diario.abrir(cfg.diario.diretorio, seg.diario_chave, {
    reterConcluidosDias: cfg.diario.reter_concluidos_dias,
    aviso: (m, c) => log.aviso(m, c),
  });
  const agente = new Agente({ cfg, segredos: seg, log, diario });
  const sinais: [Deno.Signal, () => void][] = [];
  const ouvir = (s: Deno.Signal, f: () => void) => {
    try {
      Deno.addSignalListener(s, f);
      sinais.push([s, f]);
    } catch { /* sinal indisponível (Windows) */ }
  };
  ouvir("SIGTERM", () => agente.parar());
  ouvir("SIGINT", () => agente.parar());
  if (Deno.build.os !== "windows") {
    ouvir("SIGHUP", () => {
      (async () => {
        try {
          const n = await carregar(o);
          await agente.recarregar(n.cfg, n.seg);
        } catch (e) {
          log.erro("recarga recusada: configuração ou segredo inválido (mantida a anterior)", {
            erro: e instanceof ErroConfig ? e.problemas.join("; ") : erroSeguro(e),
          });
        }
      })();
    });
  }
  try {
    if (o["uma-vez"]) {
      if (cfg.ecidade.ativo) log.info("ciclo e-Cidade", { ...await agente.cicloEcidade() as unknown as Record<string, unknown> });
      if (cfg.sei.ativo) log.info("ciclo SEI", { ...await agente.cicloSei() as unknown as Record<string, unknown> });
    } else {
      await agente.executar();
    }
  } finally {
    for (const [s, f] of sinais) {
      try {
        Deno.removeSignalListener(s, f);
      } catch { /* ignore */ }
    }
    await agente.encerrar();
    diario.fechar();
  }
  return 0;
}

// ------------------------------------------------------------------------------------------------ verificar
async function verificar(o: Args["opcoes"]): Promise<number> {
  const rel: Record<string, unknown> = { versao: VERSAO_AGENTE };
  let ok = true;
  let cfg: ConfigAgente;
  let seg: SegredosAgente;
  try {
    ({ cfg, seg } = await carregar(o));
    rel.configuracao = { ok: true, ...descreverConfig(cfg, seg) };
  } catch (e) {
    rel.configuracao = { ok: false, problemas: e instanceof ErroConfig ? e.problemas : [erroSeguro(e)] };
    saida(rel);
    return 1;
  }
  const log = new Log({ nivel: "erro" });
  // diário: só confere o diretório (não abre nem compacta: "verificar" pode rodar como root sem mudar o dono dos arquivos)
  try {
    const st = await Deno.stat(cfg.diario.diretorio);
    const aberto = st.mode !== null && (st.mode & 0o077) !== 0;
    rel.diario = { ok: st.isDirectory && !aberto, diretorio: cfg.diario.diretorio, permissao: st.mode !== null ? (st.mode & 0o777).toString(8) : null };
    if (aberto) (rel.diario as Record<string, unknown>).problema = "diretório do diário legível por outros usuários: chmod 700";
  } catch (e) {
    rel.diario = e instanceof Deno.errors.NotFound
      ? { ok: true, diretorio: cfg.diario.diretorio, observacao: "será criado na primeira execução" }
      : { ok: false, erro: erroSeguro(e) };
  }
  if (!(rel.diario as Record<string, unknown>).ok) ok = false;
  // DFP: um ack de um evento inexistente autentica o conector e mede o relógio, sem reservar nada
  const testarDfp = async (conector: string, segredo: string | null) => {
    const c = new ClienteDfp({
      url: cfg.dfp.url,
      conector,
      segredo: () => segredo,
      permitirHttp: cfg.dfp.permitir_http,
      tempoLimiteMs: cfg.dfp.tempo_limite_s * 1000,
    });
    try {
      // (evento inexistente: NAO_ENCONTRADO; a tentativa é obrigatória no agente 2.14 e não muda nada aqui)
      const r = await c.ack([{ evento_uuid: crypto.randomUUID(), tentativa: 1, status: "ENTREGUE" }]);
      return { ok: true, autenticado: true, resultado: r.itens[0]?.resultado ?? null, desvio_relogio_s: c.desvio?.s ?? null };
    } catch (e) {
      const ed = e instanceof ErroDfp ? e : null;
      const dica = ed?.codigo === "ASSINATURA_INVALIDA"
        ? "segredo do conector errado (copie o valor devolvido pela rotação no DFP)"
        : ed?.codigo === "FORA_DA_JANELA"
        ? "relógio deste servidor fora da janela de ±300 s: configure o NTP"
        : ed?.codigo === "CONECTOR_INATIVO"
        ? "conector desativado no DFP"
        : ed?.codigo === "MODULO_INATIVO"
        ? "módulo fora do plano do município"
        : ed?.codigo === "MODO_NAO_PERMITIDO"
        ? "o conector não está no modo PULL no DFP"
        : undefined;
      return { ok: false, http: ed?.status, codigo: ed?.codigo ?? "ERRO", dica, desvio_relogio_s: ed?.extra.desvio_s ?? c.desvio?.s ?? null };
    }
  };
  if (cfg.ecidade.ativo) {
    const dfp = await testarDfp(cfg.ecidade.conector, seg.dfp_segredo_ecidade);
    const ec: Record<string, unknown> = { dfp };
    if (!dfp.ok) ok = false;
    const con = new ConexaoEcidade({ cfg: cfg.ecidade, senha: seg.ecidade_senha, log });
    try {
      if (!(await con.saudavel())) throw new Error("e-Cidade inacessível (host, porta, pg_hba, TLS, senha)");
      ec.codificacao = await con.codificacao();
      const v = await con.versao();
      ec.versao_pacote = v;
      ec.pacote_compativel = Number(v.split(".")[0]) === PACOTE_ECIDADE_MAIOR;
      if (!ec.pacote_compativel) ok = false;
      const ex = new ExecutorEcidade({ conector: cfg.ecidade.conector, cfg: cfg.ecidade, conexao: con, log });
      const d = await ex.diagnosticoDados();
      ec.diagnostico = {
        ok: d.ok === true,
        falhas: d.falhas,
        avisos: Array.isArray(d.avisos) ? (d.avisos as unknown[]).slice(0, 20) : d.avisos,
        fingerprints: d.fingerprints,
      };
      if (d.ok !== true) ok = false;
      ec.dry_run_local = cfg.ecidade.dry_run;
    } catch (e) {
      ec.erro = con.descreverErro(e);
      ok = false;
    } finally {
      await con.encerrar();
    }
    rel.ecidade = ec;
  }
  if (cfg.sei.ativo) {
    const dfp = await testarDfp(cfg.sei.conector, seg.dfp_segredo_sei);
    const s: Record<string, unknown> = { dfp };
    if (!dfp.ok) ok = false;
    try {
      const xml = await baixarWsdl(urlDoWsdl(cfg.sei.url_wsdl, cfg.sei.url_ws), {
        permitirHttp: cfg.sei.permitir_http,
        tempoLimiteMs: cfg.sei.tempo_limite_s * 1000,
      });
      const v = await verificarContrato(xml);
      s.contrato_ok = v.contrato_ok;
      s.wsdl_sha256 = v.wsdl_sha256;
      s.versao_sei = v.versao_sei;
      s.divergencias = v.divergencias.slice(0, 20);
      if (!v.contrato_ok) ok = false;
    } catch (e) {
      s.erro = erroSeguro(e);
      ok = false;
    }
    s.chave_acesso = seg.sei_chave_acesso ? "configurada" : "ausente";
    rel.sei = s;
  }
  rel.ok = ok;
  saida(rel);
  return ok ? 0 : 1;
}

// ------------------------------------------------------------------------------------------------ simular (DBA)
async function simular(o: Args["opcoes"]): Promise<number> {
  if (typeof o.arquivo !== "string") throw new ErroConfig(["informe --arquivo evento.json (envelope v2 recebido do DFP)"]);
  const cfg = await carregarConfig(arquivoConfig(o));
  if (!cfg.ecidade.ativo) throw new ErroConfig(["[ecidade] ativo = false"]);
  const seg = await carregarSegredos({ ...cfg, sei: { ...cfg.sei, ativo: false } }).catch(() => null);
  const env = JSON.parse(await Deno.readTextFile(o.arquivo));
  const log = new Log({ nivel: "erro" });
  // simulação forçada: dry_run do envelope e local ligados (nada é gravado no e-Cidade)
  const con = new ConexaoEcidade({ cfg: cfg.ecidade, senha: seg?.ecidade_senha ?? null, log });
  try {
    const ex = new ExecutorEcidade({ conector: String(env.conector_id ?? cfg.ecidade.conector), cfg: { ...cfg.ecidade, dry_run: true }, conexao: con, log });
    const inv = ex.validar(env);
    if (inv) {
      saida({ ok: false, codigo: inv.codigo, motivo: inv.motivo });
      return 1;
    }
    // simulação forçada pelo envelope (o mais restritivo vence): o pacote executa e desfaz tudo
    const forcado = { ...env, dry_run: true };
    if (env.evento === "auto.cancelamento_solicitado") {
      saida({ simulado: true, resultado: await con.chamar("fc_cancelar_documento", { ...env, execucao: { dry_run: true } }) });
      return 0;
    }
    const r = await ex.executar(forcado);
    saida(r.tipo === "RETORNOS" ? { simulado: true, retornos: r.retornos } : r);
    return 0;
  } finally {
    await con.encerrar();
  }
}

// ------------------------------------------------------------------------------------------------ instalar-sql
async function instalarSql(o: Args["opcoes"]): Promise<number> {
  const { default: postgres } = await import("postgres");
  let base: ConfigAgente | null = null;
  try {
    base = await carregarConfig(arquivoConfig(o));
  } catch { /* opcional: flags bastam */ }
  const host = String(o.host ?? base?.ecidade.host ?? "");
  const porta = Number(o.porta ?? base?.ecidade.porta ?? 5432);
  const banco = String(o.banco ?? base?.ecidade.banco ?? "");
  const usuario = typeof o.usuario === "string" ? o.usuario : "";
  if (!host || !banco || !usuario) {
    throw new ErroConfig(["informe --usuario <DBA> e (no config.toml ou por --host/--banco) o banco do e-Cidade; a senha vem de PGPASSWORD"]);
  }
  const texto = await Deno.readTextFile(new URL("../sql/dfp_integracao_ecidade.sql", import.meta.url));
  const sql = postgres({
    host,
    port: porta,
    database: banco,
    username: usuario,
    password: Deno.env.get("PGPASSWORD") || undefined,
    max: 1,
    prepare: false,
    fetch_types: false,
    onnotice: () => {},
    ssl: host.startsWith("/") || o.sslmode === "disable" ? false : (o.sslmode === "require" ? "require" : "verify-full"),
    connection: { application_name: "dfp-agente-instalar", standard_conforming_strings: "off" },
  });
  try {
    await sql.unsafe(texto);
    const v = await sql`select dfp_integracao.fc_versao() as v`;
    saida({
      ok: true,
      versao_pacote: v[0]?.v,
      proximos_passos: [
        'papéis (o DBA, com psql; a senha só pela variável): psql -d <banco> -v ON_ERROR_STOP=1 -v senha_agente="…" -f agente/sql/papeis.sql',
        'configuração (fronteira de confiança): select dfp_integracao.fc_configurar(\'{"tenant_id": "…", "instit": 1, "id_usuario": …}\');',
        "diagnóstico: select dfp_integracao.fc_diagnostico('{}');  — repita até ok=true",
        "pg_hba.conf: hostssl <banco> dfp_agente <IP do agente>/32 scram-sha-256",
      ],
    });
    return 0;
  } finally {
    await sql.end({ timeout: 5 });
  }
}

// ------------------------------------------------------------------------------------------------ diario
async function diario(o: Args["opcoes"]): Promise<number> {
  const { cfg, seg } = await carregar(o);
  try {
    const d = await Diario.abrir(cfg.diario.diretorio, seg.diario_chave, { reterConcluidosDias: cfg.diario.reter_concluidos_dias });
    saida({ diretorio: cfg.diario.diretorio, ...d.resumo() });
    d.fechar();
    return 0;
  } catch (e) {
    saida({ erro: erroSeguro(e) });
    return 1;
  }
}

const AJUDA = `dfp-agente ${VERSAO_AGENTE} — agente de integração do DFP Campo (e-Cidade e SEI)

Uso: dfp-agente <comando> [--config /etc/dfp-agente/config.toml]

  executar [--uma-vez]   roda o serviço (pull → ack → processa → retorno); --uma-vez faz um ciclo e sai
  verificar              confere configuração, segredos, DFP (assinatura e relógio), e-Cidade (pacote e diagnóstico) e SEI (WSDL)
  simular --arquivo X    executa um envelope no e-Cidade em SIMULAÇÃO (nada é gravado) — para o DBA
  instalar-sql --usuario <DBA> [--host H --porta P --banco B]   instala/atualiza o pacote dfp_integracao (senha em PGPASSWORD)
  gerar-chave            gera a chave do diário local (32 bytes, base64)
  diario                 contagens do diário local (sem dados pessoais)
  versao                 versões do agente, do contrato e do pacote exigido

Segredos (nunca no config.toml): LoadCredential do systemd, variáveis DFP_AGENTE_<NOME> ou arquivos 0600 em /etc/dfp-agente/segredos.
Nomes: dfp_segredo_ecidade, dfp_segredo_sei, ecidade_senha, sei_chave_acesso, diario_chave.`;

export async function principal(argv: string[]): Promise<number> {
  const a = lerArgs(argv);
  try {
    switch (a.comando) {
      case "executar":
        return await executar(a.opcoes);
      case "verificar":
        return await verificar(a.opcoes);
      case "simular":
        return await simular(a.opcoes);
      case "instalar-sql":
        return await instalarSql(a.opcoes);
      case "gerar-chave":
        console.log(gerarChave());
        return 0;
      case "diario":
        return await diario(a.opcoes);
      case "versao":
        saida({ agente: VERSAO_AGENTE, contrato: VERSAO_CONTRATO, pacote_ecidade_maior: PACOTE_ECIDADE_MAIOR, deno: Deno.version.deno });
        return 0;
      case "ajuda":
      case "--help":
      case "-h":
        console.log(AJUDA);
        return 0;
      default:
        console.error(`comando desconhecido: ${a.comando}\n\n${AJUDA}`);
        return 2;
    }
  } catch (e) {
    if (e instanceof ErroConfig) {
      console.error(JSON.stringify({ nivel: "erro", msg: "configuração inválida", problemas: e.problemas }));
      return 1;
    }
    console.error(JSON.stringify({ nivel: "erro", msg: "falha", erro: erroSeguro(e) }));
    return 2;
  }
}

if (import.meta.main) Deno.exit(await principal(Deno.args));
