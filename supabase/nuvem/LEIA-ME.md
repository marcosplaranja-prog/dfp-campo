# Reaproveitar um projeto Supabase da v1 para a demonstração da v2.1 (pelo SQL Editor)

Use quando o projeto antigo tem **só dados de teste** e o conector do Claude não tem acesso a ele.
No painel do projeto: **SQL Editor → New query**, cole o arquivo inteiro e clique em **Run**, um de cada vez, nesta ordem.

| Passo | Arquivo | O que faz |
|---|---|---|
| 1 | `supabase/nuvem/1-inventario.sql` | só leitura: tabelas com nº de linhas, funções, buckets e logins. **Confira que nada é real** |
| 2 | `supabase/nuvem/2-apagar-v1.sql` | **irreversível**: apaga tabelas, funções e logins de teste da v1 e fecha o bucket `dfp_despachos` |
| — | painel → Storage → `dfp_despachos` | selecione todos os arquivos → Delete; depois apague o bucket (o Supabase não deixa apagar arquivos por SQL) |
| — | painel → Edge Functions | apague as funções antigas da v1 que **não** se chamem `ler-documento`, `validar-documento` ou `despachar-webhooks` |
| 3 | `build/3-instalar-v2.1-demo.sql` (gere com `bash scripts/montar-sql.sh demo-nuvem`) | instala a v2.1 + município de demonstração; o resultado final é a lista de **logins e senhas aleatórias**: copie para um cofre de senhas, nunca para a documentação |

Depois: funções e segredos (`docs/PASSO-A-PASSO-PROTOTIPO.md` §2.4), configuração do login (§2.3) e publicação do app
com `bash scripts/preparar-publicacao.sh`. Se a v1 usava alguma chave (Gemini, e-mail, HMAC), **gere chaves novas** — as antigas
podem ter ficado expostas no navegador na v1.

## Demonstração com Niterói e São Paulo (dados fictícios)

Depois das migrações até a Fase 3, num projeto **só de demonstração**:

| Passo | Arquivo | O que faz |
|---|---|---|
| 1 | `supabase/municipios/niteroi-rj.sql` | pacote público de Niterói (identidade, coordenações, tabela de valores) |
| 2 | `supabase/nuvem/demo-niteroi-sao-paulo.sql` | marca Niterói como demonstração, cria São Paulo (tabela de valores **fictícia**, sem base jurídica), 4 servidores e 4 fichas fictícias em cada um |
| 3 | `supabase/nuvem/usuario-sandbox.sql` | login de testes `mplaranja` (sandbox) em Niterói |
| 4 | consulta de `senhas-aleatorias-demo.sql`, trocando `s.tenant_id = 'demo'` por `s.tenant_id in ('niteroi-rj', 'sao-paulo-sp')` | senhas aleatórias dos logins fictícios: aparecem só no resultado, guarde num cofre |
| opcional | `python3 scripts/importar-base-juridica.py --municipio niteroi-rj` → rode o `.sql` gerado (1,2 MB) no SQL Editor ou com `psql` | leva a base jurídica de Niterói para as tabelas normativas (Central de Legislação, chips da hipótese B do auto) |

Os logins fictícios usam o domínio reservado `.test`: nenhum e-mail sai para endereço real.
