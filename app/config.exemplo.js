/* MODELO de config.js para uma prefeitura (produção ou homologação). Copie para config.js e ajuste.
 * Um config.js por publicação; produção e homologação usam projetos Supabase DIFERENTES.
 */
window.DFP_CONFIG = {
  supabaseUrl: 'https://SEU-PROJETO.supabase.co',     // ou https://api.dfp.SUAPREFEITURA.gov.br (servidor próprio)
  supabaseAnonKey: 'sb_publishable_SUA_CHAVE_PUBLICA',
  ambiente: 'producao',                               // 'producao' | 'homologacao' | 'demonstracao'
  tenantPadrao: 'niteroi-rj',                         // id do município em supabase/municipios/<id>.sql
  dominioEmail: 'fazenda.niteroi.rj.gov.br',          // e-mail institucional aceito no login
  validacaoBaseUrl: 'https://dfp.niteroi.rj.gov.br/', // domínio oficial impresso no QR Code
  baseJuridicaUrl: '',   // opcional: 'municipios/<id>/base-juridica.json'; vazio = vale o cadastro do município
  municipio: {
    nome_municipio: 'Niterói',
    identidade: {
      nome_app: 'DFP Campo', subtitulo: 'SMF / FIPO • Niterói',
      nome_departamento: 'Departamento de Fiscalização de Posturas', sigla_secretaria: 'SMF',
      brasao_url: 'municipios/niteroi-rj/brasao.png', brasao_alt: 'Prefeitura de Niterói — Secretaria da Fazenda'
    }
  },
  suporteChatUrl: '',                                // página do chatbot de suporte (aparece na tela de login); cada município pode ter a sua em Administração → Município
  iaAudio: false,                                    // true só se o servidor tiver GEMINI_API_KEY (ditado que preenche a ficha)
  versao: '2.14.5',
  libs: {},
  sri: {}
};
