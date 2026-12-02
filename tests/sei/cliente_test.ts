// Cliente SOAP do SEI: XML seguro (sem DTD/XXE, limites), serialização posicional pelo contrato, leitura de respostas
// (multiRef, Fault), classificação das falhas (ACESSO/NEGOCIO/INFRA × antes/sem resposta), segredo e dados pessoais fora dos
// logs, MD5 (RFC 1321) e datas no fuso do município. Porta 8821 (8829 = porta sem servidor).
import { assert, assertEquals, assertMatch, assertNotMatch, assertThrows } from "jsr:@std/assert@1";
import { createHash } from "node:crypto";
import {
  baixarWsdl, ClienteSei, classificarFault, CONTRATO_REFERENCIA, dataSei, epochDeDataHoraSei, ErroSei, faseDaFalhaDeRede, isoComFuso, md5Hex, type RegistroChamada,
} from "../../supabase/functions/_shared/sei/mod.ts";
import { Md5 } from "../../supabase/functions/_shared/sei/md5.ts";
import { ErroXml, lerXml } from "../../supabase/functions/_shared/sei/xml_leitor.ts";
import { escaparXml, ErroSerializacao, lerPedidoSoap, lerRespostaSoap, montarFault, montarPedidoSoap, montarRespostaSoap } from "../../supabase/functions/_shared/sei/xml.ts";
import { CHAVE, cliente, comSimulador } from "./_apoio.ts";

const P = 8821;

Deno.test("MD5 (RFC 1321): vetores oficiais; incremental = de uma vez = node:crypto", () => {
  const v: [string, string][] = [["", "d41d8cd98f00b204e9800998ecf8427e"], ["a", "0cc175b9c0f1b6a831c399e269772661"], ["abc", "900150983cd24fb0d6963f7d28e17f72"],
    ["message digest", "f96b697d7cb7938d525a2f31aaf161d0"], ["abcdefghijklmnopqrstuvwxyz", "c3fcd3d76192e4007dfb496cca67e13b"],
    ["12345678901234567890123456789012345678901234567890123456789012345678901234567890", "57edf4a22be3c955ac49da2e2107b67a"]];
  for (const [t, h] of v) assertEquals(md5Hex(t), h);
  for (const n of [55, 56, 63, 64, 65, 1000, 70_001]) {
    const b = Uint8Array.from({ length: n }, (_, i) => (i * 7 + 3) & 0xff);
    const m = new Md5();
    for (let i = 0; i < n; i += 333) m.atualizar(b.subarray(i, i + 333));
    assertEquals(m.hex(), createHash("md5").update(b).digest("hex"));
  }
});

Deno.test("XML seguro: DTD/ENTITY (XXE, expansão) recusados; só as 5 entidades; limites de tamanho, profundidade e elementos; truncado recusado", () => {
  const xxe = `<?xml version="1.0"?><!DOCTYPE r [<!ENTITY x SYSTEM "file:///etc/passwd">]><r>&x;</r>`;
  assertThrows(() => lerXml(xxe), ErroXml, "DTD");
  const bomba = `<!DOCTYPE l [<!ENTITY a "aaaa"><!ENTITY b "&a;&a;&a;">]><l>&b;</l>`;
  assertThrows(() => lerXml(bomba), ErroXml);
  assertThrows(() => lerXml("<r>&nbsp;</r>"), ErroXml, "entidade não permitida");
  assertThrows(() => lerXml("<r>&#0;</r>"), ErroXml, "caractere inválido");
  assertEquals(lerXml("<r>&lt;&amp;&#233;&#x41;<![CDATA[<x>]]></r>").texto, "<&éA<x>");
  assertThrows(() => lerXml("<r>" + "x".repeat(100) + "</r>", { maxCaracteres: 50 }), ErroXml, "acima do limite");
  assertThrows(() => lerXml("<a>".repeat(70) + "</a>".repeat(70)), ErroXml, "profundidade");
  assertThrows(() => lerXml("<r>" + "<i/>".repeat(20) + "</r>", { maxElementos: 10 }), ErroXml, "elementos demais");
  assertThrows(() => lerXml("<r><a>texto</r>"), ErroXml);
  assertThrows(() => lerXml("<r><a>texto</a>"), ErroXml, "truncado");
  assertThrows(() => lerXml("<r/><s/>"), ErroXml);
  assertThrows(() => lerXml('<r a="1" a="2"/>'), ErroXml, "repetido");
});

