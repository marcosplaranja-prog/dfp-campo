// Casos S01–S14 da síntese (§8.5) e os da CRITICA (S2, S3, J1, D7) contra o simulador SOAP do SEI, pelo MESMO executor
// usado no modo DIRETO e no agente. Porta 8822.
import { assert, assertEquals, assertMatch, assertNotMatch } from "jsr:@std/assert@1";
import { OperacoesSei, verificarAcentuacao } from "../../supabase/functions/_shared/sei/mod.ts";
import { CHAVE, chamadas, cliente, comSimulador, dadosRegistrar, env, executor, pdfFicticio, porEvento, sha256 } from "./_apoio.ts";

const P = 8822;

Deno.test("S01 auto assinado (PF), sem processo: gerarProcedimento com 1 documento externo, restrito + Informação Pessoal, sem CPF", async () => {
  await comSimulador(P, async (a) => {
    const pdf = pdfFicticio(3000);
    const h = await sha256(pdf);
    const ex = executor(a, { pdfs: new Map([["doc_s01", pdf]]) });
    const r = await ex.executar(env("sei.documento_registrar", dadosRegistrar({ documentoId: "doc_s01", sha256: h }), "doc_s01"));
    assertEquals(r.retornos.map((x) => x.evento), ["sei.processo_registrado", "sei.documento_registrado"]);
    const pr = r.retornos[0], dr = r.retornos[1];
    assertMatch(String(pr.dados.protocolo_formatado), /^NIT-050133\/\d{6}\/\d{4}$/);
    assertEquals(pr.dados.origem, "CRIADO_PELO_DFP");
    assertEquals(dr.dados.hash_pdf_enviado, h, "o SHA-256 do PDF enviado vai no retorno (o banco confere com o assinado)");
    assertEquals(dr.dados.protocolo_processo, pr.dados.protocolo_formatado);
    assertEquals(dr.entidade?.id, "doc_s01");
    assertEquals(pr.em_resposta_a, dr.em_resposta_a);
    const p = a.sim.estado.processos[String(pr.dados.protocolo_formatado)];
    assertEquals([p.NivelAcesso, p.IdHipoteseLegal], ["1", "4"]);
    assertEquals(p.observacoes[0].Descricao, "[DFP tenant=niteroi-rj doc=doc_s01]", "marcador do DFP na Observação (§7.9)");
    assertEquals(p.interessados.length, 0, "PF: nenhum interessado (nome só com interessado_pf_nome)");
    assertNotMatch(p.Especificacao, /\d{3}\.?\d{3}\.?\d{3}-?\d{2}/);
    const d = a.sim.estado.documentos[String(dr.dados.documento_formatado)];
    assertEquals([d.Tipo, d.NivelAcesso, d.IdHipoteseLegal, d.SinBloqueado, d.IdTipoConferencia, d.viaArquivo], ["R", "1", "4", "S", null, false]);
    assertEquals(d.sha256 ?? (await sha256(Uint8Array.from(atob(d.conteudoB64!), (c) => c.charCodeAt(0)))), h, "o SEI guardou exatamente o PDF assinado");
    assertEquals(chamadas(a.sim, "gerarProcedimento").length, 1);
    assert(!JSON.stringify(r.retornos).includes(CHAVE), "a chave de acesso nunca aparece nos retornos");
  });
});

Deno.test("S01b auto de PJ: hipótese própria de PJ (S3), interessado só com a razão social", async () => {
  await comSimulador(P, async (a) => {
    const pdf = pdfFicticio(1500, 2);
    const ex = executor(a, { pdfs: new Map([["doc_s01b", pdf]]) });
    const r = await ex.executar(env("sei.documento_registrar", dadosRegistrar({ documentoId: "doc_s01b", sha256: await sha256(pdf), natureza: "PJ" }), "doc_s01b"));
    const p = a.sim.estado.processos[String(r.retornos[0].dados.protocolo_formatado)];
    assertEquals([p.NivelAcesso, p.IdHipoteseLegal], ["1", "30"]);
    assertEquals(p.interessados, [{ Nome: "BAR FICTICIO LTDA", Cpf: null, Cnpj: null }]);
  });
});

Deno.test("S02 intimação em processo existente: incluirDocumento externo, sem processo novo", async () => {
  await comSimulador(P, async (a) => {
    const { protocolo } = a.sim.criarProcesso({ especificacao: "Denúncia de obra irregular (fictícia)" });
    const pdf = pdfFicticio(1800, 3);
    const ex = executor(a, { pdfs: new Map([["doc_s02", pdf]]) });
    const r = await ex.executar(env("sei.documento_registrar", dadosRegistrar({ documentoId: "doc_s02", protocolo, tipo: "INTIMAÇÃO", serie: "502", numero: "INT-2026-0002", sha256: await sha256(pdf) }), "doc_s02"));
    assertEquals(r.retornos.map((x) => x.evento), ["sei.documento_registrado"]);
    assertEquals(r.retornos[0].dados.protocolo_processo, protocolo);
    assertEquals(chamadas(a.sim, "gerarProcedimento").filter((c) => c.sistema === "DFP").length, 0);
    assertEquals(a.sim.estado.processos[protocolo].documentos.length, 1);
  });
});

