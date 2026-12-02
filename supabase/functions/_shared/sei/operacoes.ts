// Operações do SeiWS usadas pelo DFP (síntese §7.4) — nomes e partes EXATOS do WSDL (contrato_wsdl.ts), com entrada e
// saída em objetos simples. Regras de `Documento` conferidas antes de chamar (sei-ws.md §7.1): externo "R" exige Data,
// NomeArquivo, Remetente e exatamente um entre Conteudo e IdArquivo; gerado "G" exige Conteudo ou ConteudoSecoes;
// IdTipoConferencia só para digitalizado (o PDF do DFP é nato-digital: nunca enviado); restrito/sigiloso exige hipótese.
import { ClienteSei } from "./cliente.ts";
import type { ValorSoap } from "./xml.ts";

export interface UnidadeSei {
  id: string;
  sigla: string;
  descricao: string;
}
export interface UsuarioSei {
  id: string;
  sigla: string;
  nome: string;
}
export interface AtributoSei {
  nome: string;
  valor: string;
  id_origem?: string;
}
export interface AndamentoSei {
  id_andamento?: string;
  id_tarefa?: string;
  descricao: string;
  data_hora: string;
  unidade?: UnidadeSei;
  usuario?: UsuarioSei;
  atributos: AtributoSei[];
}
export interface AssinaturaSei {
  nome: string;
  cargo: string;
  data_hora: string;
  id_usuario: string;
  sigla: string;
  id_origem?: string;
  id_orgao?: string;
}

/** contato (Remetente/Interessado/Destinatario): o DFP só usa Nome e, na PJ, o CNPJ */
export interface ContatoSei {
  Nome?: string | null;
  Cnpj?: string | null;
  Cpf?: string | null;
  Sigla?: string | null;
  IdContato?: string | null;
}

/** estrutura Documento do WSDL (só os campos usados; os demais vão nulos) */
export interface DocumentoSei {
  Tipo: "R" | "G";
  ProtocoloProcedimento?: string | null;
  IdSerie: string;
  Numero?: string | null;
  NomeArvore?: string | null;
  Data?: string | null;
  Descricao?: string | null;
  Remetente?: ContatoSei | null;
  Interessados?: ContatoSei[];
  Observacao?: string | null;
  NomeArquivo?: string | null;
  NivelAcesso?: string | null;
  IdHipoteseLegal?: string | null;
  Conteudo?: string | null;
  IdArquivo?: string | null;
  SinBloqueado?: "S" | "N" | null;
}

export interface ProcedimentoSei {
  IdTipoProcedimento: string;
  Especificacao?: string | null;
  Assuntos: { CodigoEstruturado: string; Descricao?: string | null }[];
  Interessados: ContatoSei[];
  Observacao?: string | null;
  NivelAcesso: string;
  IdHipoteseLegal?: string | null;
}

/** problemas de um Documento antes do envio (vazio = ok) */
export function validarDocumento(d: DocumentoSei, noProcessoNovo = false): string[] {
  const p: string[] = [];
  const v = (x: unknown) => typeof x === "string" && x.trim() !== "";
  if (d.Tipo !== "R" && d.Tipo !== "G") p.push("Tipo deve ser R (externo) ou G (gerado)");
  if (!v(d.IdSerie)) p.push("IdSerie (tipo de documento) obrigatório");
  if (!noProcessoNovo && !v(d.ProtocoloProcedimento)) p.push("ProtocoloProcedimento obrigatório em incluirDocumento");
  if (d.Tipo === "R") {
    if (!v(d.Data) || !/^\d{2}\/\d{2}\/\d{4}$/.test(d.Data!)) p.push("documento externo exige Data dd/mm/aaaa");
    if (!v(d.NomeArquivo)) p.push("documento externo exige NomeArquivo");
    if (!d.Remetente || !v(d.Remetente.Nome)) p.push("documento externo exige Remetente com Nome");
    if (v(d.Conteudo) === v(d.IdArquivo)) p.push("documento externo exige exatamente um entre Conteudo e IdArquivo");
  } else if (d.Tipo === "G") {
    if (!v(d.Conteudo)) p.push("documento gerado exige Conteudo (HTML em Base64)");
    if (v(d.IdArquivo)) p.push("documento gerado não aceita IdArquivo");
  }
  p.push(...validarAcesso(d.NivelAcesso, d.IdHipoteseLegal, "documento"));
  return p;
}

