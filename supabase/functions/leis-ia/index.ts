// Edge Function "leis-ia" (verify_jwt = true) — Central de Legislação (Fase 1 do SaaS).
//   action "classificar": divide o texto extraído de uma lei em artigos e classifica cada um por fiscalização,
//                         prazo, penalidade e se admite intimação prévia (IA quando contratada; senão heurística).
//                         Processa em partes (devolve "restantes"); o app chama de novo até zerar.
//   action "buscar":      procura na web as normas oficiais do município (nome + UF + IBGE + fiscalização),
//                         elimina duplicadas e coloca as encontradas na fila "pendente_revisao" (aprovação em 1 clique).
// Quem pode: administrador da plataforma (qualquer município) ou admin_municipio (só o próprio).
// Nada entra em vigor sozinho: tudo nasce pendente_revisao; a aprovação é humana.
// Variáveis: SUPABASE_URL, chave de serviço, DFP_AMBIENTE, DFP_ALLOWED_ORIGINS, DFP_IA_PROVEDOR, ANTHROPIC_API_KEY,
//            ANTHROPIC_MODEL (padrão claude-opus-5-5), LEIS_IA_MAX_BUSCAS (padrão 6).
import Anthropic from "npm:@anthropic-ai/sdk@1.14.0";
import { AMBIENTE, cabecalhosCors, clienteServico, ErroHttp, json, origemPermitida } from "../_shared/comum.ts";
import { gerarJson, provedorIa, S } from "../_shared/gemini.ts";
import { temChaveAnthropic } from "../_shared/anthropic.ts";
import {
  classificarHeuristica, type Classificacao, type Dispositivo, dividirEmArtigos, TIPOS_FISCALIZACAO, type TipoFiscalizacao,
} from "../_shared/leis_classificacao.ts";

const MODELO = Deno.env.get("ANTHROPIC_MODEL") ?? "claude-opus-5-5";
const MAX_BUSCAS = Math.min(10, Math.max(1, Number(Deno.env.get("LEIS_IA_MAX_BUSCAS") ?? "6")));
const ARTIGOS_POR_CHAMADA_IA = 20;
const ARTIGOS_POR_EXECUCAO = 60;     // o restante fica para a próxima chamada (tempo limite da função)
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

type Admin = ReturnType<typeof clienteServico>;
interface Contexto { authId: string; plataforma: boolean; tenantId: string; slug: string; nome: string; uf: string; ibge: string }

// ------------------------------------------------------------------ quem chama e para qual município
async function contexto(req: Request, admin: Admin, tenantPedido: string): Promise<Contexto> {
  const token = (req.headers.get("authorization") ?? "").replace(/^Bearer\s+/i, "").trim();
  if (!token || token.startsWith("sb_publishable_")) throw new ErroHttp(401, "Sessão de usuário obrigatória.");
  const { data, error } = await admin.auth.getUser(token);
  if (error || !data?.user) throw new ErroHttp(401, "Sessão inválida ou expirada.");
  const authId = data.user.id;
  const { data: pa } = await admin.from("platform_admins").select("user_id").eq("user_id", authId).maybeSingle();
  const plataforma = !!pa;
  let tenantId = "";
  if (plataforma) {
    if (!UUID.test(tenantPedido)) throw new ErroHttp(400, "Informe o município (tenant_id).");
    tenantId = tenantPedido;
  } else {
    const { data: tu } = await admin.from("tenant_users").select("tenant_id, role, active").eq("user_id", authId).maybeSingle();
    if (!tu?.active || tu.role !== "admin_municipio") throw new ErroHttp(403, "Apenas administradores do município ou da plataforma.");
    if (tenantPedido && tenantPedido !== tu.tenant_id) throw new ErroHttp(403, "Município diferente do seu.");
    tenantId = tu.tenant_id;
  }
  const { data: t } = await admin.from("tenants").select("id, slug, name, uf, ibge_code").eq("id", tenantId).maybeSingle();
  if (!t) throw new ErroHttp(404, "Município não encontrado.");
  return { authId, plataforma, tenantId: t.id, slug: t.slug, nome: t.name, uf: t.uf ?? "", ibge: t.ibge_code ?? "" };
}