Deno.test("S03 PDF de 12 MB: adicionarArquivo + 2 × adicionarConteudoArquivo com MD5 do arquivo inteiro; MD5 errado → rejeitado sem documento", async () => {
  await comSimulador(P, async (a) => {
    const pdf = pdfFicticio(12 * 1024 * 1024, 5);
    const ex = executor(a, { pdfs: new Map([["doc_s03", pdf]]), tempoLimiteMs: 30000 });
    const r = await ex.executar(env("sei.documento_registrar", dadosRegistrar({ documentoId: "doc_s03", sha256: await sha256(pdf) }), "doc_s03"));
    assertEquals(r.retornos.map((x) => x.evento), ["sei.processo_registrado", "sei.documento_registrado"]);
    assertEquals(chamadas(a.sim, "adicionarArquivo").length, 1);
    assertEquals(chamadas(a.sim, "adicionarConteudoArquivo").length, 2, "12 MB em partes de 5 MB: 1 + 2 chamadas");
    const d = a.sim.estado.documentos[String(r.retornos[1].dados.documento_formatado)];
    assertEquals([d.viaArquivo, d.tamanho], [true, pdf.length]);
    // MD5 errado (cliente defeituoso): o SEI recusa ao completar o arquivo → rejeitado, nenhum documento
    class OpsMd5Errado extends OperacoesSei {
      override adicionarArquivo(u: string, n: string, t: number, _h: string, c: string) {
        return super.adicionarArquivo(u, n, t, "0".repeat(32), c);
      }
    }
    const antes = Object.keys(a.sim.estado.documentos).length;
    const ex2 = executor(a, { pdfs: new Map([["doc_s03b", pdf]]), ops: new OpsMd5Errado(cliente(a, { tempoLimiteMs: 30000 })) });
    const r2 = await ex2.executar(env("sei.documento_registrar", dadosRegistrar({ documentoId: "doc_s03b", sha256: await sha256(pdf), protocolo: String(r.retornos[0].dados.protocolo_formatado) }), "doc_s03b"));
    assertEquals(r2.retornos.map((x) => x.evento), ["sei.operacao_rejeitada"]);
    assertEquals([r2.retornos[0].dados.classe, r2.retornos[0].dados.definitivo], ["NEGOCIO", true]);
    assertMatch(String(r2.retornos[0].dados.mensagem), /MD5/);
    assertEquals(Object.keys(a.sim.estado.documentos).length, antes, "nenhum documento criado com o arquivo recusado");
  });
});

Deno.test("S03b upload interrompido no meio: recomeça do zero UMA vez; um só documento; arquivo órfão expira em 24 h", async () => {
  await comSimulador(P, async (a) => {
    const pdf = pdfFicticio(9 * 1024 * 1024, 6);
    a.sim.falhas.push({ operacao: "adicionarConteudoArquivo", tipo: "TIMEOUT_APOS_COMMIT", vezes: 1, atraso_ms: 3000 });
    const ex = executor(a, { pdfs: new Map([["doc_s03c", pdf]]), tempoLimiteMs: 1500 });
    const r = await ex.executar(env("sei.documento_registrar", dadosRegistrar({ documentoId: "doc_s03c", sha256: await sha256(pdf) }), "doc_s03c"));
    assertEquals(r.retornos.map((x) => x.evento), ["sei.processo_registrado", "sei.documento_registrado"]);
    assertEquals(chamadas(a.sim, "adicionarArquivo").length, 2, "recomeçou do zero");
    assertEquals(Object.keys(a.sim.estado.documentos).length, 1, "nada duplicado");
    const orfao = Object.values(a.sim.estado.arquivos).find((x) => !x.usado)!;
    assert(orfao, "o arquivo da 1ª tentativa ficou órfão");
    a.sim.estado.arquivos[orfao.IdArquivo].ativo = true; // mesmo completo, expira
    await (await fetch(`${a.url}/_sim/relogio`, { method: "POST", body: JSON.stringify({ avancar_s: 25 * 3600 }) })).json();
    const ops = new OperacoesSei(cliente(a));
    const err = await ops.incluirDocumento("110000001", {
      Tipo: "R", ProtocoloProcedimento: String(r.retornos[0].dados.protocolo_formatado), IdSerie: "501", Data: "01/12/2026", Remetente: { Nome: "DFP" },
      NomeArquivo: "x.pdf", NivelAcesso: "1", IdHipoteseLegal: "4", IdArquivo: orfao.IdArquivo,
    }).then(() => null, (e) => e);
    assertMatch(String(err?.message), /não encontrado/, "arquivo sem documento some em 24 h");
  });
});

Deno.test("S04 tempo esgotado DEPOIS do commit em incluirDocumento: reconciliação (andamentos 2/13 + consultarDocumento: Série, Número, Data) sem duplicar", async () => {
  await comSimulador(P, async (a) => {
    const { protocolo } = a.sim.criarProcesso({});
    const pdf = pdfFicticio(2500, 8);
    a.sim.falhas.push({ operacao: "incluirDocumento", tipo: "TIMEOUT_APOS_COMMIT", vezes: 1, atraso_ms: 2500 });
    const ex = executor(a, { pdfs: new Map([["doc_s04", pdf]]), tempoLimiteMs: 800 });
    const r = await ex.executar(env("sei.documento_registrar", dadosRegistrar({ documentoId: "doc_s04", protocolo, numero: "AI-2026-0004", sha256: await sha256(pdf) }), "doc_s04"));
    assertEquals(r.retornos.map((x) => x.evento), ["sei.documento_registrado"]);
    assertEquals(r.retornos[0].dados.reconciliado, true);
    assertEquals(chamadas(a.sim, "incluirDocumento").length, 1, "nunca repete a escrita");
    assertEquals(a.sim.estado.processos[protocolo].documentos.length, 1);
    assertEquals(r.retornos[0].dados.documento_formatado, a.sim.estado.processos[protocolo].documentos[0]);
  });
});

Deno.test("S04b tempo esgotado sem commit: procura não acha → INCERTO (sem repetição automática)", async () => {
  await comSimulador(P, async (a) => {
    const { protocolo } = a.sim.criarProcesso({});
    const pdf = pdfFicticio(2500, 9);
    a.sim.falhas.push({ operacao: "incluirDocumento", tipo: "TIMEOUT_ANTES", vezes: 1, atraso_ms: 2500 });
    const ex = executor(a, { pdfs: new Map([["doc_s04b", pdf]]), tempoLimiteMs: 800 });
    const r = await ex.executar(env("sei.documento_registrar", dadosRegistrar({ documentoId: "doc_s04b", protocolo, sha256: await sha256(pdf) }), "doc_s04b"));
    assertEquals(r.retornos.map((x) => x.evento), ["sei.operacao_incerta"]);
    assertEquals([r.retornos[0].dados.operacao, r.retornos[0].dados.tentativa_reconciliacao, r.retornos[0].dados.reconciliacao], ["incluirDocumento", true, "NAO_ENCONTRADO"]);
    assertEquals(chamadas(a.sim, "incluirDocumento").length, 0, "o simulador nem executou; o executor não repetiu");
    assertEquals(a.sim.estado.processos[protocolo].documentos.length, 0);
  });
});