/** nível de acesso (S3/§7.6): 0 público sem hipótese; 1 restrito com hipótese; sigiloso (2) nunca pelo DFP */
export function validarAcesso(nivel: string | null | undefined, hipotese: string | null | undefined, onde: string): string[] {
  if (nivel === "0") return hipotese ? [`${onde}: público (0) não leva hipótese legal`] : [];
  if (nivel === "1") return hipotese && String(hipotese).trim() ? [] : [`${onde}: restrito (1) exige hipótese legal`];
  if (nivel === "2") return [`${onde}: o DFP nunca envia documento sigiloso (2)`];
  return [`${onde}: nível de acesso inválido (${nivel ?? "vazio"})`];
}

function s(x: unknown): string {
  return x === null || x === undefined ? "" : String(x);
}
function lista(x: unknown): Record<string, unknown>[] {
  return Array.isArray(x) ? x.filter((i) => i && typeof i === "object") as Record<string, unknown>[] : [];
}
function obj(x: unknown): Record<string, unknown> {
  return x && typeof x === "object" && !Array.isArray(x) ? x as Record<string, unknown> : {};
}
export function unidadeDe(x: unknown): UnidadeSei | undefined {
  const o = obj(x);
  return o.IdUnidade === undefined && o.Sigla === undefined ? undefined : { id: s(o.IdUnidade), sigla: s(o.Sigla), descricao: s(o.Descricao) };
}
export function usuarioDe(x: unknown): UsuarioSei | undefined {
  const o = obj(x);
  return o.IdUsuario === undefined && o.Sigla === undefined ? undefined : { id: s(o.IdUsuario), sigla: s(o.Sigla), nome: s(o.Nome) };
}
export function andamentoDe(x: unknown): AndamentoSei | undefined {
  const o = obj(x);
  if (!Object.keys(o).length) return undefined;
  return {
    id_andamento: o.IdAndamento === undefined ? undefined : s(o.IdAndamento),
    id_tarefa: o.IdTarefa === undefined ? undefined : s(o.IdTarefa),
    descricao: s(o.Descricao),
    data_hora: s(o.DataHora),
    unidade: unidadeDe(o.Unidade),
    usuario: usuarioDe(o.Usuario),
    atributos: lista(o.Atributos).map((a) => ({ nome: s(a.Nome), valor: s(a.Valor), id_origem: a.IdOrigem === undefined ? undefined : s(a.IdOrigem) })),
  };
}
export function assinaturaDe(x: unknown): AssinaturaSei {
  const o = obj(x);
  return {
    nome: s(o.Nome), cargo: s(o.CargoFuncao), data_hora: s(o.DataHora), id_usuario: s(o.IdUsuario), sigla: s(o.Sigla),
    id_origem: o.IdOrigem === undefined ? undefined : s(o.IdOrigem), id_orgao: o.IdOrgao === undefined ? undefined : s(o.IdOrgao),
  };
}

export interface ProcessoConsultado {
  id_procedimento: string;
  procedimento_formatado: string;
  especificacao: string;
  data_autuacao: string;
  link_acesso: string;
  tipo_procedimento?: { id: string; nome: string };
  andamento_geracao?: AndamentoSei;
  ultimo_andamento?: AndamentoSei;
  unidades_abertas: { unidade?: UnidadeSei; usuario_atribuicao?: UsuarioSei }[];
  assuntos: { codigo: string; descricao: string }[];
  interessados: { nome: string; cpf: string; cnpj: string; sigla: string }[];
  observacoes: { descricao: string; unidade?: UnidadeSei }[];
  relacionados: { id_procedimento: string; procedimento_formatado: string; tipo?: string }[];
}

export interface DocumentoConsultado {
  id_procedimento: string;
  procedimento_formatado: string;
  id_documento: string;
  documento_formatado: string;
  link_acesso: string;
  serie?: { id: string; nome: string };
  numero: string;
  data: string;
  descricao: string;
  assinaturas: AssinaturaSei[];
  unidade_elaboradora?: UnidadeSei;
  andamento_geracao?: AndamentoSei;
}

export interface BlocoConsultado {
  id_bloco: string;
  estado: string;
  tipo: string;
  protocolos: { protocolo_formatado: string; identificacao: string; assinaturas: AssinaturaSei[] }[];
}

const SN = (b: boolean | undefined, padrao = false) => ((b ?? padrao) ? "S" : "N");

export class OperacoesSei {
  constructor(readonly cliente: ClienteSei) {}