Deno.test("escape: texto com marcação e controle não injeta partes; volta igual (sem os caracteres proibidos)", () => {
  const malicioso = `AI 1 </Especificacao><IdUnidade>999</IdUnidade> & "aspas" 'apóstrofo' \u0000\u0007 ]]> fim`;
  assertEquals(escaparXml("<&>\"'"), "&lt;&amp;&gt;&quot;&apos;");
  const xml = montarPedidoSoap("gerarProcedimento", {
    SiglaSistema: "DFP", IdentificacaoServico: "k", IdUnidade: "1",
    Procedimento: { IdTipoProcedimento: "100", Especificacao: malicioso, Assuntos: [], Interessados: [], Observacao: null, NivelAcesso: "0" },
  }, CONTRATO_REFERENCIA);
  const p = lerPedidoSoap(xml, CONTRATO_REFERENCIA);
  assertEquals(p.problemas, []);
  assertEquals((p.valores.Procedimento as Record<string, string>).Especificacao, malicioso.split("\u0000").join("").split("\u0007").join(""));
  assertEquals(p.valores.IdUnidade, "1");
});

Deno.test("serialização posicional: partes na ORDEM do WSDL qualquer que seja a ordem do objeto; todas presentes (xsi:nil); listas com arrayType", () => {
  const xml = montarPedidoSoap("lancarAndamento", {
    Atributos: [{ Nome: "DESCRICAO", Valor: "x", IdOrigem: "u" }], ProtocoloProcedimento: "NIT-1", IdUnidade: "1", IdTarefa: "65", SiglaSistema: "DFP", IdentificacaoServico: "k",
  }, CONTRATO_REFERENCIA);
  const ordem = [...xml.matchAll(/<(SiglaSistema|IdentificacaoServico|IdUnidade|ProtocoloProcedimento|IdTarefa|IdTarefaModulo|Atributos)[ >\/]/g)].map((m) => m[1]);
  assertEquals(ordem, ["SiglaSistema", "IdentificacaoServico", "IdUnidade", "ProtocoloProcedimento", "IdTarefa", "IdTarefaModulo", "Atributos"]);
  assertMatch(xml, /<IdTarefaModulo xsi:nil="true"\/>/);
  assertMatch(xml, /<Atributos SOAP-ENC:arrayType="sei:AtributoAndamento\[1\]" xsi:type="sei:ArrayOfAtributoAndamento"><item xsi:type="sei:AtributoAndamento">/);
  assertMatch(xml, /<sei:lancarAndamento soapenv:encodingStyle="http:\/\/schemas\.xmlsoap\.org\/soap\/encoding\/">/);
  assertThrows(() => montarPedidoSoap("lancarAndamento", { ParteInventada: "x" }, CONTRATO_REFERENCIA), ErroSerializacao, "não declarada");
  assertThrows(() => montarPedidoSoap("incluirDocumento", { Documento: { Tipo: "R", IdSerie: "1", SinAssinado: "S" } }, CONTRATO_REFERENCIA), ErroSerializacao, "não declarado");
  assertThrows(() => montarPedidoSoap("operacaoQueNaoExiste", {}, CONTRATO_REFERENCIA), ErroSerializacao);
  const vazio = montarPedidoSoap("listarAndamentos", { Tarefas: ["2", "13"] }, CONTRATO_REFERENCIA);
  assertMatch(vazio, /<Andamentos SOAP-ENC:arrayType="xsd:string\[0\]" xsi:type="sei:ArrayOfIdAndamentos"><\/Andamentos>/);
  assertMatch(vazio, /<Tarefas SOAP-ENC:arrayType="xsd:string\[2\]" xsi:type="sei:ArrayOfIdTarefas"><item xsi:type="xsd:string">2<\/item>/);
});

