# Fase 0.6 — Assinatura eletrônica interna do relatório da ficha (PLANO para aprovação)

> Pedido do cliente (03/12/2026): "Crie uma assinatura digital única e intransferível para cada fiscal. A opção gerar relatório deve se
> transformar em assinar e gerar relatório, devendo o servidor confirmar que assina o relatório. Uma vez assinado o relatório, a ficha não
> poderá mais ser alterada, salvo mediante justificativa e autorização da chefia." E: "O PDF com o relatório não precisa de assinatura com
> validade pública, pois ainda vai para o SEI."
> Versão resultante: **2.14.2**, logo depois da 2.14.1 e **antes da Fase 1**. A Fase 1 reorganiza o `index.html` inteiro, e um recurso
> novo no meio dela geraria conflito. Branch: `fase-0-6-assinatura-relatorio`.
> **Situação: APROVADO pelo cliente em 03/12/2026**, com as três recomendações (ver "Decisões"). Começa logo depois de a 2.14.1 ser fechada e aprovada (regra do roteiro: uma fase por vez).

## Modelo e esforço

| | Recomendado | Por quê |
|---|---|---|
| Implementação | **Opus 5.5, esforço alto** | Mexe em autenticação, assinatura, trava de registro e trilha de auditoria. A regra 2 do roteiro proíbe esforço abaixo de alto. |
| Revisão 🔒 ao final | **Opus 5.5, esforço máximo**, sessão nova e independente | A assinatura e a trava são pontos de segurança. |

## Natureza da assinatura (o que ela é e o que não é)

- É uma **assinatura eletrônica interna** do sistema, ligada de forma única ao servidor autenticado. Prova, **dentro do DFP**, quem assinou o relatório, quando assinou e que o conteúdo não mudou depois.
- **Não é** assinatura ICP-Brasil nem gov.br, e **não tem validade pública**. Isso é suficiente porque o relatório segue para o SEI, onde recebe a assinatura oficial. O PDF diz isso no próprio texto da assinatura.
- O enquadramento jurídico (Lei 14.063/2020, art. 4º: simples ou avançada) é da procuradoria. O desenho segue as características de uma assinatura avançada: vínculo único com o signatário, controle exclusivo dele e detecção de qualquer alteração. Sem promessa jurídica.

## Como funciona (proposta)

1. **Senha de assinatura pessoal (única e intransferível).**
   - Cada fiscal cria, uma vez, uma **senha de assinatura de 6 dígitos**, separada da senha de login.
   - O servidor guarda só o resumo (hash forte, com sal). A senha nunca fica no aparelho.
   - Para criar, é preciso estar logado e digitar a senha de login; a senha criada só passa a assinar depois que a chefia imediata, a direção ou a administração a **libera** (confirmando com o servidor). Para trocar, digita-se a senha de assinatura **atual** (revisão de segurança 1, item A1).
   - Cinco erros seguidos bloqueiam a assinatura. O desbloqueio é feito pela chefia ou pelo administrador, com registro.
   - Ninguém, nem o administrador, consegue ver ou usar a senha de outro. O administrador só consegue **zerá-la**, e aí o próprio fiscal cria outra.
2. **"Gerar Despacho" vira "Assinar e gerar relatório".**
   - O fiscal vê o resumo do que vai assinar: estabelecimento, constatações, medidas, documentos emitidos e fotos.
   - Marca **"Confirmo que sou [nome, matrícula] e assino este relatório"** e digita a senha de assinatura.
   - O **servidor confere** a senha e se quem assina é o fiscal responsável pela ficha. Só então registra a assinatura, com:
     - nome, matrícula, data e hora do servidor;
     - resumo (hash) do conteúdo da ficha naquele momento e do PDF;
     - código verificador.
   - O PDF sai com o bloco "Assinado eletronicamente por … em … — código … — assinatura interna do DFP; a assinatura oficial é a do SEI".