  private documentoParaSoap(d: DocumentoSei): Record<string, ValorSoap> {
    const contato = (c: ContatoSei | null | undefined) =>
      c ? { IdContato: c.IdContato ?? null, Cpf: c.Cpf ?? null, Cnpj: c.Cnpj ?? null, Sigla: c.Sigla ?? null, Nome: c.Nome ?? null } : null;
    return {
      Tipo: d.Tipo, IdProcedimento: null, ProtocoloProcedimento: d.ProtocoloProcedimento ?? null, IdSerie: d.IdSerie, Numero: d.Numero ?? null,
      NomeArvore: d.NomeArvore ?? null, DinValor: null, Data: d.Data ?? null, Descricao: d.Descricao ?? null, IdTipoConferencia: null,
      SinArquivamento: "N", Remetente: contato(d.Remetente), Interessados: (d.Interessados ?? []).map((c) => contato(c)), Destinatarios: [],
      Observacao: d.Observacao ?? null, NomeArquivo: d.NomeArquivo ?? null, NivelAcesso: d.NivelAcesso ?? null, IdHipoteseLegal: d.IdHipoteseLegal ?? null,
      Conteudo: d.Conteudo ?? null, ConteudoSecoes: null, ConteudoMTOM: null, IdArquivo: d.IdArquivo ?? null, Campos: [],
      SinBloqueado: d.SinBloqueado ?? null, IdItemEtapa: null,
    };
  }

  /** campos que a instância não declara são retirados (só vão os que o WSDL dela tem) */
  private ajustarAoContrato(tipo: string, v: Record<string, ValorSoap>): Record<string, ValorSoap> {
    const def = this.cliente.contrato.tipos[tipo];
    if (!def || def.categoria !== "estrutura") return v;
    const nomes = new Set(def.campos.map((c) => c.nome));
    const r: Record<string, ValorSoap> = {};
    for (const [k, x] of Object.entries(v)) if (nomes.has(k) || (x !== null && x !== undefined && !(Array.isArray(x) && x.length === 0))) r[k] = x;
    return r;
  }

  async gerarProcedimento(a: {
    idUnidade: string;
    procedimento: ProcedimentoSei;
    documentos: DocumentoSei[];
    unidadesEnvio?: string[];
    sinManterAbertoUnidade?: boolean;
    sinEnviarEmailNotificacao?: boolean;
  }) {
    const proc = this.ajustarAoContrato("Procedimento", {
      IdTipoProcedimento: a.procedimento.IdTipoProcedimento, NumeroProtocolo: null, DataAutuacao: null,
      Especificacao: a.procedimento.Especificacao ?? null,
      Assuntos: a.procedimento.Assuntos.map((x) => ({ CodigoEstruturado: x.CodigoEstruturado, Descricao: x.Descricao ?? null })),
      Interessados: a.procedimento.Interessados.map((c) => ({ IdContato: null, Cpf: c.Cpf ?? null, Cnpj: c.Cnpj ?? null, Sigla: null, Nome: c.Nome ?? null })),
      Observacao: a.procedimento.Observacao ?? null, NivelAcesso: a.procedimento.NivelAcesso, IdHipoteseLegal: a.procedimento.IdHipoteseLegal ?? null,
      IdTipoPrioridade: null,
    });
    const r = obj(await this.cliente.chamar("gerarProcedimento", {
      IdUnidade: a.idUnidade, Procedimento: proc, Documentos: a.documentos.map((d) => this.ajustarAoContrato("Documento", this.documentoParaSoap(d))),
      ProcedimentosRelacionados: [], UnidadesEnvio: a.unidadesEnvio ?? [], SinManterAbertoUnidade: SN(a.sinManterAbertoUnidade, true),
      SinEnviarEmailNotificacao: SN(a.sinEnviarEmailNotificacao), DataRetornoProgramado: null, DiasRetornoProgramado: null,
      SinDiasUteisRetornoProgramado: "N", IdMarcador: null, TextoMarcador: null, DataControlePrazo: null, DiasControlePrazo: null,
      SinDiasUteisControlePrazo: "N",
    }));
    return {
      id_procedimento: s(r.IdProcedimento), procedimento_formatado: s(r.ProcedimentoFormatado), link_acesso: s(r.LinkAcesso),
      documentos: lista(r.RetornoInclusaoDocumentos).map((d) => ({ id_documento: s(d.IdDocumento), documento_formatado: s(d.DocumentoFormatado), link_acesso: s(d.LinkAcesso) })),
    };
  }

