/* Configuração por ambiente do DFP Campo v2.
 * Publique UM config.js por ambiente (produção e homologação usam projetos Supabase DIFERENTES).
 * A chave "publishable/anon" é pública por definição: a segurança está nas políticas RLS do banco.
 * Nunca coloque aqui a service_role key, a chave do Gemini ou a do provedor de e-mail.
 */
window.DFP_CONFIG = {
  supabaseUrl: 'https://SEU-PROJETO.supabase.co',
  supabaseAnonKey: 'sb_publishable_SUA_CHAVE_PUBLICA',
  ambiente: 'producao',                       // 'producao' | 'homologacao'
  tenantPadrao: 'niteroi-rj',
  dominioEmail: 'fazenda.niteroi.rj.gov.br',
  validacaoBaseUrl: 'https://dfp.niteroi.rj.gov.br/', // domínio oficial impresso no QR Code
  versao: '2.0.0',
  // Opcional: hospedar as bibliotecas no próprio domínio (recomendado) e/ou fixar SRI.
  // Gere com: node scripts/gerar-sri.mjs
  libs: {},
  sri: {}
};
