# Contrato de integração v2 — DFP Campo ↔ e-Cidade / SEI (2.14)

Contrato único entre o DFP e os executores do município: o **agente** instalado na rede da prefeitura (`dfp-agente`, modelo *pull*), o **middleware PUSH** de quem já tem um, e a Edge Function **`sei-direto`** (SEI no modo DIRETO). Os mesmos esquemas são validados nos dois lados: o DFP confere cada envelope **antes de entregar** e cada retorno **antes de gravar**; o agente confere o que recebe e o que devolve.

| Arquivo | O que valida |
|---|---|
| `envelope.schema.json` | envelope v2 de **saída** (DFP → executor), com os `dados` de cada evento |
| `auto.definitivo.schema.json` | `dados` de `auto.definitivo` e `auto.simular` (`dfp.auto.definitivo/2`) — **lista fechada** |
| `auto.cancelamento.schema.json` | `dados` de `auto.cancelamento_solicitado` (`dfp.auto.cancelamento/2`) |
| `contribuinte.verificar.schema.json` | `dados` de `contribuinte.verificar` (só identificação) |
| `sei.documento_registrar.schema.json` | `dados` de `sei.documento_registrar` (inclusão no SEI, §7.5) |
| `sei.comandos.schema.json` | `dados` de `sei.andamento_lancar`, `sei.processo_enviar`, `sei.processo_concluir`, `sei.processo_verificar`, `sei.processo_consultar`, `sei.descoberta_solicitada` |
| `retorno.ecidade.schema.json` | envelope de **retorno** do e-Cidade (`ecidade.*`) |
| `retorno.sei.schema.json` | envelope de **retorno** do SEI (`sei.*`) |
| `transporte.schema.json` | corpos HTTP: pedido de pull/ack/PDF e respostas (inclusive o erro padronizado) |
| `comum.schema.json` | tipos comuns (UUID, datas, CPF/CNPJ, textos Latin-1 do e-Cidade, protocolo e IDs do SEI) |
| `exemplos/*.json` | um exemplo válido de cada evento e retorno (dados fictícios) — `saida.*`, `retorno.ecidade.*`, `retorno.sei.*`, `transporte.*` |

As Edge Functions e o binário do agente usam a cópia embutida `supabase/functions/_shared/integracao/esquemas_gerado.ts`. Depois de mudar um esquema: `deno run --allow-read --allow-write contratos/integracao/v2/gerar_ts.ts` (o teste `tests/integracao_edge/contrato_test.ts` falha se a cópia estiver desatualizada). Código compartilhado (sem dependências, importável pelo agente): `_shared/integracao/contrato.ts` (validador, catálogos, `dryRunEfetivo`) e `_shared/integracao/assinatura.ts` (HMAC, nonce, caminho canônico).

## Endpoints (Edge Functions, `verify_jwt = false`: a autenticação é a do conector)

| Rota | Quem chama | Corpo → resposta |
|---|---|---|
| `POST /functions/v1/integracao-fila/pull` | agente (conector **PULL**) | `{limite?: 1..100}` → `{ok, eventos: [envelope v2…], pausado, motivo_pausa, retidos, agora}` |
| `POST /functions/v1/integracao-fila/ack` | agente (PULL) | `{itens: [{evento_uuid, tentativa, status: ENTREGUE\|REJEITADO\|ADIAR, codigo?, motivo?, adiar_segundos?}]}` (≤ 100) → `{ok, itens: [{evento_uuid, resultado, codigo?, status}], aplicados}` — ver "Ack amarrado à entrega" |
| `POST /functions/v1/integracao-retorno` | agente (PULL) ou middleware (PUSH v2) | envelope de retorno (≤ 256 KB) → `{ok, resultado: APLICADO\|IGNORADO_ANTIGO\|IGNORADO_DUPLICADO\|REJEITADO\|PENDENCIA, entrada_id, …}` |
| `POST /functions/v1/integracao-pdf` | executor do SEI (PULL ou PUSH v2) | `{documento_id, papel?: ATO\|COMPROVANTE_CIENCIA}` → `{ok, url (5 min), expira_em, sha256, nome, assinado, papel}` |
| `POST /functions/v1/sei-retorno` | middleware SEI do município (conector SEI **PUSH**) | envelope de retorno `sei.*` **ou** o corpo antigo `{documento_id, protocolo, assinante, assinante_sigla?, assinante_id_usuario?, assinado_em}` (convertido em `sei.documento_assinado`) |

O **município é sempre o do conector autenticado**: `tenant_id` no corpo é ignorado. Documento de outro município, ou `em_resposta_a` de evento de outro conector → 403.

## Assinatura (HMAC-SHA256 por conector — CRITICA E18)

Cabeçalhos de todo pedido do executor:

```
X-DFP-Conector: con_…
X-DFP-Nonce: <16 a 64 caracteres [A-Za-z0-9_-], novo a cada pedido>
X-DFP-Assinatura: t=<unix em segundos>,v1=<hex de HMAC_SHA256(segredo, "<t>.<nonce>.<MÉTODO> <caminho>.<corpo>")>
X-DFP-Versao: 2
```

