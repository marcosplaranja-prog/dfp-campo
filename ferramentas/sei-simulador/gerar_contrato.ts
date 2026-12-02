// Gera supabase/functions/_shared/sei/contrato_wsdl.ts a partir do WSDL de REFERÊNCIA do SEI 5.x (wsdl/sei-5x-referencia.wsdl,
// cópia fiel do WSDL público de sei.pe.gov.br — o WSDL é o mesmo em toda instalação da mesma versão; só muda o endereço).
// CRITICA S1: este contrato é só a REFERÊNCIA do DFP. A ativação de uma instância (DIRETO/PULL) exige o WSDL DA PRÓPRIA
// instância verificado pelo teste de contrato (descoberta.ts → compararContrato).
//
// Uso:   deno run --allow-read --allow-write ferramentas/sei-simulador/gerar_contrato.ts            (grava)
//        deno run --allow-read ferramentas/sei-simulador/gerar_contrato.ts --conferir              (só confere; sai 1 se diferente)
import { impressaoDigital, lerWsdl, tiposUsados, type ContratoSei } from "../../supabase/functions/_shared/sei/wsdl.ts";

const RAIZ = new URL("../../", import.meta.url);
const WSDL = new URL("ferramentas/sei-simulador/wsdl/sei-5x-referencia.wsdl", RAIZ);
const SAIDA = new URL("supabase/functions/_shared/sei/contrato_wsdl.ts", RAIZ);

/** operações do SeiWS usadas pelo DFP (síntese §7.4) — nomes exatos do WSDL */
export const OPERACOES_USADAS = [
  // escrita
  "gerarProcedimento", "incluirDocumento", "adicionarArquivo", "adicionarConteudoArquivo", "lancarAndamento", "enviarProcesso",
  "concluirProcesso", "reabrirProcesso", "relacionarProcesso",
  // estratégia G (bloco de assinatura)
  "gerarBloco", "incluirDocumentoBloco", "disponibilizarBloco", "concluirBloco",
  // leitura e acompanhamento
  "consultarProcedimento", "consultarDocumento", "consultarBloco", "listarAndamentos",
  // configuração e descoberta
  "listarUnidades", "listarTiposProcedimento", "listarSeries", "listarHipotesesLegais", "listarFeriados", "listarExtensoesPermitidas",
  "listarUsuarios",
] as const;

/** campos que o DFP preenche ou lê, por tipo: ausentes no WSDL da instância = divergência (o resto é só aviso) */
export const CAMPOS_ESSENCIAIS: Record<string, readonly string[]> = {
  Procedimento: ["IdTipoProcedimento", "Especificacao", "Assuntos", "Interessados", "Observacao", "NivelAcesso", "IdHipoteseLegal"],
  Documento: ["Tipo", "ProtocoloProcedimento", "IdSerie", "Numero", "NomeArvore", "Data", "Descricao", "Remetente", "Interessados",
    "NomeArquivo", "NivelAcesso", "IdHipoteseLegal", "Conteudo", "IdArquivo", "SinBloqueado"],
  Remetente: ["Nome"],
  Interessado: ["Nome", "Cnpj"],
  Assunto: ["CodigoEstruturado"],
  AtributoAndamento: ["Nome", "Valor", "IdOrigem"],
  RetornoGeracaoProcedimento: ["IdProcedimento", "ProcedimentoFormatado", "LinkAcesso", "RetornoInclusaoDocumentos"],
  RetornoInclusaoDocumento: ["IdDocumento", "DocumentoFormatado", "LinkAcesso"],
  RetornoConsultaProcedimento: ["IdProcedimento", "ProcedimentoFormatado", "Especificacao", "DataAutuacao", "LinkAcesso", "TipoProcedimento",
    "AndamentoGeracao", "UltimoAndamento", "UnidadesProcedimentoAberto", "Assuntos", "Interessados", "Observacoes", "ProcedimentosRelacionados"],
  RetornoConsultaDocumento: ["IdDocumento", "DocumentoFormatado", "ProcedimentoFormatado", "Serie", "Numero", "Data", "LinkAcesso", "Assinaturas"],
  Assinatura: ["Nome", "CargoFuncao", "DataHora", "IdUsuario", "Sigla"],
  RetornoConsultaBloco: ["IdBloco", "Estado", "Protocolos"],
  ProtocoloBloco: ["ProtocoloFormatado", "Assinaturas"],
  Andamento: ["IdAndamento", "IdTarefa", "Descricao", "DataHora", "Unidade", "Usuario", "Atributos"],
  Unidade: ["IdUnidade", "Sigla", "Descricao"],
  Usuario: ["IdUsuario", "Sigla", "Nome"],
  Serie: ["IdSerie", "Nome"],
  TipoProcedimento: ["IdTipoProcedimento", "Nome"],
  HipoteseLegal: ["IdHipoteseLegal", "Nome", "NivelAcesso"],
  Feriado: ["Data", "Descricao"],
  ArquivoExtensao: ["IdArquivoExtensao", "Extensao"],
  UnidadeProcedimentoAberto: ["Unidade"],
  Observacao: ["Descricao", "Unidade"],
  ProcedimentoResumido: ["ProcedimentoFormatado"],
};

