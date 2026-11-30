// Escritor de PDF de texto corrido em várias páginas (A4), no padrão do ci_pdf.ts (pdf-lib, fontes padrão WinAnsi).
// Usado pelo Termo de Ciência e pelo Comprovante de ciência e entrega. Gerado só no servidor.
import { type PDFFont, PDFDocument, type PDFPage, rgb, StandardFonts } from "npm:pdf-lib@1.17.1";
import { limparTexto } from "./ci_pdf.ts";

const A4: [number, number] = [595.28, 841.89];
const M = 48;
const L = A4[0] - 2 * M;
const COR = rgb(0.12, 0.16, 0.22);
const CINZA = rgb(0.35, 0.38, 0.44);

export const FUSO_PADRAO = "America/Sao_Paulo";

/** Fuso IANA válido (o do município, devolvido pelo banco); se vazio ou desconhecido, o padrão America/Sao_Paulo. */
export function fusoValido(fuso: unknown): string {
  const f = String(fuso ?? "").trim();
  if (!f) return FUSO_PADRAO;
  try {
    new Intl.DateTimeFormat("pt-BR", { timeZone: f });
    return f;
  } catch {
    return FUSO_PADRAO;
  }
}

/** Fusos brasileiros no horário de Brasília (UTC−3). */
const FUSOS_BRASILIA = new Set(["America/Sao_Paulo", "America/Bahia", "America/Fortaleza", "America/Recife", "America/Maceio",
  "America/Belem", "America/Araguaina", "America/Santarem"]);
const NOMES_FUSO: Record<string, string> = {
  "America/Manaus": "horário do Amazonas", "America/Cuiaba": "horário de Mato Grosso", "America/Campo_Grande": "horário de Mato Grosso do Sul",
  "America/Porto_Velho": "horário de Rondônia", "America/Boa_Vista": "horário de Roraima", "America/Rio_Branco": "horário do Acre",
  "America/Eirunepe": "horário do Acre", "America/Noronha": "horário de Fernando de Noronha",
};

/** Rótulo legível do fuso do município, para os PDFs ("horário de Brasília", "horário do Amazonas — America/Manaus"...). */
export function rotuloFuso(fuso: unknown): string {
  const f = fusoValido(fuso);
  if (FUSOS_BRASILIA.has(f)) return "horário de Brasília";
  return NOMES_FUSO[f] ? `${NOMES_FUSO[f]} — ${f}` : `fuso ${f}`;
}

/** Data e hora legíveis no fuso do município (padrão: America/Sao_Paulo). */
export function dataHoraBr(iso: unknown, fuso = FUSO_PADRAO): string {
  const s = String(iso ?? "");
  if (!s) return "";
  if (/^\d{4}-\d{2}-\d{2}$/.test(s)) return s.split("-").reverse().join("/");
  const d = new Date(s);
  if (isNaN(d.getTime())) return s;
  const f = new Intl.DateTimeFormat("pt-BR", {
    timeZone: fusoValido(fuso), day: "2-digit", month: "2-digit", year: "numeric", hour: "2-digit", minute: "2-digit", hour12: false,
  });
  return f.format(d).replace(",", "");
}

/** Só a data (DD/MM/AAAA), sem converter fuso quando já vier como AAAA-MM-DD. */
export function dataBr(iso: unknown, fuso = FUSO_PADRAO): string {
  const s = String(iso ?? "");
  if (!s) return "";
  const m = /^(\d{4})-(\d{2})-(\d{2})$/.exec(s);
  if (m) return `${m[3]}/${m[2]}/${m[1]}`;
  return dataHoraBr(s, fuso).split(" ")[0];
}

export class EscritorPdf {
  private pag!: PDFPage;
  private y = 0;
  private paginas: PDFPage[] = [];
  private constructor(
    readonly pdf: PDFDocument, readonly normal: PDFFont, readonly negrito: PDFFont, readonly mono: PDFFont,
    private readonly marca: string, private readonly rodape: string,
  ) {}

