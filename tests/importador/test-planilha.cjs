// DFP Campo 2.15 — testes do NÚCLEO da importação de planilhas do gestor (app/index.html, trecho NUCLEO-PLANILHA), sem navegador.
// Uso: node --test tests/importador/
// O núcleo é puro (sem DOM nem rede) e fica dentro do index.html; este teste extrai o trecho entre os marcadores e o executa.
// TODOS os dados são FICTÍCIOS (nenhum dado de planilha real entra no repositório).
'use strict';
const { test } = require('node:test');
const assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const { join } = require('node:path');

const html = readFileSync(join(__dirname, '../../app/index.html'), 'utf8');
const ini = html.indexOf('/* NUCLEO-PLANILHA:INICIO */');
const fim = html.indexOf('/* NUCLEO-PLANILHA:FIM */');
assert.ok(ini > 0 && fim > ini, 'marcadores do núcleo da planilha não encontrados no index.html');
const N = new Function(html.slice(ini, fim) + '\nreturn PlanilhaNucleo;')();

// planilha fictícia no formato do relatório consolidado: 3 linhas de título, cabeçalho na linha 4, datas como texto e como número serial
const CAB = [
  'Item',
  'Fiscal de Posturas',
  'Matrícula',
  'Origem',
  'Ref. / Proc.',
  'Data',
  'Hora',
  'Tipo Ação',
  'Razão Social / Nome Fantasia',
  'Endereço / Local',
  'CNPJ / CPF',
  'Inscrição Municipal',
  'Alvará Válido?',
  'Situação',
  'Medida Fiscal Adotada',
  'Observações',
];
const matriz = [
  ['PREFEITURA FICTÍCIA'],
  ['SECRETARIA DE TESTE'],
  ['BASE CONSOLIDADA (DADOS FICTÍCIOS)'],
  CAB,
  [
    '1',
    'Fiscal Alfa da Silva',
    '000123456',
    'Ofício',
    'Ficha 910001',
    '07/09/2026',
    '14:10',
    '1ª Diligência',
    'Padaria Fictícia Ltda',
    'Rua Teste, 10',
    'CNPJ: 11.222.333/0001-81',
    '123456',
    'Sim',
    'Regular',
    'Regular (sem pendências)',
    'Tudo certo',
  ],
  [
    '2',
    'Fiscal Beta Souza',
    '234.567-8',
    'Colab',
    'S/N',
    46000,
    0.5,
    'Retorno',
    'Loja Fictícia ME',
    'Rua Teste, 20',
    'CPF: 529.982.247-25',
    'N/I',
    'Não',
    'Intimado',
    'Intimação nº 70001',
    '',
  ],
  [
    '3',
    'Fiscal Beta Souza',
    '234.567-8',
    'Feira Livre',
    'O.S. Feira Livre',
    'N/I',
    'N/I',
    '1ª Diligência',
    'Feirante Fictício',
    'Praça Teste',
    'N/I',
    'N/I',
    'N/I',
    'Autuado',
    'Auto de Infração nº AI-55/2026',
    '',
  ],
  ['', '', '', '', '', '', '', '', '', '', '', '', '', '', '', ''],
  [
    '4',
    'Fiscal Beta Souza',
    '234.567-8',
    'Processo',
    'NIT-000111/2026',
    '15/10/26',
    '9h30',
    '1ª Diligência',
    'Oficina Fictícia',
    'Rua Teste, 30',
    11222333000181,
    '77777',
    'Sim',
    'Regular',
    'Cumprida Intimação nº 70001',
    '',
  ],
];

test('o cabeçalho é achado abaixo dos títulos', () => {
  assert.equal(N.acharCabecalho(matriz, 'fichas'), 3);
  assert.equal(N.acharCabecalho([['só título'], ['nada aqui']], 'fichas'), -1);
});

test('as colunas do relatório consolidado são reconhecidas sozinhas', () => {
  const m = N.mapear(CAB, 'fichas');
  const esperado = {
    fiscal_nome: 1,
    fiscal_matricula: 2,
    origem: 3,
    referencia: 4,
    data: 5,
    hora: 6,
    tipo_acao: 7,
    razao: 8,
    endereco: 9,
    documento: 10,
    inscricao: 11,
    alvara: 12,
    situacao: 13,
    medida: 14,
    observacoes: 15,
  };
  for (const [k, i] of Object.entries(esperado)) assert.equal(m[k], i, k);
  assert.equal(m.numero_ficha, -1);
  assert.equal(m.intimacao_num, -1);
});