  async incluirDocumento(idUnidade: string, d: DocumentoSei) {
    const r = obj(await this.cliente.chamar("incluirDocumento", { IdUnidade: idUnidade, Documento: this.ajustarAoContrato("Documento", this.documentoParaSoap(d)) }));
    return { id_documento: s(r.IdDocumento), documento_formatado: s(r.DocumentoFormatado), link_acesso: s(r.LinkAcesso) };
  }

  async adicionarArquivo(idUnidade: string, nome: string, tamanho: number, hashMd5: string, conteudoBase64: string): Promise<string> {
    return s(await this.cliente.chamar("adicionarArquivo", { IdUnidade: idUnidade, Nome: nome, Tamanho: String(tamanho), Hash: hashMd5, Conteudo: conteudoBase64 }));
  }

  async adicionarConteudoArquivo(idUnidade: string, idArquivo: string, conteudoBase64: string): Promise<string> {
    return s(await this.cliente.chamar("adicionarConteudoArquivo", { IdUnidade: idUnidade, IdArquivo: idArquivo, Conteudo: conteudoBase64 }));
  }

  async lancarAndamento(idUnidade: string, protocolo: string, idTarefa: string, atributos: AtributoSei[]): Promise<AndamentoSei | undefined> {
    const r = await this.cliente.chamar("lancarAndamento", {
      IdUnidade: idUnidade, ProtocoloProcedimento: protocolo, IdTarefa: idTarefa, IdTarefaModulo: null,
      Atributos: atributos.map((a) => ({ Nome: a.nome, Valor: a.valor, IdOrigem: a.id_origem ?? null })),
    });
    return andamentoDe(r);
  }

  async enviarProcesso(a: {
    idUnidade: string;
    protocolo: string;
    unidadesDestino: string[];
    sinManterAbertoUnidade?: boolean;
    sinRemoverAnotacao?: boolean;
    sinEnviarEmailNotificacao?: boolean;
    sinReabrir?: boolean;
  }): Promise<string> {
    return s(await this.cliente.chamar("enviarProcesso", {
      IdUnidade: a.idUnidade, ProtocoloProcedimento: a.protocolo, UnidadesDestino: a.unidadesDestino, SinManterAbertoUnidade: SN(a.sinManterAbertoUnidade, true),
      SinRemoverAnotacao: SN(a.sinRemoverAnotacao), SinEnviarEmailNotificacao: SN(a.sinEnviarEmailNotificacao, true), DataRetornoProgramado: null,
      DiasRetornoProgramado: null, SinDiasUteisRetornoProgramado: "N", SinReabrir: SN(a.sinReabrir, true),
    }));
  }

  async concluirProcesso(idUnidade: string, protocolo: string): Promise<string> {
    return s(await this.cliente.chamar("concluirProcesso", { IdUnidade: idUnidade, ProtocoloProcedimento: protocolo }));
  }

  async reabrirProcesso(idUnidade: string, protocolo: string): Promise<string> {
    return s(await this.cliente.chamar("reabrirProcesso", { IdUnidade: idUnidade, ProtocoloProcedimento: protocolo }));
  }

  async relacionarProcesso(idUnidade: string, protocolo1: string, protocolo2: string): Promise<string> {
    return s(await this.cliente.chamar("relacionarProcesso", { IdUnidade: idUnidade, ProtocoloProcedimento1: protocolo1, ProtocoloProcedimento2: protocolo2 }));
  }

  async gerarBloco(a: { idUnidade: string; descricao: string; unidadesDisponibilizacao: string[]; documentos: string[]; sinDisponibilizar?: boolean }): Promise<string> {
    return s(await this.cliente.chamar("gerarBloco", {
      IdUnidade: a.idUnidade, Tipo: "A", Descricao: a.descricao, UnidadesDisponibilizacao: a.unidadesDisponibilizacao, Documentos: a.documentos,
      SinDisponibilizar: SN(a.sinDisponibilizar, true),
    }));
  }

  async incluirDocumentoBloco(idUnidade: string, idBloco: string, protocoloDocumento: string, anotacao?: string): Promise<string> {
    return s(await this.cliente.chamar("incluirDocumentoBloco", { IdUnidade: idUnidade, IdBloco: idBloco, ProtocoloDocumento: protocoloDocumento, Anotacao: anotacao ?? null }));
  }

  async disponibilizarBloco(idUnidade: string, idBloco: string): Promise<string> {
    return s(await this.cliente.chamar("disponibilizarBloco", { IdUnidade: idUnidade, IdBloco: idBloco }));
  }

