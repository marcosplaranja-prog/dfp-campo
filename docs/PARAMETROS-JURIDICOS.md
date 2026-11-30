# Parâmetros jurídicos da emissão, assinatura e ciência (v2.10)

Este documento resume as regras que o DFP Campo aplica **no servidor** (o app só repete as mesmas validações para avisar antes). O objetivo é não deixar brecha para contestar a regularidade formal dos atos. As referências federais valem como norma geral ou por analogia. **A lei municipal prevalece.** Antes de operar em produção, a procuradoria do município deve conferir os itens marcados com ⚖️ e ajustar a configuração (Administração → Preferências).

## 1. Requisitos de validade da intimação (recusados na emissão)

| Requisito | Regra no sistema | Base |
|---|---|---|
| Sujeito passivo identificado | Razão social/nome + **CPF/CNPJ válido ou inscrição municipal** + endereço | Lei 9.784/1999, art. 26, §1º, I |
| Motivação | **Fato constatado** com data e circunstâncias (mín. 20 caracteres) | Lei 9.784/1999, art. 50 |
| Objeto certo | **Exigência** determinada: o que fazer ou deixar de fazer (mín. 15 caracteres) | Lei 9.784/1999, art. 26, §1º, III a V |
| Fundamento | **Dispositivo infringido** com artigo e lei | Princípio da legalidade (CF, art. 37) |
| Consequência | **Penalidade do descumprimento** com artigo e lei | Lei 9.784/1999, art. 26, §1º, V |
| Prazo | 1 a 365 dias (mínimo configurável ⚖️), **contado da ciência**, excluído o dia do começo e incluído o do vencimento, com prorrogação para o primeiro dia útil | Lei 9.784/1999, art. 66 |
| Defesa | Prazo de impugnação contado da ciência e local de apresentação | CF, art. 5º, LV |
| Agente | Nome e matrícula; o documento só vale com assinatura eletrônica válida | Lei 14.063/2020 |

O **vencimento não é fixado na emissão**. Ele é calculado pelo motor de prazos do município quando a ciência é registrada, e só então a revistoria é agendada.

**Auto de Infração:** autuado identificado; relato circunstanciado (mín. 30 caracteres); infringência e sanção com artigo. Só cabe em duas hipóteses:
- **A:** intimação do mesmo contribuinte **com ciência registrada** e prazo vencido.
- **B:** dispositivo que dispensa a intimação prévia.

O prazo de defesa/pagamento do auto também corre da ciência do auto.

## 2. Assinatura

- **Assinatura desenhada na tela: abolida.** O traço com o dedo não identifica o signatário nem garante a integridade. A versão anterior também gravava a imagem no aparelho; essas cópias são apagadas ao abrir o app.
- **Agente fiscal**, por um destes meios:
  - **gov.br** (assinatura avançada);
  - **certificado ICP-Brasil** (qualificada, MP 2.200-2/2001, art. 10, §1º);
  - **SEI**, quando o município integra o sistema (avançada, conforme o ato do ente).

  O servidor confere integridade, cobertura do arquivo, vínculo com o PDF emitido, validade do certificado na data, cadeia confiável (quando as raízes estão configuradas) e se o assinante é o fiscal. **Sem assinatura válida o documento não pode ser entregue.**
- **Recebedor (ciência pessoal)**, nível mínimo definido pelo município ⚖️ (Lei 14.063/2020, art. 5º):
  - **simples** (padrão): confirmação no próprio celular pelo QR Code, com o **CPF informado ao fiscal**. Registra data, hora, IP e navegador. Assinatura eletrônica simples, art. 4º, I;
  - **avançada**: só gov.br ou certificado ICP-Brasil. O CPF do certificado tem de ser o do recebedor identificado;
  - em ambos os níveis: **via impressa assinada à mão**, com foto/digitalização e SHA-256.
- **SEI (preparado):** configure `tenants.settings.sei = {"ativo": true, ...}` e um **conector do tipo SEI** (middleware do município).
  1. O app emite o evento `documento.assinatura_sei_solicitada`.
  2. O middleware inclui o PDF no processo e o põe em bloco de assinatura.
  3. Quando o agente assina no SEI, o middleware chama a Edge Function **`sei-retorno`** (HMAC com `DFP_SEI_SEGREDO`), que registra o protocolo e o assinante.

## 3. Ciência (sempre depois da emissão e da assinatura)

| Meio | Quando vale | Data da ciência |
|---|---|---|
| **Pessoal** | Recebedor identificado: nome completo, CPF válido, **responsável legal** ou **colaborador/preposto** com função; assinatura conforme o item 2 | Data da confirmação/assinatura |
| **Recusa** | **Não é ciência.** Exige descrever as circunstâncias e escolher AR ou edital | — |
| **AR** | Postagem com código dos Correios; retorno com data, quem assinou e **imagem do AR** | Data do recebimento (Decreto 70.235/1972, art. 23, §2º, II) |
| **AR devolvido** | Recusado, ausente, mudou-se etc. → segue para edital | — |
| **Edital (Diário Oficial)** | Só depois de recusa, AR devolvido ou **endereço incerto declarado pela chefia** com as diligências feitas | Publicação + N dias (padrão 15 ⚖️; Decreto 70.235/1972, art. 23, §2º, IV) |
| **E-mail / WhatsApp informados pelo contribuinte** | Mensagem com link de confirmação (uso único) | Data da confirmação |
| **Eletrônica tácita** | Só se o contribuinte **autorizou expressamente** o canal | Envio + N dias (padrão 15 ⚖️; Decreto 70.235/1972, art. 23, §2º, III, *a*) |
| **WhatsApp — envio como ciência** | Desligado por padrão; só com **lei municipal expressa** ⚖️ | Data do envio |
| **Domicílio eletrônico** | Protocolo do sistema municipal | Data informada |

A ciência é de **gravação única**: não se altera, nem por quem administra o banco. A trilha da entrega (`dfp_entregas`) também é de gravação única. O CPF do recebedor fica só no registro da entrega e aparece mascarado nas telas e no validador (LGPD).

## 4. O que o município precisa decidir antes de produção ⚖️

1. **Ato do Executivo** sobre o nível mínimo de assinatura (Lei 14.063/2020, art. 5º): simples ou avançada para o recebedor, e se o SEI vale para o agente.
2. **Prazos:** mínimo da intimação, defesa, edital e ciência tácita, se a lei municipal fixar outros (Preferências).
3. **WhatsApp:** só ligue o envio como ciência se houver previsão legal expressa.
4. **Contagem** (corridos ou úteis), feriados municipais e prorrogação para o dia útil.
5. **Modelos:** endereço/horário de atendimento e protocolo digital (Administração → Município), que saem no item 4 da intimação.