  static async criar(titulo: string, opts: { marcaDagua?: string; rodape?: string; criadoEm?: Date } = {}): Promise<EscritorPdf> {
    const pdf = await PDFDocument.create();
    pdf.setTitle(limparTexto(titulo));
    pdf.setProducer("DFP Campo");
    pdf.setCreator("DFP Campo");
    if (opts.criadoEm && !isNaN(opts.criadoEm.getTime())) { pdf.setCreationDate(opts.criadoEm); pdf.setModificationDate(opts.criadoEm); }
    const e = new EscritorPdf(pdf, await pdf.embedFont(StandardFonts.Helvetica), await pdf.embedFont(StandardFonts.HelveticaBold),
      await pdf.embedFont(StandardFonts.Courier), opts.marcaDagua ?? "", opts.rodape ?? "");
    e.novaPagina();
    return e;
  }

  novaPagina() {
    this.pag = this.pdf.addPage(A4);
    this.paginas.push(this.pag);
    this.y = A4[1] - M;
  }

  /** Garante espaço vertical; senão, quebra a página. */
  espacoPara(h: number) {
    if (this.y - h < M + 28) this.novaPagina();
  }

  espaco(h = 6) { this.y -= h; }

  private quebrar(texto: string, fonte: PDFFont, tam: number, largura: number): string[] {
    const linhas: string[] = [];
    for (const bloco of limparTexto(texto).split("\n")) {
      let atual = "";
      for (let palavra of bloco.split(" ")) {
        // palavra maior que a linha (hash, URL): corta em pedaços
        while (fonte.widthOfTextAtSize(palavra, tam) > largura) {
          let n = palavra.length;
          while (n > 1 && fonte.widthOfTextAtSize(palavra.slice(0, n), tam) > largura) n--;
          if (atual) { linhas.push(atual); atual = ""; }
          linhas.push(palavra.slice(0, n));
          palavra = palavra.slice(n);
        }
        const teste = atual ? `${atual} ${palavra}` : palavra;
        if (fonte.widthOfTextAtSize(teste, tam) > largura && atual) { linhas.push(atual); atual = palavra; } else atual = teste;
      }
      linhas.push(atual);
    }
    return linhas;
  }

  texto(t: string, o: { fonte?: PDFFont; tam?: number; recuo?: number; cor?: ReturnType<typeof rgb>; depois?: number } = {}) {
    const fonte = o.fonte ?? this.normal;
    const tam = o.tam ?? 10;
    const recuo = o.recuo ?? 0;
    for (const linha of this.quebrar(t, fonte, tam, L - recuo)) {
      this.espacoPara(tam + 4);
      if (linha) this.pag.drawText(linha, { x: M + recuo, y: this.y - tam, size: tam, font: fonte, color: o.cor ?? COR });
      this.y -= tam + 4;
    }
    this.y -= o.depois ?? 2;
  }

  titulo(t: string, tam = 14) { this.espacoPara(tam + 30); this.texto(t, { fonte: this.negrito, tam, depois: 6 }); }

  secao(t: string) {
    this.espacoPara(48);
    this.y -= 6;
    this.texto(t.toUpperCase(), { fonte: this.negrito, tam: 10.5, depois: 0 });
    this.pag.drawLine({ start: { x: M, y: this.y }, end: { x: M + L, y: this.y }, thickness: 0.6, color: rgb(0.7, 0.73, 0.78) });
    this.y -= 6;
  }

  /** "Rótulo: valor" (o rótulo em negrito numa linha só quando couber). */
  campo(rotulo: string, valor: unknown, o: { mono?: boolean; recuo?: number } = {}) {
    const v = valor === null || valor === undefined || valor === "" ? "—" : String(valor);
    const recuo = o.recuo ?? 0;
    const r = limparTexto(`${rotulo}: `);
    const larguraRotulo = this.negrito.widthOfTextAtSize(r, 9.5);
    if (!o.mono && larguraRotulo < L * 0.45) {
      const linhas = this.quebrar(v, this.normal, 9.5, L - recuo - larguraRotulo);
      this.espacoPara(14);
      this.pag.drawText(r, { x: M + recuo, y: this.y - 9.5, size: 9.5, font: this.negrito, color: COR });
      linhas.forEach((ln, i) => {
        if (i > 0) this.espacoPara(14);
        if (ln) this.pag.drawText(ln, { x: M + recuo + larguraRotulo, y: this.y - 9.5, size: 9.5, font: this.normal, color: COR });
        this.y -= 13.5;
      });
      this.y -= 1;
      return;
    }
    this.texto(r, { fonte: this.negrito, tam: 9.5, recuo, depois: 0 });
    this.texto(v, { fonte: o.mono ? this.mono : this.normal, tam: o.mono ? 8 : 9.5, recuo: recuo + 10, depois: 2 });
  }

