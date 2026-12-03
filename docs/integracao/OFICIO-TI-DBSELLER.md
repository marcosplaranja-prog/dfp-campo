# Minuta de ofício — TI do município e fornecedor do e-Cidade

> **Minuta.** Ajuste o cabeçalho, o número e os nomes antes de enviar. A seção 3 descreve vulnerabilidades do e-Cidade: **envie só à TI e ao fornecedor, com tratamento reservado; não publique.**

---

**Ofício nº ___/____ — [órgão da fiscalização]**

[Cidade], __ de ________ de ____.

**À** [Diretoria/Coordenação de Tecnologia da Informação do Município]
**Com cópia ao** fornecedor do sistema e-Cidade (contrato de suporte nº ____, se houver)

**Assunto:** integração do DFP Campo (fiscalização de posturas) com o e-Cidade — autorização, configuração e achados de segurança.

Senhor(a) Diretor(a),

1. A fiscalização de posturas usa o **DFP Campo** para lavrar autos de infração, registrar a ciência e acompanhar o processo administrativo. A versão 2.14 permite **lançar no e-Cidade a multa do auto que se tornou definitivo** e **receber de volta a situação da cobrança** (pago, parcelado, dívida ativa, CDA, execução fiscal). Hoje esse lançamento é feito à mão, com risco de erro, de duplicidade e de perda de prazo.

2. A integração foi desenhada para **não alterar o código do e-Cidade** e para **não abrir porta de entrada** na rede do município:
   - um programa pequeno (o **agente**) roda num servidor da prefeitura e só faz conexões de **saída**: HTTPS para o DFP e PostgreSQL para o banco do e-Cidade;
   - o banco do e-Cidade recebe um **esquema próprio** (`dfp_integracao`), instalado pelo DBA. Ele repete a sequência da tela oficial **Diversos › Inclusão** e chama as funções oficiais (`fc_geraarrecad`, `fc_statusdebitos`, `fc_calcula`);
   - o usuário de banco do agente **só executa** as funções desse esquema; não lê nem grava nenhuma tabela;
   - instituição, usuário, departamento, procedências, teto de valor e a trava de lançamento real são gravados **pelo DBA** e não podem ser alterados pelo DFP.

   Detalhes técnicos: `docs/INTEGRACAO-ECIDADE.md`. Roteiro de homologação: `docs/integracao/HOMOLOGACAO-ECIDADE.md`.

## 1. O que pedimos à TI do município

| # | Pedido | Por quê |
|---|---|---|
| 1 | **Autorização formal** para instalar o esquema `dfp_integracao` e criar os papéis `dfp_integracao_dono` (sem login, não superusuário) e `dfp_agente` (só `EXECUTE`) no banco do e-Cidade | O pacote grava débitos pelas funções oficiais; a aprovação do DBA e do gestor do sistema é necessária |
| 2 | **Servidor (VM ou contêiner) para o agente**: Linux x86-64, 512 MB de RAM, 200 MB de disco, NTP; saída HTTPS para o endereço do DFP e TCP 5432 até o PostgreSQL do e-Cidade | Nenhuma porta de entrada é necessária |
| 3 | No `pg_hba.conf`: `hostssl <banco> dfp_agente <IP do agente>/32 scram-sha-256` e certificado TLS do PostgreSQL verificável pelo agente | Conexão cifrada, só do servidor do agente |
| 4 | **Cópia recente do banco de produção** num servidor de homologação, e janela para testes de baixa bancária, inscrição em dívida e emissão de CDA | O aceite da integração é a homologação numa cópia **real** do município: o e-Cidade varia entre versões e instalações |
| 5 | Informar: versão do e-Cidade e última migração aplicada (`select max(migration) from public.migrations`); versão do PostgreSQL; codificação; `standard_conforming_strings`; se o módulo **Fiscalização novo** está em uso; se o e-Cidade é hospedado na prefeitura ou pelo fornecedor | Define a variante do pacote e se o agente alcança o banco |
| 6 | Em PostgreSQL 14 ou anterior, avaliar `revoke create on schema public from public` | Sem isso, qualquer papel pode criar objetos em `public` (risco de sequestro de nomes); o diagnóstico do pacote acusa |
| 7 | **Usuário técnico** ativo no e-Cidade (ex.: login `dfp.integracao`) e **departamento** da fiscalização | Vão para a sessão do e-Cidade e para a auditoria do lançamento |
| 8 | Com a Fazenda: **procedência de diversos dedicada** (tipo de débito do grupo DIVERSOS, `k03_tipo = 7`), com **receita exclusiva** da integração, **procedência da dívida não tributária** (`v03_tributaria = 2`) e, se a versão tiver, o vínculo em `caixa.vinculoreceitaprocedencia` | A inscrição em lote pega a primeira procedência da receita, e a procedência da dívida é escolhida por receita na tela de inscrição: receita compartilhada ou procedência tributária geram **CDA com natureza e fundamento errados** |
| 9 | Com a Fazenda: regra de juros e multa vigente para a receita (`tabrec.k02_codjm`, `tabrecregrasjm`), texto da forma de cálculo na CDA (`procedparag.v80_docmetcalculo`) e `pardiv.v04_imphistcda = 't'` | Requisitos do termo e da CDA (LEF, art. 2º, §5º, II, III, IV e VI) |
| 10 | Ponto focal técnico (DBA) e janela de manutenção para instalar o pacote em produção depois da ata | — |

