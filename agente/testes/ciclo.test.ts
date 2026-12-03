// Ciclo do agente (síntese §6.3, §6.6, §6.10) contra o DFP falso (assinatura real) e o e-Cidade falso: ordem
// recebe → grava → confirma → processa → responde; recusas; retornos até 2xx; e-Cidade fora; funções alteradas;
// novas tentativas locais; varredura idempotente; parada do laço.
import { assert, assertEquals, assertFalse } from "@std/assert";
import { ackAutorizaExecucao, QuedaSimulada, tentativaDe } from "../src/ciclo.ts";
import { ambienteUnidade, CONECTOR, ConexaoFalsa, envelopeExemplo, type J } from "./_dubles.test.ts";

const pgErro = (code: string) => Object.assign(new Error("erro programado"), { code });

Deno.test("ack ENTREGUE só depois de o evento estar gravado (fsync) no diário; executa, responde e apaga o envelope", async () => {
  const a = await ambienteUnidade();
  try {
    const env = envelopeExemplo("auto.definitivo", { doc: "d1" });
    a.dfp.fila.push(env);
    let gravadoAntes = false;
    a.dfp.aoReceberAck = (itens) => {
      if (itens.some((i: J) => i.evento_uuid === env.evento_uuid && i.status === "ENTREGUE")) {
        gravadoAntes = Deno.readTextFileSync(`${a.dir}/diario.jsonl`).includes(env.evento_uuid) &&
          a.ec.chamadas.every((c) => c.funcao !== "fc_implantar_documento");
      }
    };
    const r = await a.agente.cicloEcidade();
    assertEquals([r.puxados, r.executados, r.falhaDfp], [1, 1, null]);
    assert(gravadoAntes, "o ack saiu depois do diário e antes da execução");
    const ret = a.dfp.retornos.find((x) => x.em_resposta_a === env.evento_uuid)!;
    assertEquals(ret.evento, "ecidade.debito_lancado");
    const e = a.diario.obter(env.evento_uuid)!;
    assertEquals([e.fase, e.cifra], ["CONCLUIDO", null]);
  } finally {
    await a.fechar();
  }
});

Deno.test("envelope fora do contrato (dado proibido, versão desconhecida, outro conector) → ack REJEITADO; o e-Cidade nunca é chamado", async () => {
  const a = await ambienteUnidade();
  try {
    const proibido = envelopeExemplo("auto.definitivo", { doc: "p1", mudar: (e) => (e.dados.sujeito_passivo.email = "x@exemplo.test") });
    const v3 = envelopeExemplo("auto.definitivo", { doc: "p2", mudar: (e) => (e.dados.schema = "dfp.auto.definitivo/3") });
    const outro = envelopeExemplo("auto.definitivo", { doc: "p3", conector: "con_outro_municipio" });
    a.dfp.fila.push(proibido, v3, outro);
    const r = await a.agente.cicloEcidade();
    assertEquals(r.recusados, 3);
    const acks = new Map(a.dfp.acks.map((x) => [x.evento_uuid, x]));
    assertEquals([acks.get(proibido.evento_uuid)?.status, acks.get(proibido.evento_uuid)?.codigo], ["REJEITADO", "ESQUEMA_INVALIDO"]);
    assertEquals(acks.get(v3.evento_uuid)?.codigo, "CONTRATO_VERSAO_NAO_SUPORTADA");
    assertEquals(acks.get(outro.evento_uuid)?.status, "REJEITADO");
    assertFalse(a.ec.chamadas.some((c) => c.funcao === "fc_implantar_documento"));
    assertFalse(a.linhas.some((l) => l.includes("x@exemplo.test")), "o dado proibido não vai ao log");
  } finally {
    await a.fechar();
  }
});

