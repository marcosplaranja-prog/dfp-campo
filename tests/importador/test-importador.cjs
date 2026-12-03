// DFP Campo 2.14 — testes do extrator da importação 1 clique (app/importador.js), sem navegador.
// Uso (a partir do repositório): node --test tests/importador/   (index.js carrega este arquivo)
// Casos em tests/importador/casos.json (pesquisa importacao-colab-sei.md §7 + casos da 2.14). Todos os dados são fictícios.
'use strict';
const { test } = require('node:test');
const assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const { join } = require('node:path');

const I = require('../../app/importador.js');
const dados = JSON.parse(readFileSync(join(__dirname, 'casos.json'), 'utf8'));
const cfgDe = (nome) => { const c = dados.configs[nome]; return c._herda ? Object.assign({}, cfgDe(c._herda), c, { _herda: undefined }) : c; };

function rodar(caso) {
  const cfg = cfgDe(caso.cfg);
  if (caso.entrada === 'payload') return I.extrairPayload(caso.payload, cfg);
  if (caso.entrada === 'consulta') return I.extrairConsultaSei(caso.consulta, cfg);
  if (caso.entrada === 'html') return I.extrair(I.htmlParaTexto(caso.html), cfg);
  return I.extrair(caso.texto, cfg);
}

for (const caso of dados.casos) {
  test(`${caso.id} ${caso.titulo}`, () => {
    const r = rodar(caso);
    const plano = Object.assign({ origem: r.origem }, r.campos, { cep: r.extras.cep, sistemaReferencia: r.extras.sistemaReferencia,
      fiscalizacaoSugerida: r.extras.fiscalizacaoSugerida });
    const erros = [];
    for (const [k, esp] of Object.entries(caso.esperado)) {
      if (k.endsWith('~')) {
        const campo = k.slice(0, -1);
        const v = campo === 'avisos' ? r.avisos.join(' | ') : String(plano[campo] || '');
        if (!v.includes(esp)) erros.push(`${campo} deveria conter "${esp}" (veio "${v}")`);
      } else if (k.endsWith('>=')) {
        const n = r[k.slice(0, -2)].length;
        if (n < esp) erros.push(`${k.slice(0, -2)}: ${n} < ${esp}`);
      } else if (k === 'revisar') {     // campos que o app traz DESMARCADOS para revisão (texto livre pode ter dados de quem denunciou)
        for (const c of esp) if (!(r.revisar || []).includes(c)) erros.push(`${c} deveria vir para revisão (revisar=${JSON.stringify(r.revisar)})`);
      } else if (esp === null) {
        if (plano[k] !== undefined && plano[k] !== '') erros.push(`${k} deveria ficar vazio (veio "${plano[k]}")`);
      } else if (plano[k] !== esp) erros.push(`${k}: esperado "${esp}", veio "${plano[k]}"`);
    }
    // LGPD: nada do cidadão em campo nenhum (nem nos extras que a tela mostra) — comparação SEM acento e sem caixa
    // (revisão 2.14: "João" escapava de uma conferência por "JOAO")
    const semAc = (x) => String(x).normalize('NFD').replace(/[\u0300-\u036f]/g, '').toLowerCase();
    const tudo = semAc(JSON.stringify({ campos: r.campos, extras: r.extras, avisos: r.avisos }));
    for (const t of caso.naoContem || []) if (tudo.includes(semAc(t))) erros.push(`LGPD: "${t}" vazou`);
    // toda confiança é alta/media/baixa e todo campo preenchido tem confiança
    for (const c of Object.keys(r.campos)) if (!['alta', 'media', 'baixa'].includes(r.confianca[c])) erros.push(`confiança ausente/ inválida em ${c}`);
    assert.deepEqual(erros, [], JSON.stringify(r));
  });
}

test('o importador nunca escolhe o departamento (D9): só sugere', () => {
  for (const caso of dados.casos) assert.equal(rodar(caso).campos.fiscalizacao, undefined, caso.id);
});

test('origem é sempre SEI, COLAB ou DESCONHECIDA', () => {
  for (const caso of dados.casos) assert.ok(['SEI', 'COLAB', 'DESCONHECIDA'].includes(rodar(caso).origem), caso.id);
});

