// Teste de contrato de uma instância REAL do SEI (CRITICA S1, homologação H3): compara o WSDL da instância com o contrato
// de referência do DFP (SEI 5.x) e mostra a impressão digital que o "Testar e descobrir" gravará no conector.
// Uso (na rede que alcança o SEI, ou com o arquivo do WSDL entregue pela PRODERJ/SETD):
//   deno run --allow-read --allow-net ferramentas/sei-simulador/conferir_wsdl.ts https://<host>/sei/controlador_ws.php?servico=sei
//   deno run --allow-read ferramentas/sei-simulador/conferir_wsdl.ts wsdl-da-instancia.xml
// Sai com código 1 se o contrato divergir (o conector não ativa nos modos DIRETO/PULL). Não usa chave de acesso.
import { baixarWsdl, verificarContrato } from "../../supabase/functions/_shared/sei/mod.ts";

export async function conferir(origem: string): Promise<Record<string, unknown>> {
  const xml = /^https?:\/\//i.test(origem) ? await baixarWsdl(origem, { permitirHttp: /^http:\/\/(127\.0\.0\.1|localhost)[:/]/.test(origem) }) : await Deno.readTextFile(origem);
  const v = await verificarContrato(xml);
  return {
    origem, contrato_ok: v.contrato_ok, wsdl_sha256: v.wsdl_sha256, wsdl_sha256_completo: v.wsdl_sha256_completo, versao_sei: v.versao_sei,
    operacoes: Object.keys(v.contrato.operacoes).length, endereco: v.contrato.endereco, divergencias: v.divergencias, avisos: v.avisos,
  };
}

if (import.meta.main) {
  if (!Deno.args[0]) {
    console.error("uso: conferir_wsdl.ts <URL do WSDL | arquivo>");
    Deno.exit(2);
  }
  const r = await conferir(Deno.args[0]);
  console.log(JSON.stringify(r, null, 2));
  Deno.exit(r.contrato_ok ? 0 : 1);
}