  async concluirBloco(idUnidade: string, idBloco: string): Promise<string> {
    return s(await this.cliente.chamar("concluirBloco", { IdUnidade: idUnidade, IdBloco: idBloco }));
  }

  async consultarProcedimento(idUnidade: string | null, protocolo: string, f: {
    assuntos?: boolean; interessados?: boolean; observacoes?: boolean; andamentoGeracao?: boolean; andamentoConclusao?: boolean;
    ultimoAndamento?: boolean; unidadesAbertas?: boolean; relacionados?: boolean; anexados?: boolean;
  } = {}): Promise<ProcessoConsultado> {
    const r = obj(await this.cliente.chamar("consultarProcedimento", {
      IdUnidade: idUnidade, ProtocoloProcedimento: protocolo, SinRetornarAssuntos: SN(f.assuntos), SinRetornarInteressados: SN(f.interessados),
      SinRetornarObservacoes: SN(f.observacoes), SinRetornarAndamentoGeracao: SN(f.andamentoGeracao), SinRetornarAndamentoConclusao: SN(f.andamentoConclusao),
      SinRetornarUltimoAndamento: SN(f.ultimoAndamento), SinRetornarUnidadesProcedimentoAberto: SN(f.unidadesAbertas),
      SinRetornarProcedimentosRelacionados: SN(f.relacionados), SinRetornarProcedimentosAnexados: SN(f.anexados),
    }));
    const tp = obj(r.TipoProcedimento);
    return {
      id_procedimento: s(r.IdProcedimento), procedimento_formatado: s(r.ProcedimentoFormatado), especificacao: s(r.Especificacao),
      data_autuacao: s(r.DataAutuacao), link_acesso: s(r.LinkAcesso),
      tipo_procedimento: Object.keys(tp).length ? { id: s(tp.IdTipoProcedimento), nome: s(tp.Nome) } : undefined,
      andamento_geracao: andamentoDe(r.AndamentoGeracao), ultimo_andamento: andamentoDe(r.UltimoAndamento),
      unidades_abertas: lista(r.UnidadesProcedimentoAberto).map((u) => ({ unidade: unidadeDe(u.Unidade), usuario_atribuicao: usuarioDe(u.UsuarioAtribuicao) })),
      assuntos: lista(r.Assuntos).map((a) => ({ codigo: s(a.CodigoEstruturado), descricao: s(a.Descricao) })),
      interessados: lista(r.Interessados).map((i) => ({ nome: s(i.Nome), cpf: s(i.Cpf), cnpj: s(i.Cnpj), sigla: s(i.Sigla) })),
      observacoes: lista(r.Observacoes).map((o) => ({ descricao: s(o.Descricao), unidade: unidadeDe(o.Unidade) })),
      relacionados: lista(r.ProcedimentosRelacionados).map((p) => ({
        id_procedimento: s(p.IdProcedimento), procedimento_formatado: s(p.ProcedimentoFormatado), tipo: s(obj(p.TipoProcedimento).Nome) || undefined,
      })),
    };
  }

  async consultarDocumento(idUnidade: string | null, protocoloDocumento: string, f: { assinaturas?: boolean; andamentoGeracao?: boolean; blocos?: boolean } = {}): Promise<DocumentoConsultado> {
    const r = obj(await this.cliente.chamar("consultarDocumento", {
      IdUnidade: idUnidade, ProtocoloDocumento: protocoloDocumento, SinRetornarAndamentoGeracao: SN(f.andamentoGeracao), SinRetornarAssinaturas: SN(f.assinaturas),
      SinRetornarPublicacao: "N", SinRetornarCampos: "N", SinRetornarBlocos: SN(f.blocos),
    }));
    const se = obj(r.Serie);
    return {
      id_procedimento: s(r.IdProcedimento), procedimento_formatado: s(r.ProcedimentoFormatado), id_documento: s(r.IdDocumento),
      documento_formatado: s(r.DocumentoFormatado), link_acesso: s(r.LinkAcesso),
      serie: Object.keys(se).length ? { id: s(se.IdSerie), nome: s(se.Nome) } : undefined,
      numero: s(r.Numero), data: s(r.Data), descricao: s(r.Descricao), assinaturas: lista(r.Assinaturas).map(assinaturaDe),
      unidade_elaboradora: unidadeDe(r.UnidadeElaboradora), andamento_geracao: andamentoDe(r.AndamentoGeracao),
    };
  }

