// MD5 (RFC 1321) incremental, em TypeScript puro. O SEI exige o MD5 hexadecimal do arquivo INTEIRO em adicionarArquivo
// (sei-ws.md §8.4); o Web Crypto não tem MD5 e o `node:crypto` nem sempre está no runtime das Edge Functions/agente
// compilado — por isso uma implementação própria, conferida com os vetores da RFC 1321 (tests/sei/md5_test.ts).
// Uso: integridade de transferência exigida pelo SEI — NUNCA como função criptográfica (para isso o DFP usa SHA-256).

const S = [7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22, 5, 9, 14, 20, 5, 9, 14, 20, 5, 9, 14, 20, 5, 9, 14, 20,
  4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23, 6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21];
const K = new Uint32Array(64);
for (let i = 0; i < 64; i++) K[i] = Math.floor(Math.abs(Math.sin(i + 1)) * 2 ** 32) >>> 0;

export class Md5 {
  private a = 0x67452301;
  private b = 0xefcdab89;
  private c = 0x98badcfe;
  private d = 0x10325476;
  private buffer = new Uint8Array(64);
  private usado = 0;
  private total = 0; // bytes
  private x = new Uint32Array(16);
  private fim = false;

  private bloco(m: Uint8Array, o: number) {
    const x = this.x;
    for (let i = 0; i < 16; i++) {
      const j = o + i * 4;
      x[i] = (m[j] | (m[j + 1] << 8) | (m[j + 2] << 16) | (m[j + 3] << 24)) >>> 0;
    }
    let a = this.a, b = this.b, c = this.c, d = this.d;
    for (let i = 0; i < 64; i++) {
      let f: number, g: number;
      if (i < 16) {
        f = (b & c) | (~b & d);
        g = i;
      } else if (i < 32) {
        f = (d & b) | (~d & c);
        g = (5 * i + 1) % 16;
      } else if (i < 48) {
        f = b ^ c ^ d;
        g = (3 * i + 5) % 16;
      } else {
        f = c ^ (b | ~d);
        g = (7 * i) % 16;
      }
      const t = d;
      d = c;
      c = b;
      const soma = (a + f + K[i] + x[g]) >>> 0;
      b = (b + ((soma << S[i]) | (soma >>> (32 - S[i])))) >>> 0;
      a = t;
    }
    this.a = (this.a + a) >>> 0;
    this.b = (this.b + b) >>> 0;
    this.c = (this.c + c) >>> 0;
    this.d = (this.d + d) >>> 0;
  }

  atualizar(dados: Uint8Array): this {
    if (this.fim) throw new Error("MD5 já finalizado");
    let i = 0;
    this.total += dados.length;
    if (this.usado > 0) {
      const n = Math.min(64 - this.usado, dados.length);
      this.buffer.set(dados.subarray(0, n), this.usado);
      this.usado += n;
      i = n;
      if (this.usado === 64) {
        this.bloco(this.buffer, 0);
        this.usado = 0;
      }
    }
    for (; i + 64 <= dados.length; i += 64) this.bloco(dados, i);
    if (i < dados.length) {
      this.buffer.set(dados.subarray(i), 0);
      this.usado = dados.length - i;
    }
    return this;
  }

  hex(): string {
    if (!this.fim) {
      const bits = this.total * 8;
      const pad = new Uint8Array(((this.usado < 56 ? 56 : 120) - this.usado) + 8);
      pad[0] = 0x80;
      const lo = bits >>> 0;
      const hi = Math.floor(bits / 2 ** 32) >>> 0;
      const n = pad.length;
      pad[n - 8] = lo & 0xff;
      pad[n - 7] = (lo >>> 8) & 0xff;
      pad[n - 6] = (lo >>> 16) & 0xff;
      pad[n - 5] = (lo >>> 24) & 0xff;
      pad[n - 4] = hi & 0xff;
      pad[n - 3] = (hi >>> 8) & 0xff;
      pad[n - 2] = (hi >>> 16) & 0xff;
      pad[n - 1] = (hi >>> 24) & 0xff;
      const total = this.total;
      this.atualizar(pad);
      this.total = total;
      this.fim = true;
    }
    let r = "";
    for (const v of [this.a, this.b, this.c, this.d]) {
      for (let k = 0; k < 4; k++) r += ((v >>> (8 * k)) & 0xff).toString(16).padStart(2, "0");
    }
    return r;
  }
}

/** MD5 hexadecimal (minúsculo) dos bytes */
export function md5Hex(dados: Uint8Array | string): string {
  return new Md5().atualizar(typeof dados === "string" ? new TextEncoder().encode(dados) : dados).hex();
}