Deno.test("retorno repetido até 2xx: DFP fora (503) → retorno guardado; no ciclo seguinte sai o MESMO evento_uuid; o evento só conclui depois", async () => {
  const a = await ambienteUnidade();
  try {
    const env = envelopeExemplo("auto.definitivo", { doc: "r1" });
    a.dfp.fila.push(env);
    a.dfp.falhas.push({ rota: "/integracao-retorno", vezes: 10, status: 503 });
    const r1 = await a.agente.cicloEcidade();
    assertEquals(r1.falhaDfp, "503 INDISPONIVEL");
    assertEquals(a.diario.obter(env.evento_uuid)?.fase, "EXECUTADO");
    const pend = a.diario.retornosPendentes(CONECTOR);
    assert(pend.length >= 1);
    a.dfp.falhas.length = 0;
    a.relogio.ms = Date.now() + 600_000 - 300_000; // a próxima tentativa do retorno venceu (e o relógio segue na janela)
    a.dfp.agora = () => Math.floor((a.relogio.ms ?? Date.now()) / 1000);
    await a.agente.cicloEcidade();
    const ret = a.dfp.retornos.filter((x) => x.em_resposta_a === env.evento_uuid);
    assertEquals(ret.length, 1);
    assertEquals(ret[0].evento_uuid, pend.find((p) => p.origem === env.evento_uuid)?.ru);
    assertEquals(a.diario.obter(env.evento_uuid)?.fase, "CONCLUIDO");
    assertEquals(a.ec.chamadas.filter((c) => c.funcao === "fc_implantar_documento").length, 1, "o e-Cidade não é chamado de novo");
  } finally {
    await a.fechar();
  }
});

Deno.test("retorno recusado pelo DFP por contrato (400) não é reenviado em laço: fica bloqueado no diário e o evento conclui", async () => {
  const a = await ambienteUnidade();
  try {
    const env = envelopeExemplo("auto.definitivo", { doc: "b1" });
    a.dfp.fila.push(env);
    let n = 0;
    a.dfp.resultadoRetorno = (r) => {
      if (r.em_resposta_a !== env.evento_uuid) return {};
      n++;
      return {
        status: 400,
        corpo: { ok: false, codigo: "ESQUEMA_INVALIDO", erro: "x", detalhes: [{ caminho: "/dados/numpre", mensagem: "deve ser inteiro" }] },
      };
    };
    await a.agente.cicloEcidade();
    await a.agente.cicloEcidade();
    await a.agente.cicloEcidade();
    assertEquals(n, 1, "uma tentativa só");
    assertEquals(a.diario.retornosPendentes(CONECTOR).filter((x) => x.origem === env.evento_uuid), []);
    assertEquals(a.diario.obter(env.evento_uuid)?.fase, "CONCLUIDO");
    assert(a.linhas.some((l) => l.includes("retorno recusado pelo DFP") && l.includes("/dados/numpre")), "motivo (caminho do esquema) no log");
  } finally {
    await a.fechar();
  }
});

