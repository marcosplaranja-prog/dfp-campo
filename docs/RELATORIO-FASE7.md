# Fase 7 — Relatório do checklist ponta a ponta

Data: 30/11/2026 · Versão publicada: **2.9.1** (https://dfp-demo.pages.dev) · Supabase de demonstração `uzvcibmiuaocljzdldti`.
Todos os dados usados são **fictícios** (Niterói e São Paulo de demonstração). Nenhuma senha aparece neste relatório.

Há dois níveis de prova:

- **Local** (banco PostgreSQL 16 de teste + app servido localmente): `supabase/tests/rodar_testes.sh` e `tests/e2e/run_*.py`.
- **Nuvem real** (app publicado ligado ao Supabase de demonstração, contas fictícias): roteiros novos em `tests/nuvem/`.
  As senhas são lidas do arquivo local `ACESSOS-DEMO.CONFIDENCIAL.txt`, que nunca vai para o git.

| # | Item | Como foi provado | Resultado |
|---|------|------------------|-----------|
| 1 | Planos e Niterói em Personalizado (Sem Cobrança) | `checklist_planos.py` (API real) + `checklist_tela.py` (tela real) | ✅ |
| 2 | Multi-fiscalizações e legislação por área | cockpit (caminho do admin da plataforma) + `checklist_legislacao.py` | ✅ |
| 3 | Documentos (Termo/Notificação/Intimação/Auto) | e2e local (tela e PDF) + conferência do prompt publicado | ✅ |
| 4 | Sandbox mplaranja/cloud7, sem "Modo Teste" | `checklist_sandbox.py` (real) + e2e local (contagem no banco) | ✅ |
| 5 | Demandas por Fiscal e Férias/CI | e2e local (fases 4 e 6) + API real + CI real emitida | ✅ |
| 6 | Celular 390x844 e computador 1440x900 | `checklist_tela.py`: 3 perfis × 2 telas × todas as abas | ✅ |
| 7 | Commit final | `chore(fase-7)` | ✅ |

## 1. Planos, direitos e bloqueio real

**Niterói** está em *Personalizado (Sem Cobrança)* com os **12 módulos** ativos (origem "personalizado"): `checklist_planos.py --municipio niteroi --esperado todos` → 0 divergências.

> **Nota (2.14.0):** o catálogo passou de 12 para **14 módulos** (Integração e-Cidade e Integração SEI, no plano Enterprise). As contagens deste relatório são as de 30/11/2026. O conjunto `todos` de `tests/nuvem/checklist_planos.py` já lista os 14 (inclui `integracao_ecidade` e `integracao_sei`). Antes de refazer o checklist depois da 2.14, rode de novo o arquivo do município (ou ligue os dois módulos em Plataforma → Módulos) — sem isso o roteiro acusa divergência.

**Troca de plano em São Paulo** (feita como administrador da plataforma, mesmo caminho e mesmas regras de RLS do cockpit; ficou na trilha `feature_audit_log`), conferida como fiscal, coordenador e admin de SP:

| Chamada real | Personalizado (12) | Gestão (5) | Essencial (1) |
|---|---|---|---|
| Direitos do usuário (`get_my_entitlements`) | 12 módulos | 5 módulos | só `campo_core` |
| Demandas do fiscal (núcleo) | 200 | 200 | 200 |
| Demandas por Fiscal (`dfp_painel_fiscais`) | 200 | 200 | **403** |
| Fila do portal / contencioso / custódia | 200 | **403** | **403** |
| Calendário de férias | 200 | **403** | **403** |
| RLS `dfp_ferias` (havia 1 pedido real) | 1 linha | **0 linhas** | **0 linhas** |
| Edge Function IA de enquadramento (`ler-documento`) | liberada¹ | liberada¹ | **403** |
| Edge Function busca de leis por IA (`leis-ia`) | liberada¹ | liberada¹ | **403** |
| Edge Function `ferias` | liberada | **403** | **403** |

¹ A trava do módulo deixa passar; a resposta é 503 "IA não configurada" porque o projeto de demonstração ainda não tem chave de IA nem `DFP_AMBIENTE=demonstracao` (ver Pendências).

**A tela segue o plano** (`checklist_tela.py`): no Essencial, coordenador e fiscal não veem Estatísticas, Demandas por Fiscal, Férias nem Pós-Campo; com todos os módulos, essas abas aparecem. No fim, São Paulo voltou para *Personalizado* com os 12 módulos (conferido de novo: 0 divergências).

## 2. Multi-fiscalizações e legislação

- **Posturas** continua padrão. Em Niterói foram ativadas **Obras**, **Meio Ambiente** e **Vigilância Sanitária**; **Tributos** foi cadastrada e **a ativação foi recusada pelo banco** (situação "a desenvolver").
- A barra de fiscalização mostra *Todas · Posturas · Obras · Meio Ambiente · Vigilância Sanitária · Tributos (Em breve / A desenvolver)*. Na 2.9.1 ela passou para **abaixo do menu**, com rótulos curtos (o nome completo fica no título).
- Legislação de Niterói: geral (1), Posturas (2), Obras (1), Meio Ambiente (1), com 1.034 artigos ativos.
- **Envio + fila de classificação** (`checklist_legislacao.py`, real): o admin municipal enviou uma lei **fictícia** específica de Vigilância Sanitária. A função `leis-ia` dividiu em 4 artigos, classificou (heurística, sem chave de IA) e pôs tudo **pendente de revisão**, vinculado à área. O Art. 2º saiu como "admite intimação, prazo 30 dias" e o Art. 3º como "autuação imediata". O fiscal **não via** os artigos pendentes; depois da aprovação passou a ver os 4. A lei de teste foi revogada e apagada (uma lei ativa só pode ser apagada depois de revogada).

## 3. Documentos fiscais

- **Tela e PDF**: `run_e2e.py` (41 verificações) e `run_fase3.py` (9, celular). Cobrem: Termo de Orientação e Notificação informativos (sem prazo), Intimação com prazo calculado e revistoria, Auto só nas hipóteses A/B validadas no servidor, PDF no modelo novo e gravação única.
- **Prompt da IA**: a versão de `ler-documento` publicada no Supabase é **idêntica** à do repositório e leva o bloco "Natureza jurídica dos documentos fiscais" na consulta legal e no enquadramento. Esse bloco diz: Notificação não cria obrigação, Intimação é a regra na 1ª vistoria e Auto só nas hipóteses A ou B.

## 4. Sandbox

- `checklist_sandbox.py` (real, celular): o login curto `mplaranja` entra no **AMBIENTE DE TESTES**. Fez ficha + intimação simulada (`TESTE-INT-0001`, selo de simulação) e "Resetar Simulação". Durante todo o fluxo saíram **3 requisições** ao Supabase (login e leituras) e **0 tentativas de gravação** (banco, armazenamento ou Edge Functions).
- `run_e2e.py` (local) compara a contagem de **todas** as tabelas antes e depois: idêntica.
- O pacote publicado **não tem nenhum resto** do antigo "Modo Teste". Na 2.9.1 saíram os últimos comentários no código e a frase do FAQ foi reescrita.

## 5. Demandas por Fiscal e Férias/CI

- Local: `run_fase4.py` (8) e `run_fase6.py` (8); banco: `09_testes_fase4.sql` e `11_testes_fase6.sql`. Cobrem fiscal→coordenador, coordenador→diretor, bloqueios, lotação, dupla assinatura, avisos D-1 (simulação) e destaques.
- Real: `dfp_painel_fiscais` responde ao coordenador. A **CI-2026-0001** (SP, fictícia) foi emitida com as duas assinaturas, o PDF foi guardado no servidor e o e-mail ficou SIMULADO. A função `ferias` foi republicada com o novo leiaute das caixas de assinatura.

## 6. Celular e computador

`checklist_tela.py` entra como **admin, coordenador e fiscal** de Niterói, em **390x844** e **1440x900**, e abre **todas as abas** de cada perfil (8, 7 e 5): **nenhuma rolagem lateral** e **0 erros de JavaScript**. As capturas ficam em `build/capturas-fase7/` (fora do git).

## Regressão completa (local)

Banco (suítes 01–11): todas passaram · e2e: 41 + 9 + 8 + 11 + 8 · cache offline: ok · `deno check` das funções: ok · testes da CI: 3.

## Pendências de configuração (painel do Supabase, sem código)

1. Authentication → URL Configuration → **Site URL** = `https://dfp-demo.pages.dev`.
2. Edge Functions → Secrets: **`DFP_ALLOWED_ORIGINS`** = `https://dfp-demo.pages.dev` e **`DFP_AMBIENTE`** = `demonstracao`. Com isso a IA e o e-mail simulados funcionam na demonstração. Para IA real, cadastre também `ANTHROPIC_API_KEY`.
3. Opcional: `RESEND_API_KEY`, `DFP_EMAIL_FROM` e `DFP_CRON_SECRET` para e-mails reais de férias e avisos.

## Como repetir

```bash
python3 tests/nuvem/checklist_planos.py --municipio niteroi --esperado todos
python3 tests/nuvem/checklist_legislacao.py --municipio niteroi --area vigilancia_sanitaria
DFP_CHROME=/opt/pw-browsers/chromium python3 tests/nuvem/checklist_sandbox.py
DFP_CHROME=/opt/pw-browsers/chromium python3 tests/nuvem/checklist_tela.py --municipio niteroi --esperado todos
```
Para repetir o teste de planos: troque o plano do município no cockpit e rode `checklist_planos.py --esperado essencial|gestao`. Antes de trocar, salve as personalizações e depois restaure.