Deno.test("S04c verificação RECONCILIAR (rotina do banco): acha o documento incerto pela Série/Número/Data; responde ao evento INCERTO; avisa duplicados", async () => {
  await comSimulador(P, async (a) => {
    const { protocolo } = a.sim.criarProcesso({});
    const ops = new OperacoesSei(cliente(a));
    const base = { Tipo: "R" as const, ProtocoloProcedimento: protocolo, Data: "01/12/2026", Remetente: { Nome: "DFP" }, NivelAcesso: "1", IdHipoteseLegal: "4", Conteudo: btoa("%PDF-1.4 a") };
    await ops.incluirDocumento("110000001", { ...base, IdSerie: "501", Numero: "AI-2026-0099", NomeArquivo: "outro.pdf" }); // mesma série, outro número
    const d1 = await ops.incluirDocumento("110000001", { ...base, IdSerie: "501", Numero: "AI-2026-0005", NomeArquivo: "a.pdf" });
    const d2 = await ops.incluirDocumento("110000001", { ...base, IdSerie: "501", Numero: "AI-2026-0005", NomeArquivo: "a.pdf" }); // cópia (proxy repetiu)
    const incerto = crypto.randomUUID();
    const ex = executor(a);
    const r = await ex.executar(env("sei.processo_verificar", {
      schema: "dfp.sei.processo_verificar/2", motivo: "RECONCILIAR", protocolo, documento_id: "doc_s04c", id_unidade: "110000001",
      reconciliar: { evento_uuid: incerto, operacao: "incluirDocumento", papel: "ATO", id_serie: "501", numero: "AI-2026-0005", data: "01/12/2026",
        hash_pdf: "ab".repeat(32), enviado_em: new Date(Date.now() - 60_000).toISOString(), tarefas: ["2", "13"] },
    }, null));
    assertEquals(r.retornos.map((x) => x.evento), ["sei.documento_registrado", "sei.processo_verificado"]);
    const dr = r.retornos[0];
    assertEquals([dr.em_resposta_a, dr.entidade?.id, dr.dados.documento_formatado, dr.dados.reconciliado], [incerto, "doc_s04c", d1.documento_formatado, true]);
    assertEquals(dr.dados.duplicados, [d2.documento_formatado], "a cópia vai para a chefia cancelar no SEI");
    assertEquals((r.retornos[1].dados.reconciliacao as Record<string, unknown>).encontrado, true);
    assert(r.retornos[1].em_resposta_a !== incerto);
    // nada parecido (outra série): só a verificação, encontrado = false
    const r2 = await ex.executar(env("sei.processo_verificar", {
      schema: "dfp.sei.processo_verificar/2", motivo: "RECONCILIAR", protocolo, documento_id: "doc_s04c", id_unidade: "110000001",
      reconciliar: { evento_uuid: incerto, id_serie: "502", numero: "AI-2026-0005", data: "01/12/2026", enviado_em: new Date(Date.now() - 60_000).toISOString() },
    }, null));
    assertEquals(r2.retornos.map((x) => x.evento), ["sei.processo_verificado"]);
    assertEquals((r2.retornos[0].dados.reconciliacao as Record<string, unknown>).encontrado, false);
  });
});

Deno.test("S04d modo DUPLICIDADE do simulador: o pedido executado 2 vezes (proxy) aparece na reconciliação; o executor nunca repete", async () => {
  await comSimulador(P, async (a) => {
    const { protocolo } = a.sim.criarProcesso({});
    const pdf = pdfFicticio(2000, 10);
    a.sim.falhas.push({ operacao: "incluirDocumento", tipo: "DUPLICIDADE", vezes: 1 });
    const ex = executor(a, { pdfs: new Map([["doc_dup", pdf]]) });
    const r = await ex.executar(env("sei.documento_registrar", dadosRegistrar({ documentoId: "doc_dup", protocolo, numero: "AI-2026-0010", sha256: await sha256(pdf) }), "doc_dup"));
    assertEquals(r.retornos.map((x) => x.evento), ["sei.documento_registrado"]);
    assertEquals(a.sim.estado.processos[protocolo].documentos.length, 2, "o simulador gravou a cópia (modo de falha)");
    const v = await ex.executar(env("sei.processo_verificar", {
      motivo: "RECONCILIAR", protocolo, documento_id: "doc_dup", id_unidade: "110000001",
      reconciliar: { evento_uuid: crypto.randomUUID(), id_serie: "501", numero: "AI-2026-0010", data: "01/12/2026", enviado_em: new Date(Date.now() - 60_000).toISOString() },
    }, null));
    assertEquals((porEvento(v.retornos, "sei.documento_registrado")[0].dados.duplicados as string[]).length, 1);
  });
});

Deno.test("S05 tempo esgotado depois do commit em gerarProcedimento: INCERTO com o marcador, sem repetição automática", async () => {
  await comSimulador(P, async (a) => {
    const pdf = pdfFicticio(2200, 11);
    a.sim.falhas.push({ operacao: "gerarProcedimento", tipo: "TIMEOUT_APOS_COMMIT", vezes: 1, atraso_ms: 2500 });
    const ex = executor(a, { pdfs: new Map([["doc_s05", pdf]]), tempoLimiteMs: 800 });
    const r = await ex.executar(env("sei.documento_registrar", dadosRegistrar({ documentoId: "doc_s05", sha256: await sha256(pdf) }), "doc_s05"));
    assertEquals(r.retornos.map((x) => x.evento), ["sei.operacao_incerta"]);
    assertEquals([r.retornos[0].dados.operacao, r.retornos[0].dados.marcador], ["gerarProcedimento", "[DFP tenant=niteroi-rj doc=doc_s05]"]);
    assertEquals(chamadas(a.sim, "gerarProcedimento").length, 1);
    assertEquals(Object.keys(a.sim.estado.processos).length, 1, "o SEI criou um processo; o DFP não cria outro");
    // a resposta truncada (corpo cortado) também é incerta
    a.sim.falhas.push({ operacao: "gerarProcedimento", tipo: "TRUNCADA", vezes: 1 });
    const r2 = await ex.executar(env("sei.documento_registrar", dadosRegistrar({ documentoId: "doc_s05", sha256: await sha256(pdf) }), "doc_s05"));
    assertEquals(r2.retornos.map((x) => x.evento), ["sei.operacao_incerta"]);
  });
});

