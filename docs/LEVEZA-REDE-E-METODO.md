# DFP Campo 2.13 — Método de fluxo dos documentos fiscais, leveza e rede

Este documento registra (1) o método adotado para acelerar a emissão e a validação do recebimento dos documentos fiscais,
(2) a avaliação de rede e peso do app, com o que foi implementado e medido, e (3) as recomendações que dependem de decisões
de infraestrutura do município.

## 1. Método: fluxo puxado pelo gargalo (Teoria das Restrições + Lean)

O ciclo de um documento fiscal é **emitir → assinar → entregar → ciência → prazo → (cumprimento ou auto)**. O prazo só corre
depois da **ciência**: ela é o **gargalo** (a restrição do sistema, na Teoria das Restrições de Goldratt). Ganhar tempo em
qualquer outra etapa não encurta o processo se o documento ficar parado esperando assinatura ou entrega.

O que a 2.13 faz com isso:

| Princípio | Como aparece no app |
|---|---|
| **Identificar a restrição** (TOC, passo 1) | Pendências ordenadas por urgência: prazo vencido → assinar → entregar → aguardando ciência. O indicador "dias até a ciência" e "% com ciência em até 7 dias" mede o gargalo por fiscal. |
| **Explorar a restrição** (TOC, passo 2) | Nada que trava a ciência fica escondido: o cartão **"N documentos esperam você"** no início e o número na aba Documentos. |
| **Subordinar o resto à restrição** (TOC, passo 3 / tambor-pulmão-corda) | A fila é **puxada** pelo próximo passo de cada documento (kanban de uma coluna por estado), e não pela ordem de emissão. |
| **Elevar a restrição** (TOC, passo 4) | **Assinatura em lote** (vários PDFs de uma vez, reconhecidos pelo número ou pelo conteúdo) — reduz o tempo de preparação (SMED) de N envios para 1. |
| **Fluxo unitário + um toque** (Lean) | Cada cartão leva direto ao passo certo do documento: Assinar agora, Entregar agora, Lavrar Auto (hipótese A) já preenchido, Cumprida. |
| **À prova de erro** (poka-yoke) | **Aviso ao lavrar**: documentos anteriores para o mesmo CPF/CNPJ, inscrição, nome ou endereço (logradouro + número) — evita ato duplicado e mostra a reincidência; atalho para o Auto vinculado à intimação vencida. A emissão pelo app some da ficha que já tem documento de papel com foto. |
| **Gestão à vista** | Estatísticas da chefia com o resumo por fiscal (pendências, ciência, prazo vencido, autos anulados) e o mapa de calor por tipo de documento. |

O efeito esperado é medido no próprio painel: **queda do "dias até a ciência"** e do **"falta assinar"**, e alta do
**"% com ciência em até 7 dias"**, por fiscal e no município.

## 2. Leveza e rede — avaliação e o que foi implementado

### Diagnóstico (2.12)
- Antes da primeira tela, o navegador baixava e executava **~1,24 MB de JavaScript bloqueante**: Leaflet (148 KB), Chart.js (205 KB),
  Lucide completo (356 KB, ~1.700 ícones — o app usa 97), jsPDF (364 KB), QR Code (57 KB) e Supabase (112 KB).
- A conexão com o servidor de dados (DNS + TCP + TLS, 2 a 4 idas e voltas no 4G) só começava quando o código pedia o primeiro dado.

### Implementado (2.13)
| Medida | Ganho medido |
|---|---|
| Pacote de ícones só com os usados (`lucide-dfp.js`, gerado por `scripts/gerar-icones.mjs`; SVG idêntico ao do Lucide, conferido ícone a ícone) | 356 KB → **22 KB** (80 KB → 6 KB comprimido) |
| Chart.js **sob demanda** (só quando a chefia abre um painel com gráficos) | −205 KB na abertura (−69 KB comprimido) |
| jsPDF e QR Code com `defer` (não bloqueiam o desenho da tela; prontos antes de qualquer toque) | −421 KB de JS bloqueante |
| `preconnect` + `dns-prefetch` para o servidor do município logo no início; cabeçalho `Link: rel=preconnect` (na Cloudflare, **103 Early Hints**: a conexão começa antes de o HTML chegar) | DNS + TCP + TLS fora do caminho crítico do login |
| `dns-prefetch` para o servidor de mapas | resolução de nome antecipada |
| Service worker instala sempre a versão nova (`cache: 'reload'`); gráficos e mapa de calor guardados como opcionais | atualização sem arquivo antigo do cache HTTP |

| Índices de expressão no banco para o aviso ao lavrar e a fila de pendências (CPF/CNPJ, inscrição, nome e endereço normalizados) | com 20 mil documentos: aviso **~750 ms → ~10 ms**; pendências **~1,2 s → ~6 ms** |

**Total:** JS bloqueante de **~1,24 MB para ~0,28 MB** (−77%); **~530 KB a menos** baixados na abertura.

### Recomendações (dependem de infraestrutura do município)
1. **Domínio próprio na Cloudflare** (ex.: `campo.<municipio>.gov.br`) com HTTP/3 e 0-RTT ativos — menos idas e voltas em rede móvel ruim.
2. **Região do banco no Brasil** (São Paulo) — a maior latência de cada chamada é a distância física até o servidor de dados.
3. **Mesma origem para a API** (proxy da API do Supabase no mesmo domínio do app): elimina a pré-verificação CORS (OPTIONS) de cada
   endereço novo e uma conexão TLS. Exige cuidado com cabeçalhos de autenticação e limites de tamanho — avaliar com a TI.
4. **Separar o código do `index.html`** (hoje ~1,1 MB, 270 KB comprimido, com o JavaScript embutido) num arquivo `app.js` com `defer`:
   o HTML revalida a cada abertura (sem cache), o código ficaria no cache do aparelho até mudar de versão.
5. **TTL de DNS** de pelo menos 1 hora no domínio do app, para o celular não perguntar o endereço a cada abertura.
