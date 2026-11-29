// Certificados RAIZ confiáveis para conferir a cadeia das assinaturas digitais (formato PEM).
// NÃO edite à mão: gere com   bash scripts/instalar-raizes.sh <arquivos .crt/.cer/.pem baixados das fontes oficiais>
// (ICP-Brasil: repositório da AC Raiz do ITI; assinatura gov.br: cadeia da AC do Governo Federal).
// Também é possível informar raízes extras no segredo DFP_RAIZES_CONFIANCA_PEM (vários blocos PEM juntos).
// Vazio = a assinatura é conferida (integridade, cobertura, vínculo e assinante), mas a cadeia não.
export const RAIZES_CONFIANCA: { nome: string; sha256: string; pem: string }[] = [];
