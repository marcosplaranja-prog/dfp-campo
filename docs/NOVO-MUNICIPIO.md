# Como preparar o DFP Campo para outra prefeitura

O código é o mesmo para todos os municípios. Para uma nova prefeitura você só cria **dados**:

| O quê | Arquivo | Quem fornece |
|---|---|---|
| Cadastro do município | `supabase/municipios/<id>.sql` | TI + fiscalização |
| Brasão | `app/municipios/<id>/brasao.png` | comunicação da prefeitura |
| Base jurídica (normas, catálogo de infrações, tabela de valores, regras de exigência) | `app/municipios/<id>/base-juridica.json` | fiscalização + Procuradoria |
| Configuração da publicação | `config.js` (nuvem) ou `deploy/.env` (servidor próprio) | TI |

`<id>` usa minúsculas, sem acento e com a UF: `campos-dos-goytacazes-rj`, `manaus-am`.

## 1. Cadastro do município (SQL)

Copie `supabase/municipios/_modelo.sql` para `supabase/municipios/<id>.sql` e preencha:

- **Identificação:** nome, UF, sigla do órgão, domínio do e-mail institucional, endereço oficial do app.
- **`fuso_horario`:** nome IANA. Estados fora do horário de Brasília: AC `America/Rio_Branco`; AM/RR/RO `America/Manaus`, `America/Boa_Vista`, `America/Porto_Velho`; MT/MS `America/Cuiaba`, `America/Campo_Grande`; Fernando de Noronha `America/Noronha`. O fuso define o "hoje" da data do fato e o ano da numeração.
- **`numeracao`:**
  - prefixos do Auto de Infração e da Intimação, de 1 a 6 letras, conforme a norma local (ex.: `AIF`, `NOT`);
  - quantidade de dígitos (3 a 8);
  - validade do talão em dias.

  **Os prefixos travam depois do 1º documento emitido.**
- **`identidade`:**
  - nomes que saem no cabeçalho dos PDFs (prefeitura, secretaria, departamento);
  - cores;
  - caminho do brasão.
- **`canais`:** endereço/canal de atendimento (sai na intimação e no aviso legal), e-mail de atendimento, link oficial da tabela de multas.
- **`territorio`:** centro do mapa `[lat, lng]` e lista de bairros.
- **Coordenações** e **tabela de valores por vigência** (`dfp_tabela_valores`): uma linha por código e vigência, com a norma.

Rode depois do esquema-base, em homologação primeiro:

```bash
psql "$DATABASE_URL" -f supabase/municipios/<id>.sql
```

No servidor próprio, ponha `DFP_MUNICIPIO=<id>` no `deploy/.env` e rode `bash deploy/instalar.sh`.

Depois de instalado, o administrador ajusta quase tudo pela tela **Administração → Município** (nomes, cores, fuso, bairros, endereço). O arquivo SQL serve para a carga inicial e para reinstalações; em reexecuções, o que foi ajustado no painel prevalece.

## 2. Brasão

PNG horizontal, fundo branco ou transparente, cerca de 520×160 px, menos de 100 KB. Salve em `app/municipios/<id>/brasao.png` e aponte `identidade.brasao_url` para esse caminho. Ele aparece no login, no topo do app e na ficha em PDF.

## 3. Configuração da publicação

- **Nuvem:** copie `app/config.exemplo.js` para `app/config.js` e preencha `supabaseUrl`, a chave pública, `tenantPadrao: '<id>'`, `dominioEmail`, `validacaoBaseUrl` e `baseJuridicaUrl: 'municipios/<id>/base-juridica.json'`.
- **Servidor próprio:** o contêiner gera o `config.js` sozinho e usa `municipios/<id>/base-juridica.json` e `municipios/<id>/brasao.png` se existirem.

## 4. Base jurídica do município (JSON)

O app carrega um único JSON, que também fica guardado no aparelho para uso offline. O de Niterói está em `app/municipios/niteroi-rj/base-juridica.json` e serve de exemplo completo. Estrutura:

```jsonc
{
  "versao": "2027.01",
  "municipio": "<id>",
  "descricao": "Base jurídica do DFP Campo (<Município>/UF)",

  // Vigências da tabela de valores. A "chave" liga cada valor à sua vigência.
  "vigencias": [
    { "chave": "v2026", "inicio": "2026-01-01", "fim": "2026-12-31", "rotulo": "Decreto 100/2025 (Vigência 2026)", "norma_curta": "Dec. 100/25" },
    { "chave": "v2027", "inicio": "2027-01-01", "fim": "2027-12-31", "rotulo": "Decreto 200/2026 (Vigência 2027)", "norma_curta": "Dec. 200/26" }
  ],

  // Valores por referência e vigência (o app mostra até as 3 últimas vigências e usa a da DATA DO FATO no auto)
  "ref_values": {
    "M": { "M1": { "v2026": 100.0, "v2027": 104.5 }, "M2": { "v2026": 200.0, "v2027": 209.0 } },
    "MA_SONORA": [ { "faixa": "Até 05 dB(A)", "ref": "MA10", "v2026": 1000.0, "v2027": 1045.0 } ]
  },

  // Textos da tabela de valores
  "rotulos_valores": {
    "titulo_m": "Multas (Anexo I da Lei nº …)",
    "titulo_ma": "Multas Ambientais — Poluição Sonora (Lei nº …)",
    "nota_m": "Fonte: Decretos 100/25 e 200/26",
    "nota_ma": "Observação sobre a forma de cálculo, se houver",
    "complemento_sancao_m": "c/c Anexo I da Lei nº …"
  },

  // Irregularidade (texto da ficha) → exigência + base legal + prazo + PENALIDADE, usadas para pré-preencher a INTIMAÇÃO.
  // "padrao" é uma expressão regular aplicada ao texto sem acentos e em minúsculas.
  // "sancao_ids" (v2.12): ids do "penalty_catalog" que podem ser a penalidade se a intimação for descumprida; o app escolhe
  // o que mais combina com o fato (as palavras que acionaram a regra pesam mais) e mostra os outros como opções.
  // Sem "sancao_ids", o app procura no catálogo pelo texto do fato.
  "regras_exigencia": {
    "sem_texto": { "base_legal": "Lei nº … (Código de Posturas), Art. …", "prazo_dias": 10, "sancao_ids": ["p_residual"] },
    "padrao":    { "exigencia_modelo": "Sanar as irregularidades constatadas ({irregularidades}) e comprovar a regularização junto ao órgão.",
                   "base_legal": "Lei nº …, Art. …", "prazo_dias": 10, "sancao_ids": ["p_residual"] },
    "regras": [
      { "padrao": "alvara|licenca|funcionamento", "marcar": "alvara",
        "exigencia": "Apresentar Alvará de Funcionamento vigente…", "base_legal": "Lei nº …, Art. …", "prazo_dias": 10,
        "sancao_ids": ["p_alvara"] }
    ]
  },

  // Catálogo de infrações (busca do enquadramento) e normas consolidadas (busca de artigos e contexto da IA)
  "penalty_catalog": [ { "id": "…", "infracao": "…", "lawId": "posturas", "lei": "…", "art": "…", "ref": "M2", "obsRef": "", "medida": "…", "kw": "palavras chave" } ],
  "legal_docs": [ { "id": "posturas", "title": "Código de Posturas (Lei nº …)", "short": "Posturas", "year": "2008", "builtin": true,
                    "articles": [ { "a": "Art. 1º", "s": "Seção/Título", "t": "Texto do artigo" } ] } ]
}
```

Valores aceitos em `marcar`: `alvara`, `publicidade`, `ocupacao_solo`, `pta`, `outras` (as caixas de seleção da intimação).

**Ano novo / nova resolução:**

1. Acrescente a vigência em `vigencias` e as chaves novas em `ref_values`.
2. Insira as linhas novas em `dfp_tabela_valores`.

Não apague as vigências antigas: documentos com data do fato antiga ainda dependem delas.

**Revisão:** a base jurídica é conteúdo normativo. Antes de produção, a Procuradoria confere:

- o catálogo;
- as regras de exigência;
- os prazos;
- os valores.

## 5. Checklist do novo município

- [ ] `supabase/municipios/<id>.sql` revisado (nomes oficiais, fuso, prefixos, bairros, valores).
- [ ] Brasão no tamanho certo.
- [ ] Base jurídica revisada pela Procuradoria.
- [ ] Domínio oficial e DNS (app e API).
- [ ] SMTP institucional com SPF/DKIM.
- [ ] Projeto/servidor de **homologação** separado da produção.
- [ ] 1º administrador cadastrado; teste de aceite (`docs/IMPLANTACAO.md` §7) aprovado.
- [ ] `docs/CHECKLIST-JURIDICO-LGPD.md` com a Procuradoria e o Encarregado de Dados.