Deno.test("S06 Fault de acesso negado: rejeitado ACESSO (o banco pausa o conector); reenviável depois de corrigir", async () => {
  await comSimulador(P, async (a) => {
    const pdf = pdfFicticio(1200, 12);
    const ex = executor(a, { pdfs: new Map([["doc_s06", pdf]]), chave: "chave-ficticia-errada" });
    const r = await ex.executar(env("sei.documento_registrar", dadosRegistrar({ documentoId: "doc_s06", sha256: await sha256(pdf) }), "doc_s06"));
    assertEquals(r.retornos.map((x) => x.evento), ["sei.operacao_rejeitada"]);
    const d = r.retornos[0].dados;
    assertEquals([d.classe, d.codigo, d.definitivo], ["ACESSO", "SEI_ACESSO_NEGADO", false]);
    assert(!JSON.stringify(d).includes("chave-ficticia-errada"), "a chave não aparece na mensagem");
    assertEquals(Object.keys(a.sim.estado.processos).length, 0);
  });
});

Deno.test("S07 processo informado inexistente → processo_verificado {existe:false}; existente → unidades abertas, último andamento", async () => {
  await comSimulador(P, async (a) => {
    const ex = executor(a);
    const r = await ex.executar(env("sei.processo_verificar", { schema: "dfp.sei.processo_verificar/2", motivo: "INFORMADO", protocolo: "NIT-050133/999999/2026", documento_id: "doc_s07", id_unidade: "110000001", retornar: { ultimo_andamento: "S", unidades_abertas: "S" } }, null));
    assertEquals(r.retornos.map((x) => x.evento), ["sei.processo_verificado"]);
    assertEquals([r.retornos[0].dados.existe, r.retornos[0].entidade?.id], [false, "doc_s07"]);
    const { protocolo } = a.sim.criarProcesso({});
    const r2 = await ex.executar(env("sei.processo_verificar", { motivo: "INFORMADO", protocolo, documento_id: "doc_s07", id_unidade: "110000001" }, null));
    const d = r2.retornos[0].dados;
    assertEquals([d.existe, d.concluido, (d.unidades_abertas as unknown[]).length], [true, false, 1]);
    assertEquals((d.ultimo_andamento as Record<string, string>).unidade, "NIT/SMF/FIPO");
    assert(typeof r2.retornos[0].versao_externa === "number" && r2.retornos[0].versao_externa! >= r.retornos[0].versao_externa!, "versao_externa crescente (o banco ignora retorno antigo)");
  });
});

Deno.test("S09 estratégia G: documento gerado + bloco; assinatura pelo fiscal → documento_assinado (ASSINATURA)", async () => {
  await comSimulador(P, async (a) => {
    const ex = executor(a);
    const r = await ex.executar(env("sei.documento_registrar", dadosRegistrar({ documentoId: "doc_s09", tipoSei: "G", natureza: "PJ" }), "doc_s09"));
    assertEquals(r.retornos.map((x) => x.evento), ["sei.processo_registrado", "sei.documento_registrado"]);
    const dr = r.retornos[1].dados;
    assert(dr.id_bloco, "bloco de assinatura criado");
    assertEquals(dr.tipo_sei, "G");
    const doc = a.sim.estado.documentos[String(dr.documento_formatado)];
    assertEquals(doc.Tipo, "G");
    assertMatch(doc.html!, /Mesas e cadeiras no passeio/);
    assertEquals(a.sim.estado.blocos[String(dr.id_bloco)].Tipo, "A");
    // ainda sem assinatura: nada a relatar além da verificação
    const docs = [{ id_documento: dr.id_documento, documento_formatado: dr.documento_formatado, id_bloco: dr.id_bloco }];
    const v0 = await ex.executar(env("sei.processo_verificar", { motivo: "ASSINATURA", protocolo: dr.protocolo_processo, documento_id: "doc_s09", id_unidade: "110000001", documentos: docs }, null));
    assertEquals(v0.retornos.map((x) => x.evento), ["sei.processo_verificado"]);
    a.sim.assinar({ documento: String(dr.documento_formatado), sigla: "fiscal.a", cargo: "Agente Fiscal de Posturas" });
    const v = await ex.executar(env("sei.processo_verificar", { motivo: "ASSINATURA", protocolo: dr.protocolo_processo, documento_id: "doc_s09", id_unidade: "110000001", documentos: docs }, null));
    assertEquals(v.retornos.map((x) => x.evento), ["sei.documento_assinado", "sei.processo_verificado"]);
    const da = v.retornos[0].dados;
    assertEquals([da.acao, da.documento_formatado, da.processo, v.retornos[0].entidade?.id], ["ASSINATURA", dr.documento_formatado, dr.protocolo_processo, "doc_s09"]);
    const ass = (da.assinaturas as Record<string, string>[])[0];
    assertEquals([ass.sigla, ass.cargo, ass.id_usuario], ["fiscal.a", "Agente Fiscal de Posturas", "9001"]);
    assertMatch(ass.data_hora, /^\d{2}\/\d{2}\/\d{4} \d{2}:\d{2}:\d{2}$/);
  });
});

Deno.test("S10 assinatura por outro usuário: relatada com a sigla real (o banco abre a pendência e não marca autoria — L-05)", async () => {
  await comSimulador(P, async (a) => {
    const ex = executor(a);
    const r = await ex.executar(env("sei.documento_registrar", dadosRegistrar({ documentoId: "doc_s10", tipoSei: "G", natureza: "PJ" }), "doc_s10"));
    const dr = r.retornos[1].dados;
    a.sim.assinar({ documento: String(dr.documento_formatado), sigla: "chefe.c" });
    const v = await ex.executar(env("sei.processo_verificar", { motivo: "ASSINATURA", protocolo: dr.protocolo_processo, documento_id: "doc_s10", id_unidade: "110000001",
      documentos: [{ id_documento: dr.id_documento, documento_formatado: dr.documento_formatado, id_bloco: dr.id_bloco }] }, null));
    const da = porEvento(v.retornos, "sei.documento_assinado")[0].dados;
    assertEquals((da.assinaturas as Record<string, string>[]).map((x) => x.sigla), ["chefe.c"]);
  });
});