  async consultarBloco(idUnidade: string | null, idBloco: string): Promise<BlocoConsultado> {
    const r = obj(await this.cliente.chamar("consultarBloco", { IdUnidade: idUnidade, IdBloco: idBloco, SinRetornarProtocolos: "S" }));
    return {
      id_bloco: s(r.IdBloco), estado: s(r.Estado), tipo: s(r.Tipo),
      protocolos: lista(r.Protocolos).map((p) => ({ protocolo_formatado: s(p.ProtocoloFormatado), identificacao: s(p.Identificacao), assinaturas: lista(p.Assinaturas).map(assinaturaDe) })),
    };
  }

  async listarAndamentos(idUnidade: string | null, protocolo: string, f: { tarefas?: string[]; andamentos?: string[]; atributos?: boolean }): Promise<AndamentoSei[]> {
    if (!(f.tarefas?.length) && !(f.andamentos?.length)) throw new Error("listarAndamentos exige filtro de tarefas ou de andamentos");
    const r = await this.cliente.chamar("listarAndamentos", {
      IdUnidade: idUnidade, ProtocoloProcedimento: protocolo, SinRetornarAtributos: SN(f.atributos, true), Andamentos: f.andamentos ?? [],
      Tarefas: f.tarefas ?? [], TarefasModulos: [],
    });
    return (Array.isArray(r) ? r : []).map(andamentoDe).filter((a): a is AndamentoSei => !!a);
  }

  async listarUnidades(idTipoProcedimento?: string | null, idSerie?: string | null): Promise<UnidadeSei[]> {
    const r = await this.cliente.chamar("listarUnidades", { IdTipoProcedimento: idTipoProcedimento ?? null, IdSerie: idSerie ?? null });
    return lista(r).map((u) => unidadeDe(u)!).filter(Boolean);
  }

  async listarTiposProcedimento(idUnidade?: string | null, idSerie?: string | null): Promise<{ id: string; nome: string }[]> {
    const r = await this.cliente.chamar("listarTiposProcedimento", { IdUnidade: idUnidade ?? null, IdSerie: idSerie ?? null, SinIndividual: "N" });
    return lista(r).map((t) => ({ id: s(t.IdTipoProcedimento), nome: s(t.Nome) }));
  }

  async listarSeries(idUnidade?: string | null, idTipoProcedimento?: string | null): Promise<{ id: string; nome: string; aplicabilidade?: string }[]> {
    const r = await this.cliente.chamar("listarSeries", { IdUnidade: idUnidade ?? null, IdTipoProcedimento: idTipoProcedimento ?? null });
    return lista(r).map((t) => ({ id: s(t.IdSerie), nome: s(t.Nome), aplicabilidade: t.Aplicabilidade === undefined ? undefined : s(t.Aplicabilidade) }));
  }

  async listarHipotesesLegais(idUnidade: string | null, nivelAcesso: string): Promise<{ id: string; nome: string; base_legal: string; nivel_acesso: string }[]> {
    const r = await this.cliente.chamar("listarHipotesesLegais", { IdUnidade: idUnidade, NivelAcesso: nivelAcesso });
    return lista(r).map((h) => ({ id: s(h.IdHipoteseLegal), nome: s(h.Nome), base_legal: s(h.BaseLegal), nivel_acesso: s(h.NivelAcesso) }));
  }

  async listarFeriados(idUnidade: string | null, idOrgao: string | null, dataInicial: string, dataFinal: string): Promise<{ data: string; descricao: string }[]> {
    const r = await this.cliente.chamar("listarFeriados", { IdUnidade: idUnidade, IdOrgao: idOrgao, DataInicial: dataInicial, DataFinal: dataFinal });
    return lista(r).map((f) => ({ data: s(f.Data), descricao: s(f.Descricao) }));
  }

  async listarExtensoesPermitidas(idUnidade: string | null): Promise<{ id: string; extensao: string; descricao: string }[]> {
    const r = await this.cliente.chamar("listarExtensoesPermitidas", { IdUnidade: idUnidade, IdArquivoExtensao: null });
    return lista(r).map((e) => ({ id: s(e.IdArquivoExtensao), extensao: s(e.Extensao), descricao: s(e.Descricao) }));
  }

  async listarUsuarios(idUnidade: string | null, idUsuario?: string | null): Promise<UsuarioSei[]> {
    const r = await this.cliente.chamar("listarUsuarios", { IdUnidade: idUnidade, IdUsuario: idUsuario ?? null });
    return lista(r).map((u) => usuarioDe(u)!).filter(Boolean);
  }
}
