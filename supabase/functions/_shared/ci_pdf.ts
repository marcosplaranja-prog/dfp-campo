// PDF oficial da Comunicação Interna (CI) de férias, com as duas assinaturas eletrônicas (solicitante e chefia),
// os resumos SHA-256 e o código verificador. Gerado só no servidor (Edge Function "ferias").
import { PDFDocument, rgb, StandardFonts } from "npm:pdf-lib@1.17.1";

export interface Assinatura { nome: string; matricula: string; cargo: string; hash: string; em: string }
export interface DadosCi {
  ci_numero: string; ci_texto: string; ci_codigo: string; inicio: string; fim: string; quebra?: string | null;
  solicitante: Assinatura & { coord?: string }; aprovador: Assinatura;
  municipio: { nome?: string; orgao?: string; demonstracao?: boolean; identidade?: Record<string, string> };
}

const CARGO: Record<string, string> = { fiscal: "Fiscal", coordenador: "Coordenador(a)", diretor: "Diretor(a)", admin: "Administração" };

/** Só caracteres que a fonte padrão (WinAnsi) consegue escrever. */
export function limparTexto(s: unknown): string {
  return String(s ?? "").replace(/[\r\t]/g, " ").replace(/[^\n\x20-\x7E -ÿ–—‘’“”•]/g, "-");
}

function dataHora(iso: string): string {
  const d = new Date(iso);
  if (isNaN(d.getTime())) return "";
  const p = (n: number) => String(n).padStart(2, "0");
  // horário de Brasília (UTC-3) — data legível no documento; o instante exato fica no hash
  const b = new Date(d.getTime() - 3 * 3600_000);
  return `${p(b.getUTCDate())}/${p(b.getUTCMonth() + 1)}/${b.getUTCFullYear()} ${p(b.getUTCHours())}:${p(b.getUTCMinutes())}`;
}

export async function montarPdfCi(c: DadosCi): Promise<Uint8Array> {
  const pdf = await PDFDocument.create();
  pdf.setTitle(`${c.ci_numero} — Férias`);
  pdf.setProducer("DFP Campo");
  const pag = pdf.addPage([595.28, 841.89]); // A4
  const normal = await pdf.embedFont(StandardFonts.Helvetica);
  const negrito = await pdf.embedFont(StandardFonts.HelveticaBold);
  const mono = await pdf.embedFont(StandardFonts.Courier);
  const M = 50, L = 595.28 - 2 * M;
  let y = 790;
  const linha = (t: string, f = normal, tam = 10, cor = rgb(0.12, 0.16, 0.22), x = M) => { pag.drawText(limparTexto(t), { x, y, size: tam, font: f, color: cor }); y -= tam + 5; };
  const paragrafo = (t: string, f = normal, tam = 10.5, recuo = 0, depois = 4) => {
    for (const bloco of limparTexto(t).split("\n")) {
      let atual = "";
      for (const palavra of bloco.split(" ")) {
        const teste = atual ? `${atual} ${palavra}` : palavra;
        if (f.widthOfTextAtSize(teste, tam) > L - 2 * recuo) { linha(atual, f, tam, undefined, M + recuo); atual = palavra; } else atual = teste;
      }
      if (atual) linha(atual, f, tam, undefined, M + recuo);
    }
    y -= depois;
  };
  const id = c.municipio.identidade || {};
  linha(id.nome_prefeitura || `Município de ${c.municipio.nome || ""}`, negrito, 12);
  if (id.nome_secretaria) linha(id.nome_secretaria, normal, 9.5);
  if (c.municipio.orgao) linha(c.municipio.orgao, normal, 9.5);
  y -= 6;
  pag.drawLine({ start: { x: M, y }, end: { x: M + L, y }, thickness: 0.8, color: rgb(0.6, 0.64, 0.7) });
  y -= 22;
  linha(`COMUNICAÇÃO INTERNA Nº ${c.ci_numero}`, negrito, 14);
  linha("Assunto: férias regulamentares", normal, 10.5);
  y -= 6;
  paragrafo(c.ci_texto);
  paragrafo(`Período confirmado: ${c.inicio.split("-").reverse().join("/")} a ${c.fim.split("-").reverse().join("/")}.`, negrito);
  if (c.quebra) paragrafo(`Autorizado acima do limite de lotação/bloqueio. Justificativa da chefia: ${c.quebra}`, normal, 9.5);
  y -= 10;
  for (const [rotulo, a] of [["SOLICITANTE", c.solicitante], ["CONFIRMAÇÃO DA CHEFIA", c.aprovador]] as const) {
    const topo = y + 10;
    y -= 4;
    linha(rotulo, negrito, 9, undefined, M + 8);
    paragrafo(`Assinado eletronicamente por ${a.nome} — matrícula ${a.matricula} — ${CARGO[a.cargo] || a.cargo}`, normal, 9.5, 8, 0);
    linha(`Em ${dataHora(a.em)} (horário de Brasília)`, normal, 9, undefined, M + 8);
    pag.drawText(`SHA-256: ${limparTexto(a.hash)}`, { x: M + 8, y, size: 7.5, font: mono, color: rgb(0.3, 0.33, 0.4) });
    y -= 10;
    pag.drawRectangle({ x: M, y, width: L, height: topo - y, borderColor: rgb(0.75, 0.78, 0.82), borderWidth: 0.8 });
    y -= 16;
  }
  y -= 6;
  linha(`Código verificador: ${c.ci_codigo}`, negrito, 11);
  paragrafo("Documento assinado eletronicamente pelas duas partes. A integridade pode ser conferida pelos resumos SHA-256 acima, "
    + "registrados de forma imutável no sistema DFP Campo.", normal, 8.5);
  if (c.municipio.demonstracao) {
    pag.drawText("DEMONSTRAÇÃO — SEM VALIDADE JURÍDICA", { x: 70, y: 380, size: 26, font: negrito, color: rgb(0.85, 0.2, 0.2), opacity: 0.25, rotate: { type: "degrees" as never, angle: 35 } as never });
  }
  return await pdf.save();
}