## 2. O que pedimos ao fornecedor do e-Cidade (se houver contrato de suporte)

| # | Pedido | Por quê |
|---|---|---|
| 1 | **Aceite técnico** do pacote `agente/sql/dfp_integracao_ecidade.sql` (ou indicação de alternativa: plugin SOAP que chame as mesmas funções, ou rota REST própria) | O pacote usa as funções oficiais e não altera tabelas fora da sequência da tela; queremos a confirmação de quem mantém o sistema |
| 2 | Aviso prévio de atualizações que mudem `fc_geraarrecad`, `fc_statusdebitos`, `fc_calcula`, `fc_cgmcorreto`, os gatilhos de `caixa.arrecad` ou as tabelas `diversos`, `arrecad`, `cancdebitos*`, `divida`, `certid` | O pacote confere a impressão digital dessas funções e **suspende o lançamento** quando elas mudam, até nova homologação |
| 3 | Data prevista para o suporte a **CNPJ alfanumérico** (em vigor desde julho de 2026) | Hoje o pacote recusa CNPJ com letras (`CNPJ_ALFANUMERICO_SEM_SUPORTE_ECIDADE`) e o lançamento fica manual |
| 4 | Confirmar se a CDA usa `z01_nome` (40 caracteres) ou `z01_nomecomple` como nome do devedor | Nomes longos de pessoa jurídica podem sair cortados na CDA |
| 5 | Confirmar a semântica de `reciboregistra.k146_numpre` e de `recibobarpix` | O pacote recusa cancelar débito com boleto registrado ou PIX; a regra se apoia nessas tabelas |
| 6 | Tratar os achados de segurança da seção 3 | O DFP não usa esses canais, mas eles expõem o e-Cidade do município |

## 3. Achados de segurança no e-Cidade (tratamento reservado)

Encontrados na leitura do código público do e-Cidade (clone de referência, commit `84d153d`) durante o desenho da integração: S-1, S-2 e S-4 são os três achados do item **E19** da revisão cética de 01/12/2026; S-3 e S-5 a S-10 vêm dos levantamentos de API e de infraestrutura do mesmo estudo. **O DFP não usa nenhum destes canais.** Recomendamos verificar se a versão instalada no município tem os mesmos pontos e corrigir.