Deno.test("S11 autenticação (tarefa 115) não é assinatura: acao AUTENTICACAO; bloco de assinatura recusa documento externo", async () => {
  await comSimulador(P, async (a) => {
    const ex = executor(a);
    const r = await ex.executar(env("sei.documento_registrar", dadosRegistrar({ documentoId: "doc_s11", tipoSei: "G", natureza: "PJ" }), "doc_s11"));
    const dr = r.retornos[1].dados;
    a.sim.assinar({ documento: String(dr.documento_formatado), sigla: "fiscal.a", acao: "AUTENTICACAO" });
    const v = await ex.executar(env("sei.processo_verificar", { motivo: "ASSINATURA", protocolo: dr.protocolo_processo, documento_id: "doc_s11", id_unidade: "110000001",
      documentos: [{ id_documento: dr.id_documento, documento_formatado: dr.documento_formatado }] }, null));
    assertEquals(porEvento(v.retornos, "sei.documento_assinado")[0].dados.acao, "AUTENTICACAO");
    // documento externo (R) nunca vai a bloco de assinatura (juridico §9.3): o SEI (simulado) recusa
    const pdf = pdfFicticio(1000, 13);
    const ex2 = executor(a, { pdfs: new Map([["doc_s11r", pdf]]) });
    const r2 = await ex2.executar(env("sei.documento_registrar", dadosRegistrar({ documentoId: "doc_s11r", sha256: await sha256(pdf) }), "doc_s11r"));
    const ops = new OperacoesSei(cliente(a));
    const e = await ops.gerarBloco({ idUnidade: "110000001", descricao: "x", unidadesDisponibilizacao: [], documentos: [String(r2.retornos[1].dados.documento_formatado)] }).then(() => null, (x) => x);
    assertMatch(String(e?.message), /externo não pode ser incluído em bloco de assinatura/);
    assertEquals(chamadas(a.sim, "gerarBloco").filter((c) => c.resultado === "OK").length, 1, "só o bloco do documento gerado");
  });
});

