# Anexos do diagnóstico da Fase 0

- `BANCO-CATALOGO.md` — catálogo gerado do banco (tabelas, RLS, políticas, grants, funções). Regerar: `bash scripts/diagnostico/catalogo-banco.sh`.
- `auditoria-app/AUDITORIA-APP.md` — auditoria de qualidade do app (confiabilidade, prova de erros, usabilidade/acessibilidade, desempenho), com
  os roteiros de reprodução em `auditoria-app/scripts/`.
- `auditoria-retaguarda/AUDITORIA-RETAGUARDA-QA.md` — auditoria da retaguarda (validação, concorrência, isolamento, desempenho com volume,
  Edge Functions, operação) e da garantia de qualidade (cobertura, mutações, robustez dos testes, publicação), com as sondas em
  `auditoria-retaguarda/sondas/`.

Os roteiros foram escritos para o ambiente de auditoria (Postgres de teste local, portas e caminhos de trabalho próprios, dados fictícios). Eles
documentam **como** cada achado foi reproduzido e servem de base para virar testes automatizados nas próximas fases; não fazem parte do CI.
Caminhos citados nos relatórios como `$F/...` ou `scratchpad/...` se referem às pastas de trabalho da auditoria, que não estão no repositório.
