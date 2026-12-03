/* DFP Campo 2.14 — Importação "1 clique" de demandas (SEI LESTE / SEI Municípios RJ e Colab).
 *
 * Extrator PURO (sem DOM, sem rede, sem armazenamento): ImportadorDemanda.extrair(texto, contexto) devolve
 *   { origem: 'SEI' | 'COLAB' | 'DESCONHECIDA',
 *     campos: { referencia, canal, razaoSocial, endereco, bairro, obsCoord, origemCritica, prioridade, tipoAcao, cnpj, lat, lng },
 *     confianca: { <campo>: 'alta' | 'media' | 'baixa' },
 *     extras: { cep, sistemaReferencia, outrosNumeros, processoRelacionado, prazoDias, fiscalizacaoSugerida, status, ... },
 *     descartados: [{ rotulo, motivo }],      // o que NÃO foi importado (dados pessoais do cidadão/denunciante — LGPD)
 *     avisos: [texto] }
 * Regras de proteção de dados (LGPD art. 6º, III; Lei 13.460/2017 art. 10, §7º): o cidadão/denunciante NUNCA vira Razão Social;
 * nome, CPF, e-mail, telefone e endereço do denunciante são descartados e listados; o resumo sai mascarado; o texto bruto
 * não é guardado em lugar nenhum (o app só guarda os campos que o usuário aplicou).
 * O departamento (fiscalização) NÃO é escolhido pelo importador (a demanda segue o fiscal designado — D9): só uma sugestão em extras.
 * Usado pelo app (window.ImportadorDemanda) e pelos testes (node --test tests/importador/). Todos os exemplos são fictícios.
 */