Deno.test("S12 charset latin1 na instância: o teste de acentuação acusa a configuração; com conteudo_charset ISO-8859-1 sai certo", async () => {
  await comSimulador(P, async (a) => {
    a.sim.charset = "latin1";
    const ex = executor(a);
    const relato = "Ocupação irregular do passeio — ação fiscal nº 12";
    const r = await ex.executar(env("sei.documento_registrar", dadosRegistrar({ documentoId: "doc_s12", tipoSei: "G", natureza: "PJ", campos: { relato } }), "doc_s12"));
    const html1 = a.sim.estado.documentos[String(r.retornos[1].dados.documento_formatado)].html!;
    const t1 = verificarAcentuacao(relato, (/Relato:<\/strong> ([^<]*)</.exec(html1) ?? [])[1] ?? "");
    assertEquals([t1.ok, t1.problema], [false, "UTF8_LIDO_COMO_LATIN1"]);
    assertMatch(t1.sugestao!, /ISO-8859-1/);
    const r2 = await ex.executar(env("sei.documento_registrar", dadosRegistrar({ documentoId: "doc_s12b", tipoSei: "G", natureza: "PJ", campos: { relato }, charset: "ISO-8859-1" }), "doc_s12b"));
    const html2 = a.sim.estado.documentos[String(r2.retornos[1].dados.documento_formatado)].html!;
    assertMatch(html2, /Ocupação irregular do passeio &#8212; ação fiscal/, "acentos certos; o travessão (fora do Latin-1) vira referência numérica");
    assertEquals(verificarAcentuacao("Ocupação", "Ocupação").ok, true);
  });
});

Deno.test("S13 descoberta numa instância compartilhada com 2 órgãos: contrato ok, catálogos, unidades do órgão marcadas; resultado cabe no retorno", async () => {
  await comSimulador(P, async (a) => {
    const ex = executor(a, { orgaoSigla: "NIT", idUnidade: "110000001" });
    const r = await ex.executar(env("sei.descoberta_solicitada", {}, null));
    assertEquals(r.retornos.map((x) => x.evento), ["sei.descoberta"]);
    const d = r.retornos[0].dados;
    assertEquals([d.contrato_ok, d.ok], [true, true]);
    assertMatch(String(d.wsdl_sha256), /^[0-9a-f]{64}$/);
    const u = d.unidades as Record<string, string>[];
    assertEquals(u.length, 6, "a instância lista as unidades dos dois órgãos");
    assertEquals(u.filter((x) => x.orgao_sigla === "NIT").map((x) => x.sigla).sort(), ["NIT/PGM/DAT", "NIT/SMF/CRF", "NIT/SMF/FIPO", "NIT/SMF/JUR"]);
    assert(!u.some((x) => x.sigla.startsWith("MAR") && x.orgao_sigla), "unidade de Maricá nunca marcada como do órgão NIT");
    assertEquals(d.unidade_consultada, "110000001");
    assertEquals((d.hipoteses_legais as Record<string, string>[]).map((h) => h.id), ["4", "18", "30"], "só as de nível restrito");
    assertEquals((d.usuarios as Record<string, string>[]).map((x) => x.sigla), ["fiscal.a", "fiscal.b", "chefe.c"]);
    assert((d.feriados as unknown[]).length >= 1 && (d.feriados as Record<string, string>[]).every((f) => !/Maricá/.test(f.descricao)), "feriados do órgão NIT");
    // instância grande: as unidades de outros órgãos saem primeiro para caber no retorno
    const { descobrir, verificarContrato, OperacoesSei: Ops } = await import("../../supabase/functions/_shared/sei/mod.ts");
    const v = await verificarContrato(await (await fetch(`${a.urlWs}?wsdl`)).text());
    const pequeno = await descobrir(new Ops(cliente(a)), v, { orgaoSigla: "NIT", idUnidade: "110000001", maxBytes: 2500 });
    assertEquals((pequeno.unidades as unknown[]).length, 4);
    assertEquals(pequeno.unidades_outras_omitidas, 2);
  });
});

Deno.test("S14 defesa protocolada: andamento (tarefa 65, IdOrigem = evento) + enviarProcesso à unidade de julgamento", async () => {
  await comSimulador(P, async (a) => {
    const { protocolo } = a.sim.criarProcesso({});
    const ex = executor(a);
    const e1 = env("sei.andamento_lancar", {
      schema: "dfp.sei.andamento_lancar/2", tipo: "CONTENCIOSO_PROTOCOLO", protocolo, id_unidade: "110000001", sigla_sistema: "DFP", id_tarefa: "65",
      texto: "DFP Campo: defesa (1ª instância) protocolada em 01/12/2026 — AI-2026-0014.", atributos: [{ nome: "DESCRICAO", valor: "DFP Campo: defesa (1ª instância) protocolada em 01/12/2026 — AI-2026-0014." }],
    }, "doc_s14");
    const r1 = await ex.executar(e1);
    assertEquals(r1.retornos.map((x) => x.evento), ["sei.andamento_lancado"]);
    const and = a.sim.estado.processos[protocolo].andamentos.find((x) => x.IdTarefa === "65")!;
    assertEquals(and.atributos[0].IdOrigem, e1.evento_uuid, "IdOrigem = evento_uuid (permite reconciliar)");
    assertEquals(r1.retornos[0].dados.id_andamento, and.IdAndamento);
    const r2 = await ex.executar(env("sei.processo_enviar", {
      schema: "dfp.sei.processo_enviar/2", protocolo, id_unidade: "110000001", instancia: 1, unidades_destino: ["110000002"],
      sin_manter_aberto_unidade: "S", sin_remover_anotacao: "N", sin_enviar_email_notificacao: "S", sin_reabrir: "S",
    }, "doc_s14"));
    assertEquals(r2.retornos.map((x) => x.evento), ["sei.processo_enviado"]);
    assertEquals(a.sim.estado.processos[protocolo].abertoEm.sort(), ["110000001", "110000002"]);
  });
});

Deno.test("andamento e envio sem resposta: reconciliados (IdOrigem / unidades abertas) sem duplicar; sem efeito → INCERTO", async () => {
  await comSimulador(P, async (a) => {
    const { protocolo } = a.sim.criarProcesso({});
    const ex = executor(a, { tempoLimiteMs: 700 });
    const dados = { protocolo, id_unidade: "110000001", id_tarefa: "65", texto: "DFP Campo: ciência do autuado em 01/12/2026 (AR) — AI-2026-0015." };
    a.sim.falhas.push({ operacao: "lancarAndamento", tipo: "TIMEOUT_APOS_COMMIT", vezes: 1, atraso_ms: 2000 });
    const r = await ex.executar(env("sei.andamento_lancar", dados, "doc_a1"));
    assertEquals([r.retornos[0].evento, r.retornos[0].dados.reconciliado], ["sei.andamento_lancado", true]);
    assertEquals(a.sim.estado.processos[protocolo].andamentos.filter((x) => x.IdTarefa === "65").length, 1);
    a.sim.falhas.push({ operacao: "lancarAndamento", tipo: "TIMEOUT_ANTES", vezes: 1, atraso_ms: 2000 });
    const r2 = await ex.executar(env("sei.andamento_lancar", { ...dados, texto: "DFP Campo: outro andamento de teste." }, "doc_a1"));
    assertEquals([r2.retornos[0].evento, r2.retornos[0].dados.reconciliacao], ["sei.operacao_incerta", "NAO_ENCONTRADO"]);
    a.sim.falhas.push({ operacao: "enviarProcesso", tipo: "TIMEOUT_APOS_COMMIT", vezes: 1, atraso_ms: 2000 });
    const r3 = await ex.executar(env("sei.processo_enviar", { protocolo, id_unidade: "110000001", unidades_destino: ["110000003"] }, "doc_a1"));
    assertEquals([r3.retornos[0].evento, r3.retornos[0].dados.reconciliado], ["sei.processo_enviado", true]);
    assertEquals(chamadas(a.sim, "enviarProcesso").length, 1);
  });
});

Deno.test("conclusão: ok; já concluído → concluído; sem resposta → conferida e concluída", async () => {
  await comSimulador(P, async (a) => {
    const { protocolo } = a.sim.criarProcesso({});
    const ex = executor(a, { tempoLimiteMs: 700 });
    const r = await ex.executar(env("sei.processo_concluir", { schema: "dfp.sei.processo_concluir/2", protocolo, id_unidade: "110000001" }, "doc_c1"));
    assertEquals(r.retornos.map((x) => x.evento), ["sei.processo_concluido"]);
    const r2 = await ex.executar(env("sei.processo_concluir", { protocolo, id_unidade: "110000001" }, "doc_c1"));
    assertEquals([r2.retornos[0].evento, r2.retornos[0].dados.ja_concluido], ["sei.processo_concluido", true]);
    const p2 = a.sim.criarProcesso({}).protocolo;
    a.sim.falhas.push({ operacao: "concluirProcesso", tipo: "TIMEOUT_APOS_COMMIT", vezes: 1, atraso_ms: 2000 });
    const r3 = await ex.executar(env("sei.processo_concluir", { protocolo: p2, id_unidade: "110000001" }, "doc_c2"));
    assertEquals([r3.retornos[0].evento, r3.retornos[0].dados.reconciliado], ["sei.processo_concluido", true]);
    assertEquals(a.sim.estado.processos[p2].abertoEm, []);
  });
});

Deno.test("J1 petição depois da ciência: documento incluído por usuário externo relatado (os do próprio DFP e os anteriores não)", async () => {
  await comSimulador(P, async (a) => {
    const pdf = pdfFicticio(1000, 14);
    const ex = executor(a, { pdfs: new Map([["doc_j1", pdf]]) });
    const r = await ex.executar(env("sei.documento_registrar", dadosRegistrar({ documentoId: "doc_j1", sha256: await sha256(pdf) }), "doc_j1"));
    const protocolo = String(r.retornos[0].dados.protocolo_formatado);
    const v0 = await ex.executar(env("sei.processo_verificar", { motivo: "PETICAO", protocolo, documento_id: "doc_j1", id_unidade: "110000001", peticoes_desde: "2026-11-01", tarefas: ["2", "13"] }, null));
    assertEquals((v0.retornos[0].dados.peticoes as unknown[]).length, 0, "o documento que o próprio DFP incluiu não é petição");
    const pet = a.sim.peticionar({ protocolo });
    const v = await ex.executar(env("sei.processo_verificar", { motivo: "PETICAO", protocolo, documento_id: "doc_j1", id_unidade: "110000001", peticoes_desde: "2026-11-01", tarefas: ["2", "13"] }, null));
    const p = v.retornos[0].dados.peticoes as Record<string, string>[];
    assertEquals(p.map((x) => x.documento_formatado), [pet.documento]);
    assertEquals(p[0].serie, "Defesa");
    const futuro = await ex.executar(env("sei.processo_verificar", { motivo: "PETICAO", protocolo, documento_id: "doc_j1", id_unidade: "110000001", peticoes_desde: "2099-01-01" }, null));
    assertEquals((futuro.retornos[0].dados.peticoes as unknown[]).length, 0, "antes da ciência não conta");
  });
});

Deno.test("D7 consulta do processo pelo número (importação): minimizada na origem — só PJ, sem CPF; inexistente → existe:false", async () => {
  await comSimulador(P, async (a) => {
    const { protocolo } = a.sim.criarProcesso({
      especificacao: "Denúncia contra bar — reclamante CPF 529.982.247-25 (fictício)",
      interessados: [{ Nome: "MARIA RECLAMANTE FICTICIA", Cpf: "52998224725", Cnpj: null }, { Nome: "BAR DO TESTE LTDA", Cpf: null, Cnpj: "11222333000181" }],
      observacao: "Reclamante: 529.982.247-25",
    });
    const ex = executor(a);
    const consulta = crypto.randomUUID();
    const r = await ex.executar(env("sei.processo_consultar", { schema: "dfp.sei.processo_consultar/2", protocolo, consulta_id: consulta, id_unidade: "110000001",
      retornar: { assuntos: "S", interessados: "S", observacoes: "S", andamento_geracao: "S", ultimo_andamento: "S", unidades_abertas: "S", relacionados: "S" } }, null));
    assertEquals(r.retornos.map((x) => x.evento), ["sei.processo_consultado"]);
    const d = r.retornos[0].dados;
    const tudo = JSON.stringify(d);
    assertEquals(d.interessados, [{ nome: "BAR DO TESTE LTDA", cnpj: "11222333000181" }]);
    assertEquals(d.interessados_omitidos, 1);
    assertNotMatch(tudo, /529\.?982\.?247-?25|MARIA RECLAMANTE/, "CPF e nome da pessoa física não saem da rede do município");
    assertEquals([d.existe, d.protocolo_formatado, (d.tipo_procedimento as Record<string, string>).nome], [true, protocolo, "Ouvidoria: Denúncia"]);
    assertEquals(r.retornos[0].em_resposta_a !== undefined, true);
    const r2 = await ex.executar(env("sei.processo_consultar", { protocolo: "NIT-050133/888888/2026", consulta_id: consulta }, null));
    assertEquals([r2.retornos[0].evento, r2.retornos[0].dados.existe], ["sei.processo_consultado", false], "inexistente não vira Fault/pendência (pedido C (c))");
  });
});

Deno.test("S3/§7.6 no executor (defesa em profundidade): sigiloso, restrito sem hipótese, CPF na especificação, interessado com CPF → recusado sem chamar o SEI", async () => {
  await comSimulador(P, async (a) => {
    const pdf = pdfFicticio(900, 15);
    const h = await sha256(pdf);
    const ex = executor(a, { pdfs: new Map([["doc_s3", pdf]]) });
    const casos: [Record<string, unknown>, RegExp][] = [
      [dadosRegistrar({ documentoId: "doc_s3", sha256: h, nivel: "2", hipotese: "40" }), /sigiloso/],
      [dadosRegistrar({ documentoId: "doc_s3", sha256: h, hipotese: null }), /restrito \(1\) exige hipótese/],
      [dadosRegistrar({ documentoId: "doc_s3", sha256: h, especificacao: "Auto contra 111.444.777-35" }), /CPF/],
      [dadosRegistrar({ documentoId: "doc_s3", sha256: h, interessados: [{ nome: "JOSE", cpf: "11144477735" }] }), /CPF de interessado/],
      [dadosRegistrar({ documentoId: "doc_s3", sha256: h, nivel: "0", hipotese: "4" }), /público \(0\) não leva hipótese/],
    ];
    for (const [dados, re] of casos) {
      const r = await ex.executar(env("sei.documento_registrar", dados, "doc_s3"));
      assertEquals(r.ack?.codigo, "ESQUEMA_INVALIDO");
      assertMatch(r.ack!.motivo, re);
      assertEquals(r.retornos.length, 0);
    }
    assertEquals(chamadas(a.sim).length, 0, "nada chegou ao SEI");
    // público (nivel 0, PJ com decisão da Controladoria) é aceito
    const ok = await ex.executar(env("sei.documento_registrar", dadosRegistrar({ documentoId: "doc_s3", sha256: h, nivel: "0", hipotese: null, natureza: "PJ" }), "doc_s3"));
    assertEquals(ok.retornos.map((x) => x.evento), ["sei.processo_registrado", "sei.documento_registrado"]);
  });
});

Deno.test("PDF diferente do assinado (SHA-256) → rejeitado SEI_HASH_DIVERGENTE sem chamar o SEI; PDF indisponível → rejeitado reenviável", async () => {
  await comSimulador(P, async (a) => {
    const ex = executor(a, { pdfs: new Map([["doc_h", pdfFicticio(800, 16)]]) });
    const r = await ex.executar(env("sei.documento_registrar", dadosRegistrar({ documentoId: "doc_h", sha256: "0".repeat(64) }), "doc_h"));
    assertEquals([r.retornos[0].evento, r.retornos[0].dados.codigo, r.retornos[0].dados.definitivo], ["sei.operacao_rejeitada", "SEI_HASH_DIVERGENTE", true]);
    const r2 = await ex.executar(env("sei.documento_registrar", dadosRegistrar({ documentoId: "doc_sem_pdf", sha256: "1".repeat(64) }), "doc_sem_pdf"));
    assertEquals([r2.retornos[0].evento, r2.retornos[0].dados.classe, r2.retornos[0].dados.definitivo], ["sei.operacao_rejeitada", "INFRA", false]);
    assertEquals(chamadas(a.sim).length, 0);
  });
});

Deno.test("versão/esquema: evento desconhecido e schema /3 → CONTRATO_VERSAO_NAO_SUPORTADA; schema de outro evento → ESQUEMA_INVALIDO", async () => {
  await comSimulador(P, async (a) => {
    const ex = executor(a);
    assertEquals((await ex.executar(env("sei.processo_arquivar", {}, null))).ack?.codigo, "CONTRATO_VERSAO_NAO_SUPORTADA");
    assertEquals((await ex.executar(env("sei.andamento_lancar", { schema: "dfp.sei.andamento_lancar/3", protocolo: "x" }, null))).ack?.codigo, "CONTRATO_VERSAO_NAO_SUPORTADA");
    assertEquals((await ex.executar(env("sei.andamento_lancar", { schema: "dfp.sei.processo_concluir/2", protocolo: "x" }, null))).ack?.codigo, "ESQUEMA_INVALIDO");
    assertEquals((await ex.executar({ ...env("sei.processo_verificar", {}, null), versao: 1 })).ack?.codigo, "CONTRATO_VERSAO_NAO_SUPORTADA");
  });
});

Deno.test("retornos com UUID determinístico: a mesma entrega produz os mesmos UUIDs; nova tentativa, novos", async () => {
  await comSimulador(P, async (a) => {
    const { protocolo } = a.sim.criarProcesso({});
    const ex = executor(a);
    const e = env("sei.processo_verificar", { motivo: "POLLING", protocolo, documento_id: "doc_u", id_unidade: "110000001" }, null);
    const r1 = await ex.executar(e), r2 = await ex.executar(e), r3 = await ex.executar({ ...e, tentativa: 2 });
    assertEquals(r1.retornos[0].evento_uuid, r2.retornos[0].evento_uuid);
    assert(r1.retornos[0].evento_uuid !== r3.retornos[0].evento_uuid);
    assertMatch(r1.retornos[0].evento_uuid, /^[0-9a-f]{8}-[0-9a-f]{4}-5[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/);
  });
});

Deno.test("S13b instância regional grande (2.500 unidades de outros órgãos): o retorno cabe em 256 KB e mantém todas as unidades do órgão", async () => {
  await comSimulador(P, async (a) => {
    for (let i = 0; i < 2500; i++) {
      a.sim.catalogo.unidades.push({ IdUnidade: String(300000000 + i), Sigla: `OUT${i % 9}/SEC${i}`, Descricao: `Secretaria fictícia número ${i} de outro município da região`, orgao: "MAR" });
    }
    const r = await executor(a, { orgaoSigla: "NIT" }).executar(env("sei.descoberta_solicitada", {}, null));
    const ret = r.retornos[0];
    const tam = new TextEncoder().encode(JSON.stringify(ret)).length;
    assert(tam < 256 * 1024, `retorno com ${tam} bytes`);
    const u = ret.dados.unidades as Record<string, string>[];
    assertEquals(u.filter((x) => x.orgao_sigla === "NIT").length, 4);
    assertEquals(ret.dados.unidades_outras_omitidas, 2502);
  });
});

Deno.test("comprovante de ciência (§7.5 c): o PDF certo (papel COMPROVANTE_CIENCIA, série própria) entra no processo do ato, sempre restrito", async () => {
  await comSimulador(P, async (a) => {
    const { protocolo } = a.sim.criarProcesso({});
    const pedidos: string[] = [];
    const cc = pdfFicticio(1300, 17);
    const ex = executor(a);
    const ex2 = new (ex.constructor as typeof import("../../supabase/functions/_shared/sei/mod.ts").ExecutorSei)({
      ...ex.ctx, obterPdf: (doc, papel) => {
        pedidos.push(`${doc}:${papel}`);
        return Promise.resolve({ bytes: cc });
      },
    });
    const r = await ex2.executar(env("sei.documento_registrar", dadosRegistrar({
      documentoId: "doc_cc", papel: "COMPROVANTE_CIENCIA", protocolo, serie: "505", numero: "AI-2026-0001/CC", sha256: await sha256(cc), natureza: "PJ", hipotese: "4",
    }), "doc_cc"));
    assertEquals(pedidos, ["doc_cc:COMPROVANTE_CIENCIA"]);
    assertEquals([r.retornos[0].evento, r.retornos[0].dados.papel], ["sei.documento_registrado", "COMPROVANTE_CIENCIA"]);
    const d = a.sim.estado.documentos[String(r.retornos[0].dados.documento_formatado)];
    assertEquals([d.IdSerie, d.NivelAcesso, d.IdHipoteseLegal, d.processo], ["505", "1", "4", protocolo]);
  });
});

Deno.test("erro inesperado DEPOIS de gravar no SEI (defeito do executor) → INCERTO, nunca 'rejeitado reenviável' (evita duplicar no SEI)", async () => {
  await comSimulador(P, async (a) => {
    class OpsDefeituosa extends OperacoesSei {
      override async gerarProcedimento(x: Parameters<OperacoesSei["gerarProcedimento"]>[0]) {
        const r = await super.gerarProcedimento(x);
        return { ...r, get documentos(): never { throw new Error("defeito simulado ao ler a resposta"); } };
      }
    }
    const pdf = pdfFicticio(900, 18);
    const ex = executor(a, { pdfs: new Map([["doc_bug", pdf]]), ops: new OpsDefeituosa(cliente(a)) });
    const r = await ex.executar(env("sei.documento_registrar", dadosRegistrar({ documentoId: "doc_bug", sha256: await sha256(pdf) }), "doc_bug"));
    assertEquals(r.retornos.map((x) => x.evento), ["sei.operacao_incerta"]);
    assertMatch(String(r.retornos[0].dados.mensagem), /erro inesperado no executor/);
    assertEquals(Object.keys(a.sim.estado.processos).length, 1, "o SEI gravou; o DFP fica sabendo que é incerto");
  });
});