Deno.test("E18: recusa do retorno (400/403/413) SEM a assinatura do DFP — proxy, WAF ou gateway no caminho — não descarta o retorno: fica pendente e é reenviado", async () => {
  for (const [status, codigo] of [[400, "ESQUEMA_INVALIDO"], [413, "CORPO_GRANDE_DEMAIS"], [403, "PROIBIDO"]] as const) {
    const a = await ambienteUnidade();
    try {
      const env = envelopeExemplo("auto.definitivo", { doc: `na${status}` });
      a.dfp.fila.push(env);
      let n = 0;
      a.dfp.resultadoRetorno = (r) => {
        if (r.em_resposta_a !== env.evento_uuid) return {};
        n++;
        // só a 1ª resposta é "de um intermediário" (página de erro sem a assinatura do DFP); depois o DFP responde 200 assinado
        return n === 1 ? { status, corpo: { ok: false, codigo, erro: "página de erro do proxy" } } : {};
      };
      a.dfp.falhas.push({ rota: "/integracao-retorno", vezes: 50, semAssinatura: true });
      const r1 = await a.agente.cicloEcidade();
      assertEquals(n, 1);
      assert(r1.falhaDfp, "a falha aparece no resumo do ciclo");
      const pend = a.diario.retornosPendentes(CONECTOR).filter((x) => x.origem === env.evento_uuid);
      assertEquals(pend.length, 1, `HTTP ${status} sem assinatura: o retorno do lançamento continua pendente`);
      assertEquals(a.diario.obter(env.evento_uuid)?.fase, "EXECUTADO", "o evento não conclui sem o DFP receber o retorno");
      assert(a.linhas.some((l) => l.includes("RESPOSTA_NAO_ASSINADA") && l.includes("continua pendente")), "alerta no log");
      assert(!a.linhas.some((l) => l.includes("não será reenviado")));
      a.dfp.falhas.length = 0;
      a.relogio.ms = Date.now() + 300_000; // a próxima tentativa venceu (e o relógio segue na janela)
      a.dfp.agora = () => Math.floor((a.relogio.ms ?? Date.now()) / 1000);
      await a.agente.cicloEcidade();
      const ret = a.dfp.retornos.filter((x) => x.em_resposta_a === env.evento_uuid);
      assertEquals([n, ret.length, ret[0]?.evento_uuid], [2, 1, pend[0].ru], "o MESMO retorno foi entregue na tentativa seguinte");
      assertEquals(a.diario.obter(env.evento_uuid)?.fase, "CONCLUIDO");
      assertEquals(a.ec.chamadas.filter((c) => c.funcao === "fc_implantar_documento").length, 1, "o e-Cidade não é chamado de novo");
    } finally {
      await a.fechar();
    }
  }
});

Deno.test("e-Cidade fora: o agente NÃO puxa eventos; depois de 15 min avisa o DFP (diagnóstico ECIDADE_INACESSIVEL); ao voltar manda diagnóstico novo", async () => {
  const a = await ambienteUnidade();
  try {
    a.ec.saudavelOk = false;
    a.dfp.fila.push(envelopeExemplo("auto.definitivo", { doc: "f1" }));
    let r = await a.agente.cicloEcidade();
    assertEquals([r.puxados, r.ecidadeInacessivel], [0, true]);
    assertFalse(a.dfp.pedidos.some((p) => p.rota === "/integracao-fila/pull"), "nada reservado no DFP com o e-Cidade fora");
    a.relogio.ms = Date.now() + 16 * 60_000;
    a.dfp.agora = () => Math.floor((a.relogio.ms ?? Date.now()) / 1000);
    r = await a.agente.cicloEcidade();
    const d = a.dfp.retornos.find((x) => x.evento === "ecidade.diagnostico");
    assertEquals([d?.dados.ok, d?.dados.falhas, d?.em_resposta_a], [false, ["ECIDADE_INACESSIVEL"], null]);
    a.ec.saudavelOk = true;
    r = await a.agente.cicloEcidade();
    assertEquals(r.puxados, 1);
    const ds = a.dfp.retornos.filter((x) => x.evento === "ecidade.diagnostico");
    assertEquals(ds.at(-1)?.dados.ok, true, "voltou: diagnóstico sem falhas destrava o DFP");
  } finally {
    await a.fechar();
  }
});

