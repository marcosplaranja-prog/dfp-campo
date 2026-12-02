# syntax=docker/dockerfile:1
# Imagem do agente de integração do DFP Campo (dfp-agente) — alternativa ao binário + systemd (síntese §6.1).
# O contexto de build é a RAIZ do repositório: o agente reusa o contrato v2 (supabase/functions/_shared/integracao) e o
# cliente do SEI (supabase/functions/_shared/sei), sem duas implementações.
#
#   docker build -f agente/Dockerfile -t dfp-agente:1.0.0 .
#   docker run -d --name dfp-agente --restart=always --read-only --cap-drop=ALL --security-opt no-new-privileges \
#     -v /etc/dfp-agente/config.toml:/etc/dfp-agente/config.toml:ro \
#     -v /etc/dfp-agente/segredos:/run/secrets:ro -e CREDENTIALS_DIRECTORY=/run/secrets \
#     -v dfp-agente-diario:/var/lib/dfp-agente  dfp-agente:1.0.0
#
# Segredos: NUNCA em -e VARIAVEL=valor na linha de comando (fica no histórico e no "docker inspect"). Monte os arquivos
# (Docker/Kubernetes secrets) e aponte CREDENTIALS_DIRECTORY para eles. Nenhuma porta é exposta: só conexões de saída.
ARG DENO_VERSION=2.9.6

FROM denoland/deno:${DENO_VERSION} AS build
WORKDIR /src
COPY supabase/functions/_shared/integracao supabase/functions/_shared/integracao
COPY supabase/functions/_shared/sei supabase/functions/_shared/sei
COPY agente/deno.json agente/deno.lock agente/
COPY agente/src agente/src
COPY agente/sql/dfp_integracao_ecidade.sql agente/sql/dfp_integracao_ecidade.sql
WORKDIR /src/agente
# --frozen: dependências exatamente as do deno.lock (cadeia de suprimentos)
RUN deno task compilar && ./dist/dfp-agente versao && mkdir -p /saida/var/lib/dfp-agente && chmod 700 /saida/var/lib/dfp-agente

FROM gcr.io/distroless/cc-debian12:nonroot
LABEL org.opencontainers.image.title="dfp-agente" \
      org.opencontainers.image.description="DFP Campo - agente de integração com o e-Cidade e o SEI (modelo pull, só saída)" \
      org.opencontainers.image.version="1.0.0"
COPY --from=build /src/agente/dist/dfp-agente /usr/local/bin/dfp-agente
# diário (volume) do usuário nonroot (65532), 0700 — um volume novo herda esse dono
COPY --from=build --chown=65532:65532 /saida/var/lib/dfp-agente /var/lib/dfp-agente
ENV DFP_AGENTE_CONFIG=/etc/dfp-agente/config.toml
VOLUME ["/var/lib/dfp-agente"]
USER nonroot:nonroot
ENTRYPOINT ["/usr/local/bin/dfp-agente"]
CMD ["executar"]