test('montar: datas (texto dd/mm/aaaa, aa e serial), horas (texto, "9h30", fração do dia), vazios e documento', () => {
  const m = N.mapear(CAB, 'fichas');
  const { linhas, vazias } = N.montar('fichas', matriz, 3, m, 'Todas', 0);
  assert.equal(vazias, 1);
  assert.equal(linhas.length, 4);
  const [a, b, c, d] = linhas;
  assert.equal(a.data, '2026-09-07');
  assert.equal(a.hora, '14:10');
  assert.equal(a.fiscal_matricula, '000123456');
  assert.equal(a._linha, 5);
  assert.equal(a._aba, 'Todas');
  assert.equal(b.data, '2025-12-09');
  assert.equal(b.hora, '12:00'); // serial 46000; fração 0,5 = meio-dia
  assert.equal(c.data, '');
  assert.equal(c.hora, '');
  assert.equal(c.documento, '');
  assert.equal(d.data, '2026-10-15');
  assert.equal(d.hora, '09:30');
  assert.equal(d.documento, '11222333000181');
});

test('o número de documento sai da medida; "Cumprida Intimação" não é documento novo', () => {
  const m = N.mapear(CAB, 'fichas');
  const { linhas } = N.montar('fichas', matriz, 3, m, 'Todas', 0);
  assert.equal(linhas[0].intimacao_num, '');
  assert.equal(linhas[0].numero_ficha, '910001'); // "Ficha 910001" vira o nº da ficha
  assert.equal(linhas[1].intimacao_num, '70001');
  assert.equal(linhas[1].numero_ficha, ''); // "S/N" = vazio
  assert.equal(linhas[2].auto_num, 'AI-55/2026');
  assert.equal(linhas[3].intimacao_num, ''); // baixa de intimação anterior
  assert.deepEqual(N.documentosDaMedida('Intimação nº 123 e Notificação 45'), { intimacao_num: '123', notificacao_num: '45' });
  assert.deepEqual(N.documentosDaMedida('Aguardando intimação posterior'), {});
  assert.deepEqual(N.documentosDaMedida('Sem atividade'), {});
});

test('datas: serial do Excel, formatos brasileiros e lixo', () => {
  assert.equal(N.dataIso(45000), '2023-03-15');
  assert.equal(N.dataIso('31/12/2026'), '2026-12-31');
  assert.equal(N.dataIso('1/2/26'), '2026-02-01');
  assert.equal(N.dataIso('2026-10-05'), '2026-10-05');
  assert.equal(N.dataIso('31/02/2026'), '');
  assert.equal(N.dataIso('N/I'), '');
  assert.equal(N.dataIso(''), '');
  assert.equal(N.dataIso(5), '');
  assert.equal(N.horaHm('7:05'), '07:05');
  assert.equal(N.horaHm('14h10'), '14:10');
  assert.equal(N.horaHm(0.75), '18:00');
  assert.equal(N.horaHm('25:00'), '');
  assert.equal(N.horaHm('N/I'), '');
});

test('documento que veio como número ganha os zeros à esquerda', () => {
  assert.equal(N.documentoTexto(1234567890123), '01234567890123');
  assert.equal(N.documentoTexto(5299822472), '05299822472');
  assert.equal(N.documentoTexto('CPF: 529.982.247-25'), 'CPF: 529.982.247-25');
  assert.equal(N.documentoTexto('N/I'), '');
});

test('repetidas entre abas são descartadas; o envio não leva as marcas internas e é numerado', () => {
  const m = N.mapear(CAB, 'fichas');
  const a = N.montar('fichas', matriz, 3, m, 'Todas', 0).linhas;
  const b = N.montar('fichas', matriz, 3, m, 'Fiscal Beta', 0).linhas.slice(1, 3); // as mesmas vistorias, em outra aba
  const r = N.semRepetidas('fichas', a.concat(b));
  assert.equal(r.linhas.length, 4);
  assert.equal(r.repetidas, 2);
  const envio = N.paraEnvio(r.linhas);
  assert.equal(envio[0].linha, 1);
  assert.equal(envio[3].linha, 4);
  assert.ok(envio.every((l) => !('_aba' in l) && !('_linha' in l)));
  assert.ok(!('hora' in envio[2])); // campo vazio não vai
  assert.deepEqual(N.lotes([1, 2, 3, 4, 5], 2), [[1, 2], [3, 4], [5]]);
});