Deno.test("§6.7/§6.10 funções oficiais do e-Cidade mudaram: lançamentos ADIADOS (1 h) e diagnóstico ao DFP; lido e simulação seguem; chegou ao DFP → liberado", async () => {
  const a = await ambienteUnidade();
  try {
    a.dfp.fila.push(envelopeExemplo("ecidade.situacao_solicitada"));
    await a.agente.cicloEcidade(); // diagnóstico inicial: guarda a base
    a.ec.fingerprints["fc_geraarrecad(integer,integer,boolean,integer,boolean)"] = "b".repeat(64);
    await a.agente.agendarDiagnostico();
    const def = envelopeExemplo("auto.definitivo", { doc: "fp1" });
    const sim = envelopeExemplo("auto.simular", { doc: "fp2" });
    a.dfp.falhas.push({ rota: "/integracao-retorno", vezes: 1, status: 503 }); // o diagnóstico não chega nesta volta
    a.dfp.fila.push(def, sim);
    await a.agente.cicloEcidade();
    const ack = a.dfp.acks.find((x) => x.evento_uuid === def.evento_uuid);
    assertEquals([ack?.status, ack?.codigo, ack?.adiar_segundos], ["ADIAR", "FINGERPRINT_DIVERGENTE", 3600]);
    assertEquals(a.dfp.acks.find((x) => x.evento_uuid === sim.evento_uuid)?.status, "ENTREGUE", "simulação não grava: segue");
    assertFalse(a.ec.chamadas.some((c) => c.funcao === "fc_implantar_documento" && c.arg.evento_uuid === def.evento_uuid));
    assert(a.agente.escritaSuspensa());
    // o diagnóstico chega ao DFP: a partir daí a trava é a do DFP (bloqueio até a aprovação)
    a.relogio.ms = Date.now() + 120_000;
    await a.agente.cicloEcidade();
    const diag = a.dfp.retornos.filter((x) => x.evento === "ecidade.diagnostico").at(-1);
    assert(JSON.stringify(diag?.dados.avisos).includes("FINGERPRINT_ALTERADO"), JSON.stringify(diag?.dados.avisos));
    assertFalse(a.agente.escritaSuspensa());
  } finally {
    await a.fechar();
  }
});

Deno.test("erro transitório: novas tentativas LOCAIS com recuo (nada devolvido ao DFP); janela esgotada → rejeição NÃO definitiva com o código", async () => {
  const a = await ambienteUnidade({ extra: "" });
  try {
    const env = envelopeExemplo("auto.definitivo", { doc: "t1" });
    a.dfp.fila.push(env);
    a.ec.programado.push({ funcao: "fc_implantar_documento", erro: pgErro("40P01") });
    await a.agente.cicloEcidade();
    let e = a.diario.obter(env.evento_uuid)!;
    assertEquals([e.fase, e.codigo, e.tentativas], ["AGUARDANDO", "ECIDADE_INDISPONIVEL", 1]);
    assertFalse(a.dfp.retornos.some((x) => x.em_resposta_a === env.evento_uuid));
    assert(e.proxima_em! > Date.now() + 20_000, "recuo de pelo menos ~30 s");
    // antes do prazo não tenta de novo
    await a.agente.cicloEcidade();
    assertEquals(a.ec.chamadas.filter((c) => c.funcao === "fc_implantar_documento").length, 1);
    // 25 h depois, ainda falhando: devolve ao DFP a rejeição não definitiva
    a.ec.programado.push({ funcao: "fc_implantar_documento", erro: pgErro("08006") });
    a.relogio.ms = Date.now() + 25 * 3_600_000;
    a.dfp.agora = () => Math.floor((a.relogio.ms ?? Date.now()) / 1000);
    await a.agente.cicloEcidade();
    const rej = a.dfp.retornos.find((x) => x.em_resposta_a === env.evento_uuid)!;
    assertEquals([rej.evento, rej.dados.codigo, rej.dados.definitivo], ["ecidade.lancamento_rejeitado", "ECIDADE_INDISPONIVEL", false]);
    e = a.diario.obter(env.evento_uuid)!;
    assertEquals(e.fase, "CONCLUIDO");
  } finally {
    await a.fechar();
  }
});