(function (raiz, fabrica) {
  'use strict';
  const m = fabrica();
  if (typeof module === 'object' && module && module.exports) module.exports = m;
  if (raiz) raiz.ImportadorDemanda = m;
})(typeof self !== 'undefined' ? self : (typeof globalThis !== 'undefined' ? globalThis : this), function () {
  'use strict';
  const VERSAO = '2.14.1';
  const MAX_TEXTO = 20000;

  // ------------------------------------------------------------------ utilidades
  const semAcento = (s) => String(s || '').normalize('NFD').replace(/[\u0300-\u036f]/g, '');
  const chave = (s) => semAcento(s).toLowerCase().replace(/\s+/g, ' ').trim();
  const limpa = (s) => String(s || '').replace(/\s+/g, ' ').trim();
  const escRe = (s) => String(s).replace(/[.*+?^${}()|[\]\\]/g, '\\$&');

  function normalizar(raw) {
    return String(raw || '').slice(0, MAX_TEXTO)
      .replace(/\r\n?/g, '\n')
      .replace(/[\u00A0\u2007\u202F]/g, ' ')
      .replace(/[\u200B-\u200D\uFEFF]/g, '')
      .replace(/[\u2010-\u2015\u2212]/g, '-')
      .normalize('NFC');
  }

  function docNorm(v) { return String(v || '').toUpperCase().replace(/[^0-9A-Z]/g, ''); }
  function validarCNPJ(v) {
    const s = docNorm(v);
    if (!/^[0-9A-Z]{12}[0-9]{2}$/.test(s) || /^(.)\1{13}$/.test(s)) return false;
    const val = (c) => c.charCodeAt(0) - 48;
    const dv = (len) => {
      const p = len === 12 ? [5, 4, 3, 2, 9, 8, 7, 6, 5, 4, 3, 2] : [6, 5, 4, 3, 2, 9, 8, 7, 6, 5, 4, 3, 2];
      let soma = 0; for (let i = 0; i < len; i++) soma += val(s[i]) * p[i];
      const r = soma % 11; return r < 2 ? 0 : 11 - r;
    };
    return dv(12) === Number(s[12]) && dv(13) === Number(s[13]);
  }
  function validarCPF(v) {
    const s = String(v || '').replace(/\D/g, '');
    if (s.length !== 11 || /^(\d)\1{10}$/.test(s)) return false;
    const dv = (len) => { let soma = 0; for (let i = 0; i < len; i++) soma += Number(s[i]) * (len + 1 - i); const r = (soma * 10) % 11; return r === 10 ? 0 : r; };
    return dv(9) === Number(s[9]) && dv(10) === Number(s[10]);
  }
  function formatarCNPJ(v) {
    const s = docNorm(v);
    return s.length === 14 ? `${s.slice(0, 2)}.${s.slice(2, 5)}.${s.slice(5, 8)}/${s.slice(8, 12)}-${s.slice(12)}` : String(v || '');
  }

  // HTML copiado (área de transferência, arrastar e soltar) → texto "Rótulo: valor". Sem DOM: funciona no aparelho e nos testes.
  function htmlParaTexto(html) {
    let s = String(html || '').slice(0, MAX_TEXTO * 4);
    s = s.replace(/<!--[\s\S]*?-->/g, '')
      .replace(/<(script|style|head|title|noscript|template)\b[\s\S]*?<\/\1\s*>/gi, '')
      .replace(/<select\b[\s\S]*?<\/select\s*>/gi, ' ')                  // listas de opções do SEI poluem (tipos, hipóteses legais)
      .replace(/<br\s*\/?>/gi, '\n')
      .replace(/<\/(td|th)\s*>\s*<(td|th)\b[^>]*>/gi, '\t')
      .replace(/<\/(p|div|li|tr|h[1-6]|table|tbody|thead|section|article|header|footer|dt|dd|caption|legend|fieldset|blockquote|pre)\s*>/gi, '\n')
      .replace(/<(p|div|li|tr|h[1-6]|table|dt|dd|caption|legend)\b[^>]*>/gi, '\n')
      .replace(/<a\b[^>]*\bhref\s*=\s*"(https?:[^"]+)"[^>]*>([\s\S]*?)<\/a\s*>/gi, (m, h, t) => (/https?:/.test(t) ? t : `${t} ${h}`))
      .replace(/<[^>]+>/g, '');
    const ent = { amp: '&', lt: '<', gt: '>', quot: '"', apos: "'", nbsp: ' ', ordm: 'º', ordf: 'ª', deg: '°', ndash: '-', mdash: '-', hellip: '…' };
    s = s.replace(/&(#x[0-9a-f]+|#\d+|[a-z]+);/gi, (m, e) => {
      if (e[0] === '#') { const n = e[1] === 'x' || e[1] === 'X' ? parseInt(e.slice(2), 16) : parseInt(e.slice(1), 10); return Number.isFinite(n) && n > 0 && n < 0x110000 ? String.fromCodePoint(n) : ''; }
      return Object.prototype.hasOwnProperty.call(ent, e.toLowerCase()) ? ent[e.toLowerCase()] : m;
    });
    return s.split('\n').map((l) => l.replace(/[ \u00A0]+/g, ' ').replace(/\t +| +\t/g, '\t').trim()).filter(Boolean).join('\n').trim();
  }

  // ------------------------------------------------------------------ dicionário de rótulos (sinônimos -> campo canônico)
  // papel: 'alvo' = estabelecimento/local denunciado; 'pessoa' = cidadão (LGPD: descartar); 'ambiguo' = classificar;
  // 'meta' = metadado do processo/ocorrência; 'ruido' = ignorar.
  const ROTULOS = [
    ['endereco_pessoal', 'pessoa', ['endereco (?:do|da) (?:requerente|manifestante|solicitante|denunciante|interessad[oa]|cidada[oa]|reclamante|usuari[oa]|autor[a]?)', 'endereco residencial', 'meu endereco', 'endereco para (?:correspondencia|contato)']],
    ['pessoa', 'pessoa', ['nome', 'nome completo', 'nome social', 'nome do (?:cidadao|solicitante|requerente|manifestante|usuario|denunciante|reclamante)', 'cidadao', 'cidada', 'usuario', 'autor', 'autora', 'publicado por', 'publicada por', 'aberto por', 'aberta por', 'criado por', 'criada por', 'solicitante', 'manifestante', 'denunciante', 'reclamante', 'e-?mail', 'email do (?:cidadao|solicitante)', 'telefone', 'tel', 'fone', 'celular', 'whatsapp', 'contato', 'cpf', 'cpf do (?:requerente|solicitante|manifestante|denunciante)', 'rg', 'identidade', 'orgao expedidor', 'data de nascimento']],
    ['requerente', 'ambiguo', ['requerente', 'requerente/interessado', 'interessad[oa]s?', 'interessad[oa]\\(s\\)', 'interessados?/remetente', 'remetente', 'de']],
    ['estabelecimento', 'alvo', ['razao social', 'nome empresarial', 'nome fantasia', 'estabelecimento', 'nome do estabelecimento', 'estabelecimento denunciado', 'empresa', 'empresa denunciada', 'denunciad[oa]', 'reclamad[oa]', 'infrator', 'autuad[oa]', 'contribuinte', 'pessoa juridica', 'responsavel pelo estabelecimento']],
    ['cnpj', 'alvo', ['cnpj', 'cnpj do estabelecimento', 'cnpj/cpf', 'cpf/cnpj']],
    ['inscricao', 'alvo', ['inscricao municipal', 'insc\\.? municipal', 'i\\.?m\\.?']],
    ['processo', 'meta', ['processo', 'processo sei', 'processo n[oº°]?', 'n[oº°]? (?:do )?processo', 'numero do processo', 'protocolo', 'protocolo sei', 'n[oº°]? sei', 'processo/documento', 'referencia', 'ref\\.?']],
    ['id_colab', 'meta', ['id', 'id da (?:solicitacao|ocorrencia|demanda|publicacao)', 'codigo', 'n[oº°]? da (?:solicitacao|ocorrencia|demanda)', 'numero da (?:solicitacao|ocorrencia|demanda)', 'solicitacao', 'ocorrencia', 'demanda', 'chamado', 'ticket']],
    ['tipo_processo', 'meta', ['tipo do processo', 'tipo de processo', 'tipo']],
    ['especificacao', 'meta', ['especificacao', 'assunto', 'resumo', 'titulo', 'objeto']],
    ['assuntos', 'meta', ['classificacao por assuntos', 'assuntos']],
    ['observacoes', 'meta', ['observacoes desta unidade', 'observacoes', 'observacao', 'obs']],
    ['nivel_acesso', 'meta', ['nivel de acesso', 'hipotese legal']],
    ['orgao_sei', 'meta', ['orgao', 'orgao gerador', 'unidade geradora']],
    ['data', 'meta', ['data de geracao', 'data de registro', 'data de autuacao', 'data de abertura', 'data de criacao', 'data da solicitacao', 'data da ocorrencia', 'aberto em', 'aberta em', 'criado em', 'criada em', 'publicado em', 'publicada em', 'registrado em', 'enviada em', 'enviado em', 'data']],
    ['prazo', 'meta', ['prazo', 'prazo de atendimento', 'prazo para resposta', 'prazo de resposta', 'vencimento', 'data limite', 'sla', 'previsao']],
    ['categoria', 'meta', ['categoria', 'tipo de solicitacao', 'tipo de ocorrencia', 'tipo de manifestacao', 'servico', 'tema', 'natureza', 'classificacao']],
    ['subcategoria', 'meta', ['subcategoria', 'sub-categoria', 'subtipo', 'detalhamento', 'subtema']],
    ['status', 'meta', ['status', 'situacao', 'estado', 'andamento']],
    ['orgao_resp', 'meta', ['orgao responsavel', 'secretaria', 'secretaria responsavel', 'unidade responsavel', 'equipe', 'equipe responsavel', 'encaminhado para', 'encaminhada para', 'responsavel']],
    ['endereco', 'alvo', ['endereco da ocorrencia', 'local da ocorrencia', 'local do fato', 'endereco do fato', 'endereco do estabelecimento', 'endereco do denunciado', 'endereco da denuncia', 'local', 'localizacao', 'endereco', 'logradouro', 'onde']],
    ['bairro', 'alvo', ['bairro', 'bairro da ocorrencia']],
    ['cidade', 'alvo', ['cidade', 'municipio', 'cidade/uf']],
    ['cep', 'alvo', ['cep']],
    ['latitude', 'alvo', ['latitude', 'lat']],
    ['longitude', 'alvo', ['longitude', 'lng', 'long', 'lon']],
    ['coordenadas', 'alvo', ['coordenadas', 'geolocalizacao', 'lat\\s*/\\s*long', 'latitude\\s*/\\s*longitude', 'gps']],
    ['descricao', 'meta', ['descricao', 'descricao da manifestacao', 'descricao da solicitacao', 'relato', 'mensagem', 'texto', 'conteudo', 'detalhes', 'teor', 'fatos', 'comentario do cidadao', 'manifestacao']],
    ['ignorar', 'ruido', ['resposta', 'resposta da prefeitura', 'resposta do orgao', 'comentarios', 'comentario', 'apoios', 'apoiadores', 'curtidas', 'fotos', 'imagens', 'anexos', 'historico', 'lista de protocolos.*', 'lista de andamentos.*', 'protocolos.*', 'andamentos.*', 'data/hora', 'unidade', 'descricao das acoes']],
  ].map(([campo, papel, pads]) => ({ campo, papel, re: new RegExp('^(?:' + pads.join('|') + ')$') }));

  function qualRotulo(txt) {
    const k = chave(txt).replace(/^[•*\-\s]+/, '').replace(/\s*\(s\)$/, 's').replace(/[:.\s]+$/, '');
    if (!k || k.length > 60) return null;
    for (const r of ROTULOS) if (r.re.test(k)) return r;
    return null;
  }
  const RE_PAR = /^([^:\t]{1,60}?)\s*(?::|\t)\s*(.*)$/;

  // pares {campo, papel, rotulo, valor}: "Rótulo: valor", "Rótulo<TAB>valor", rótulo sozinho (valor nas linhas seguintes),
  // vários pares por linha separados por " | " ou " • "
  function paresRotulados(texto) {
    const linhas = texto.split('\n').flatMap((l) => l.split(/\s+\|\s+|\s+•\s+/));
    const pares = [];
    const ehRotuloLinha = (lj) => { const mj = RE_PAR.exec(lj); return !!(qualRotulo(lj) || (mj && !/^https?$/i.test(mj[1].trim()) && qualRotulo(mj[1]))); };
    for (let i = 0; i < linhas.length; i++) {
      const l = linhas[i].trim();
      if (!l) continue;
      let m = RE_PAR.exec(l);
      if (m && /^https?$/i.test(m[1].trim())) m = null;   // "https://..." não é rótulo
      let r = m ? qualRotulo(m[1]) : null;
      let valor = m ? m[2].trim() : '';
      if (!r) { r = qualRotulo(l); valor = ''; if (r && r.campo === 'requerente' && chave(l) === 'de') r = null; }
      if (!r) continue;
      if (valor && r.campo === 'requerente') {   // "Interessados: Fulano" + mais nomes nas linhas seguintes (Pesquisa Pública)
        let j = i + 1;
        while (j < linhas.length && linhas[j].trim() && !ehRotuloLinha(linhas[j].trim()) && j - i <= 10) { valor += '\n' + linhas[j].trim(); j++; }
        i = j - 1;
      }
      if (!valor) {           // valor nas linhas seguintes, até o próximo rótulo
        const partes = [];
        const max = ['descricao', 'requerente', 'assuntos', 'observacoes'].includes(r.campo) ? 12 : 1;
        let j = i + 1;
        for (; j < linhas.length && partes.length < max; j++) {
          const lj = linhas[j].trim();
          if (!lj) { if (partes.length) break; else continue; }
          if (ehRotuloLinha(lj)) break;
          partes.push(lj);
        }
        valor = partes.join(r.campo === 'descricao' ? ' ' : '\n');
        i = j - 1;
      }
      pares.push({ campo: r.campo, papel: r.papel, rotulo: limpa(m ? m[1] : l), valor: valor.trim() });
    }
    return pares;
  }

  // ------------------------------------------------------------------ padrões sem rótulo
  const RE_PROC = [
    // SEI Municípios RJ / SEI LESTE (sigla do órgão) e SEI-RJ estadual (prefixo SEI-)
    { tipo: 'SEI_MUN_RJ', re: /\b([A-Z]{2,5})\s*-\s*(\d{6})\s*\/\s*(\d{6})\s*\/\s*(\d{4})\b/g, fmt: (m) => `${m[1]}-${m[2]}/${m[3]}/${m[4]}` },
    { tipo: 'NUP', re: /\b(\d{5})\.(\d{6})\/(\d{4})-(\d{2})\b/g, fmt: (m) => m[0] },
    { tipo: 'SEI_ITABORAI', re: /\b(\d{4})\.(\d{6})\/(\d{4})-(\d{2})\b/g, fmt: (m) => m[0] },
    { tipo: 'SEI_SAO_GONCALO', re: /\b(\d{2})\.(\d{5})\/(\d{4})-(\d)\b/g, fmt: (m) => m[0] },
    { tipo: 'E_CIGA', re: /\b(\d{10})\/(\d{4}|\d{2})\b/g, fmt: (m) => m[0] },
  ];
  // contexto que NÃO é número de processo (norma, documento, CNPJ, CEP...)
  const RE_CTX_NAO_PROC = /(cnpj|cpf|cep|lei|lei complementar|decreto|portaria|resolucao|res\.|instrucao normativa|in rfb|oficio|of\.|memorando|parecer|nota tecnica|intimacao|notificacao|auto de infracao|ai|int|documento sei|sei n[oº°]?|codigo verificador|crc|noticia de fato|inquerito civil|ic|procedimento preparatorio)\s*(n[oº°.]*)?\s*[:-]?\s*$/;

  function acharProcessos(texto) {
    const achados = [];
    for (const p of RE_PROC) {
      p.re.lastIndex = 0;
      let m;
      while ((m = p.re.exec(texto))) {
        const antes = chave(texto.slice(Math.max(0, m.index - 30), m.index));
        if (RE_CTX_NAO_PROC.test(antes) && !/process[oa]\s*(sei)?\s*(n[oº°.]*)?\s*[:-]?\s*$/.test(antes)) continue;
        if (p.tipo === 'SEI_MUN_RJ' && ['CNPJ', 'CPF', 'CEP', 'INT', 'AI', 'NOT'].includes(m[1])) continue;
        if (achados.some((a) => a.inicio <= m.index && m.index < a.fim)) continue;  // já coberto por padrão mais forte
        achados.push({ tipo: p.tipo, numero: p.fmt(m), inicio: m.index, fim: m.index + m[0].length,
          rotulado: /process[oa]|protocolo|referencia|sei/.test(antes) });
      }
    }
    return achados.sort((a, b) => a.inicio - b.inicio);
  }

  function acharColabId(texto, pares) {
    const rot = pares.find((p) => p.campo === 'id_colab' && /\d{4,}/.test(p.valor))
      || pares.find((p) => p.campo === 'processo' && /^\s*#?\s*\d{4,12}\s*$/.test(p.valor));
    if (rot) return rot.valor.match(/\d{4,12}/)[0];
    const url = /https?:\/\/(?:[\w-]+\.)*colab\.re\/[^\s]*?(\d{5,12})(?:[/?#\s]|$)/i.exec(texto);
    if (url) return url[1];
    const hash = /(?:^|[\s(])#\s?(\d{5,12})\b/.exec(texto);
    if (hash) return hash[1];
    const proto = /\b(?:protocolo|solicita[cç][aã]o|ocorr[eê]ncia|demanda)\s*(?:n[ºo°.]*\s*)?[:#]?\s*(\d{5,12})\b/i.exec(texto);
    return proto ? proto[1] : '';
  }

  const RE_CNPJ = /\b([0-9A-Z]{2}\.?[0-9A-Z]{3}\.?[0-9A-Z]{3}\/?[0-9A-Z]{4}-?\d{2})\b/g;
  const RE_CPF = /\b(\d{3}\.?\d{3}\.?\d{3}-?\d{2})\b/g;
  const RE_EMAIL = /[\w.+-]+@[\w-]+(?:\.[\w-]+)+/g;
  const RE_FONE = /(?:\+?55\s?)?\(?\b\d{2}\)?\s?9?\d{4}[-\s]?\d{4}\b/g;
  const RE_CEP = /\b(\d{5})-?(\d{3})\b/;
  const LOGRA = '(?:Rua|R\\.|Avenida|Av\\.?|Travessa|Tv\\.?|Trav\\.|Estrada|Estr\\.|Alameda|Al\\.|Pra[çc]a|P[çc]a\\.|Largo|Ladeira|Rodovia|Rod\\.|Beco|Vila|Via|Caminho|Servid[ãa]o|Praia|Boulevard|Parque|Morro)';
  const RE_ENDERECO = new RegExp('\\b(' + LOGRA + '\\s+[A-ZÀ-Úa-zà-ú0-9º°ª\'".\\- ]{2,80}?,?\\s*(?:n[º°o.]*\\s*)?(?:\\d{1,5}[A-Za-z]?|s\\/?n[º°o]?)\\b'
    + '(?:\\s*[,\\-]\\s*(?:loja|lj\\.?|sala|sl\\.?|apto?\\.?|apartamento|bloco|bl\\.?|casa|fundos|box|quiosque)\\s*[\\w-]+)*'
    + '(?:[ \\t]*[-,][ \\t]*[A-ZÀ-Ú][\\wÀ-ú\']+(?:[ \\t]+(?:d[aeo]s?|[A-ZÀ-Ú][\\wÀ-ú\']+)){0,3})?)');
  const frases = (t) => t.split(/(?<=[.!?])\s+|\n/);
  const RE_LINHA_PESSOAL = /(requerente|manifestante|solicitante|denunciante|reclamante|cidad[aã][oa]?|resid[eê]|moro\b|minha casa|meu endere|publicad[oa] por|meu (?:telefone|contato|e-?mail|cpf))/i;

  // ------------------------------------------------------------------ regras de negócio (configuráveis por município)
  const RE_ORGAO = /\b(prefeitura|secretaria|subsecretaria|ouvidoria|ministerio publico|promotoria|mprj|mp-?rj|defensoria|dprj|camara municipal|tribunal|coordenac\w*|departamento|diretoria|gabinete|procuradoria|controladoria|guarda municipal|seop|smf|fipo|smu|nittrans|clin|inea|policia|delegacia|conselho tutelar|tce|orgao)\b/i;
  // PJ: palavras do negócio (sem acento, minúsculas) e sufixos SÓ em caixa alta no texto original ("me" pronome ≠ ME)
  const RE_PJ_PALAVRA = /\b(ltda|eireli|comercio|comercial|servicos|restaurante|bar|lanchonete|padaria|mercado|supermercado|mercearia|hortifruti|loja|magazine|academia|clinica|farmacia|drogaria|hotel|pousada|hostel|igreja|templo|condominio|associacao|clube|oficina|posto|distribuidora|deposito|boate|choperia|pizzaria|hamburgueria|quiosque|bistro|cafe|cafeteria|pet ?shop|barbearia|salao|estetica|imobiliaria|construtora|incorporadora|engenharia|transportes|grupo|industria|fabrica|tabacaria|adega|conveniencia|food ?truck)\b/i;
  const RE_PJ_SUFIXO = /(?:^|[\s,.(-])(LTDA|ME|EPP|EIRELI|S\/A|S\.A\.?|MEI|CIA)(?=$|[\s,.)-])/;
  const ehPJ = (nome) => RE_PJ_PALAVRA.test(semAcento(nome)) || RE_PJ_SUFIXO.test(nome);
  const RE_TIPO_NEGOCIO = /\b((?:Bar|Restaurante|Lanchonete|Padaria|Mercado|Supermercado|Mercearia|Loja|Academia|Oficina|Posto|Hotel|Pousada|Quiosque|Cl[ií]nica|Farm[aá]cia|Dep[oó]sito|Boate|Distribuidora|Pizzaria|Hamburgueria|Choperia|Barbearia|Sal[aã]o|Tabacaria|Adega|Conveni[eê]ncia|Igreja|Pet ?Shop)(?:\s+(?:do|da|de|dos|das|e|&))?(?:\s+[A-ZÀ-Ú][\wÀ-ú'&.-]*){1,5})/;

  const REGRAS_CATEGORIA = [   // ordem importa: a 1ª que casar sugere a fiscalização (só sugestão; o departamento segue o fiscal)
    { fisc: 'vigilancia_sanitaria', re: /vigilancia sanitaria|alimento (?:estragado|vencido)|produto vencido|higiene|barata|rato|intoxica/ },
    { fisc: 'obras', re: /obra (?:irregular|sem licenca|clandestina)|construcao (?:irregular|sem licenca)|reforma sem licenca|demolic|puxadinho|acrescimo irregular|embargo|tapume|andaime/ },
    { fisc: 'meio_ambiente', re: /desmatamento|corte (?:de|ilegal de) arvore|supressao de vegetacao|queimada|esgoto|despejo de oleo|poluicao (?:hidrica|do ar|atmosferica)|descarte irregular de residuo/ },
    { fisc: 'posturas', re: /mesas? e cadeiras|calcada|passeio|ambulante|camelo|comercio (?:irregular|ambulante)|ocupacao (?:irregular|de area publica|indevida)|area publica|letreiro|placa|publicidade|faixa|banner|outdoor|toldo|alvara|funcionamento|horario|empachamento|mercadorias?|quiosque|food ?truck|trailer|feira|som alto|musica alta|barulho|poluicao sonora|perturbacao do sossego|ruido/ },
  ];
  const RE_URGENTE = /risco de (?:vida|morte|desabamento|queda|incendio|choque)|desabamento|incendio|vazamento de gas|risco iminente|\burgente\b|urgencia|liminar|ordem judicial|decisao judicial|em 24 ?h|em 48 ?h|prazo de (?:24|48) ?horas/;
  const RE_ALTA = /reincid|reitera|pela (?:segunda|terceira|quarta|\d+a?) vez|varias denuncias|novamente|de novo|todas as noites|toda (?:noite|madrugada)|madrugada|idos[oa]s?|crianca|escola|hospital|acessibilidade|cadeirante/;
  const RE_MP = /ministerio publico|\bmprj\b|\bmp-?rj\b|promotoria|promotor[a]? de justica|\bgaema\b|inquerito civil|noticia de fato|procedimento preparatorio/;
  const RE_DEF = /defensoria|\bdprj\b|\bdpe-?rj\b|defensor[a]? public/;
  const RE_OUV = /ouvidoria|fala\.?br|manifestacao de ouvidoria|e-?ouv\b/;
  const RE_RETORNO = /prazo (?:vencido|expirado|esgotado)|\bretorno\b|revistoria|nova vistoria|verificar (?:o )?cumprimento|descumprimento|reincid|prazo da intimacao (?:venceu|vencido|expirou)/;

  function prazoEmDias(txtKey) {
    const m = /prazo (?:de|maximo de|improrrogavel de)?\s*(\d{1,3})\s*(?:\([^)]*\)\s*)?dias?/.exec(txtKey);
    return m ? Number(m[1]) : null;
  }

  // ------------------------------------------------------------------ bairro
  function acharBairro(cands, cfg) {
    const lista = (cfg.bairros || []).filter((b) => b !== 'Outro');
    const termos = lista.map((b) => ({ termo: chave(b), bairro: b }))
      .concat(Object.entries(cfg.aliasesBairros || {}).filter(([, v]) => lista.includes(v)).map(([k, v]) => ({ termo: chave(k), bairro: v })))
      .filter((t) => t.termo.length >= 3)
      .sort((a, b) => b.termo.length - a.termo.length);
    let melhor = null;
    for (const c of cands) {               // c = {texto, peso}
      const k = chave(c.texto);
      for (const t of termos) {
        const re = new RegExp('(^|[^a-z0-9])' + escRe(t.termo) + '(?=$|[^a-z0-9])', 'g');
        let m;
        while ((m = re.exec(k))) {
          const antes = k.slice(Math.max(0, m.index - 14), m.index + m[1].length);
          let score = c.peso + t.termo.length / 100;
          if (/(rua|r\.|avenida|av\.?|travessa|praca|estrada|alameda|largo|ladeira|dr\.?|doutor|professor|prof\.?)\s*$/.test(antes)) score -= 5; // nome de rua
          if (/(no|na|do|da)\s*$/.test(antes) && t.termo === 'centro') score -= 2;   // "no centro da quadra"
          if (/(-|,)\s*$/.test(antes)) score += 1;                                     // "..., 45 - Ingá"
          if (!melhor || score > melhor.score) melhor = { bairro: t.bairro, score };
        }
      }
    }
    return melhor && melhor.score > 0 ? melhor : null;
  }

  // ------------------------------------------------------------------ contexto do município
  function contextoPadrao(ctx) {
    const c = Object.assign({ bairros: [], aliasesBairros: {}, canais: ['Processo', 'Ouvidoria', 'Fisc. de Ofício', 'Outros'], siglasSei: [],
      numeracao: null, cidade: '', bbox: null, cepFaixas: [], referenciasExistentes: [], canalColab: 'Colab', formatoColab: 'Colab #{id}' }, ctx || {});
    if (c.numeracao && c.numeracao.orgao_sigla && !c.siglasSei.length) c.siglasSei = [String(c.numeracao.orgao_sigla).toUpperCase()];
    return c;
  }
  function canalDe(cfg, preferido, alternativos) {
    const lista = cfg.canais || [];
    if (lista.includes(preferido)) return preferido;
    return (alternativos || []).find((x) => lista.includes(x)) || '';
  }

  // ------------------------------------------------------------------ principal
  function extrair(raw, contexto) {
    const cfg = contextoPadrao(contexto);
    const texto = normalizar(raw);
    const K = chave(texto);
    const out = { origem: 'DESCONHECIDA', campos: {}, confianca: {}, extras: {}, descartados: [], avisos: [], revisar: [], versao: VERSAO };
    if (!texto.trim()) { out.avisos.push('Nada para importar: o texto está vazio.'); return out; }
    const pares = paresRotulados(texto);
    const val = (campo) => (pares.find((p) => p.campo === campo && p.valor) || {}).valor || '';
    const set = (c, v, conf) => { if (v !== undefined && v !== null && v !== '') { out.campos[c] = v; out.confianca[c] = conf; } };

    // 1) origem
    let sSei = 0, sColab = 0;
    if (/\b[A-Z]{2,5}-\d{6}\/\d{6}\/\d{4}\b/.test(texto)) sSei += 3;
    if (/\bsei\b/.test(K)) sSei += 1;
    for (const r of [/tipo do processo/, /especificacao/, /interessados/, /classificacao por assuntos/, /nivel de acesso/, /andamentos/, /data de (?:geracao|registro|autuacao)/, /unidade geradora/, /codigo verificador/, /pesquisa publica/, /\d{5}\.\d{6}\/\d{4}-\d{2}/])
      if (r.test(K)) sSei += 1;
    if (/colab/.test(K)) sColab += 3;
    for (const r of [/\bapoio|apoiaram|apoiadores/, /publicad[oa] por/, /\bcategoria\b/, /subcategoria/, /(^|\s)#\d{5,}/, /fiscalize/, /\bcomentarios?\b/])
      if (r.test(K)) sColab += 1;
    out.origem = sSei >= 2 && sSei >= sColab ? 'SEI' : sColab >= 2 ? 'COLAB' : (sSei >= 1 ? 'SEI' : 'DESCONHECIDA');

    // 2) referência (número SEI pelo preset do município; Colab "Colab #id")
    const procs = acharProcessos(texto);
    const procRot = val('processo');
    const procDoRotulo = procRot ? acharProcessos(procRot)[0] : null;
    const principal = procDoRotulo || procs.find((p) => p.rotulado) || procs[0];
    if (out.origem === 'COLAB' || (!principal && /colab/.test(K))) {
      const id = acharColabId(texto, pares);
      if (id) { set('referencia', String(cfg.formatoColab || 'Colab #{id}').replace('{id}', id), 'alta'); out.extras.idExterno = id; }
      if (principal) out.extras.processoRelacionado = principal.numero;
      if (out.origem !== 'COLAB' && id) out.origem = 'COLAB';
    } else if (principal) {
      set('referencia', principal.numero, procDoRotulo || principal.rotulado ? 'alta' : 'media');
      out.extras.sistemaReferencia = principal.tipo;
      if (principal.tipo === 'E_CIGA') out.avisos.push('Número no formato do e-CIGA (sistema antigo): confira se já existe processo no SEI.');
      if (principal.tipo === 'SEI_MUN_RJ') {
        const sigla = principal.numero.slice(0, principal.numero.indexOf('-'));
        if (cfg.siglasSei.length && !cfg.siglasSei.includes(sigla)) out.avisos.push(`Processo de outra instância/órgão (${sigla}): confira se é deste município.`);
        if (out.origem === 'DESCONHECIDA') out.origem = 'SEI';
      } else if (principal.tipo !== 'E_CIGA' && out.origem === 'DESCONHECIDA') out.origem = 'SEI';
      if (cfg.numeracao && cfg.numeracao.regex) {
        try { if (!new RegExp(cfg.numeracao.regex).test(principal.numero) && principal.tipo !== 'E_CIGA' && !(cfg.siglasSei.length && principal.tipo === 'SEI_MUN_RJ')) out.avisos.push(`O número não segue o formato do SEI do município${cfg.numeracao.exemplo ? ` (ex.: ${cfg.numeracao.exemplo})` : ''}: confira.`); } catch (e) { /* regex do município inválida: ignora */ }
      }
      const outros = procs.filter((p) => p.numero !== principal.numero).map((p) => p.numero);
      if (outros.length) out.extras.outrosNumeros = [...new Set(outros)];
    }

    // 3) canal
    const temNumero = !!out.campos.referencia;
    const canalFonte = out.origem === 'COLAB' ? canalDe(cfg, cfg.canalColab || 'Colab', ['Ouvidoria', 'Outros'])
      : (out.origem === 'SEI' || (temNumero && out.extras.sistemaReferencia)) ? canalDe(cfg, 'Processo', []) : '';
    if (canalFonte) set('canal', canalFonte, 'alta');

    // 4) LGPD: tudo que é do cidadão fica de fora (e é listado)
    const nomesPessoais = [];   // nomes de pessoa física vistos no texto: saem também do resumo (Orientação)
    for (const p of pares.filter((x) => x.papel === 'pessoa' && x.valor)) {
      out.descartados.push({ rotulo: p.rotulo, motivo: 'dado pessoal do cidadão/denunciante (LGPD)' });
      if (p.campo === 'pessoa') p.valor.split(/\n|;/).map(limpa).filter((n) => n.length >= 4 && !/\d/.test(n)).forEach((n) => nomesPessoais.push(n));
    }

    // 5) estabelecimento (nunca nome de pessoa física)
    const candidatos = [];
    const est = val('estabelecimento');
    if (est) candidatos.push({ nome: est, conf: 'alta' });
    for (const p of pares.filter((x) => x.campo === 'requerente' && x.valor)) {
      for (const nome of p.valor.split(/\n|;|<br\s*\/?>/).map(limpa).filter(Boolean)) {
        if (RE_ORGAO.test(semAcento(nome))) { out.extras.orgaosInteressados = (out.extras.orgaosInteressados || []).concat(nome); continue; }
        RE_CNPJ.lastIndex = 0;
        if (ehPJ(nome) || RE_CNPJ.test(nome.toUpperCase())) { RE_CNPJ.lastIndex = 0; candidatos.push({ nome, conf: 'media' }); continue; }
        RE_CNPJ.lastIndex = 0;
        out.descartados.push({ rotulo: p.rotulo, motivo: 'interessado/requerente pessoa física: não vira Razão Social (LGPD)' });
        if (nome.length >= 4) nomesPessoais.push(nome.replace(/\s*[-–(].*$/, '').trim());
      }
    }
    // CNPJ válido no texto (com o nome antes, na mesma linha)
    let cnpjAchado = '';
    const cnpjRot = val('cnpj');
    if (cnpjRot && validarCNPJ(cnpjRot)) cnpjAchado = cnpjRot;
    for (const linha of texto.split('\n')) {
      const mp = RE_PAR.exec(linha.trim()); const rp = mp ? qualRotulo(mp[1]) : null;
      if (rp && rp.papel === 'pessoa') continue;                 // "CPF/Telefone/Denunciante: …" nunca é o estabelecimento
      RE_CNPJ.lastIndex = 0; let m;
      const L = linha.toUpperCase();
      while ((m = RE_CNPJ.exec(L))) {
        if (!/[/.-]/.test(m[1]) && !/^\d+$/.test(m[1])) continue;
        if (!validarCNPJ(m[1])) continue;
        cnpjAchado = cnpjAchado || m[1];
        const antes = linha.slice(0, m.index).replace(/\b(cnpj|cnpj\/cpf|inscrit[oa] no|sob o|n[ºo°.]*)\b/gi, ' ').replace(/[(:,-]+\s*$/, '').trim();
        const nomeAntes = antes.split(/[:;|,]/).pop().replace(/^.*\b(?:estabelecimento|empresa|denominad[ao]|raz[aã]o social|firma|contribuinte)\s+/i, '').replace(/^(?:a|o)\s+/i, '').trim();
        if (nomeAntes && nomeAntes.length >= 3 && !RE_ORGAO.test(semAcento(nomeAntes)) && !qualRotulo(nomeAntes)) candidatos.push({ nome: nomeAntes, conf: 'media' });
      }
    }
    if (!candidatos.length) {
      const t = RE_TIPO_NEGOCIO.exec(frases(texto).filter((l) => !RE_LINHA_PESSOAL.test(l)).join('\n'));
      if (t) candidatos.push({ nome: limpa(t[1]).replace(/[.,;]+$/, ''), conf: 'baixa' });
    }
    if (candidatos.length) {
      const rs = limpa(candidatos[0].nome).replace(/\s*[-,(]?\s*\b(?:CNPJ|CPF|C\.N\.P\.J\.)\b.*$/i, '').replace(/[,;.]+$/, '').slice(0, 120);
      if (rs.length >= 3 && !RE_EMAIL.test(rs)) set('razaoSocial', rs, candidatos[0].conf);
      RE_EMAIL.lastIndex = 0;
    }
    if (cnpjAchado) set('cnpj', formatarCNPJ(cnpjAchado), cnpjRot ? 'alta' : 'media');
    RE_CPF.lastIndex = 0;
    if ([...texto.matchAll(RE_CPF)].some((m) => validarCPF(m[1])) && !out.descartados.some((d) => /cpf/i.test(d.rotulo))) out.descartados.push({ rotulo: 'CPF', motivo: 'CPF no texto: não importado (LGPD)' });

    // 6) endereço / CEP / coordenadas / bairro
    let end = val('endereco');
    let endConf = 'alta';
    if (end && /^https?:\/\//i.test(end.trim())) end = '';        // "Local: <link do mapa>" não é endereço
    if (!end) {
      const linhasOk = frases(texto).filter((l) => !RE_LINHA_PESSOAL.test(l));
      const m = RE_ENDERECO.exec(linhasOk.join('\n'));
      if (m) { end = m[1]; endConf = 'media'; }
    }
    if (end) {
      end = end.replace(/https?:\/\/\S+/g, '').replace(/\s*(?:CEP:?\s*)?\d{5}-?\d{3}.*$/i, '');
      if (cfg.cidade) end = end.replace(new RegExp('[,-]\\s*' + String(cfg.cidade).replace(/[^A-Za-z]/g, '.') + '.*$', 'i'), '');
      end = end.replace(/[,;\s-]+$/, '').trim();
      if (end.length >= 4) set('endereco', end.slice(0, 200), endConf);
    }
    const cepTxt = val('cep') || ((/cep\s*:?\s*(\d{5}-?\d{3})/i.exec(texto) || [])[1]) || ((/\b(\d{5}-\d{3})\b/.exec(val('endereco')) || [])[1]) || '';
    if (cepTxt && RE_CEP.test(cepTxt)) {
      const c = cepTxt.replace(/\D/g, '');
      out.extras.cep = c.slice(0, 5) + '-' + c.slice(5);
      if (cfg.cepFaixas.length && !cfg.cepFaixas.some(([a, b]) => +c >= a && +c <= b)) out.avisos.push(`CEP ${out.extras.cep} fora da faixa do município.`);
    }
    const lat = val('latitude'), lng = val('longitude');
    let coord = lat && lng ? [lat, lng] : null;
    if (!coord) {
      const m = /(-\d{1,2}[.,]\d{3,})\s*[,;/ ]\s*(-\d{1,3}[.,]\d{3,})/.exec(val('coordenadas') || texto) || /[@=](-\d{1,2}\.\d{3,}),(-\d{1,3}\.\d{3,})/.exec(texto);
      if (m) coord = [m[1], m[2]];
    }
    if (coord) {
      const [la, ln] = coord.map((x) => Number(String(x).replace(',', '.')));
      const b = cfg.bbox;
      if (Number.isFinite(la) && Number.isFinite(ln) && Math.abs(la) <= 90 && Math.abs(ln) <= 180
          && (!b || (la >= b.latMin && la <= b.latMax && ln >= b.lngMin && ln <= b.lngMax))) { set('lat', la, 'alta'); set('lng', ln, 'alta'); }
      else out.avisos.push('Coordenadas fora do município: ignoradas.');
    }
    const bRot = val('bairro');
    const candB = [];
    if (bRot) candB.push({ texto: bRot, peso: 10 });
    if (end) candB.push({ texto: (val('endereco') || end), peso: 6 });
    candB.push({ texto: frases(texto).filter((l) => !RE_LINHA_PESSOAL.test(l)).join('\n'), peso: 1 });
    const b = acharBairro(candB, cfg);
    if (b) set('bairro', b.bairro, b.score >= 9 ? 'alta' : b.score >= 5 ? 'media' : 'baixa');
    else if (bRot && (cfg.bairros || []).includes('Outro')) { set('bairro', 'Outro', 'media'); out.avisos.push(`Bairro "${limpa(bRot).slice(0, 40)}" fora da lista do município: marcado como Outro.`); }

    // 7) classificação: origem crítica, prioridade, tipo de ação (departamento: só sugestão)
    let categoria = [val('categoria'), val('subcategoria')].filter(Boolean).join(' / ');
    if (!categoria && out.origem === 'COLAB') {
      const id = (out.campos.referencia || '').replace(/\D/g, '');
      const aposId = id && new RegExp(id + '\\s*-\\s*([^\\n]{4,80})').exec(texto);
      const l1 = texto.split('\n').map((l) => l.trim()).find((l) => l && !/colab|https?:|#\d|\d{3,}|[!?,:]/i.test(l) && l.length <= 60
        && !qualRotulo(l) && !/^(ola|oi|bom dia|boa tarde|boa noite|prezad)/.test(chave(l)));
      categoria = aposId ? aposId[1].trim() : (l1 ? l1.replace(/\s*-\s*$/, '') : '');
    }
    const tipoProc = val('tipo_processo');
    const espec = /nova solicita|notifica|\bcolab\b/i.test(val('especificacao')) && out.origem === 'COLAB' ? '' : val('especificacao');
    const desc = val('descricao');
    const baseClass = chave([categoria, tipoProc, espec, desc, val('assuntos'), K].join(' '));
    const regra = REGRAS_CATEGORIA.find((r) => r.re.test(chave([categoria, tipoProc, espec, val('assuntos')].join(' '))))
      || REGRAS_CATEGORIA.find((r) => r.re.test(baseClass));
    if (regra) out.extras.fiscalizacaoSugerida = regra.fisc;
    let origem = '';
    if (RE_MP.test(K)) origem = 'MP'; else if (RE_DEF.test(K)) origem = 'Defensoria'; else if (RE_OUV.test(K)) origem = 'Ouvidoria';
    if (origem) set('origemCritica', origem, 'media');
    const dias = prazoEmDias(K);
    const temConteudo = Object.keys(out.campos).some((k) => !['canal'].includes(k));
    if (temConteudo) {
      let prio = 'Normal';
      if (RE_URGENTE.test(K) || (dias !== null && dias <= 5)) prio = 'Urgente';
      else if (RE_ALTA.test(K) || origem === 'MP' || origem === 'Defensoria' || (dias !== null && dias <= 15)) prio = 'Alta';
      set('prioridade', prio, prio === 'Normal' ? 'baixa' : 'media');
    }
    if (dias !== null) out.extras.prazoDias = dias;
    const ref = out.campos.referencia;
    const jaExiste = ref && (cfg.referenciasExistentes || []).some((r) => chave(r) === chave(ref) || docNorm(r) === docNorm(ref));
    if (temConteudo) set('tipoAcao', jaExiste || RE_RETORNO.test(K) ? 'Retorno' : '1ª Diligência', jaExiste ? 'alta' : 'baixa');
    if (jaExiste) out.avisos.push(`Já existe ficha com a referência ${ref}: confira se é um retorno.`);

    // 8) orientação da coordenação (resumo sem dados pessoais). Especificação e Relato são TEXTO LIVRE escrito pelo cidadão ou
    //    copiado da denúncia: saem sem nome, endereço residencial, apto, CPF, e-mail e telefone de quem denunciou e o campo vem
    //    para REVISÃO (o app traz desmarcado, com aviso) — LGPD art. 6º, III; Lei 13.460/2017 art. 10, §7º
    const ctxPes = { nomes: nomesPessoais, endereco: out.campos.endereco || '', razao: out.campos.razaoSocial || '' };
    const espL = espec ? limparPessoal(espec, ctxPes) : { texto: '', removeu: false };
    const descL = desc ? limparPessoal(desc, ctxPes) : { texto: '', removeu: false };
    const catL = categoria ? limparPessoal(categoria, ctxPes) : { texto: '', removeu: false };
    const resumo = [tipoProc && `Tipo: ${tipoProc}`, catL.texto && `Categoria: ${catL.texto}`, espL.texto && `Especificação: ${espL.texto}`,
      descL.texto && `Relato: ${descL.texto.length > 220 ? descL.texto.slice(0, 220) + '…' : descL.texto}`, val('prazo') && `Prazo na origem: ${val('prazo')}`]
      .filter(Boolean).join(' | ');
    const resumoLimpo = mascarar(resumo);
    if (resumoLimpo) set('obsCoord', resumoLimpo.slice(0, 400), 'media');
    if (out.campos.obsCoord && (espL.texto || descL.texto)) out.revisar = (out.revisar || []).concat('obsCoord');
    if (espL.removeu || descL.removeu || catL.removeu) {
      out.descartados.push({ rotulo: 'Orientação da coordenação', motivo: 'nome/endereço de quem denunciou retirados do resumo (LGPD)' });
    }
    for (const k of ['status', 'data', 'prazo', 'orgao_resp', 'categoria']) if (val(k)) out.extras[k] = mascarar(val(k)).slice(0, 120);
    if (out.extras.status && /resolvid|concluid|finalizad|encerrad|atendid/.test(chave(out.extras.status))) out.avisos.push(`A ocorrência consta como "${out.extras.status}" na origem: confira se ainda é preciso fiscalizar.`);
    if (/sigilos|restrit/.test(chave(val('nivel_acesso')))) out.avisos.push('Processo com acesso restrito/sigiloso no SEI: cuidado com os dados copiados.');

    if (!Object.keys(out.campos).length) {
      out.origem = 'DESCONHECIDA';
      out.avisos.push('Não reconheci dados de demanda neste texto. Copie a tela do processo no SEI (ou o card do Colab) e cole de novo, ou preencha à mão.');
    }
    return out;
  }

  function mascarar(t) {
    RE_EMAIL.lastIndex = 0; RE_CPF.lastIndex = 0; RE_FONE.lastIndex = 0;
    return String(t || '').replace(RE_EMAIL, '[e-mail]').replace(RE_CPF, (m) => (validarCPF(m) ? '[CPF]' : m))
      .replace(/\bCPF\s*(?:n[º°o.]*)?\s*:?\s*[\d*][\d*.\-/ ]{5,}[\d*]/gi, '[CPF]')
      .replace(RE_FONE, (m, ...a) => {   // "0001234567/2024" (processo do e-CIGA) e "NIT-050133/000921/2026" não são telefone
        const txt = a[a.length - 1]; const i = a[a.length - 2]; const depois = txt.slice(i + m.length, i + m.length + 2); const antes = txt.slice(Math.max(0, i - 1), i);
        return /^\/\d/.test(depois) || /[\/\d-]$/.test(antes) ? m : '[telefone]';
      });
  }

  // ------------------------------------------------------------------ LGPD: o que é de quem denunciou sai do TEXTO LIVRE
  // (Especificação / Relato / Descrição). Heurísticas conservadoras: na dúvida, tira. O campo ainda vem para revisão no app.
  const VAR = { a: 'aáàâãä', e: 'eéèêë', i: 'iíìîï', o: 'oóòôõö', u: 'uúùûü', c: 'cç' };
  const flex = (frase) => Array.from(semAcento(frase)).map((ch) => {     // casa sem ligar para acento nem caixa
    const l = ch.toLowerCase();
    if (/\s/.test(ch)) return '\\s+';
    if (!/[a-z]/.test(l)) return escRe(ch);
    const v = VAR[l] || l; return '[' + v + v.toUpperCase() + ']';
  }).join('');
  const PAL_NOME = "[A-ZÀ-ÖØ-Þ][a-zà-öø-ÿ'’]+";
  const NOME = `${PAL_NOME}(?:\\s+(?:(?:d[aeo]s?|e)\\s+)?${PAL_NOME}){0,5}`;
  const NAO_NOME = new Set(('rua avenida av travessa estrada praca largo ladeira rodovia alameda beco vila via praia morro parque bar restaurante lanchonete '
    + 'padaria mercado loja quiosque perturbacao sossego poluicao sonora som musica barulho ruido obra obras construcao ocupacao comercio ambulante mesas '
    + 'cadeiras calcada passeio posturas fiscalizacao vigilancia sanitaria ordem publica publico lixo entulho meio ambiente licenca alvara prefeitura secretaria '
    + 'denuncia reclamacao ouvidoria sei colab processo centro municipio cidade estado brasil rio janeiro niteroi sao goncalo norte sul leste oeste segunda terca '
    + 'quarta quinta sexta sabado domingo janeiro fevereiro marco abril maio junho julho agosto setembro outubro novembro dezembro deus nossa senhora').split(' '));
  function pareceNome(n, minPalavras) {
    const pal = n.split(/\s+/).filter((w) => !/^(d[aeo]s?|e)$/i.test(w));
    if (pal.length < minPalavras) return false;
    if (ehPJ(n) || RE_ORGAO.test(semAcento(n))) return false;
    return !pal.some((w) => NAO_NOME.has(chave(w)));
  }
  const RE_MARCA_NOME_2 = new RegExp('(\\b(?:' + ['denuncia', 'reclamacao', 'queixa', 'manifestacao', 'solicitacao', 'pedido', 'requerimento', 'relato', 'oficio',
    'e-mail', 'mensagem', 'ligacao'].map(flex).join('|') + ')(?:\\s+(?:' + ['feita', 'feito', 'apresentada', 'enviada', 'formulada', 'registrada', 'anonima'].map(flex).join('|')
    + '))?\\s+(?:de|do|da|por|pelo|pela|d[ao]\\s+(?:sr\\.?|sra\\.?|senhora?|dona|seu))\\s+)(' + NOME + ')', 'g');
  const RE_MARCA_NOME_1 = new RegExp('((?:\\b(?:' + ['meu nome e', 'me chamo', 'eu sou o', 'eu sou a', 'sou o', 'sou a', 'denunciante', 'requerente', 'reclamante',
    'manifestante', 'solicitante', 'cidadao', 'cidada', 'morador', 'moradora', 'vizinho', 'vizinha', 'senhor', 'senhora', 'sr.', 'sra.', 'dona', 'seu', 'assinado',
    'atenciosamente', 'att', 'nome'].map(flex).join('|') + ')|\\b[Ee]u),?\\s*:?\\s+)(' + NOME + ')', 'g');
  const RE_RESID = new RegExp('\\b(?:' + ['moro', 'resido', 'residente', 'residencia', 'morador', 'moradora', 'moradores', 'minha casa', 'meu endereco',
    'minha residencia', 'meu predio', 'meu apartamento', 'vizinho', 'vizinha', 'domiciliado', 'domiciliada'].map(flex).join('|')
    + ')(?:\\s+(?:e|é|fica))?(?:\\s+(?:n[ao]s?|em|à|a|d[aeo]s?|ao))?\\s+', 'g');
  const RE_END_INICIO = new RegExp('^' + RE_ENDERECO.source);
  const RE_END_G = new RegExp(RE_ENDERECO.source, 'g');
  const RE_COMPL = /\b(?:apto?\.?|apartamento|ap\.)\s*(?:n[º°o.]*\s*)?\d{1,5}[A-Za-z]?\b/gi;
  const rua = (e) => chave(e).replace(/[,\d].*$/, '').replace(/\s+(?:n|no|nº)$/, '').trim();
  function limparPessoal(t, ctx) {
    const c = ctx || {};
    let s = String(t || ''); const antes = s;
    s = s.replace(RE_MARCA_NOME_2, (m, pre, nome) => (pareceNome(nome, 2) ? pre + '[nome]' : m));
    s = s.replace(RE_MARCA_NOME_1, (m, pre, nome) => (pareceNome(nome, 1) ? pre + '[nome]' : m));
    for (const n of (c.nomes || [])) {   // nomes de pessoa física que o próprio texto identificou (interessado, denunciante…),
      const nome = limpa(n); if (nome.length < 4 || !/[A-Za-zÀ-ÿ]{3}/.test(nome)) continue;   // com os sobrenomes que vierem depois
      s = s.replace(new RegExp(flex(nome) + `(?:\\s+(?:(?:d[aeo]s?|e)\\s+)?${PAL_NOME})*`, 'g'), '[nome]');
    }
    // endereço residencial depois de "moro/morador/residente…" e qualquer endereço que não é o do estabelecimento
    let saida = ''; let i = 0; RE_RESID.lastIndex = 0; let m;
    while ((m = RE_RESID.exec(s))) {
      const fim = m.index + m[0].length; const e = RE_END_INICIO.exec(s.slice(fim));
      if (e) { saida += s.slice(i, fim) + '[endereço]'; i = fim + e[0].length; RE_RESID.lastIndex = i; }
    }
    s = saida + s.slice(i);
    const ruaAlvo = rua(c.endereco || '');
    s = s.replace(RE_END_G, (e0) => (ruaAlvo && rua(e0) === ruaAlvo ? e0 : '[endereço]'));
    s = s.replace(RE_COMPL, '[complemento]');
    s = mascarar(s);
    return { texto: s, removeu: s !== mascarar(antes) };
  }

  // Payload estruturado do favorito v2 (bookmarklet) ou do "Compartilhar" do celular: campos lidos por ID valem mais que o texto.
  function extrairPayload(p, contexto) {
    const cfg = contextoPadrao(contexto);
    const c = (p && typeof p === 'object' && p.campos && typeof p.campos === 'object') ? p.campos : {};
    const s = (v, n) => String(v == null ? '' : v).slice(0, n || 400);
    const lista = (v) => (Array.isArray(v) ? v.slice(0, 30).map((x) => s(x, 200)).filter(Boolean) : []);
    const linhas = [];
    const proto = s(c.protocolo || c.protocoloArvore, 80).trim();
    if (proto) linhas.push('Processo: ' + proto);
    if (c.tipoProcesso || c.tipoArvore) linhas.push('Tipo do Processo: ' + s(c.tipoProcesso || c.tipoArvore, 200));
    if (c.especificacao) linhas.push('Especificação: ' + s(c.especificacao, 250));
    if (lista(c.assuntos).length) linhas.push('Classificação por Assuntos: ' + lista(c.assuntos).join('; '));
    if (lista(c.interessados).length) linhas.push('Interessados:\n' + lista(c.interessados).join('\n'));
    if (c.observacoes) linhas.push('Observações desta unidade: ' + s(c.observacoes, 500));
    const titulo = s(p && (p.titulo || p.title), 300);
    const corpo = s(p && (p.texto || p.text), MAX_TEXTO);
    const url = s(p && p.url, 1000).replace(/([?&])(infra_hash|infra_sistema|infra_unidade_atual|token|access_token|sessao|session)=[^&#]*/gi, '$1');
    const r = extrair([linhas.join('\n'), titulo && !corpo.includes(titulo) ? titulo : '', corpo, url].filter(Boolean).join('\n'), cfg);
    if (proto && !r.campos.referencia) {          // formato fora dos padrões conhecidos: aceita o do campo, com aviso
      r.campos.referencia = proto; r.confianca.referencia = 'media';
      r.avisos = r.avisos.filter((a) => !/^Não reconheci/.test(a));
      r.avisos.push(`Número "${proto}" em formato não reconhecido para este município: confira.`);
      if (!r.campos.canal && cfg.canais.includes('Processo')) { r.campos.canal = 'Processo'; r.confianca.canal = 'media'; }
      if (r.origem === 'DESCONHECIDA') r.origem = 'SEI';
    }
    if (/(^|\.)colab\.re$/i.test(String((p && p.host) || '')) && r.origem === 'DESCONHECIDA') r.origem = 'COLAB';
    if (r.origem === 'COLAB' && !r.campos.canal) { const cn = canalDe(cfg, cfg.canalColab || 'Colab', ['Ouvidoria', 'Outros']); if (cn) { r.campos.canal = cn; r.confianca.canal = 'alta'; } }
    return r;
  }

  // Resultado minimizado do "Buscar no SEI" (dfp_sei_consulta_resultado → sei.processo_consultado): interessados PF já vêm
  // omitidos pelo servidor; o CNPJ do interessado PJ é a melhor pista da Razão Social (confiança alta).
  function extrairConsultaSei(res, contexto) {
    const cfg = contextoPadrao(contexto);
    const r0 = res && typeof res === 'object' ? res : {};
    const nomeTipo = r0.tipo_procedimento && typeof r0.tipo_procedimento === 'object' ? r0.tipo_procedimento.nome : r0.tipo_procedimento;
    const linhas = [];
    if (r0.protocolo) linhas.push('Processo: ' + String(r0.protocolo).slice(0, 80));
    if (nomeTipo) linhas.push('Tipo do Processo: ' + String(nomeTipo).slice(0, 200));
    if (r0.especificacao) linhas.push('Especificação: ' + String(r0.especificacao).slice(0, 250));
    const ass = (Array.isArray(r0.assuntos) ? r0.assuntos : []).map((a) => [a && a.codigo, a && a.descricao].filter(Boolean).join(' - ')).filter(Boolean);
    if (ass.length) linhas.push('Classificação por Assuntos: ' + ass.join('; '));
    const obs = (Array.isArray(r0.observacoes) ? r0.observacoes : []).map((o) => o && o.descricao).filter(Boolean);
    if (obs.length) linhas.push('Observações desta unidade: ' + obs.join(' / ').slice(0, 500));
    const unid = r0.andamento_geracao && r0.andamento_geracao.unidade;
    if (unid) linhas.push('Unidade Geradora: ' + String(unid).slice(0, 60));
    const r = extrair(linhas.join('\n'), cfg);
    r.origem = 'SEI';
    if (r0.protocolo) { r.campos.referencia = String(r0.protocolo); r.confianca.referencia = 'alta'; }
    const pj = (Array.isArray(r0.interessados) ? r0.interessados : []).find((i) => i && i.cnpj && validarCNPJ(i.cnpj));
    if (pj) {
      r.campos.razaoSocial = limpa(pj.nome).slice(0, 120); r.confianca.razaoSocial = 'alta';
      r.campos.cnpj = formatarCNPJ(pj.cnpj); r.confianca.cnpj = 'alta';
    }
    if (Number(r0.interessados_omitidos) > 0) r.descartados.push({ rotulo: 'Interessados', motivo: `${Number(r0.interessados_omitidos)} interessado(s) pessoa física: não importado(s) (LGPD)` });
    if (cfg.canais.includes('Processo')) { r.campos.canal = 'Processo'; r.confianca.canal = 'alta'; }
    if (!r.campos.prioridade) { r.campos.prioridade = 'Normal'; r.confianca.prioridade = 'baixa'; }
    if (!r.campos.tipoAcao) { r.campos.tipoAcao = '1ª Diligência'; r.confianca.tipoAcao = 'baixa'; }
    r.avisos = r.avisos.filter((a) => !/^Não reconheci/.test(a));
    if (Array.isArray(r0.unidades_abertas) && r0.unidades_abertas.length) r.extras.unidadesAbertas = r0.unidades_abertas.map((u) => u && u.sigla).filter(Boolean).slice(0, 10);
    if (r0.link_acesso) r.extras.linkSei = String(r0.link_acesso).slice(0, 1000);
    return r;
  }

  // Colagem "de importação" (multilinha, longa, número de processo, Colab ou link) × colagem comum num campo
  function pareceImportavel(txt) {
    const t = String(txt || '').trim();
    if (!t) return false;
    if (/\n/.test(t) || t.length > 80) return true;
    return /\b[A-Z]{2,5}\s*-\s*\d{6}\s*\/\s*\d{6}\s*\/\s*\d{4}\b/.test(t) || /colab/i.test(t) || /^#\s?\d{5,12}$/.test(t)
      || /^https?:\/\//i.test(t) || /\b\d{5}\.\d{6}\/\d{4}-\d{2}\b/.test(t) || /\b\d{10}\/(\d{4}|\d{2})\b/.test(t);
  }

  // Favorito (bookmarklet) v2 "Enviar ao DFP": lê a tela do SEI (iframes da mesma origem, campos por ID, nó da árvore) ou a
  // página do Colab; envia a SELEÇÃO quando houver; abre o DFP com os dados no #fragmento (não vai ao servidor; o app apaga).
  // Não faz nenhuma requisição ao SEI. __APP__ = endereço do app.
  const FONTE_FAVORITO = "(function(){var MAX=12000,docs=[];(function w(d,n){if(!d||n>4)return;docs.push(d);var fs=d.querySelectorAll('iframe,frame');for(var i=0;i<fs.length;i++){try{w(fs[i].contentDocument,n+1)}catch(e){}}})(document,0);"
    + "function el(id){for(var i=0;i<docs.length;i++){var e=docs[i].getElementById(id);if(e)return e}return null}"
    + "function val(id){var e=el(id);return e?String(e.value||'').trim():''}"
    + "function sel(id){var e=el(id);return e&&e.selectedIndex>=0&&e.options[e.selectedIndex].value!=='null'?e.options[e.selectedIndex].text.trim():''}"
    + "function todos(id){var e=el(id);return e?Array.prototype.map.call(e.options,function(o){return o.text.trim()}).filter(Boolean):[]}"
    + "var c={protocolo:val('txtProtocoloExibir')||val('hdnProtocoloFormatado'),tipoProcesso:sel('selTipoProcedimento'),especificacao:val('txtDescricao'),assuntos:todos('selAssuntos'),interessados:todos('selInteressadosProcedimento'),observacoes:val('txaObservacoes')};"
    + "for(var i=0;i<docs.length&&!c.protocoloArvore;i++){var h=docs[i].documentElement?docs[i].documentElement.innerHTML:'';var m=/Nos\\[0\\]\\s*=\\s*new infraArvoreNo\\(\"PROCESSO\",\"\\d+\",[^,]*,\"[^\"]*\",\"[^\"]*\",\"([^\"]+)\",\"([^\"]*)\"/.exec(h);if(m){c.protocoloArvore=m[1];c.tipoArvore=m[2]}}"
    + "var t='';for(i=0;i<docs.length&&!t;i++){try{t=String(docs[i].getSelection()||'').trim()}catch(e){}}var de=t?'selecao':'pagina';"
    + "if(!t){t=docs.map(function(d){if(!d.body)return'';var s=d.body.innerText||'';Array.prototype.forEach.call(d.querySelectorAll('select'),function(x){var o=(x.innerText||'').trim();if(o.length>40)s=s.split(o).join('')});return s}).join('\\n')}"
    + "var u=location.href.split('#')[0].replace(/([?&])(infra_hash|infra_sistema|infra_unidade_atual)=[^&]*/g,'$1').replace(/[?&]+$/,'');"
    + "var p={v:2,origem:'favorito',host:location.hostname,url:u,titulo:document.title,texto_de:de,campos:c,texto:t.replace(/[ \\t]+\\n/g,'\\n').replace(/\\n{3,}/g,'\\n\\n').slice(0,MAX)};"
    + "window.open('__APP__#importar='+encodeURIComponent(JSON.stringify(p)),'_blank')})();";
  function favorito(urlApp) {
    const base = String(urlApp || '').split('#')[0];
    return 'javascript:' + encodeURIComponent(FONTE_FAVORITO.replace('__APP__', base.replace(/'/g, '%27')));
  }

  // Lê o fragmento "#importar=<json>" (favorito v2) ou o antigo "#nova-sei=<json>" (2.13). Limita o tamanho; nunca lança.
  function lerFragmento(hash) {
    const h = String(hash || '');
    let bruto = '';
    if (h.startsWith('#importar=')) bruto = h.slice(10);
    else if (h.startsWith('#nova-sei=')) bruto = h.slice(10);
    else return null;
    if (bruto.length > 120000) return { erro: 'dados grandes demais' };
    try {
      const p = JSON.parse(decodeURIComponent(bruto));
      if (!p || typeof p !== 'object') return { erro: 'formato inválido' };
      if (h.startsWith('#nova-sei=')) {   // 2.13: {referencia, razaoSocial, endereco, obsCoord} → texto rotulado
        return { v: 1, origem: 'favorito-antigo', texto: [p.referencia && 'Processo: ' + p.referencia, p.razaoSocial && 'Interessados: ' + p.razaoSocial,
          p.endereco && 'Endereço: ' + p.endereco, p.obsCoord && 'Especificação: ' + p.obsCoord].filter(Boolean).map((x) => String(x).slice(0, 400)).join('\n') };
      }
      return p;
    } catch (e) { return { erro: 'formato inválido' }; }
  }

  return { versao: VERSAO, extrair, extrairPayload, extrairConsultaSei, htmlParaTexto, pareceImportavel, normalizar, mascarar, limparPessoal,
    favorito, lerFragmento, validarCNPJ, validarCPF, paresRotulados, acharProcessos };
});
