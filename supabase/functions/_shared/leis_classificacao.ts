// Fase 1 — Central de Legislação: divide o texto de uma lei em dispositivos (artigos) e faz uma
// classificação HEURÍSTICA (sem IA) por fiscalização, prazo, penalidade e se admite intimação prévia.
// Usada quando a IA não está disponível/contratada e como rede de segurança. Tudo entra "pendente_revisao".

export const TIPOS_FISCALIZACAO = ["posturas", "obras", "meio_ambiente", "vigilancia_sanitaria", "tributos"] as const;
export type TipoFiscalizacao = typeof TIPOS_FISCALIZACAO[number];

export interface Dispositivo {
  rotulo: string;          // "Art. 12" / "Art. 12-A"
  secao: string;           // título/capítulo/seção vigente no ponto do artigo
  texto: string;
  ordem: number;
}

export interface Classificacao {
  rotulo: string;
  fiscalizacoes_relacionadas: TipoFiscalizacao[];
  admite_intimacao_previa: boolean | null;
  prazo_padrao_dias: number | null;
  penalidade_base: string;
  palavras_chave: string[];
}

const sem = (s: string) => s.normalize("NFD").replace(/[̀-ͯ]/g, "").toLowerCase();

const PALAVRAS: Record<TipoFiscalizacao, string[]> = {
  posturas: ["calcada", "passeio", "logradouro", "via publica", "ambulante", "camelo", "comercio", "alvara", "licenca de funcionamento",
    "publicidade", "letreiro", "anuncio", "engenho publicitario", "mesas", "cadeiras", "toldo", "feira", "quiosque", "horario de funcionamento",
    "banca", "empachamento", "mercadoria", "evento", "som", "sossego"],
  obras: ["obra", "edificacao", "construcao", "demolicao", "reforma", "acrescimo", "licenca de obra", "habite-se", "embargo", "tapume",
    "andaime", "projeto aprovado", "responsavel tecnico", "afastamento", "gabarito", "loteamento", "parcelamento do solo"],
  meio_ambiente: ["ambiental", "meio ambiente", "poluicao", "ruido", "sonora", "decibeis", "db(a)", "residuo", "lixo", "entulho",
    "vegetacao", "arvore", "poda", "supressao", "efluente", "esgoto", "emissao", "fauna", "flora", "area de preservacao"],
  vigilancia_sanitaria: ["sanitari", "alimento", "higiene", "manipulacao", "prazo de validade", "vetores", "saude publica",
    "estabelecimento de saude", "farmacia", "drogaria", "cozinha", "agua potavel", "zoonose", "intoxicacao"],
  tributos: ["tributo", "imposto", "iss", "iptu", "itbi", "taxa", "lancamento", "credito tributario", "inscricao municipal",
    "contribuinte", "divida ativa", "base de calculo", "aliquota", "nota fiscal", "substituicao tributaria"],
};

const RE_ARTIGO = /(?:^|\n)[ \t]*(Art(?:igo)?\.?[ \t]*(\d{1,4})[ \t]*(?:[º°o]|-?[A-Z](?![a-z]))?(?:-[A-Z])?)[ \t]*[.:\-–—]?[ \t]*/g;
const RE_SECAO = /(?:^|\n)[ \t]*((?:T[ÍI]TULO|CAP[ÍI]TULO|SE[ÇC][ÃA]O|SUBSE[ÇC][ÃA]O|LIVRO)[ \t]+[IVXLCDM\d]+[^\n]{0,120})/gi;

/** Divide o texto extraído (PDF/HTML) em artigos, guardando a seção em que cada um aparece. */
export function dividirEmArtigos(texto: string, max = 3000): Dispositivo[] {
  const limpo = texto.replace(/\r/g, "").replace(/[ \t]+\n/g, "\n");
  const marcas: { i: number; fim: number; rotulo: string }[] = [];
  for (const m of limpo.matchAll(RE_ARTIGO)) {
    const num = m[2];
    const sufixo = /-([A-Z])/.exec(m[1])?.[1];
    const ordinal = Number(num) <= 9 ? "º" : "";
    marcas.push({ i: m.index ?? 0, fim: (m.index ?? 0) + m[0].length, rotulo: `Art. ${num}${ordinal}${sufixo ? "-" + sufixo : ""}` });
  }
  const secoes = [...limpo.matchAll(RE_SECAO)].map((m) => ({ i: m.index ?? 0, nome: m[1].replace(/\s+/g, " ").trim() }));
  const saida: Dispositivo[] = [];
  const vistos = new Set<string>();
  for (let k = 0; k < marcas.length && saida.length < max; k++) {
    const corpo = limpo.slice(marcas[k].fim, k + 1 < marcas.length ? marcas[k + 1].i : undefined).replace(/\s+/g, " ").trim();
    if (corpo.length < 8) continue;
    let rotulo = marcas[k].rotulo;
    // artigo repetido (lei que altera outra, anexos): diferencia pela ordem
    if (vistos.has(rotulo)) rotulo = `${rotulo} (${k + 1})`;
    vistos.add(rotulo);
    const secao = secoes.filter((s) => s.i < marcas[k].i).pop()?.nome ?? "";
    saida.push({ rotulo, secao: secao.slice(0, 200), texto: corpo.slice(0, 20000), ordem: saida.length + 1 });
  }
  return saida;
}

/** Classificação por palavras-chave (determinística, explicável, sem custo). */
export function classificarHeuristica(d: Dispositivo, padrao: TipoFiscalizacao[] = []): Classificacao {
  const t = sem(`${d.secao} ${d.texto}`);
  const pontos = TIPOS_FISCALIZACAO.map((tipo) => {
    const achadas = PALAVRAS[tipo].filter((p) => t.includes(p));
    return { tipo, achadas };
  }).filter((x) => x.achadas.length > 0).sort((a, b) => b.achadas.length - a.achadas.length);
  const fisc = pontos.length ? pontos.filter((p) => p.achadas.length >= Math.max(1, pontos[0].achadas.length - 1)).map((p) => p.tipo) : padrao;

  let admite: boolean | null = null;
  if (/independentemente de (previa )?(intimacao|notificacao)|sem previa (intimacao|notificacao)|autuacao imediata|imediatamente autuad/.test(t)) admite = false;
  else if (/(previa|prévia) (intimacao|notificacao)|sera (intimado|notificado)|prazo para (regularizar|regularizacao|sanar|cumprimento)|apos (intimacao|notificacao)/.test(t)) admite = true;

  const prazo = /prazo (?:maximo |minimo )?(?:de |para [^.;]{0,40}?)?(\d{1,4})\s*(?:\([^)]{0,30}\)\s*)?dias/.exec(t);
  const pen = /multa[^.;]{0,120}?((?:referencia\s+)?m\s?\d{1,3}\b|r\$\s?[\d.]+,\d{2}|\d+(?:,\d+)?\s*(?:ufir|ufinit|ufm|ufesp|upf)\w*)/.exec(t);
  const chaves = [...new Set(pontos.flatMap((p) => p.achadas))].slice(0, 8);
  return {
    rotulo: d.rotulo,
    fiscalizacoes_relacionadas: fisc,
    admite_intimacao_previa: admite,
    prazo_padrao_dias: prazo ? Math.min(3650, Number(prazo[1])) : null,
    penalidade_base: pen ? pen[1].toUpperCase().replace(/^REFERENCIA\s+/, "").replace(/\s+/g, "") : "",
    palavras_chave: chaves,
  };
}