async function temModulo(admin: Admin, slug: string, modulo: string): Promise<boolean> {
  const { data, error } = await admin.rpc("dfp_srv_tem_modulo", { p_slug: slug, p_feature: modulo });
  if (error) throw new ErroHttp(503, "Não foi possível conferir o contrato do município.");
  return data === true;
}

// ------------------------------------------------------------------ classificar
const ESQ_CLASSIFICACAO = S.obj({
  dispositivos: S.arr(S.obj({
    rotulo: S.str("Rótulo exatamente como recebido (ex.: Art. 12)"),
    fiscalizacoes_relacionadas: S.arr(S.enumStr([...TIPOS_FISCALIZACAO])),
    admite_intimacao_previa: S.enumStr(["sim", "nao", "indefinido"]),
    prazo_padrao_dias: S.int("Prazo em dias fixado no próprio artigo; 0 se não houver"),
    penalidade_base: S.str("Penalidade/referência de multa citada no artigo (ex.: M2, R$ 500,00); vazio se não houver"),
    palavras_chave: S.arr(S.str()),
  })),
}, ["dispositivos"]);

const SISTEMA_CLASSIFICACAO = `Você classifica artigos de leis municipais brasileiras para uma plataforma de fiscalização.
Para cada artigo recebido, informe:
- fiscalizacoes_relacionadas: quais fiscalizações aplicam o artigo (posturas, obras, meio_ambiente, vigilancia_sanitaria, tributos). Lista vazia se for norma de procedimento geral sem tema próprio.
- admite_intimacao_previa: "sim" se o artigo prevê intimação/notificação para regularizar antes da multa; "nao" se prevê autuação imediata/independente de intimação; "indefinido" se o artigo não diz.
- prazo_padrao_dias: só o prazo escrito no artigo; 0 se não houver.
- penalidade_base: só o que está escrito no artigo; não invente.
- palavras_chave: até 6 termos de busca que um fiscal usaria.
Use apenas o texto fornecido. Devolva um item para cada rótulo recebido, com o rótulo idêntico.`;

async function classificarIa(lote: Dispositivo[], municipio: string): Promise<Map<string, Classificacao>> {
  const texto = `Município: ${municipio}\n\n` + lote.map((d) => `### ${d.rotulo}${d.secao ? ` (${d.secao})` : ""}\n${d.texto.slice(0, 2500)}`).join("\n\n");
  const r = await gerarJson<{ dispositivos: Array<Record<string, unknown>> }>({
    acao: "classificar_leis", sistema: SISTEMA_CLASSIFICACAO, texto, esquema: ESQ_CLASSIFICACAO, timeoutMs: 90000,
  });
  const mapa = new Map<string, Classificacao>();
  for (const it of r.dispositivos ?? []) {
    const rotulo = String(it.rotulo ?? "");
    const fisc = (Array.isArray(it.fiscalizacoes_relacionadas) ? it.fiscalizacoes_relacionadas : [])
      .map(String).filter((x): x is TipoFiscalizacao => (TIPOS_FISCALIZACAO as readonly string[]).includes(x));
    const adm = String(it.admite_intimacao_previa ?? "");
    const prazo = Number(it.prazo_padrao_dias ?? 0);
    mapa.set(rotulo, {
      rotulo,
      fiscalizacoes_relacionadas: [...new Set(fisc)],
      admite_intimacao_previa: adm === "sim" ? true : adm === "nao" ? false : null,
      prazo_padrao_dias: Number.isFinite(prazo) && prazo > 0 ? Math.min(3650, Math.round(prazo)) : null,
      penalidade_base: String(it.penalidade_base ?? "").slice(0, 200),
      palavras_chave: (Array.isArray(it.palavras_chave) ? it.palavras_chave : []).map((x) => String(x).slice(0, 60)).slice(0, 8),
    });
  }
  return mapa;
}