- `<caminho>` é o caminho **canônico**: sem `/functions/v1`, sem query e sem `/` final — ex.: `/integracao-fila/pull`. A assinatura de uma rota não vale em outra (a de um *ack* não serve no *retorno*).
- `<corpo>`: exatamente os bytes enviados (UTF-8); corpo vazio = `""`.
- Janela: `|agora − t| ≤ 300 s` (ou `config.janela_assinatura_s`, 60–600). Fora dela, com HMAC válido, o DFP responde **401 `FORA_DA_JANELA`** com `agora_servidor` e `desvio_s` e registra o desvio (pendência `RELOGIO_DESSINCRONIZADO` acima de 120 s). Acerte o relógio por NTP.
- Nonce: único por conector; repetição → **401 `NONCE_REPETIDO`**. O DFP só grava o nonce **depois** de conferir o HMAC.
- Rotação: `dfp_admin_rotacionar_segredo` devolve o segredo novo uma vez; o anterior continua valendo **24 h**.
- **Resposta assinada**: toda resposta a pedido autenticado traz `X-DFP-Assinatura: t=…,v1=HMAC(segredo, "<t>.<nonce do pedido>.RESPOSTA <status> <caminho>.<corpo da resposta>")` com o segredo que conferiu. O agente **descarta** resposta sem assinatura válida (proxy TLS na rede da prefeitura).

Push (DFP → endpoint do município, conectores PUSH): `X-DFP-Assinatura: t=<unix>,v1=<hex HMAC(segredo, "<t>.<corpo>")>` (formato da 2.13), `X-DFP-Evento`, `X-DFP-Id`, `X-DFP-Evento-Id` (UUID), `X-DFP-Versao` (1 ou 2), `Idempotency-Key` (chave estável). Em PHP: `hash_equals(hash_hmac('sha256', "$t.$corpo", $segredo), $v1)` e `abs(time() - $t) <= 300`; recuse `X-DFP-Evento-Id` repetido.

Vetores de teste: `tests/integracao_edge/assinatura_test.ts` (conferidos com `openssl dgst -sha256 -hmac`).

## Códigos de erro (`{ok: false, codigo, erro}`)

| HTTP | `codigo` | Quando — o que o executor faz |
|---|---|---|
| 400 | `ESQUEMA_INVALIDO`, `CONTRATO_VERSAO_NAO_SUPORTADA`, `JSON_INVALIDO` | mensagem fora do contrato (`detalhes` aponta os campos) — corrigir; **não** repetir igual |
| 401 | `NAO_AUTENTICADO`, `ASSINATURA_INVALIDA`, `FORA_DA_JANELA`, `NONCE_REPETIDO` | credencial, relógio ou pedido repetido |
| 403 | `CONECTOR_INATIVO`, `MODULO_INATIVO`, `MODO_NAO_PERMITIDO`, `PROIBIDO`, `PDF_INDISPONIVEL` | estado do conector/plano, município errado, PDF sem evento em andamento |
| 404 | `ROTA_DESCONHECIDA`, `PDF_INDISPONIVEL` (documento sem PDF) | — |
| 405/413 | `METODO_NAO_PERMITIDO`, `CORPO_GRANDE_DEMAIS` | — |
| 503 | `INDISPONIVEL` | banco/armazenamento fora — **repetir** (pull, ack e retorno são idempotentes) |

Códigos de negócio no `ack`/retorno (§2.12 da síntese + CRITICA): `CONTRATO_VERSAO_NAO_SUPORTADA`, `ESQUEMA_INVALIDO`, `SESSAO_INCOMPLETA`, `CONFIG_*`, `CGM_AMBIGUO`, `CGM_INCOMPLETO`, `CNPJ_ALFANUMERICO_SEM_SUPORTE_ECIDADE`, `MUNICIPIO_IBGE_NAO_ENCONTRADO`, `DOCUMENTO_INVALIDO`, `CARACTERE_INVALIDO`, `VALOR_PRECISAO`, `GERAARRECAD_<n>`, `AUTODEINFRACAO_TEXTO`, `POS_VERIFICACAO_FALHOU`, `DUPLICIDADE_SUSPEITA`, `CANCELAMENTO_BLOQUEADO_PAGO`, `REQUER_ATO_PROCURADORIA`, `NAO_ENCONTRADO`, `FINGERPRINT_DIVERGENTE`, `CONFIG_DIVERGENTE`, `PROCDIVER_NAO_AUTORIZADA`, `VALOR_ACIMA_DO_LIMITE`, `TITULAR_ALTERADO`, `PROCEDENCIA_DIVIDA_MANUAL`, `PROCEDENCIA_DIVIDA_INCOMPATIVEL`, `CANCELAMENTO_REQUER_BAIXA_BOLETO`, `CALCULO_INDISPONIVEL_<n>`, `DOMICILIO_NAO_CONFIRMADO`, `ERRO_INTERNO`.