3. **Ficha assinada fica travada no servidor, não só na tela.** Qualquer alteração é recusada pelo banco, inclusive se tentada por fora do app.
4. **Para alterar depois de assinar:**
   1. O fiscal toca **"Pedir para alterar"** e escreve a justificativa, com no mínimo 15 caracteres.
   2. A **chefia imediata** (coordenador; na ausência dele, o Diretor) autoriza ou recusa, com motivo. Ninguém autoriza o próprio pedido.
   3. Autorizado, a ficha destrava **uma vez**. A assinatura anterior fica registrada como "substituída", com o PDF antigo preservado no histórico.
   4. O fiscal corrige e **assina de novo** (versão 2, 3…).
   5. Tudo fica na trilha de auditoria: pedido, justificativa, quem autorizou, versões.
5. **A validação da chefia continua depois da assinatura**, como hoje: a chefia valida ou devolve a ficha assinada. Uma ficha **devolvida** pela chefia destrava para correção sem precisar de pedido, porque a devolução já é a autorização da chefia, e exige nova assinatura.
6. **Sem sinal:**
   - A assinatura **precisa do servidor**, porque é ele que confere a senha. Sem rede, o relatório fica **"aguardando assinatura"** em "Precisa de você", com um toque para assinar quando a rede voltar.
   - O PDF provisório sai marcado "NÃO ASSINADO — rascunho".
   - A senha de assinatura nunca é guardada no aparelho para assinar depois.

## Testes

- **Banco:**
  - só o fiscal da ficha assina, e com a senha certa;
  - bloqueio depois de 5 erros;
  - ficha assinada recusa alteração por qualquer caminho, inclusive REST direto;
  - destravamento só com pedido justificado e autorização da chefia imediata ou do Diretor, nunca autoautorizado;
  - versões e histórico;
  - devolução da chefia exige nova assinatura;
  - isolamento entre municípios;
  - senha nunca legível por ninguém, nem pelo administrador;
  - prova por mutação das regras-chave.
- **Tela:**
  - fluxo completo no celular: criar senha, assinar, tentar editar (travado), pedir alteração, autorizar, editar e assinar de novo;
  - sem sinal: "aguardando assinatura";
  - toque duplo em assinar não gera duas assinaturas.

## Decisões (aprovadas pelo cliente em 03/12/2026)

1. **Confirmação da identidade ao assinar: senha de assinatura de 6 dígitos**, separada da senha de login, conferida pelo servidor e guardada só como resumo (hash com sal). Ela nunca fica no aparelho. O próprio fiscal troca a senha usando a senha de assinatura atual (a senha criada, inclusive depois de zerada, aguarda a liberação da chefia — revisão de segurança 1, A1). Cinco erros seguidos bloqueiam a assinatura, e o desbloqueio é feito pela chefia ou pelo administrador, com registro. Ninguém vê a senha de outro; o administrador só pode zerá-la.
2. **Quem autoriza alterar uma ficha assinada: a chefia imediata do fiscal (coordenador)**, com o **Diretor** como alternativa na ausência ou nas férias dela. Ninguém autoriza o próprio pedido. É a mesma cadeia da produtividade.
3. **Sem sinal: a assinatura só acontece com rede.** O relatório sai como rascunho marcado "NÃO ASSINADO" e fica em "Precisa de você", e o fiscal assina com um toque e a senha quando a rede voltar. Nada que permita assinar fica guardado no aparelho.

## Riscos

| Risco | Como trato |
|---|---|
| Fiscal esquecer a senha de assinatura | A administração zera; ele cria outra com a senha de login e a chefia a libera. O bloqueio é liberado pela chefia ou pelo administrador. |
| Fichas antigas, sem assinatura | Continuam como estão. A regra vale para o que for assinado a partir da 2.14.2, e as antigas podem ser assinadas quando o fiscal abrir. |
| Conflito com a validação já existente | Ordem clara: assinar → chefia valida ou devolve. Coberta por teste. |

**Reversão:** a migração é idempotente e traz o script de reversão. O app volta para a 2.14.1.