async function classificar(admin: Admin, ctx: Contexto, leiId: string, usarIa: boolean) {
  if (!UUID.test(leiId)) throw new ErroHttp(400, "Lei inválida.");
  const { data: lei } = await admin.from("tenant_leis")
    .select("id, tenant_id, titulo, texto_extraido, escopo, fiscalizacao_tipo_key").eq("id", leiId).eq("tenant_id", ctx.tenantId).maybeSingle();
  if (!lei) throw new ErroHttp(404, "Lei não encontrada neste município.");
  if (!lei.texto_extraido || lei.texto_extraido.length < 20) throw new ErroHttp(422, "A lei ainda não tem texto extraído. Envie o PDF com texto (não digitalizado como imagem).");

  const todos = dividirEmArtigos(lei.texto_extraido);
  if (!todos.length) throw new ErroHttp(422, "Não encontrei artigos (\"Art. 1º\"...) no texto desta lei.");
  const { data: existentes } = await admin.from("tenant_lei_dispositivos").select("rotulo").eq("lei_id", leiId);
  const feitos = new Set((existentes ?? []).map((x) => x.rotulo));
  const pendentes = todos.filter((d) => !feitos.has(d.rotulo));
  const agora = pendentes.slice(0, ARTIGOS_POR_EXECUCAO);
  const padrao = lei.escopo === "especifica_fiscalizacao" && lei.fiscalizacao_tipo_key ? [lei.fiscalizacao_tipo_key as TipoFiscalizacao] : [];

  let porIa = 0;
  const linhas: Record<string, unknown>[] = [];
  for (let i = 0; i < agora.length; i += ARTIGOS_POR_CHAMADA_IA) {
    const lote = agora.slice(i, i + ARTIGOS_POR_CHAMADA_IA);
    let mapa = new Map<string, Classificacao>();
    if (usarIa) {
      try { mapa = await classificarIa(lote, `${ctx.nome}/${ctx.uf}`); } catch (e) {
        console.error("leis-ia classificar:", e instanceof Error ? e.message : e);  // cai para a heurística
      }
    }
    for (const d of lote) {
      const ia = mapa.get(d.rotulo);
      const c = ia ?? classificarHeuristica(d, padrao);
      if (ia) porIa++;
      linhas.push({
        lei_id: leiId, tenant_id: ctx.tenantId, tipo: "artigo", rotulo: d.rotulo, secao: d.secao, texto: d.texto, ordem: d.ordem,
        fiscalizacoes_relacionadas: c.fiscalizacoes_relacionadas.length ? c.fiscalizacoes_relacionadas : padrao,
        admite_intimacao_previa: c.admite_intimacao_previa, prazo_padrao_dias: c.prazo_padrao_dias,
        penalidade_base: c.penalidade_base, palavras_chave: c.palavras_chave,
        status_validacao: "pendente_revisao", classificado_por: ia ? "ia" : "heuristica",
      });
    }
  }
  if (linhas.length) {
    const { error } = await admin.from("tenant_lei_dispositivos").upsert(linhas, { onConflict: "lei_id,rotulo", ignoreDuplicates: true });
    if (error) throw new ErroHttp(500, "Não foi possível gravar os dispositivos.");
  }
  return { lei_id: leiId, total_artigos: todos.length, gravados_agora: linhas.length, por_ia: porIa, restantes: pendentes.length - agora.length };
}

// ------------------------------------------------------------------ buscar
interface Candidata {
  titulo: string; numero_lei: string; ano: number; ementa: string; url: string;
  escopo: "geral_municipio" | "especifica_fiscalizacao"; fiscalizacao_tipo_key: string; fonte_oficial: boolean;
}

