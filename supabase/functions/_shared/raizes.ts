// Raízes de confiança efetivas (arquivo gerado + segredos), já rotuladas por família (ICP-Brasil × gov.br).
import { raizesRotuladas, type RaizRotulada } from "./assinatura_pdf.ts";
import { RAIZES_CONFIANCA } from "./raizes_confianca.ts";

export function raizesConfiguradas(): RaizRotulada[] {
  const env = (n: string) => Deno.env.get(n) ?? "";
  return raizesRotuladas([
    ...RAIZES_CONFIANCA.map((r) => ({ pem: r.pem, familia: r.familia, nome: r.nome })),
    ...(env("DFP_RAIZES_ICP_PEM") ? [{ pem: env("DFP_RAIZES_ICP_PEM"), familia: "ICP" as const }] : []),
    ...(env("DFP_RAIZES_GOVBR_PEM") ? [{ pem: env("DFP_RAIZES_GOVBR_PEM"), familia: "GOVBR" as const }] : []),
    ...(env("DFP_RAIZES_CONFIANCA_PEM") ? [env("DFP_RAIZES_CONFIANCA_PEM")] : []),
  ]);
}
