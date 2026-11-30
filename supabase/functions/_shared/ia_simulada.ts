// IA SIMULADA — para protótipo e testes sem chave de IA e sem enviar dados a terceiros.
// Gera respostas no MESMO formato (esquema) da IA real, sempre marcadas com "[SIMULADO]".
// Nunca é usada em produção: gerarJson() recusa DFP_IA_PROVEDOR=simulado quando DFP_AMBIENTE=producao.
import type { Esquema } from "./gemini.ts";

const MARCA = "[SIMULADO]";

/** Preenche um objeto que respeita o esquema (tipos, enums e campos obrigatórios). */
function preencher(esq: Esquema, nome = ""): unknown {
  const tipo = String(esq.type ?? "STRING");
  if (Array.isArray(esq.enum) && esq.enum.length) return esq.enum[0];
  switch (tipo) {
    case "OBJECT": {
      const props = (esq.properties ?? {}) as Record<string, Esquema>;
      const out: Record<string, unknown> = {};
      for (const [k, v] of Object.entries(props)) out[k] = preencher(v, k);
      return out;
    }
    case "ARRAY": return [preencher((esq.items ?? { type: "STRING" }) as Esquema, nome)];
    case "INTEGER": return /prazo/i.test(nome) ? 15 : 0;
    case "BOOLEAN": return false;
    default: return /numero|num$/i.test(nome) ? "" : `${MARCA} ${nome || "texto"}`;
  }
}

function primeiroTrecho(contexto: string): { lei: string; art: string; texto: string } | null {
  try {
    const c = JSON.parse(contexto.split("Contexto: ")[1] ?? "{}");
    const t = (c.trechos_legais ?? [])[0];
    return t ? { lei: String(t.lei ?? ""), art: String(t.art ?? ""), texto: String(t.texto ?? "") } : null;
  } catch { return null; }
}

export function simularJson(acao: string, esquema: Esquema, texto: string): Record<string, unknown> {
  const base = preencher(esquema) as Record<string, unknown>;
  const t = primeiroTrecho(texto);
  const ref = t ? `${t.lei}, ${t.art}` : "trecho legal não informado";
  switch (acao) {
    case "ler_doc":
      return { ...base, numero: "", data: "", relato: `${MARCA} Leitura de documento simulada — confira e digite os dados manualmente.`, prazo_dias: 0, valor: "", confianca: "baixa" };
    case "audio_ficha":
      return { ...base, transcricao: `${MARCA} Transcrição simulada do áudio. Nenhum campo foi preenchido automaticamente.`,
        razaoSocial: "", endereco: "", bairro: "", alvara: "", letreiro: "", modulos: "", faixa: "", pta: "", irregularidades: "",
        notificado: false, notificadoNum: "", intimado: false, intimadoNum: "", prazo_dias: 0, autuado: false, autuadoNum: "", autuadoValor: "" };
    case "legenda_foto":
      return { legenda: `${MARCA} Fachada de estabelecimento comercial (legenda de exemplo).` };
    case "despacho":
      return { despacho: `${MARCA} Despacho de exemplo. Em diligência realizada, verifiquei os fatos descritos na ficha. Encaminho para análise da chefia.` };
    case "revisar_chefia":
      return { status_sugerido: "Revisar", pontos_atencao: [`${MARCA} Conferir se há fotos e se o prazo informado está correto.`], parecer_sugerido: `${MARCA} Revisão de exemplo.` };
    case "analise_gerencial":
      return { resumo_executivo: `${MARCA} Análise gerencial de exemplo, gerada sem IA.`, alertas: [`${MARCA} Exemplo de alerta.`], sugestoes_oficio: [`${MARCA} Exemplo de ação de ofício.`] };
    case "consulta_legislacao":
    case "consultar_multa":
      return {
        ...base,
        resumo: `${MARCA} Resposta de exemplo baseada em ${ref}. A IA real só usa os trechos enviados; aqui nada foi analisado.`,
        tipo_documento: "INTIMAÇÃO",
        motivo_enquadramento: `${MARCA} Em 1ª vistoria sem flagrante de risco, a regra é intimar antes de autuar.`,
        hipotese_auto: "", admite_intimacao_previa: "indefinido", dispositivo_autuacao_direta: "",
        base_legal: t ? ref : "",
        dispositivos: t ? [{ lei: t.lei, artigo: t.art, resumo: `${MARCA} ${t.texto.slice(0, 160)}` }] : [],
        sancoes: [],
        valor_vigente: "", vigencia_aplicada: "", referencia_multa: "",
        fundamentacao_suficiente: false,
      };
  }
  return base;
}