const ESQ_CANDIDATAS = S.obj({
  normas: S.arr(S.obj({
    titulo: S.str("Nome oficial da norma (ex.: Lei nº 2.624/2008 — Código de Posturas)"),
    numero_lei: S.str("Só o número (ex.: 2624)"),
    ano: S.int("Ano da norma (4 dígitos)"),
    ementa: S.str("Ementa ou resumo de uma linha"),
    url: S.str("Endereço onde a norma foi encontrada — copie exatamente de uma das fontes listadas"),
    escopo: S.enumStr(["geral_municipio", "especifica_fiscalizacao"]),
    fiscalizacao_tipo_key: S.enumStr(["", ...TIPOS_FISCALIZACAO]),
    fonte_oficial: S.bool("true se a fonte é da prefeitura, câmara ou diário oficial"),
  })),
}, ["normas"]);

function normalizarUrl(u: string): string {
  try { const x = new URL(u); x.hash = ""; return x.toString().replace(/\/$/, ""); } catch { return ""; }
}

/** Passo 1: pesquisa na web (ferramenta de busca do Claude) e devolve o relato + as fontes realmente consultadas. */
async function pesquisarWeb(ctx: Contexto, fiscalizacaoNome: string): Promise<{ relato: string; fontes: Map<string, string> }> {
  const cliente = new Anthropic({ apiKey: Deno.env.get("ANTHROPIC_API_KEY") ?? "", timeout: 120000, maxRetries: 2 });
  const pergunta = `Encontre a legislação municipal vigente de ${ctx.nome} (${ctx.uf})${ctx.ibge ? `, código IBGE ${ctx.ibge}` : ""}, ` +
    `aplicável à ${fiscalizacaoNome}. Procure: código específico (posturas, obras, ambiental, sanitário ou tributário, conforme o caso), ` +
    `leis e decretos que fixam infrações e multas, e a tabela de valores. Prefira fontes oficiais (site da prefeitura, da câmara municipal, ` +
    `diário oficial do município). Para cada norma encontrada, informe número, ano, ementa e o endereço da página. ` +
    `Não inclua normas de outros municípios nem projetos de lei não aprovados.`;
  const mensagens: Anthropic.Beta.BetaMessageParam[] = [{ role: "user", content: pergunta }];
  const fontes = new Map<string, string>();
  const partes: string[] = [];
  for (let volta = 0; volta < 4; volta++) {
    const r = await cliente.beta.messages.create({
      model: MODELO, max_tokens: 8000,
      betas: ["server-side-fallback-2026-07-01"], fallbacks: "default",
      output_config: { effort: "medium" },
      tools: [{ type: "web_search_20260209", name: "web_search", max_uses: MAX_BUSCAS }],
      messages: mensagens,
    });
    for (const b of r.content) {
      if (b.type === "text") {
        partes.push(b.text);
        for (const c of b.citations ?? []) {
          if (c.type === "web_search_result_location" && c.url) fontes.set(normalizarUrl(c.url), c.title ?? "");
        }
      } else if (b.type === "web_search_tool_result" && Array.isArray(b.content)) {
        for (const res of b.content) if (res.type === "web_search_result") fontes.set(normalizarUrl(res.url), res.title);
      }
    }
    if (r.stop_reason === "refusal") throw new ErroHttp(422, "A IA recusou a busca. Envie as leis manualmente.");
    if (r.stop_reason !== "pause_turn") break;
    mensagens.push({ role: "assistant", content: r.content as Anthropic.Beta.BetaContentBlockParam[] }); // continua a mesma resposta
  }
  fontes.delete("");
  return { relato: partes.join("").slice(0, 60000), fontes };
}