test('htmlParaTexto: células viram "Rótulo<TAB>valor", <br> vira linha, entidades decodificadas, listas de opções somem', () => {
  const t = I.htmlParaTexto('<table><tr><td>Processo:</td><td>NIT-050133/000001/2026</td></tr><tr><td>Interessados:</td><td>A &amp; B Ltda<br>Outro</td></tr></table><select><option>Lei 1</option></select><script>alert(1)</script>');
  assert.equal(t, 'Processo:\tNIT-050133/000001/2026\nInteressados:\tA & B Ltda\nOutro');
});

test('pareceImportavel: colagem curta comum num campo não é interceptada; número SEI, Colab, link ou texto longo sim', () => {
  assert.equal(I.pareceImportavel('Bar do Zé'), false);
  assert.equal(I.pareceImportavel('Rua Exemplo, 10'), false);
  assert.equal(I.pareceImportavel('NIT-050133/000906/2026'), true);
  assert.equal(I.pareceImportavel('Colab #1234567'), true);
  assert.equal(I.pareceImportavel('https://gov.colab.re/x/7788990'), true);
  assert.equal(I.pareceImportavel('linha 1\nlinha 2'), true);
  assert.equal(I.pareceImportavel('x'.repeat(81)), true);
});

test('favorito (bookmarklet) v2: javascript: válido, aponta para o app com #importar= e não faz requisição ao SEI', () => {
  const f = I.favorito('https://dfp.exemplo.test/app/index.html#qualquer');
  assert.ok(f.startsWith('javascript:'));
  const fonte = decodeURIComponent(f.slice('javascript:'.length));
  assert.doesNotThrow(() => new Function(fonte));   // sintaxe válida
  assert.ok(fonte.includes("https://dfp.exemplo.test/app/index.html#importar="));
  assert.ok(!/fetch\(|XMLHttpRequest|\.ajax\(/.test(fonte), 'o favorito não pede nada ao SEI');
});

test('lerFragmento: #importar= (v2), #nova-sei= (2.13) e lixo nunca lançam', () => {
  const p = { v: 2, origem: 'favorito', campos: { protocolo: 'NIT-050133/000913/2026' }, texto: 'x' };
  assert.deepEqual(I.lerFragmento('#importar=' + encodeURIComponent(JSON.stringify(p))), p);
  const antigo = I.lerFragmento('#nova-sei=' + encodeURIComponent(JSON.stringify({ referencia: 'NIT-050133/000914/2026', razaoSocial: 'Bar Antigo Ltda' })));
  assert.equal(antigo.v, 1);
  assert.equal(I.extrairPayload(antigo, cfgDe('niteroi')).campos.referencia, 'NIT-050133/000914/2026');
  assert.deepEqual(I.lerFragmento('#importar=%E0%A4%A'), { erro: 'formato inválido' });
  assert.deepEqual(I.lerFragmento('#importar=' + 'a'.repeat(130000)), { erro: 'dados grandes demais' });
  assert.equal(I.lerFragmento('#demanda=d_1'), null);
});

test('robustez: entradas estranhas não lançam e não preenchem nada perigoso', () => {
  const cfg = cfgDe('niteroi');
  const estranhos = ['', '   ', null, undefined, 12345, '\u0000​', '<img src=x onerror=alert(1)>', 'a:'.repeat(5000), 'Processo:\n'.repeat(300),
    JSON.stringify({ a: 1 }), '#'.repeat(100), 'Rua'.repeat(3000)];
  for (const e of estranhos) {
    const r = I.extrair(e, cfg);
    assert.ok(r && typeof r === 'object' && r.campos && Array.isArray(r.avisos));
    for (const v of Object.values(r.campos)) assert.ok(String(v).length <= 400);
  }
  assert.doesNotThrow(() => I.extrairPayload(null, cfg));
  assert.doesNotThrow(() => I.extrairPayload({ campos: { interessados: 'não é lista', assuntos: 3 } }, cfg));
  assert.doesNotThrow(() => I.extrairConsultaSei(null, cfg));
});

test('validadores do importador batem com os do app (CNPJ numérico e alfanumérico, CPF)', () => {
  assert.equal(I.validarCNPJ('11.222.333/0001-81'), true);
  assert.equal(I.validarCNPJ('12.ABC.345/01DE-35'), true);
  assert.equal(I.validarCNPJ('11.222.333/0001-82'), false);
  assert.equal(I.validarCPF('123.456.789-09'), true);
  assert.equal(I.validarCPF('111.111.111-11'), false);
});
