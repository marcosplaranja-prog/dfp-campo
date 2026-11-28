# Checklist para a Procuradoria e o Encarregado de Dados (LGPD)

A tecnologia da v2.1 está pronta para dar suporte às decisões abaixo, mas **as decisões são jurídicas**. Leve este roteiro à Procuradoria-Geral do Município e ao Encarregado (DPO) antes da implantação ampla.

## A. Procuradoria — validade dos atos

1. **Nível de assinatura** (Lei 14.063/2020): a lei classifica a assinatura eletrônica em simples, avançada e qualificada, e cabe ao ente definir o nível exigido para cada ato.
   - A assinatura desenhada na tela, registrada com identidade autenticada, hash e trilha, é no máximo **simples**.
   - Pergunta: qual nível é exigido para **auto de infração** e para **intimação**? Há decreto municipal a editar? O app já aceita anexar a versão assinada no Gov.br (avançada).
2. **Intimação eletrônica:** o Código Tributário Municipal e a lei de processo administrativo do município admitem e-mail ou WhatsApp como meio de ciência?
   - Se admitem: exigem cadastro prévio do domicílio eletrônico ou consentimento do contribuinte?
   - O sistema registra **envio** com comprovante (hash). Ele não comprova **leitura**.
3. **Talão digital:**
   - A numeração por faixas reservadas a cada fiscal substitui o talão físico?
   - Quem inutiliza números de faixas não usadas (aparelho perdido)? Esse ato precisa ser publicado?
4. **Emissão offline:** o documento traz a data e a hora do aparelho, e o registro no servidor traz o horário oficial. Qual vale para contagem de prazo?
5. **Retificação e cancelamento:** a competência é da chefia (cancelamento motivado) ou do fiscal emitente (ato retificador)? O motivo mínimo hoje é de 10 caracteres.
6. **Validador público:** os dados exibidos (razão social, CNPJ mascarado, nome do fiscal, situação) são adequados à publicidade do ato?
7. **IA:** é necessário informar no documento que houve sugestão automatizada do enquadramento?
   - Hoje o fiscal confirma obrigatoriamente.
   - O registro guarda a sugestão, a origem (IA ou catálogo) e se o fiscal a aceitou ou alterou.

## B. Encarregado de Dados — LGPD

1. **Base legal:** execução de competência legal e políticas públicas (arts. 7º, III, e 23). Registrar no inventário de dados.
2. **Relatório de Impacto (RIPD):** recomendado. Há tratamento em larga escala com fotos, áudio e documentos de terceiros.
3. **Operadores e contratos:**
   - Hospedagem: Supabase gerenciado (região São Paulo) **ou** servidor próprio da prefeitura (kit `deploy/`). No servidor próprio, banco e arquivos não saem do datacenter municipal.
   - A v2.1 não carrega bibliotecas de CDN de terceiros para abrir o app. Restam, sob demanda: SheetJS (planilhas), Tesseract (OCR), ArcGIS (mapa), BrasilAPI (consulta de CNPJ) e Google Maps embutido. Avaliar se algum deve ser desligado.
   - Google (API Gemini): usar o plano **pago**; confirmar nos termos que os dados não são usados para treino.
   - Provedor de e-mail (ex.: Resend).
   - Para cada um: contrato com cláusulas de proteção de dados.
4. **Transferência internacional (art. 33):** a IA e o e-mail podem processar dados fora do Brasil. Avaliar cláusulas-padrão da ANPD (Res. CD/ANPD nº 19/2024) e a minimização do que vai à IA (só o necessário de cada ficha).
5. **Retenção:** definir prazos com base na tabela de temporalidade (documentos fiscais, fotos, áudios e trilha de auditoria). Áudios usados para preencher a ficha não são guardados pelo app. Confirmar a mesma política no provedor de IA.
6. **Dados dos servidores:** o diretório agora fica só no banco. O arquivo de carga inicial é confidencial, não faz parte do pacote e deve ser descartado após o uso.
   - **Protótipo/demonstração:** usa só dados fictícios (município de demonstração). Testadores não devem inserir dados reais nem prints com dados reais.
7. **Direitos dos titulares:** definir o canal de atendimento (acesso, correção) para contribuintes e servidores.
8. **Incidentes (art. 48):**
   - Definir o plano de resposta.
   - A verificação da trilha de auditoria detecta adulteração.
   - O admin pode desativar acessos e inutilizar talões na hora.
9. **Aparelhos:** política de bloqueio de tela e criptografia do celular. A chave da fila offline não é exportável, mas a proteção final depende do aparelho. O logout apaga o cache local.

## C. Itens específicos de cada município

1. **Prefixos da numeração** (ex.: AI/INT) e quantidade de dígitos conforme a norma local. Eles travam após o 1º documento.
2. **Base jurídica** (`app/municipios/<id>/base-juridica.json`) revisada:
   - catálogo de infrações;
   - regras "irregularidade → exigência + base legal + prazo";
   - tabela de valores por vigência.
3. **Endereço/canal de apresentação** que sai nas intimações.