Deno.test("resposta: multiRef (href/id) resolvido; Fault com detalhe; resposta de outra operação recusada", () => {
  const multi = `<SOAP-ENV:Envelope xmlns:SOAP-ENV="http://schemas.xmlsoap.org/soap/envelope/" xmlns:ns1="Sei"><SOAP-ENV:Body>
    <ns1:listarUnidadesResponse><parametros><item href="#r1"/><item href="#r1"/></parametros></ns1:listarUnidadesResponse>
    <multiRef id="r1"><IdUnidade>7</IdUnidade><Sigla>NIT/X</Sigla><Descricao>Unidade X</Descricao></multiRef></SOAP-ENV:Body></SOAP-ENV:Envelope>`;
  const r = lerRespostaSoap(multi, "listarUnidades", CONTRATO_REFERENCIA);
  assertEquals((r.partes!.parametros as Record<string, string>[]).map((u) => u.Sigla), ["NIT/X", "NIT/X"]);
  const f = lerRespostaSoap(montarFault("SOAP-ENV:Client", "Processo não encontrado."), "consultarProcedimento", CONTRATO_REFERENCIA);
  assertEquals([f.fault?.mensagem, f.fault?.detalhe.infra_tipo_excecao], ["Processo não encontrado.", "INFRA_ERRO"]);
  const outra = montarRespostaSoap("concluirProcesso", { parametros: "1" }, CONTRATO_REFERENCIA);
  assertThrows(() => lerRespostaSoap(outra, "gerarProcedimento", CONTRATO_REFERENCIA), ErroXml, "resposta inesperada");
  const nil = lerRespostaSoap(montarRespostaSoap("listarAndamentos", { parametros: null }, CONTRATO_REFERENCIA), "listarAndamentos", CONTRATO_REFERENCIA);
  assertEquals(nil.partes!.parametros, []);
});

Deno.test("classificação dos Faults (padrões do SEI/MonteiroTI)", () => {
  assertEquals(classificarFault({ mensagem: 'Serviço "Pesquisa de Usuários" não foi liberado para o sistema Sistema Teste/ANPD.' }), "ACESSO");
  assertEquals(classificarFault({ mensagem: "Chave de acesso inválida para o serviço do sistema DFP." }), "ACESSO");
  assertEquals(classificarFault({ mensagem: "Acesso negado." }), "ACESSO");
  assertEquals(classificarFault({ mensagem: "Erro de conexão com o banco de dados." }), "INFRA");
  assertEquals(classificarFault({ mensagem: "Processo [X] não está aberto na unidade [Y]." }), "NEGOCIO");
  assertEquals(classificarFault({ codigo: "SOAP-ENV:Server", mensagem: "" }), "INFRA");
});

async function erroDe(p: Promise<unknown>): Promise<ErroSei> {
  try {
    await p;
  } catch (e) {
    if (e instanceof ErroSei) return e;
    throw e;
  }
  throw new Error("esperava ErroSei");
}