async function buscar(admin: Admin, ctx: Contexto, tipoKey: string) {
  const geral = !tipoKey;
  if (!geral && !(TIPOS_FISCALIZACAO as readonly string[]).includes(tipoKey)) throw new ErroHttp(400, "Fiscalização inválida.");
  const { data: tipo } = geral ? { data: null } : await admin.from("fiscalizacao_tipos").select("nome").eq("key", tipoKey).maybeSingle();
  const nomeFisc = geral ? "fiscalização municipal em geral (código tributário, processo administrativo fiscal e normas gerais)" : (tipo?.nome ?? tipoKey);

  let candidatas: Candidata[] = [];
  let fontesConsultadas = 0;
  const provedor = provedorIa();
  if (provedor === "anthropic" && temChaveAnthropic()) {
    const { relato, fontes } = await pesquisarWeb(ctx, nomeFisc);
    fontesConsultadas = fontes.size;
    if (!relato.trim() || !fontes.size) return { encontradas: 0, inseridas: 0, duplicadas: 0, descartadas: 0, fontes_consultadas: 0 };
    const lista = [...fontes.entries()].map(([u, t]) => `- ${u} — ${t}`).join("\n").slice(0, 20000);
    const r = await gerarJson<{ normas: Candidata[] }>({
      acao: "buscar_leis",
      sistema: "Você organiza o resultado de uma pesquisa de legislação municipal. Use só o relato e as fontes fornecidos. " +
        "Cada norma precisa ter a url copiada EXATAMENTE de uma das fontes listadas. Não invente normas, números ou anos.",
      texto: `Município: ${ctx.nome}/${ctx.uf}. Fiscalização: ${nomeFisc}.\n\nRelato da pesquisa:\n${relato}\n\nFontes consultadas:\n${lista}`,
      esquema: ESQ_CANDIDATAS, timeoutMs: 90000,
    });
    // anti-alucinação: só entra o que veio de uma fonte realmente consultada
    candidatas = (r.normas ?? []).filter((c) => fontes.has(normalizarUrl(c.url)));
  } else if (AMBIENTE !== "producao") {
    candidatas = [{
      titulo: `[SIMULAÇÃO] Código de ${geral ? "Posturas" : nomeFisc} de ${ctx.nome}`, numero_lei: "0000", ano: new Date().getFullYear(),
      ementa: "Registro de demonstração gerado sem IA — rejeite. Configure ANTHROPIC_API_KEY para a busca real.",
      url: "", escopo: geral ? "geral_municipio" : "especifica_fiscalizacao", fiscalizacao_tipo_key: tipoKey, fonte_oficial: false,
    }];
  } else {
    throw new ErroHttp(503, "Busca automática indisponível: configure o provedor de IA (ANTHROPIC_API_KEY).");
  }

  // elimina duplicadas (mesmo número/ano ou mesmo endereço já cadastrados no município)
  const { data: atuais } = await admin.from("tenant_leis").select("numero_lei, ano, arquivo_url, fiscalizacao_tipo_key").eq("tenant_id", ctx.tenantId);
  const chave = (n: string, a: number | null) => `${String(n ?? "").replace(/\D/g, "")}/${a ?? ""}`;
  const jaTem = new Set((atuais ?? []).flatMap((l) => [chave(l.numero_lei ?? "", l.ano), normalizarUrl(l.arquivo_url ?? "")]).filter((x) => x && x !== "/"));
  let duplicadas = 0, descartadas = 0;
  const novas: Record<string, unknown>[] = [];
  for (const c of candidatas) {
    const ano = Number(c.ano);
    if (!c.titulo || c.titulo.length < 3 || (ano && (ano < 1800 || ano > 2200))) { descartadas++; continue; }
    const k = chave(c.numero_lei, ano || null);
    const u = normalizarUrl(c.url);
    if ((k !== "/" && jaTem.has(k)) || (u && jaTem.has(u))) { duplicadas++; continue; }
    jaTem.add(k); if (u) jaTem.add(u);
    const especifica = c.escopo === "especifica_fiscalizacao" && (c.fiscalizacao_tipo_key || tipoKey);
    novas.push({
      tenant_id: ctx.tenantId,
      escopo: especifica ? "especifica_fiscalizacao" : "geral_municipio",
      fiscalizacao_tipo_key: especifica ? (c.fiscalizacao_tipo_key || tipoKey) : null,
      titulo: c.titulo.slice(0, 300), numero_lei: String(c.numero_lei ?? "").replace(/[^\dA-Za-z./-]/g, "").slice(0, 30) || null,
      ano: ano || null, ementa: `${(c.ementa ?? "").slice(0, 900)}${c.fonte_oficial ? "" : " (fonte não oficial: confira no diário oficial)"}`,
      arquivo_url: u || null, origem: "busca_automatica", status_validacao: "pendente_revisao", criado_por: ctx.authId,
    });
  }
  if (novas.length) {
    const { error } = await admin.from("tenant_leis").insert(novas);
    if (error) throw new ErroHttp(500, "Não foi possível gravar as normas encontradas.");
  }
  return { encontradas: candidatas.length, inseridas: novas.length, duplicadas, descartadas, fontes_consultadas: fontesConsultadas };
}

