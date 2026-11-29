// Testes do e-mail seguro (deno test --allow-env tests/email/)
import { emailValido, novoTokenConfirmacao, semControle, tokenFormatoValido, verificarAssinaturaSvix } from "../../supabase/functions/_shared/email_seguro.ts";

function esperar(c: boolean, m: string) { if (!c) throw new Error(m); }
const SEG = "whsec_c2VncmVkby1kZS10ZXN0ZS0zMi1ieXRlcy0xMjM0NTY=";
const CORPO = '{"type":"email.delivered","data":{"email_id":"e1"}}';
const SIG = "QJbLKIoK60OLrCoOKCJeKj1f6ue8q+LHWSlvsxKOycc="; // calculada à parte (Python hmac)

Deno.test("aviso do provedor: assinatura correta aceita; adulterada, antiga ou sem segredo recusada", async () => {
  esperar(await verificarAssinaturaSvix(SEG, "msg_abc", "1700000000", CORPO, `v1,${SIG}`, 1700000100), "válida");
  esperar(await verificarAssinaturaSvix(SEG, "msg_abc", "1700000000", CORPO, `v1,xxxx v1,${SIG}`, 1700000100), "várias assinaturas");
  esperar(!await verificarAssinaturaSvix(SEG, "msg_abc", "1700000000", CORPO.replace("delivered", "bounced"), `v1,${SIG}`, 1700000100), "corpo adulterado");
  esperar(!await verificarAssinaturaSvix(SEG, "msg_xyz", "1700000000", CORPO, `v1,${SIG}`, 1700000100), "id trocado");
  esperar(!await verificarAssinaturaSvix(SEG, "msg_abc", "1700000000", CORPO, `v1,${SIG}`, 1700000000 + 301), "repetição após 5 min");
  esperar(!await verificarAssinaturaSvix("", "msg_abc", "1700000000", CORPO, `v1,${SIG}`, 1700000100), "sem segredo");
  esperar(!await verificarAssinaturaSvix(SEG, "msg_abc", "1700000000", CORPO, `v2,${SIG}`, 1700000100), "versão desconhecida");
});

Deno.test("endereço: um só, sem injeção de cabeçalho", () => {
  for (const ok of ["contato@empresa.com.br", "joao.silva+fiscal@prefeitura.rj.gov.br"]) esperar(emailValido(ok), ok);
  for (const ruim of ["a@b", "x@y.c", "um@a.com,dois@b.com", "a@b.com\r\nBcc: c@d.com", "Nome <a@b.com>", ".a@b.com", "a..b@c.com", "a@-b.com", "a b@c.com"]) {
    esperar(!emailValido(ruim), ruim);
  }
});

Deno.test("assunto/cabeçalho sem quebras de linha nem caracteres de controle", () => {
  esperar(semControle("Bar\r\nBcc: x@y.com Z") === "Bar Bcc: x@y.com Z", semControle("Bar\r\nBcc: x@y.com Z"));
  esperar(semControle("a".repeat(500), 10).length === 10, "limite");
});

Deno.test("token de confirmação: 256 bits, formato fixo, só o hash vai ao banco", async () => {
  const a = await novoTokenConfirmacao(), b = await novoTokenConfirmacao();
  esperar(tokenFormatoValido(a.token) && a.token !== b.token && /^[0-9a-f]{64}$/.test(a.hash) && a.hash !== a.token, "token");
  esperar(!tokenFormatoValido("curto") && !tokenFormatoValido(a.token + "x"), "formato");
});