Deno.test("falhas pelo simulador: chave errada (ACESSO), infra, 502 (sem resposta: incerto na escrita), 503 (antes: repetível), tempo esgotado na leitura (repetível)", async () => {
  await comSimulador(P, async (a) => {
    const ok = cliente(a);
    const { protocolo } = a.sim.criarProcesso({});
    let e = await erroDe(cliente(a, { chave: "chave-ficticia-errada" }).chamar("listarUnidades", {}));
    assertEquals([e.classe, e.fase, e.incerto], ["ACESSO", "RESPOSTA", false]);
    a.sim.falhas.push({ operacao: "consultarProcedimento", tipo: "FAULT_INFRA", vezes: 1 });
    e = await erroDe(ok.chamar("consultarProcedimento", { IdUnidade: "110000001", ProtocoloProcedimento: protocolo }));
    assertEquals([e.classe, e.fase, e.repetivel], ["INFRA", "RESPOSTA", true]);
    a.sim.falhas.push({ operacao: "lancarAndamento", tipo: "HTTP_502", vezes: 1 });
    e = await erroDe(ok.chamar("lancarAndamento", { IdUnidade: "110000001", ProtocoloProcedimento: protocolo, IdTarefa: "65", Atributos: [{ Nome: "DESCRICAO", Valor: "x", IdOrigem: null }] }));
    assertEquals([e.classe, e.fase, e.incerto, e.extra.httpStatus], ["INFRA", "SEM_RESPOSTA", true, 502]);
    a.sim.falhas.push({ operacao: "lancarAndamento", tipo: "HTTP_503", vezes: 1 });
    e = await erroDe(ok.chamar("lancarAndamento", { IdUnidade: "110000001", ProtocoloProcedimento: protocolo, IdTarefa: "65", Atributos: [{ Nome: "DESCRICAO", Valor: "x", IdOrigem: null }] }));
    assertEquals([e.fase, e.incerto, e.repetivel], ["ANTES_DO_ENVIO", false, true]);
    a.sim.falhas.push({ operacao: "consultarProcedimento", tipo: "TIMEOUT_APOS_COMMIT", vezes: 1, atraso_ms: 1500 });
    e = await erroDe(cliente(a, { tempoLimiteMs: 300 }).chamar("consultarProcedimento", { IdUnidade: "110000001", ProtocoloProcedimento: protocolo }));
    assertEquals([e.fase, e.incerto, e.repetivel], ["SEM_RESPOSTA", false, true], "leitura sem resposta não é incerta: pode repetir");
    a.sim.falhas.push({ operacao: "consultarProcedimento", tipo: "TRUNCADA", vezes: 1 });
    e = await erroDe(ok.chamar("consultarProcedimento", { IdUnidade: "110000001", ProtocoloProcedimento: protocolo }));
    assertEquals([e.fase, e.classe], ["SEM_RESPOSTA", "INFRA"]);
    // sem servidor na porta: a conexão nem abriu → antes do envio
    const off = new ClienteSei({ urlWs: "http://127.0.0.1:8829/sei/ws/SeiWS.php", siglaSistema: "DFP", chaveAcesso: CHAVE, permitirHttp: true, tempoLimiteMs: 2000 });
    e = await erroDe(off.chamar("listarUnidades", {}));
    assertEquals([e.fase, e.repetivel], ["ANTES_DO_ENVIO", true]);
  });
});

Deno.test("segredo e dados pessoais: a chave nunca aparece em erro/log (mesmo se o SEI a ecoar); CPF/e-mail mascarados", async () => {
  await comSimulador(P, async (a) => {
    const logs: RegistroChamada[] = [];
    const c = cliente(a, { registrar: (r) => logs.push(r) });
    a.sim.falhas.push({ operacao: "listarUnidades", tipo: "FAULT_NEGOCIO", vezes: 1, mensagem: `Chave ${CHAVE} recusada para 529.982.247-25 (fulano@exemplo.test)` });
    const e = await erroDe(c.chamar("listarUnidades", {}));
    assertNotMatch(e.message + JSON.stringify(e.extra), new RegExp(CHAVE));
    assertMatch(e.message, /\[chave\]/);
    assertNotMatch(e.message, /529\.982\.247-25|fulano@/);
    await c.chamar("listarUnidades", {});
    assertEquals(logs.length, 2);
    assertNotMatch(JSON.stringify(logs), new RegExp(CHAVE));
    assertEquals(logs[1].resultado, "OK");
  });
});