  /** Resumo SHA-256 (fonte monoespaçada). */
  hash(rotulo: string, h: unknown, recuo = 0) {
    this.espacoPara(28); // rótulo e valor na mesma página
    this.texto(`${rotulo}:`, { fonte: this.negrito, tam: 8.5, recuo, depois: 0 });
    this.texto(String(h || "—"), { fonte: this.mono, tam: 7.8, recuo: recuo + 10, cor: CINZA, depois: 2 });
  }

  /** Caixa de destaque com texto (ex.: declaração, aviso). */
  caixa(t: string, o: { tam?: number; negrito?: boolean } = {}) {
    const tam = o.tam ?? 9.5;
    const fonte = o.negrito ? this.negrito : this.normal;
    const linhas = this.quebrar(t, fonte, tam, L - 16);
    const altura = linhas.length * (tam + 4) + 12;
    if (altura < A4[1] - 2 * M - 60) this.espacoPara(altura);
    const topo = this.y;
    this.y -= 6;
    const primeiraPagina = this.pag;
    for (const ln of linhas) {
      this.espacoPara(tam + 4);
      if (ln) this.pag.drawText(ln, { x: M + 8, y: this.y - tam, size: tam, font: fonte, color: COR });
      this.y -= tam + 4;
    }
    this.y -= 6;
    if (this.pag === primeiraPagina) {
      this.pag.drawRectangle({ x: M, y: this.y, width: L, height: topo - this.y, borderColor: rgb(0.72, 0.75, 0.8), borderWidth: 0.8 });
    }
    this.y -= 6;
  }

  /** Desenha um QR Code (matriz de módulos) no canto direito da posição atual. */
  qr(modulos: boolean[][], legenda: string, tamanho = 92) {
    this.espacoPara(tamanho + 24);
    const n = modulos.length;
    const m = tamanho / (n + 8);
    const x0 = M + L - tamanho;
    const y0 = this.y - tamanho;
    this.pag.drawRectangle({ x: x0, y: y0, width: tamanho, height: tamanho, color: rgb(1, 1, 1) });
    for (let r = 0; r < n; r++) {
      for (let c = 0; c < n; c++) {
        if (modulos[r][c]) {
          this.pag.drawRectangle({ x: x0 + (c + 4) * m, y: y0 + tamanho - (r + 5) * m, width: m, height: m, color: rgb(0, 0, 0) });
        }
      }
    }
    const linhas = this.quebrar(legenda, this.normal, 8.5, L - tamanho - 16);
    let yy = this.y - 10;
    for (const ln of linhas) {
      this.pag.drawText(ln, { x: M, y: yy, size: 8.5, font: this.normal, color: CINZA });
      yy -= 12;
    }
    this.y = Math.min(y0, yy) - 8;
  }

  async salvar(): Promise<Uint8Array> {
    const total = this.paginas.length;
    this.paginas.forEach((p, i) => {
      if (this.rodape) {
        for (const [k, ln] of this.quebrar(this.rodape, this.normal, 7, L - 70).entries()) {
          p.drawText(ln, { x: M, y: 30 - k * 9, size: 7, font: this.normal, color: CINZA });
        }
      }
      p.drawText(`Página ${i + 1} de ${total}`, { x: M + L - 60, y: 30, size: 7.5, font: this.normal, color: CINZA });
      if (this.marca) {
        p.drawText(limparTexto(this.marca), {
          x: 70, y: 300, size: 28, font: this.negrito, color: rgb(0.85, 0.2, 0.2), opacity: 0.22,
          rotate: { type: "degrees" as never, angle: 35 } as never,
        });
      }
    });
    // sem fluxos de objetos: os assinadores (gov.br/ICP) acrescentam a assinatura de forma incremental com mais facilidade
    return await this.pdf.save({ useObjectStreams: false });
  }
}