## Regras que o contrato garante

- **Lista fechada ao tributário** (L-01/L-08): `auto.definitivo`/`auto.simular`/`auto.cancelamento_solicitado`/`contribuinte.verificar` não aceitam campo fora do esquema nem `telefone`, `email`, `whatsapp`, `recebedor`, `ip`, `geo`, `fotos`, `relato` em nível algum. O DFP **retém** o evento fora do contrato (vira `REJEITADO` + pendência `ESQUEMA_INVALIDO`): ele nunca sai.
- **Simulação** (E3): `auto.simular` tem chave própria e fica fora da ordem do documento; o `dry_run` do envelope é o vigente **no pull** — o agente usa o mais restritivo entre ele e `dados.ecidade.dry_run` (`dryRunEfetivo`).
- **Textos do e-Cidade** (E7/E16): Latin-1 por lista fechada; `texto_obs` ≤ 150 com `[DFP:<documento_id>]` por último; cancelamento só tipo 1 e descrição ≤ 50 (E12); domicílio de origem `ATO` nunca cria CGM (J3); origem padrão `CGM` (E4).
- **WSDL homologado do SEI** (S1): o envelope dos eventos do SEI traz `contrato_wsdl_sha256`, a impressão digital do teste de contrato vigente no conector **no pull**. O executor (agente ou `sei-direto`) confere o WSDL da instância contra ela antes de gravar; diferente ou desconhecida → a escrita é adiada (`ADIAR`, `SEI_CONTRATO_DIVERGENTE`) e o DFP recebe uma descoberta não solicitada.
- **PDF** (B10): `integracao-pdf` só atende o conector do **SEI** e só entrega o arquivo que um `sei.documento_registrar` em andamento (`RESERVADO`/`ENTREGUE`; `ENVIANDO` no PUSH) manda incluir — mesmo documento e mesmo papel. O conector do e-Cidade nunca recebe PDF.
- **SEI** (§7.6, S3): restrito sempre com hipótese legal, sigiloso nunca; Especificação, descrição e andamentos sem CPF; Interessados só nome (e CNPJ quando configurado); verificação/consulta sem entidade (não ficam atrás de escrita `INCERTO`).
- **Ack amarrado à entrega** (2.14, DEFEITO-J-3 do teste ponta a ponta): a `tentativa` do envelope é o **número da entrega** — 1 na primeira reserva e sempre maior a cada nova reserva (reserva de 10 min vencida, `ADIAR`, Reenviar). O executor devolve essa `tentativa` em cada item do ack. Com dois agentes do mesmo conector (instalação duplicada, troca de servidor sem desligar o antigo) e uma reserva vencida, o ack atrasado da entrega anterior **não vale** para a entrega atual:
  - `tentativa` ≠ entrega atual, ou reserva vencida que voltou à fila → `IGNORADO` com `codigo: ENTREGA_VENCIDA` (nada muda);
  - `ENTREGUE` só sobre a reserva da mesma entrega; repetido na mesma entrega (resposta perdida) → `JA_REGISTRADO`;
  - `REJEITADO`/`ADIAR` só da entrega atual: sobre a reserva, ou depois do `ENTREGUE` dessa mesma entrega (o executor recusa ou adia o que não chegou a gravar);
  - **só `ENTREGUE` autoriza a execução.** `JA_REGISTRADO`: o e-Cidade pode executar (idempotente pela chave); **escrita no SEI não executa** (fica `ENTREGUE` no DFP e, sem retorno, vira `INCERTO` com pendência — nunca é repetida);
  - **compatibilidade:** `tentativa` é opcional na leitura. Sem ela (executor anterior; a `sei-direto` do modo DIRETO), valem regras conservadoras: `ENTREGUE` repetido de escrita do SEI → `IGNORADO` (`TENTATIVA_AUSENTE`), e `REJEITADO`/`ADIAR` só sobre a reserva (no DIRETO também depois do `ENTREGUE`: a execução da Edge Function cabe com folga nos 10 min da reserva). O agente 2.14 sempre envia `tentativa`; um DFP anterior a esta regra recusaria o campo (`ESQUEMA_INVALIDO`, sem efeito nenhum) — publique DFP e agente juntos.
- **Ordem e idempotência**: `sequencia_entidade` por documento; `chave_idempotencia` começa por `<município>:`; retorno repetido com o mesmo `evento_uuid` = `IGNORADO_DUPLICADO`; evento `ecidade.*`/`sei.*` desconhecido é guardado como `REJEITADO` (reaplicável depois de atualizar o DFP), não recusado.

## Versionamento

`dados.schema` traz a versão (`dfp.auto.definitivo/2`). Mudança compatível só acrescenta campos opcionais (os retornos aceitam campos novos em `dados`; os envios do DFP são lista fechada e mudam junto com o agente). Mudança incompatível: `/3` e o conector declara `versao_contrato`. O executor recusa (`ack` `REJEITADO`, `CONTRATO_VERSAO_NAO_SUPORTADA`) o que não conhece.