Deno.test("transporte: só https (http só no simulador); URL com credenciais recusada; redirecionamento não seguido; resposta grande demais; resposta Latin-1", async () => {
  assertThrows(() => new ClienteSei({ urlWs: "http://sei.exemplo.test/sei/ws/SeiWS.php", siglaSistema: "DFP", chaveAcesso: "k" }), ErroSei, "https");
  assertThrows(() => new ClienteSei({ urlWs: "https://u:s@sei.exemplo.test/sei/ws/SeiWS.php", siglaSistema: "DFP", chaveAcesso: "k" }), ErroSei, "usuário");
  assertThrows(() => new ClienteSei({ urlWs: "https://sei.exemplo.test/sei/ws/SeiWS.php", siglaSistema: "DFP", chaveAcesso: "" }), ErroSei, "chave");
  let destino = "";
  const redir: typeof fetch = (_u, init) => {
    destino = String((init as RequestInit).redirect);
    return Promise.resolve(new Response(null, { status: 302, headers: { Location: "https://outro.exemplo.test/" } }));
  };
  let e = await erroDe(new ClienteSei({ urlWs: "https://sei.exemplo.test/sei/ws/SeiWS.php", siglaSistema: "DFP", chaveAcesso: "k", fetch: redir }).chamar("listarUnidades", {}));
  assertEquals([destino, e.fase, e.extra.httpStatus], ["manual", "RESPOSTA", 302]);
  const enorme: typeof fetch = () => Promise.resolve(new Response("<x>" + "a".repeat(5000) + "</x>", { status: 200 }));
  e = await erroDe(new ClienteSei({ urlWs: "https://sei.exemplo.test/sei/ws/SeiWS.php", siglaSistema: "DFP", chaveAcesso: "k", fetch: enorme, maxRespostaBytes: 1000 }).chamar("listarUnidades", {}));
  assertEquals(e.fase, "SEM_RESPOSTA");
  const xml = montarRespostaSoap("listarUnidades", { parametros: [{ IdUnidade: "1", Sigla: "NIT/AÇÃO", Descricao: "Fiscalização" }] }, CONTRATO_REFERENCIA)
    .replace('encoding="UTF-8"', 'encoding="ISO-8859-1"');
  const latin1 = Uint8Array.from([...xml].map((c) => c.charCodeAt(0)));
  const f: typeof fetch = () => Promise.resolve(new Response(latin1, { status: 200, headers: { "Content-Type": "text/xml; charset=ISO-8859-1" } }));
  const r = await new ClienteSei({ urlWs: "https://sei.exemplo.test/sei/ws/SeiWS.php", siglaSistema: "DFP", chaveAcesso: "k", fetch: f }).chamar("listarUnidades", {});
  assertEquals((r as Record<string, string>[])[0].Sigla, "NIT/AÇÃO");
});

Deno.test("datas no fuso do município: dd/mm/aaaa hh:mm:ss ↔ instante; ISO com deslocamento", () => {
  const t = epochDeDataHoraSei("01/12/2026 14:35:10", "America/Sao_Paulo")!;
  assertEquals(new Date(t).toISOString(), "2026-12-01T17:35:10.000Z");
  assertEquals(epochDeDataHoraSei("01/12/2026 14:35:10", -180), t);
  assertEquals(new Date(epochDeDataHoraSei("01/12/2026 14:35", "America/Manaus")!).toISOString(), "2026-12-01T18:35:00.000Z");
  assertEquals(epochDeDataHoraSei("31/02/2026", -180), null);
  assertEquals(isoComFuso(new Date("2026-12-01T17:35:10Z"), "America/Sao_Paulo"), "2026-12-01T14:35:10-03:00");
  assertEquals(dataSei(new Date("2026-12-02T02:00:00Z"), "America/Sao_Paulo"), "01/12/2026", "23h no município ainda é o dia 1º");
  assert(epochDeDataHoraSei("lixo", -180) === null);
});

// ------------------------------------------------------------------------------------------------ revisão da 2.14
Deno.test("fase da falha de rede: só o que falhou ao CONECTAR é 'antes do envio'; conexão fechada/reiniciada (inclusive TLS sem close_notify) é 'sem resposta'", () => {
  const antes = [
    "fetch failed ← error sending request for url (https://sei.exemplo.test/x): client error (Connect): tcp connect error: Connection refused (os error 111)",
    "error sending request: client error (Connect): dns error: failed to lookup address information: Name or service not known",
    "error sending request: client error (Connect): invalid peer certificate: UnknownIssuer",
    // falha durante o handshake TLS ainda é a fase de conexão: nada do pedido saiu
    "error sending request: client error (Connect): peer closed connection without sending TLS close_notify",
    "connect ECONNREFUSED 10.0.0.5:443", "getaddrinfo ENOTFOUND sei.exemplo.test", "No route to host (os error 113)",
  ];
  const depois = [
    "fetch failed ← peer closed connection without sending TLS close_notify: https://docs.rs/rustls/latest/rustls/manual/_03_howto/index.html#unexpected-eof",
    "error sending request for url (https://sei.exemplo.test/x): client error (SendRequest): connection closed before message completed",
    "error sending request: connection error: Connection reset by peer (os error 104)",
    "Broken pipe (os error 32)", "read ECONNRESET", "other side closed", "socket hang up", "connection error: unexpected end of file",
    "tls handshake eof", "erro de rede desconhecido", "",
  ];
  for (const m of antes) assertEquals(faseDaFalhaDeRede(m), "ANTES_DO_ENVIO", m);
  for (const m of depois) assertEquals(faseDaFalhaDeRede(m), "SEM_RESPOSTA", m);
});

