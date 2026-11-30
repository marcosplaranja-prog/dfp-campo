// Certificados RAIZ confiáveis para conferir a cadeia das assinaturas digitais (formato PEM), com a FAMÍLIA de cada um:
//   ICP   = ICP-Brasil (AC Raiz do ITI) — com a política ICP-Brasil no certificado, a assinatura é QUALIFICADA (Q3);
//   GOVBR = assinatura gov.br (AC Raiz do Governo Federal do Brasil) — assinatura AVANÇADA (A2).
// NÃO edite à mão: gere com   bash scripts/instalar-raizes.sh --familia ICP <raízes ICP-Brasil> --familia GOVBR <raiz gov.br>
// (ICP-Brasil: repositório da AC Raiz do ITI; assinatura gov.br: cadeia da AC do Governo Federal).
// Também é possível informar raízes extras nos segredos DFP_RAIZES_ICP_PEM / DFP_RAIZES_GOVBR_PEM (vários blocos PEM juntos)
// ou em DFP_RAIZES_CONFIANCA_PEM (família deduzida pelo nome: "Governo Federal" → GOVBR; demais → ICP).
// Vazio = a assinatura é conferida (integridade, cobertura, vínculo e assinante), mas a cadeia não (e o nível só é
// reconhecido no município de demonstração).
export const RAIZES_CONFIANCA: { nome: string; sha256: string; familia: "ICP" | "GOVBR"; pem: string }[] = [];
