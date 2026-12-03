/* Configuração por publicação do DFP Campo.
 * ESTE ARQUIVO aponta para o PROTÓTIPO LOCAL (supabase start). Para outros ambientes:
 *   - demonstração na nuvem / homologação / produção: copie config.exemplo.js, ou
 *   - servidor próprio (Docker): o config.js é GERADO a partir do .env (deploy/app/gerar-config.sh).
 * A chave "publishable/anon" é pública por definição: a segurança está nas políticas RLS do banco.
 * Nunca coloque aqui a service_role/secret key, a chave de IA ou a do provedor de e-mail.
 */
window.DFP_CONFIG = {
  supabaseUrl: 'http://127.0.0.1:54321',
  // chave anon PADRÃO do Supabase local (igual em todas as instalações do Supabase CLI; não é segredo)
  supabaseAnonKey: 'eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZS1kZW1vIiwicm9sZSI6ImFub24iLCJleHAiOjE5ODM4MTI5OTZ9.CRXP1A7WOeoJeXxjNni43kdQwgnWNReilDMblYTn_I0',
  ambiente: 'demonstracao',          // 'producao' | 'homologacao' | 'demonstracao'
  tenantPadrao: 'demo',
  dominioEmail: '',                  // vazio = aceita qualquer domínio (o banco ainda exige cadastro prévio)
  validacaoBaseUrl: '',              // vazio = usa o endereço desta página
  baseJuridicaUrl: '',               // vazio = vale o cadastro do município (tenants.settings.base_juridica_url)
  municipio: {                       // identidade exibida antes do login (depois vale o cadastro do banco)
    nome_municipio: 'Município de Demonstração',
    identidade: { nome_app: 'DFP Campo', subtitulo: 'DEMONSTRAÇÃO • dados fictícios', nome_departamento: 'Departamento de Fiscalização de Posturas' }
  },
  suporteChatUrl: '',
  iaAudio: false,
  versao: '2.14.1',
  libs: {},
  sri: {}
};