Deno.test({
  name: "TLS: o servidor recebe o pedido INTEIRO e cai sem close_notify → escrita INCERTA (nunca 'antes do envio, pode repetir') — evita duplicar no SEI",
  // precisa do openssl (certificado e servidor TLS de teste) e de gravar num diretório temporário
  ignore: Deno.permissions.querySync({ name: "run", command: "openssl" }).state !== "granted" || Deno.permissions.querySync({ name: "write" }).state !== "granted",
  fn: async () => {
    const PORTA = 8851;
    const dir = await Deno.makeTempDir({ prefix: "dfp-sei-tls-" });
    let srv: Deno.ChildProcess | null = null;
    // deno-lint-ignore no-explicit-any
    let http: any = null;
    try {
      // certificado de servidor autoassinado (CA:FALSE) aceito só por este cliente de teste
      const gen = await new Deno.Command("openssl", {
        args: ["req", "-x509", "-newkey", "rsa:2048", "-nodes", "-keyout", `${dir}/k.pem`, "-out", `${dir}/c.pem`, "-days", "1", "-subj", "/CN=127.0.0.1",
          "-addext", "subjectAltName=IP:127.0.0.1", "-addext", "basicConstraints=critical,CA:FALSE"],
        stdout: "null", stderr: "null",
      }).output();
      assertEquals(gen.code, 0, "openssl req");
      srv = new Deno.Command("openssl", {
        args: ["s_server", "-accept", `127.0.0.1:${PORTA}`, "-cert", `${dir}/c.pem`, "-key", `${dir}/k.pem`, "-naccept", "1"],
        stdin: "piped", stdout: "piped", stderr: "null",
      }).spawn();
      // o s_server ecoa o que recebe: quando o envelope SOAP chega inteiro, o processo é morto (TCP fechado sem close_notify) —
      // é o PHP/proxy do SEI caindo DEPOIS de receber (e possivelmente gravar) o pedido
      let recebido = "";
      const processo = srv;
      let pronto: () => void = () => {};
      const abriu = new Promise<void>((ok) => (pronto = ok));
      const leitura = (async () => {
        const dec = new TextDecoder();
        for await (const parte of processo.stdout) {
          recebido += dec.decode(parte, { stream: true });
          if (recebido.includes("ACCEPT")) pronto(); // o s_server avisa quando a porta está aberta
          if (/<\/[A-Za-z0-9-]*:?Envelope>/.test(recebido)) {
            try { processo.kill("SIGKILL"); } catch { /* já saiu */ }
          }
        }
        pronto();
      })();
      await Promise.race([abriu, new Promise((r) => setTimeout(r, 5000))]);
      // deno-lint-ignore no-explicit-any
      http = (Deno as any).createHttpClient({ caCerts: [await Deno.readTextFile(`${dir}/c.pem`)] });
      const f: typeof fetch = (u, i) => fetch(u, { ...(i ?? {}), client: http } as RequestInit);
      const c = new ClienteSei({ urlWs: `https://127.0.0.1:${PORTA}/sei/ws/SeiWS.php`, siglaSistema: "DFP", chaveAcesso: CHAVE, tempoLimiteMs: 8000, fetch: f, redeInterna: true });
      const e = await erroDe(c.chamar("lancarAndamento", { IdUnidade: "110000001", ProtocoloProcedimento: "NIT-050133/000001/2026", IdTarefa: "65", Atributos: [{ Nome: "DESCRICAO", Valor: "x", IdOrigem: null }] }));
      await leitura.catch(() => {});
      assert(/lancarAndamento/.test(recebido) && /Envelope>/.test(recebido), "o servidor recebeu o pedido SOAP inteiro antes de cair");
      assertEquals([e.classe, e.fase, e.incerto, e.repetivel], ["INFRA", "SEM_RESPOSTA", true, false], e.message);
    } finally {
      try { http?.close(); } catch { /* */ }
      try { srv?.kill("SIGKILL"); } catch { /* já saiu */ }
      try { await srv?.stdin.close(); } catch { /* */ }
      await srv?.status.catch(() => {});
      await Deno.remove(dir, { recursive: true }).catch(() => {});
    }
  },
});

