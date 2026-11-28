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

## 9. Integrações (opcional)

Se houver conector de webhook (SEI e outros sistemas), agende o envio da fila:

```bash
bash deploy/agendar-webhooks.sh      # imprime a linha para o crontab
```

## 10. Onde está cada coisa

| Caminho | Conteúdo |
|---|---|
| `deploy/.env` | configuração do DFP (município, endereços, SMTP, IA). **Segredo** |
| `deploy/supabase/.env` | segredos gerados (JWT, chaves, senhas). **Segredo** |
| `deploy/supabase/volumes/db/data` | dados do PostgreSQL |
| `deploy/supabase/volumes/storage` | PDFs e fotos |
| `deploy/supabase/volumes/functions` | Edge Functions (copiadas do pacote pelo instalador) |
| `deploy/backups/` | backups locais (copie para fora) |
