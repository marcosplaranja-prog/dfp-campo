// Destinos de rede das chamadas que saem do DFP (webhooks e SEI no modo DIRETO): conferência do texto do endereço e da
// resolução DNS (SSRF). Sem rede: o resolvedor é um dublê.
import { assert, assertEquals } from "jsr:@std/assert@1";
import { enderecoPermitido, enderecoPermitidoResolvido, ipReservado } from "../../supabase/functions/_shared/integracao/rede.ts";

Deno.test("rede: IP local, privado, link-local (metadados da nuvem), CGNAT, multicast e os equivalentes IPv6 são reservados; público não", () => {
  for (const ip of ["127.0.0.1", "10.1.2.3", "172.16.0.1", "172.31.255.255", "192.168.0.10", "169.254.169.254", "100.64.0.1", "0.0.0.0", "224.0.0.1", "255.255.255.255",
    "::1", "::", "fd00::1", "fc00::1", "fe80::1", "::ffff:10.0.0.1", "::ffff:7f00:1", "[::1]", "64:ff9b::a00:1"]) {
    assert(ipReservado(ip) !== null, ip);
  }
  for (const ip of ["8.8.8.8", "200.160.2.3", "172.32.0.1", "100.128.0.1", "2001:4860:4860::8888", "::ffff:8.8.8.8"]) assertEquals(ipReservado(ip), null, ip);
});

Deno.test("rede: o endereço escrito como número (decimal, hexadecimal) ou com ponto final cai na mesma regra", () => {
  for (const u of ["https://2130706433/x", "https://0x7f000001/x", "https://127.1/x", "https://localhost./x", "https://servidor.internal./x", "https://017700000001/x"]) {
    assert(!enderecoPermitido(u, false).ok, u);
  }
  assert(enderecoPermitido("https://sei.prefeitura.exemplo.test/sei/ws/SeiWS.php", false).ok);
});

Deno.test("rede: nome público que RESOLVE para dentro é recusado; basta um endereço privado entre os devolvidos; rede interna liberada não consulta o DNS", async () => {
  const chamadas: string[] = [];
  const resolver = (mapa: Record<string, string[]>) => (nome: string, tipo: "A" | "AAAA") => {
    chamadas.push(`${nome}:${tipo}`);
    const r = mapa[`${nome}:${tipo}`];
    return r ? Promise.resolve(r) : Promise.reject(new Error("sem registro"));
  };
  const u = "https://parece-publico.exemplo.test/hook";
  assertEquals((await enderecoPermitidoResolvido(u, false, resolver({ "parece-publico.exemplo.test:A": ["127.0.0.1"] }))).ok, false);
  assertEquals((await enderecoPermitidoResolvido(u, false, resolver({ "parece-publico.exemplo.test:A": ["169.254.169.254"] }))).ok, false);
  assertEquals((await enderecoPermitidoResolvido(u, false, resolver({ "parece-publico.exemplo.test:A": ["200.160.2.3", "10.0.0.8"] }))).ok, false, "um privado entre vários");
  assertEquals((await enderecoPermitidoResolvido(u, false, resolver({ "parece-publico.exemplo.test:A": ["200.160.2.3"], "parece-publico.exemplo.test:AAAA": ["fd00::8"] }))).ok, false, "privado só no AAAA");
  const v = await enderecoPermitidoResolvido(u, false, resolver({ "parece-publico.exemplo.test:A": ["200.160.2.3"], "parece-publico.exemplo.test:AAAA": ["2001:db8:1::1"] }));
  assertEquals(v.ok, true);
  // nome que não resolve passa adiante (o fetch falha sozinho; nada é alcançado)
  assertEquals((await enderecoPermitidoResolvido(u, false, resolver({}))).ok, true);
  // o texto continua valendo antes do DNS; IP literal não consulta o DNS
  chamadas.length = 0;
  assertEquals((await enderecoPermitidoResolvido("https://10.0.0.5/x", false, resolver({}))).ok, false);
  assertEquals((await enderecoPermitidoResolvido("http://parece-publico.exemplo.test/x", false, resolver({}))).ok, false);
  assertEquals((await enderecoPermitidoResolvido("https://200.160.2.3/x", false, resolver({}))).ok, true);
  assertEquals(chamadas, []);
  // servidor próprio na rede da prefeitura (DFP_WEBHOOK_REDE_INTERNA=sim) e agente: sem consulta e sem recusa
  assertEquals((await enderecoPermitidoResolvido(u, true, resolver({ "parece-publico.exemplo.test:A": ["10.0.0.8"] }))).ok, true);
  assertEquals((await enderecoPermitidoResolvido("https://10.0.0.5/x", true, resolver({}))).ok, true);
  assertEquals(chamadas, []);
  // sem resolvedor no ambiente: vale a conferência do texto
  assertEquals((await enderecoPermitidoResolvido(u, false, null)).ok, true);
});