export async function gerar(): Promise<string> {
  const w = lerWsdl(await Deno.readTextFile(WSDL));
  const tudo = await impressaoDigital(w);
  const usados = await impressaoDigital(w, OPERACOES_USADAS);
  const faltam = OPERACOES_USADAS.filter((o) => !w.operacoes[o]);
  if (faltam.length) throw new Error(`WSDL de referência sem as operações: ${faltam.join(", ")}`);
  const tipos = [...tiposUsados(w, OPERACOES_USADAS)].sort();
  const sub: ContratoSei = {
    namespace: w.namespace,
    operacoes: Object.fromEntries(OPERACOES_USADAS.map((o) => [o, w.operacoes[o]])),
    tipos: Object.fromEntries(tipos.map((t) => [t, w.tipos[t]])),
  };
  const linhas: string[] = [];
  linhas.push("// GERADO por ferramentas/sei-simulador/gerar_contrato.ts — NÃO EDITE À MÃO.");
  linhas.push("// Fonte: ferramentas/sei-simulador/wsdl/sei-5x-referencia.wsdl (WSDL público do SEI 5.x de sei.pe.gov.br).");
  linhas.push("// Contrato de REFERÊNCIA (CRITICA S1): cada instância só opera depois do teste de contrato com o SEU WSDL.");
  linhas.push("// Partes das operações na ORDEM do WSDL (o SoapServer do PHP em RPC/encoded é posicional).");
  linhas.push('import type { ContratoSei } from "./wsdl.ts";');
  linhas.push("");
  linhas.push(`/** impressão digital canônica do WSDL de referência INTEIRO (${Object.keys(w.operacoes).length} operações, ${Object.keys(w.tipos).length} tipos) */`);
  linhas.push(`export const REFERENCIA_SHA256 = "${tudo}";`);
  linhas.push("/** impressão digital canônica só das operações usadas pelo DFP (e dos tipos que elas alcançam) */");
  linhas.push(`export const REFERENCIA_USADO_SHA256 = "${usados}";`);
  linhas.push("");
  linhas.push(`export const OPERACOES_USADAS = ${JSON.stringify(OPERACOES_USADAS)} as const;`);
  linhas.push("export type OperacaoSei = typeof OPERACOES_USADAS[number];");
  linhas.push("");
  linhas.push("/** campos que o DFP preenche ou lê (ausentes no WSDL da instância = contrato divergente) */");
  linhas.push("export const CAMPOS_ESSENCIAIS: Record<string, readonly string[]> = {");
  for (const [k, v] of Object.entries(CAMPOS_ESSENCIAIS)) linhas.push(`  ${k}: ${JSON.stringify(v)},`);
  linhas.push("};");
  linhas.push("");
  linhas.push("export const CONTRATO_REFERENCIA: ContratoSei = {");
  linhas.push(`  namespace: ${JSON.stringify(sub.namespace)},`);
  linhas.push("  operacoes: {");
  for (const o of OPERACOES_USADAS) {
    const op = sub.operacoes[o];
    linhas.push(`    ${o}: {`);
    linhas.push(`      nome: ${JSON.stringify(op.nome)}, soapAction: ${JSON.stringify(op.soapAction)}, estilo: ${JSON.stringify(op.estilo)}, uso: ${JSON.stringify(op.uso)}, namespace: ${JSON.stringify(op.namespace)},`);
    linhas.push(`      entrada: [${op.entrada.map((p) => `{ nome: ${JSON.stringify(p.nome)}, tipo: ${JSON.stringify(p.tipo)} }`).join(", ")}],`);
    linhas.push(`      saida: [${op.saida.map((p) => `{ nome: ${JSON.stringify(p.nome)}, tipo: ${JSON.stringify(p.tipo)} }`).join(", ")}],`);
    linhas.push("    },");
  }
  linhas.push("  },");
  linhas.push("  tipos: {");
  for (const t of tipos) {
    const ti = sub.tipos[t];
    if (!ti) continue;
    if (ti.categoria === "lista") {
      linhas.push(`    ${t}: { nome: ${JSON.stringify(t)}, categoria: "lista", item: ${JSON.stringify(ti.item)} },`);
    } else {
      linhas.push(`    ${t}: { nome: ${JSON.stringify(t)}, categoria: "estrutura", campos: [`);
      for (const f of ti.campos) {
        linhas.push(`      { nome: ${JSON.stringify(f.nome)}, tipo: ${JSON.stringify(f.tipo)}, minOccurs: ${f.minOccurs}, nillable: ${f.nillable} },`);
      }
      linhas.push("    ] },");
    }
  }
  linhas.push("  },");
  linhas.push("};");
  linhas.push("");
  return linhas.join("\n");
}

if (import.meta.main) {
  const texto = await gerar();
  if (Deno.args.includes("--conferir")) {
    const atual = await Deno.readTextFile(SAIDA).catch(() => "");
    if (atual !== texto) {
      console.error("contrato_wsdl.ts está desatualizado: rode gerar_contrato.ts");
      Deno.exit(1);
    }
    console.log("contrato_wsdl.ts confere com o WSDL de referência");
  } else {
    await Deno.writeTextFile(SAIDA, texto);
    console.log(`gravado ${SAIDA.pathname}`);
  }
}