Deno.test("queda depois do COMMIT: na volta o evento EXECUTANDO é reexecutado (idempotente: ja_existia, mesmo numpre) e respondido uma vez", async () => {
  const dir = await Deno.makeTempDir({ prefix: "dfp-agente-unid-queda-" });
  const ec = new ConexaoFalsa();
  const a = await ambienteUnidade({
    dir,
    ec,
    ganchos: {
      aposExecutar: () => {
        throw new QuedaSimulada();
      },
    },
  });
  const env = envelopeExemplo("auto.definitivo", { doc: "q1" });
  a.dfp.fila.push(env);
  await a.agente.cicloEcidade().catch((e) => assert(e instanceof QuedaSimulada));
  a.diario.fechar();
  const b = await ambienteUnidade({ dir, ec, dfp: a.dfp });
  try {
    assertEquals(b.diario.obter(env.evento_uuid)?.fase, "EXECUTANDO");
    await b.agente.cicloEcidade();
    const rets = a.dfp.retornos.filter((x) => x.em_resposta_a === env.evento_uuid);
    assertEquals(rets.length, 1);
    assertEquals([rets[0].dados.ja_existia, ec.lancados.size], [true, 1]);
  } finally {
    await b.fechar();
    await a.dfp.parar();
  }
});

Deno.test("varredura: a mesma mudança vista de novo (queda antes do COMMIT) gera o MESMO evento_uuid — o DFP descarta o repetido", async () => {
  const a = await ambienteUnidade();
  try {
    const linha = {
      evento: "ecidade.situacao_atualizada",
      tenant_id: "niteroi-rj",
      documento_id: "v1",
      versao: 1,
      numpre: 900001,
      versao_externa: 3,
      chave_idempotencia: "niteroi-rj:v1:ecidade.situacao:3",
      dados: { numpre: 900001, situacao: "PAGO", bloqueado: false, cadeia: [900001], avisos: [], pendencias: [] },
    };
    a.ec.varreduraPendente.push(structuredClone(linha));
    await a.agente.cicloEcidade();
    a.ec.varreduraPendente.push(structuredClone(linha));
    a.agente.agendarVarredura();
    await a.agente.cicloEcidade();
    const rs = a.dfp.retornos.filter((x) => x.evento === "ecidade.situacao_atualizada");
    assertEquals(rs.length, 1, "o diário não guarda duas vezes o mesmo retorno determinístico");
    assertEquals([rs[0].versao_externa, rs[0].entidade.id, rs[0].em_resposta_a, rs[0].chave_idempotencia], [3, "v1", null, linha.chave_idempotencia]);
  } finally {
    await a.fechar();
  }
});

Deno.test("laço: DFP fora → recuo (sem martelar); parar() termina o laço com o evento em andamento concluído", async () => {
  const a = await ambienteUnidade();
  try {
    await a.dfp.parar(); // DFP fora do ar
    const t0 = Date.now();
    const p = a.agente.executar();
    await new Promise((r) => setTimeout(r, 1500));
    const n = a.linhas.filter((l) => l.includes("falha ao falar com o DFP")).length;
    a.agente.parar();
    await p;
    assert(n >= 1 && n <= 3, `tentativas em 1,5 s com recuo: ${n}`);
    assert(Date.now() - t0 < 5000, "parar() acorda o laço");
  } finally {
    await a.fechar().catch(() => {});
  }
});

// ================================================================================================ DEFEITO-J-3 (ponta a ponta)
Deno.test("DEFEITO-J-3: todo ack leva a tentativa do envelope (número da entrega); na reentrega do mesmo evento o diário guarda a tentativa nova e o ack sai com ela", async () => {
  const a = await ambienteUnidade();
  try {
    const env = envelopeExemplo("auto.definitivo", { doc: "tj1", mudar: (e) => (e.tentativa = 3) });
    const fora = envelopeExemplo("auto.definitivo", { doc: "tj2", mudar: (e) => ((e.tentativa = 5), (e.dados.sujeito_passivo.email = "x@exemplo.test")) });
    a.dfp.fila.push(env, fora);
    a.ec.programado.push({ funcao: "fc_implantar_documento", erro: pgErro("40P01") }); // erro transitório: fica no diário (AGUARDANDO)
    await a.agente.cicloEcidade();
    const acks1 = a.dfp.acks.filter((x) => x.evento_uuid === env.evento_uuid);
    assertEquals(acks1.map((x) => `${x.status}:${x.tentativa}`), ["ENTREGUE:3"]);
    assertEquals(a.dfp.acks.find((x) => x.evento_uuid === fora.evento_uuid)?.tentativa, 5, "a recusa (fora do contrato) também leva a tentativa");
    assertEquals([a.diario.obter(env.evento_uuid)?.fase, a.diario.obter(env.evento_uuid)?.tentativa_dfp], ["AGUARDANDO", 3]);
    // 27 h depois o DFP reentrega o MESMO evento (E11): nova reserva, tentativa 4 — o ack precisa ser desta entrega
    env.tentativa = 4;
    a.dfp.status.set(env.evento_uuid, "PENDENTE");
    await a.agente.cicloEcidade();
    const acks2 = a.dfp.acks.filter((x) => x.evento_uuid === env.evento_uuid);
    assertEquals(acks2.map((x) => `${x.status}:${x.tentativa}`), ["ENTREGUE:3", "ENTREGUE:4"]);
    assertEquals(a.diario.obter(env.evento_uuid)?.tentativa_dfp, 4);
    assertEquals(a.dfp.status.get(env.evento_uuid), "ENTREGUE", "o DFP aceitou o ack da entrega atual");
  } finally {
    await a.fechar();
  }
});