test('empresas: colunas e linhas', () => {
  const cab = ['Nome Fantasia', 'CNPJ', 'Inscrição', 'Endereço', 'Bairro'];
  assert.deepEqual(N.mapear(cab, 'empresas'), { razao: 0, documento: 1, inscricao: 2, endereco: 3, bairro: 4 });
  const { linhas } = N.montar(
    'empresas',
    [cab, ['Loja Um', '11.222.333/0001-81', '1234', 'Rua A, 1', 'Centro'], ['', '', '', '', ''], ['Loja Dois', 'N/I', 'N/I', '', '']],
    0,
    N.mapear(cab, 'empresas'),
    'P',
    0,
  );
  assert.equal(linhas.length, 2);
  assert.equal(linhas[1].documento, '');
  assert.equal(linhas[1].inscricao, '');
});

test('documentos: formato em linhas (uma coluna por tipo) vira uma linha por documento', () => {
  const cab = ['Nº da ficha', 'CNPJ', 'Data', 'Intimação', 'Notificação', 'Auto de Infração'];
  const mapa = N.mapear(cab, 'documentos');
  assert.equal(mapa.ficha, 0);
  assert.equal(mapa.intimacao_num, 3);
  assert.equal(mapa.auto_num, 5);
  const { linhas } = N.montar('documentos', [cab, ['910001', '', '07/09/2026', '70001', '', 'AI-9'], ['910002', '', '', '', '', '']], 0, mapa, 'P', 0);
  assert.equal(linhas.length, 3); // 2 documentos da 1ª linha + a 2ª, sem documento (o servidor recusa com motivo)
  assert.deepEqual(
    linhas.slice(0, 2).map((l) => [l.tipo, l.numero]),
    [
      ['Intimação', '70001'],
      ['Auto de Infração', 'AI-9'],
    ],
  );
  assert.equal(linhas[0].data, '2026-09-07');
});

test('CSV: UTF-8 e Windows-1252, ; , e aspas', () => {
  const csv = 'Razão Social;CNPJ;Endereço\r\n"Loja ""A"", Ltda";11.222.333/0001-81;"Rua X, 1"\r\nLoja B;N/I;Rua Y\r\n';
  const u8 = Buffer.from('﻿' + csv, 'utf8');
  const w = Buffer.from(csv, 'latin1'); // Excel em português salva assim
  for (const buf of [u8, w]) {
    const m = N.parseCsv(N.decodificar(buf));
    assert.deepEqual(m[0], ['Razão Social', 'CNPJ', 'Endereço']);
    assert.deepEqual(m[1], ['Loja "A", Ltda', '11.222.333/0001-81', 'Rua X, 1']);
    assert.equal(m.length, 3);
  }
  assert.deepEqual(N.parseCsv('a,b\n1,2')[1], ['1', '2']);
  assert.deepEqual(N.parseCsv('a\tb\n1\t2')[1], ['1', '2']);
});

test('modelo: cabeçalho que o próprio núcleo reconhece', () => {
  for (const tipo of Object.keys(N.TIPOS)) {
    const [cab, ex] = N.modelo(tipo);
    assert.equal(cab.length, ex.length);
    const m = N.mapear(cab, tipo);
    const obrig = N.CAMPOS[tipo].filter((c) => c.obrig).map((c) => c.k);
    for (const k of obrig) assert.ok(m[k] >= 0, `${tipo}: ${k}`);
    assert.ok(N.acharCabecalho([cab, ex], tipo) === 0, tipo);
  }
});

// 2.14.5: o modelo que o próprio app oferece ("baixar modelo") tem de ser reconhecido inteiro — antes "Razão social / nome",
// "Matrícula do fiscal" e "Nº da intimação" não batiam e a importação do modelo parava com "falta a coluna"
test('modelo do app: todas as colunas reconhecidas e a linha de exemplo montada, nos 3 tipos', () => {
  for (const tipo of Object.keys(N.TIPOS)) {
    const m = N.modelo(tipo);
    assert.equal(N.acharCabecalho(m, tipo), 0, `${tipo}: cabeçalho na linha 1`);
    const mapa = N.mapear(m[0].map(N.texto), tipo);
    const rotulos = m[0].map(N.texto);
    for (const c of N.CAMPOS[tipo]) {
      if (rotulos.includes(c.rotulo)) assert.ok(mapa[c.k] >= 0, `${tipo}: coluna "${c.rotulo}" não reconhecida`);
    }
    const faltam = N.CAMPOS[tipo].filter((c) => c.obrig && !(mapa[c.k] >= 0));
    assert.deepEqual(faltam, [], `${tipo}: falta coluna obrigatória`);
    const r = N.montar(tipo, m, 0, mapa, 'Modelo', 0);
    assert.equal(r.linhas.length, 1, `${tipo}: 1 linha de exemplo`);
  }
});