// limite por município e por hora (a busca na web é a operação mais cara)
const LIMITE_HORA: Record<string, number> = { buscar_leis: 10, classificar_leis: 120 };
async function limiteDeUso(admin: Admin, ctx: Contexto, acao: string) {
  const desde = new Date(Date.now() - 3600_000).toISOString();
  const { count } = await admin.from("dfp_ia_uso").select("id", { count: "exact", head: true })
    .eq("tenant_id", ctx.slug).eq("acao", acao).gte("ocorrido_em", desde);
  if ((count ?? 0) >= LIMITE_HORA[acao]) throw new ErroHttp(429, "Limite de uso por hora atingido para este município. Tente mais tarde.");
}
const registrarUso = (admin: Admin, ctx: Contexto, acao: string, sucesso: boolean) =>
  admin.from("dfp_ia_uso").insert({ tenant_id: ctx.slug, servidor_id: `auth:${ctx.authId}`, acao, sucesso }).then(() => {}, () => {});

// ------------------------------------------------------------------ servidor HTTP
Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cabecalhosCors(req) });
  if (req.method !== "POST") return json(req, 405, { ok: false, error: "Método não permitido." });
  if (!origemPermitida(req)) return json(req, 403, { ok: false, error: "Origem não autorizada." });
  if (Number(req.headers.get("content-length") ?? "0") > 64 * 1024) return json(req, 413, { ok: false, error: "Pedido muito grande." });
  const admin = clienteServico();
  let ctx: Contexto | null = null;
  let uso = "";
  try {
    const p = JSON.parse((await req.text()) || "{}") as Record<string, unknown>;
    const acao = String(p.action ?? "");
    if (acao !== "classificar" && acao !== "buscar") throw new ErroHttp(400, "Ação não permitida.");
    ctx = await contexto(req, admin, String(p.tenant_id ?? ""));
    uso = acao === "buscar" ? "buscar_leis" : "classificar_leis";
    await limiteDeUso(admin, ctx, uso);
    // admin municipal: município ativo e com IA contratada; a plataforma pode preparar a legislação na implantação
    const comIa = await temModulo(admin, ctx.slug, "ia_enquadramento");
    if (!ctx.plataforma && !(await temModulo(admin, ctx.slug, "campo_core"))) throw new ErroHttp(403, "Município sem contrato ativo.");
    let data: unknown;
    if (acao === "classificar") {
      const usarIa = (comIa || ctx.plataforma) && provedorIa() !== "simulado";
      data = await classificar(admin, ctx, String(p.lei_id ?? ""), usarIa);
    } else {
      if (!comIa && !ctx.plataforma) throw new ErroHttp(403, "A busca automática faz parte do módulo IA de Enquadramento (plano Gestão ou superior).");
      data = await buscar(admin, ctx, String(p.fiscalizacao_tipo_key ?? ""));
    }
    await registrarUso(admin, ctx, uso, true);
    return json(req, 200, { ok: true, data, aviso: "Tudo entra como pendente de revisão: aprove o que estiver correto." });
  } catch (e) {
    if (ctx && uso) await registrarUso(admin, ctx, uso, false);
    const status = e instanceof ErroHttp ? e.status : 500;
    if (!(e instanceof ErroHttp)) console.error("leis-ia:", e);
    return json(req, status, { ok: false, error: e instanceof ErroHttp ? e.message : "Erro interno." });
  }
});