Deno.test("DEFEITO-J-3: ack de entrega vencida (a reserva venceu e outro agente recebeu o evento) volta IGNORADO/ENTREGA_VENCIDA e este agente NÃO executa", async () => {
  const a = await ambienteUnidade();
  try {
    const env = envelopeExemplo("auto.definitivo", { doc: "tj3", mudar: (e) => (e.tentativa = 1) });
    a.dfp.fila.push(env);
    // este agente demorou (VM pausada): quando o ack chega, o DFP já entregou o evento de novo a outro agente (tentativa 2)
    a.dfp.aoReceberAck = (itens) => {
      if (itens.some((i: J) => i.evento_uuid === env.evento_uuid)) a.dfp.tentativas.set(env.evento_uuid, 2);
    };
    const r = await a.agente.cicloEcidade();
    assertEquals([r.puxados, r.executados], [1, 0]);
    assertFalse(a.ec.chamadas.some((c) => c.funcao === "fc_implantar_documento"), "o e-Cidade não é chamado");
    const e = a.diario.obter(env.evento_uuid)!;
    assertEquals([e.fase, e.codigo], ["DESCARTADO", "ACK_IGNORADO"]);
    assert(a.linhas.some((l) => l.includes('"codigo":"ENTREGA_VENCIDA"') && l.includes(env.evento_uuid)), "log diz por quê");
  } finally {
    await a.fechar();
  }
});

Deno.test("DEFEITO-J-3: só ENTREGUE autoriza executar; JA_REGISTRADO serve ao e-Cidade (idempotente) e à leitura do SEI, NUNCA à escrita no SEI", () => {
  const ec = { sistema: "ECIDADE", evento: "auto.definitivo" };
  for (const ev of ["sei.documento_registrar", "sei.andamento_lancar", "sei.processo_enviar", "sei.processo_concluir"]) {
    assert(ackAutorizaExecucao("ENTREGUE", { sistema: "SEI", evento: ev }), ev);
    assertFalse(ackAutorizaExecucao("JA_REGISTRADO", { sistema: "SEI", evento: ev }), `${ev}: escrita no SEI não executa com JA_REGISTRADO`);
  }
  assert(ackAutorizaExecucao("JA_REGISTRADO", ec));
  assert(ackAutorizaExecucao("JA_REGISTRADO", { sistema: "SEI", evento: "sei.processo_verificar" }));
  for (const r of ["IGNORADO", "NAO_ENCONTRADO", "INVALIDO", undefined]) {
    assertFalse(ackAutorizaExecucao(r, ec), String(r));
    assertFalse(ackAutorizaExecucao(r, { sistema: "SEI", evento: "sei.documento_registrar" }), String(r));
  }
  assertEquals([tentativaDe({ tentativa: 7 }), tentativaDe({ tentativa: "7" }), tentativaDe({}), tentativaDe(null)], [7, 0, 0, 0]);
});