| # | Achado | Evidência (caminho no código do e-Cidade) | Risco | Recomendação |
|---|---|---|---|---|
| S-1 | O grupo de rotas `v4/api` roda só com o middleware `api` (limite de taxa, sessão e log), **sem autenticação** em parte das rotas | `app/Http/Kernel.php:58-64`; `RouteServiceProvider::mapApiRoutes` | Rotas sem login acessíveis a quem alcança o servidor | Exigir autenticação em todas as rotas que não sejam públicas por natureza |
| S-2 | Rotas de **dívida ativa** montadas sem `auth`, inclusive `POST lancamento-historico/dividas`, que **grava** histórico na dívida | `routes/api.php:187`; `routes/api/tributario/divida-ativa.php:11`; controlador sem autenticação em `LancamentoHistoricoController.php:42-120` | Alteração do histórico da dívida por quem não tem login | Proteger as rotas; bloquear no proxy reverso enquanto isso |
| S-3 | O mesmo serviço de histórico monta SQL por **interpolação de texto** | `app/Domain/Tributario/DividaAtiva/Services/LancamentoHistorico/DividasService.php:204-211` | **Injeção de SQL** | Usar parâmetros (bind) |
| S-4 | O `SessionMiddleware` monta a sessão com os parâmetros da requisição (`addFromRequest($request->all())`), que aceita `DB_instit`, `DB_coddepto`, `DB_id_usuario` e `DB_datausu` vindos do cliente | `src/Lib/Session/DefaultSession.php:200-225` | O usuário auditado e a instituição são **declarados por quem chama** | Derivar a sessão da credencial autenticada, nunca do corpo da requisição |
| S-5 | Segredo do cliente OAuth `9999999` publicado no repositório; ele também emite tokens `client_credentials` | `database/migrations/2020_01_24_152723_add_oauth_clients.php:23`; `config/application.default.php:169` | Token de aplicação válido para quem conhece o segredo público, inclusive para gravar CGM | Trocar o segredo ou revogar e recriar o cliente |
| S-6 | `APP_ENV=local` no `.env.example`, copiado sem troca pelo instalador; nesse modo a validação de senha do Passport aceita qualquer senha | `.env.example:2`; `docker/install.sh:38`; `Usuario.php:111-115` | Login sem senha válida | Garantir `APP_ENV=production` em produção |
| S-7 | `POST /v4/api/client/auth/usuario` gera token de usuário só com CPF/CNPJ | `routes/api/client/client.php`; `app/Domain/Client/Controllers/ClientController.php:17-35` | Acesso em nome de contribuinte sem credencial | Bloquear a rota se não for usada |
| S-8 | A inscrição em dívida interpola a observação do débito em SQL (com `standard_conforming_strings = off`, a barra invertida é escape) | `src/Tributario/Divida/ImportacaoDividaAtiva.php:524, 1483, 1569` | Texto de débito com `\'` quebra o lote de inscrição ou injeta SQL (injeção de segunda ordem) | Usar parâmetros. **O DFP já saneia** todo texto que grava (lista fechada de caracteres) |
| S-9 | Parâmetros do SOAP `consultar` e de repositórios (CGM, procedências) montados por concatenação | `getSituacaoGuia.xml:6`, `getReciboPago.xml:13`, `getCgm.xml:18`; `app/Domain/Patrimonial/Protocolo/Repository/CgmRepository.php:44-69`; `app/Domain/Tributario/Diversos/Repositories/ProcedenciaRepository.php:44-79` | Injeção de SQL | Usar parâmetros; restringir o SOAP por IP |
| S-10 | API V1 com vetor de inicialização fixo na cifra AES-CFB; SOAP roda como usuário administrador | `src/Configuracao/Api/Generator/HashGenerator.php:9-10`; `requisicao.webservice.php:47-69` | Cifra previsível; métodos sem autenticação com privilégio alto | Não usar a API V1; restringir o SOAP à rede interna e por IP |

**Consequência para a integração:** o canal REST de leitura citado em versões anteriores do desenho depende de rota sem autenticação (S-2). Por isso o DFP **não** o usa; a leitura da situação é feita pelo próprio pacote no banco. Se um dia for preciso ler pela API, será com credencial OAuth própria (`client_credentials`), nunca pela rota aberta.

## 4. Próximos passos propostos

1. Reunião técnica (TI, DBA, Fazenda, fiscalização) para os itens 1 a 10 da seção 1.
2. Instalação na **cópia de homologação** e execução do roteiro `docs/integracao/HOMOLOGACAO-ECIDADE.md`.
3. Ata de homologação (Fazenda, Procuradoria e TI) e instalação em produção.

Colocamo-nos à disposição.

Atenciosamente,

______________________________
[Nome] — [Cargo]
[Órgão da fiscalização]