Deno.test("SSRF: url_ws/WSDL em endereço local, privado ou de metadados é recusado sem 'rede interna' (modo DIRETO na nuvem); o agente na intranet passa", async () => {
  const base = { siglaSistema: "DFP", chaveAcesso: "k" };
  for (const u of ["https://169.254.169.254/sei/ws/SeiWS.php", "https://10.0.0.5/sei/ws/SeiWS.php", "https://127.0.0.1/sei/ws/SeiWS.php", "https://localhost/sei/ws/SeiWS.php",
    "https://192.168.1.10/sei/ws/SeiWS.php", "https://[::1]/sei/ws/SeiWS.php", "https://sei.internal/sei/ws/SeiWS.php", "https://2130706433/sei/ws/SeiWS.php"]) {
    assertThrows(() => new ClienteSei({ ...base, urlWs: u, redeInterna: false }), ErroSei, "recusada", u);
    await assertRejeita(() => baixarWsdl(u + "?wsdl", { redeInterna: false, fetch: () => Promise.reject(new Error("não deveria chamar")) }), "recusado");
  }
  // rede interna liberada (agente PULL; servidor próprio): aceito — e o https continua obrigatório
  new ClienteSei({ ...base, urlWs: "https://10.0.0.5/sei/ws/SeiWS.php", redeInterna: true });
  assertThrows(() => new ClienteSei({ ...base, urlWs: "http://10.0.0.5/sei/ws/SeiWS.php", redeInterna: true }), ErroSei, "https");
  // endereço público passa
  new ClienteSei({ ...base, urlWs: "https://sei.exemplo.test/sei/ws/SeiWS.php", redeInterna: false });
});

async function assertRejeita(f: () => Promise<unknown>, contem: string): Promise<void> {
  try {
    await f();
  } catch (e) {
    assertMatch(String((e as Error).message), new RegExp(contem));
    return;
  }
  throw new Error("esperava erro: " + contem);
}

Deno.test("WSDL lido em fluxo com limite: resposta sem fim (ou enorme) é cortada no limite — a memória não cresce antes da recusa", async () => {
  let enviados = 0;
  const semFim: typeof fetch = () => {
    const corpo = new ReadableStream<Uint8Array>({
      pull(c) {
        enviados += 65536;
        c.enqueue(new Uint8Array(65536).fill(0x20));
        if (enviados > 64 * 1024 * 1024) c.close(); // 64 MiB: nunca deveria chegar aqui (o limite do teste é 1 MiB)
      },
    }, { highWaterMark: 0 });
    return Promise.resolve(new Response(corpo, { status: 200 }));
  };
  await assertRejeita(() => baixarWsdl("https://sei.exemplo.test/sei/ws/SeiWS.php?wsdl", { fetch: semFim, maxBytes: 1024 * 1024 }), "acima do limite");
  assert(enviados <= 1024 * 1024 + 4 * 65536, `leu ${enviados} bytes para um limite de 1 MiB`);
  // tamanho declarado acima do limite: recusado sem ler o corpo
  let lido = false;
  const declarado: typeof fetch = () =>
    Promise.resolve(new Response(new ReadableStream<Uint8Array>({ pull(c) { lido = true; c.enqueue(new Uint8Array(10)); c.close(); } }, { highWaterMark: 0 }), { status: 200, headers: { "content-length": String(200 * 1024 * 1024) } }));
  await assertRejeita(() => baixarWsdl("https://sei.exemplo.test/sei/ws/SeiWS.php?wsdl", { fetch: declarado }), "acima do limite \\(209715200 bytes\\)");
  assertEquals(lido, false);
  // dentro do limite: devolve o texto
  const ok: typeof fetch = () => Promise.resolve(new Response("<definitions/>", { status: 200 }));
  assertEquals(await baixarWsdl("https://sei.exemplo.test/sei/ws/SeiWS.php?wsdl", { fetch: ok }), "<definitions/>");
});
