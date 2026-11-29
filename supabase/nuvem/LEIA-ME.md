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
