# Instalação em servidor próprio da prefeitura (Docker)

Para prefeituras que hospedam o sistema no **próprio datacenter**. O kit `deploy/` monta tudo com Docker:

- o **Supabase auto-hospedado oficial** (banco PostgreSQL, login, API, arquivos e funções), na versão fixada e testada `self-hosted/v0.8.5`;
- o **aplicativo** (nginx), com o `config.js` gerado a partir do `.env`;
- **HTTPS** opcional e automático (Caddy + Let's Encrypt), ou atrás do proxy que a prefeitura já tem;
- scripts de **1º administrador**, **backup**, **atualização** e **webhooks**.

> Testado de ponta a ponta no desenvolvimento: instalação, segunda execução (idempotente), login, RLS, app no navegador, 1º administrador, backup e restauração.

## 1. Requisitos

| Item | Mínimo | Recomendado |
|---|---|---|
| Sistema | Linux x86_64 (Ubuntu 22.04/24.04, Debian 12, RHEL 9) | idem |
| CPU / RAM | 4 vCPU / 8 GB | 8 vCPU / 16 GB |
| Disco | 60 GB SSD | 200 GB SSD + volume de backup separado |
| Software | Docker Engine 24+ com plugin `compose`, `git`, `openssl` | idem |
| Rede | saída para Docker Hub, `ghcr.io`, `github.com`, `jsr.io` e `registry.npmjs.org` na instalação (ou imagens carregadas offline, §8) | — |
| DNS | dois nomes, ex.: `dfp.prefeitura.gov.br` (app) e `api.dfp.prefeitura.gov.br` (API) | — |
| E-mail | SMTP institucional (ou provedor com SPF/DKIM no domínio) | — |

Instalar o Docker (Ubuntu): https://docs.docker.com/engine/install/ubuntu/. Depois rode `sudo usermod -aG docker $USER` e entre de novo.

## 2. Instalar

```bash
sudo mkdir -p /opt/dfp && sudo chown $USER /opt/dfp
# copie o pacote para /opt/dfp (git clone do repositório interno ou o .zip)
cd /opt/dfp
cp deploy/.env.exemplo deploy/.env && chmod 600 deploy/.env
nano deploy/.env          # município, endereços, SMTP, IA/e-mail (comentários no próprio arquivo)
bash deploy/instalar.sh
```

O instalador:

1. baixa o kit oficial do Supabase na versão fixada (`deploy/supabase/`);
2. **gera os segredos** (JWT, chaves, senhas do banco e do painel) em `deploy/supabase/.env`;
3. copia as funções do DFP e configura e-mail, senha mínima e o modelo do código de acesso;
4. sobe os contêineres;
5. aplica `supabase/migrations/*` e o arquivo do município (ou o de demonstração, com `DFP_DEMO=sim`).

Pode ser executado de novo sem perder dados.

> **Guarde `deploy/supabase/.env` em local seguro** (cofre de senhas da TI). Sem ele não há como emitir chaves compatíveis nem recuperar o acesso ao painel.

## 3. HTTPS

Escolha em `DFP_HTTPS`:

- **`externo`** (padrão): a prefeitura já tem proxy ou balanceador com certificado. Configure:
  - `dfp.prefeitura.gov.br` → `http://SERVIDOR:8080`;
  - `api.dfp.prefeitura.gov.br` → `http://SERVIDOR:8000`, **somente** os caminhos `/auth/v1/`, `/rest/v1/`, `/storage/v1/` e `/functions/v1/`;
  - o proxy precisa enviar o IP real do cidadão em `X-Real-IP` (ou ajuste `DFP_IP_CABECALHO`).
- **`caddy`**: o kit emite e renova os certificados sozinho. Exige DNS público apontando para o servidor e as portas 80/443 livres. O `deploy/Caddyfile` já expõe só as rotas da API.

**Nunca exponha na internet** o painel (Studio), que fica na raiz da porta 8000, nem a porta 5432 do banco. Acesse o painel por túnel SSH:

```bash
ssh -L 8000:localhost:8000 usuario@servidor
# navegador: http://localhost:8000  — usuário dfp-admin, senha em deploy/supabase/.env (DASHBOARD_PASSWORD)
```

Firewall sugerido (ufw): liberar 22 (só da rede da TI), 80/443 (se `caddy`) ou 8080/8000 (só do proxy). Bloquear todo o resto.

## 4. Primeiro administrador e primeiro acesso

```bash
bash deploy/primeiro-admin.sh "NOME COMPLETO" nome@prefeitura.gov.br 1.234.567-8
```

A pessoa abre o app → **Primeiro acesso** → recebe o código no e-mail → define a senha. Os demais servidores são cadastrados por ela no app (Administração → Equipe).

## 5. Conferência pós-instalação

- [ ] `docker compose -f deploy/supabase/docker-compose.yml ps`: todos `healthy`. O `supabase-pooler` pode ser desligado se não for usado; o DFP não usa o pooler.
- [ ] `https://dfp.prefeitura.gov.br/config.js` mostra a URL da API e o município certos.
- [ ] Os cabeçalhos de segurança aparecem: `curl -sI https://dfp.prefeitura.gov.br/ | grep -i -E "x-frame|content-security"`.
- [ ] `https://api.dfp.prefeitura.gov.br/` responde **404** (o painel não está exposto).
- [ ] Teste de aceite completo: `docs/IMPLANTACAO.md` §7.

## 6. Backup e restauração

```bash
bash deploy/backup.sh                                  # → deploy/backups/AAAAMMDD-HHMM/
DFP_BACKUP_DIR=/mnt/backup DFP_BACKUP_DIAS=30 bash deploy/backup.sh
```

O backup guarda:

- `banco.dump` (pg_dump, formato custom);
- `storage.tar.gz` (PDFs e fotos);
- os dois `.env`;
- `SHA256SUMS`.

Agende no cron e **copie para fora do servidor** (outro prédio ou nuvem institucional):

```
0 2 * * * cd /opt/dfp && bash deploy/backup.sh >> /var/log/dfp-backup.log 2>&1
```

**Restauração** (ensaie a cada trimestre, num servidor de teste):

```bash
# 1) instale o kit normalmente (mesmo deploy/.env) e restaure os segredos:
cp BACKUP/supabase.env deploy/supabase/.env && cp BACKUP/dfp.env deploy/.env
bash deploy/instalar.sh
# 2) banco e arquivos:
cd deploy/supabase && docker compose stop auth rest storage functions
docker compose exec -T db pg_restore -U postgres -d postgres --clean --if-exists --no-owner < BACKUP/banco.dump
tar -xzf BACKUP/storage.tar.gz -C volumes && docker compose up -d
```

`pg_restore` mostra avisos de privilégios de esquemas internos do Supabase; são esperados. Confira o resultado pelas contagens, que devem bater com a produção:

```sql
select count(*) from dfp_documentos;
select count(*) from dfp_demandas;
select count(*) from auth.users;
```

## 7. Atualizar para uma nova versão do DFP

```bash
bash deploy/backup.sh
# substitua os arquivos do pacote pela nova versão (git pull ou novo .zip), mantendo deploy/.env e deploy/supabase/
bash deploy/atualizar.sh        # aplica só as migrações novas, atualiza funções e o app
```

Os aparelhos recebem o app novo na próxima abertura com internet.

O `atualizar.sh` copia **todas** as pastas de `supabase/functions/` (desde a 2.14; antes era uma lista fixa), mas **não** copia variáveis novas do `deploy/.env`: quando a versão trouxer variável nova, rode também `bash deploy/instalar.sh` (idempotente). Na 2.14.0, confira ainda os agendamentos (§9) e a seção v2.14.0 de `docs/IMPLANTACAO.md`.

Atualizar o **Supabase** em si é outra operação: siga o guia oficial (`deploy/supabase/README.md`, comando `update.sh`). Teste antes em homologação.

## 8. Servidor sem internet (instalação offline)

Numa máquina com internet, rode a instalação uma vez e exporte as imagens:

```bash
docker save $(docker compose -f deploy/supabase/docker-compose.yml config --images) caddy:2.8-alpine nginx:1.27-alpine -o dfp-imagens.tar
```

No servidor:

1. Copie `dfp-imagens.tar` e a pasta do pacote (incluindo `deploy/supabase/`).
2. Rode `docker load -i dfp-imagens.tar`.
3. Ponha `DFP_SEM_PULL=sim` no `deploy/.env`.
4. Rode `bash deploy/instalar.sh`.

As Edge Functions baixam dependências (`npm:`/`jsr:`) na 1ª execução. Libere `registry.npmjs.org` e `jsr.io` no proxy de saída, ou aceite que IA, e-mail oficial e validador público fiquem indisponíveis até isso.

## 9. Integrações e agendamentos

O servidor próprio não tem `pg_cron`: as tarefas periódicas rodam pelo **cron do sistema**, no usuário que roda o Docker.

**Agendamento básico (toda instalação, desde a 2.14.1).** O `deploy/instalar.sh` e o `deploy/atualizar.sh` instalam sozinhos, no crontab de quem os roda, o **expurgo diário da telemetria de erros do app** (todo dia às 03:17; apaga o que passou de 90 dias, por LGPD). É o mesmo que `bash deploy/agendar-webhooks.sh basico`, que pode ser rodado de novo sem duplicar a linha. Cuidados com o crontab que já existe:

- **Só a linha desta instalação é tocada.** Ela termina com o marcador e a pasta da instalação: `# dfp:expurgo-erros /opt/dfp`. A linha que uma versão anterior instalava (marcador sem pasta, ou sem marcador, com `agendar-webhooks.sh expurgo-erros` ou `agendar-integracao.sh expurgo-erros`) só é trocada se o comando aponta para esta pasta. Linhas de outros sistemas, mesmo que citem "expurgo-erros", e linhas comentadas ficam como estão.
- **Várias instalações no mesmo servidor** (por exemplo, homologação em `/opt/dfp-homolog` e produção em `/opt/dfp`, com o mesmo usuário): cada uma cuida só da própria linha. A linha de outra instalação fica no crontab, e o script avisa: `há outra instalação do DFP neste crontab: /opt/dfp-homolog — mantida`. Cada linha tem a sua trava (`flock -n /tmp/dfp-erros-expurgo-<número>.lock`, o número vem da pasta): as duas rodam às 03:17 sem uma pular a outra. Ao desativar uma instalação, apague a linha dela à mão (`crontab -e`). **Atenção:** o kit usa nomes fixos de contêineres e as mesmas portas; duas pilhas completas no mesmo Docker exigem ajustes (nome do projeto do Compose, portas e domínios) que o instalador **não** faz. O recomendado é homologação e produção em servidores (ou máquinas virtuais) separados; o caso de duas pastas no mesmo crontab cobre, por exemplo, uma instalação antiga ainda não removida. A pasta da instalação não pode terminar em espaço (o agendamento recusa, com o código 4, e mostra a linha para agendar à mão).
- **Cópia antes de alterar.** Antes de gravar, o script guarda o crontab anterior em `deploy/backups/crontab-<data>-<hora>.txt`, com permissão 600 (outra pasta: `DFP_BACKUP_DIR`, a mesma do `backup.sh`). Sem conseguir guardar a cópia, não altera nada. Para voltar: `crontab deploy/backups/crontab-<data>-<hora>.txt`.
- **Para em erro de leitura.** Se `crontab -l` falhar por outro motivo que não "no crontab for <usuário>" (ainda não há crontab), o script **não mexe** no crontab, mostra o erro e sai com código 3. O `instalar.sh` e o `atualizar.sh` continuam, e repetem o AVISO para agendar à mão no fim da saída. Resolva o problema do cron e rode `bash deploy/agendar-webhooks.sh basico` de novo.
- **Caminho da instalação.** O caminho vai entre aspas na linha, então pasta com espaço funciona. Caminho com `%`, aspas, `$`, crase ou barra invertida é recusado (código 4), com a linha para agendar à mão. Nessa linha o `%` já vem escrito `\%` (o cron troca `%` sem barra por quebra de linha): cole como está.
- **Sem `crontab` no servidor:** o script avisa e mostra a linha para agendar à mão. Com o job já no `pg_cron` do banco, nada vai para o crontab.

Conferência: `crontab -l | grep 'dfp:expurgo-erros'` (uma linha por instalação, cada uma com a sua pasta no fim).

Os demais agendamentos são **opcionais**: os scripts só **imprimem** as linhas; cole-as com `crontab -e` (a linha com `# dfp:expurgo-erros` impressa já está instalada: não repita).

```bash
bash deploy/agendar-webhooks.sh        # webhooks (despachar, a cada minuto) e monitor de leis (1x por dia)
bash deploy/agendar-integracao.sh      # 2.14: integração e-Cidade/SEI (rotina a cada 15 min; sei-direto a cada 5 min, opcional)
crontab -e                             # cole as linhas impressas
```

| Linha | Quando é preciso |
|---|---|
| `agendar-webhooks.sh despachar` (a cada minuto) | Se houver conector no modo PUSH (webhook genérico, middleware do SEI ou do tributário) |
| `agendar-webhooks.sh monitorar-leis` (diária) | Se a Central de Legislação monitora páginas oficiais |
| `agendar-integracao.sh rotina` (a cada 15 min) | Sempre que houver conector e-Cidade ou SEI: constituição dos autos definitivos, lançamento ou simulação, reconciliação diária, consultas ao SEI, prazos de eventos sem retorno, pendências e expurgo LGPD |
| `agendar-integracao.sh sei-direto` (a cada 5 min) | Só se algum município usar o SEI no modo DIRETO |

- **O segredo do agendador** (`DFP_CRON_SECRET`) é lido do `.env` na hora de cada execução e vai ao `curl` pela entrada padrão: não fica escrito no crontab nem aparece na lista de processos (`ps`). Exige curl 7.55 ou mais novo.
- **Quem instalou com as linhas antigas do `agendar-webhooks.sh`** (antes da 2.14, com o `curl` e o segredo escritos no próprio crontab) deve trocá-las pelas impressas agora. Como o segredo ficou exposto, considere trocar o `DFP_CRON_SECRET` em `deploy/.env` e rodar `bash deploy/instalar.sh` de novo.
- Teste na hora: `bash deploy/agendar-integracao.sh rotina` (sem saída = ok) e `journalctl -t dfp-integracao` / `journalctl -t dfp-webhooks` para os registros.
- **Duas instalações com integração no mesmo servidor:** as linhas do `agendar-integracao.sh` usam travas de nome fixo (`/tmp/dfp-integracao-rotina.lock`, `/tmp/dfp-sei-direto.lock`). Ao colar as linhas da segunda instalação, troque o nome da trava (ex.: `/tmp/dfp-integracao-rotina-homolog.lock`); senão, quando as duas coincidem no mesmo minuto, uma delas pula aquela rodada.

**Variáveis da integração** (em `deploy/.env`; depois rode `bash deploy/instalar.sh` de novo, que copia para `deploy/supabase/.env`):

| Variável | Padrão | Uso |
|---|---|---|
| `DFP_WEBHOOK_REDE_INTERNA` | `nao` | `sim` só se este servidor está **dentro da rede da prefeitura** e algum webhook ou o SEI no modo DIRETO fica em endereço interno. Com `nao`, endereço local ou privado é recusado (proteção contra SSRF) |
| `DFP_SEI_LEGADO_ATE`, `DFP_SEI_SEGREDO` | vazias | Transição do middleware SEI da 2.13, por no máximo 30 dias (`docs/INTEGRACAO-SEI.md`, seção 11) |

**Agente do e-Cidade e do SEI.** O `dfp-agente` roda **na rede que alcança o e-Cidade (e o SEI, no modo PULL)**, de preferência num servidor separado do DFP. Ele precisa de saída HTTPS para o endereço público da API do DFP (`DFP_URL_API`, caminho `/functions/v1/`). Instalação: `docs/INTEGRACAO-ECIDADE.md`, seção 6, e `agente/README.md`. O pacote SQL do e-Cidade é instalado pelo DBA (`docs/INTEGRACAO-ECIDADE.md`, seção 4).

## 10. Onde está cada coisa

| Caminho | Conteúdo |
|---|---|
| `deploy/.env` | configuração do DFP (município, endereços, SMTP, IA). **Segredo** |
| `deploy/supabase/.env` | segredos gerados (JWT, chaves, senhas). **Segredo** |
| `deploy/supabase/volumes/db/data` | dados do PostgreSQL |
| `deploy/supabase/volumes/storage` | PDFs e fotos |
| `deploy/supabase/volumes/functions` | Edge Functions (copiadas do pacote pelo instalador) |
| `deploy/backups/` | backups locais (copie para fora) |
| `deploy/agendar-webhooks.sh`, `deploy/agendar-integracao.sh` | linhas do crontab (webhooks, monitor de leis, integração e-Cidade/SEI) |
| `agente/` | agente do município (instalado em outro servidor da rede da prefeitura) e pacote SQL do e-Cidade (`agente/sql/`) |
