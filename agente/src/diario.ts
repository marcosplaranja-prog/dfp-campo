// Diário local do agente (síntese §6.3, §6.6 camada 2): o que foi recebido, confirmado, executado e respondido.
//
// Por que existe: o modelo é "recebe, confirma, processa, responde" (REDESIM). Entre confirmar (ack ENTREGUE) e responder
// (integracao-retorno) o agente pode cair; o diário guarda o evento e o resultado para retomar SEM repetir o que não pode
// ser repetido (escrita no SEI) e para reenviar o retorno até o DFP confirmar.
//
// Formato: arquivo JSONL de acréscimo (diario.jsonl), um registro por linha: "<json>\t<sha256(json)[0:16]>". Cada mudança de
// estado é uma linha nova gravada com fsync antes de o agente seguir (ex.: o ack ENTREGUE só sai depois de o evento estar no
// disco). Linha cortada no fim (queda durante a gravação) ou com soma errada é ignorada na leitura. A compactação regrava só o
// estado vivo num arquivo temporário + fsync + rename atômico + fsync do diretório.
// Sem SQLite de propósito: nenhuma biblioteca nativa (FFI) no binário, e o formato é simples de auditar.
//
// LGPD: o envelope recebido e os retornos são CIFRADOS (AES-256-GCM, chave diario_chave, dado adicional autenticado = uuid do
// evento) e apagados quando o evento conclui (a cifra some do arquivo na compactação seguinte). Metadados (uuid, evento,
// documento, situação, horários) ficam reter_concluidos_dias para suporte e depois são descartados.
// Um único agente por diário: trava exclusiva (flock) em diario.lock.

export type Fase =
  | "RECEBIDO" //     gravado; aguardando confirmação/execução
  | "EXECUTANDO" //   execução iniciada (se o agente cair aqui: e-Cidade reexecuta — idempotente; SEI escrita → incerta)
  | "AGUARDANDO" //   erro transitório: nova tentativa em proxima_em
  | "EXECUTADO" //    resultado e retornos gravados; retornos sendo entregues
  | "CONCLUIDO" //    todos os retornos entregues (payload apagado)
  | "DESCARTADO"; //  recusado/adiado no ack (o DFP reentrega se for o caso)

export type Ack = "ENTREGUE" | "REJEITADO" | "ADIAR";

export interface EventoDiario {
  uuid: string;
  conector: string;
  sistema: "ECIDADE" | "SEI";
  evento: string;
  entidade: string | null;
  sequencia: number | null;
  chave: string;
  tentativa_dfp: number;
  recebido_em: number;
  sha256: string;
  fase: Fase;
  ack: Ack | null;
  ack_em: number | null;
  tentativas: number;
  primeira_falha_em: number | null;
  proxima_em: number | null;
  codigo: string | null;
  executando_em: number | null;
  concluido_em: number | null;
  /** base64(iv ‖ texto cifrado) do envelope; null depois de apagado */
  cifra: string | null;
}

export interface RetornoDiario {
  ru: string;
  origem: string | null;
  conector: string;
  evento: string;
  ordem: number;
  criado_em: number;
  entregue_em: number | null;
  resultado: string | null;
  tentativas: number;
  proxima_em: number | null;
  /** motivo de não envio definitivo (ex.: fora do contrato) — fica para suporte, não é reenviado */
  bloqueado: string | null;
  cifra: string | null;
}

type Registro =
  | { k: "ev"; e: EventoDiario }
  | { k: "st"; u: string; m: Partial<EventoDiario> }
  | { k: "rt"; r: RetornoDiario }
  | { k: "rs"; ru: string; m: Partial<RetornoDiario> }
  | { k: "kv"; c: string; v: unknown }
  | { k: "rm"; u: string }
  | { k: "rr"; ru: string };

export class ErroDiario extends Error {}

const enc = new TextEncoder();
const dec = new TextDecoder();

async function hash16(s: string): Promise<string> {
  const d = new Uint8Array(await crypto.subtle.digest("SHA-256", enc.encode(s)));
  return Array.from(d.slice(0, 8)).map((b) => b.toString(16).padStart(2, "0")).join("");
}

export async function sha256Hex(s: string | Uint8Array): Promise<string> {
  const d = new Uint8Array(await crypto.subtle.digest("SHA-256", (typeof s === "string" ? enc.encode(s) : s) as BufferSource));
  return Array.from(d).map((b) => b.toString(16).padStart(2, "0")).join("");
}

function b64(b: Uint8Array): string {
  let s = "";
  for (let i = 0; i < b.length; i += 0x8000) s += String.fromCharCode(...b.subarray(i, i + 0x8000));
  return btoa(s);
}
function deB64(s: string): Uint8Array<ArrayBuffer> {
  return Uint8Array.from(atob(s), (c) => c.charCodeAt(0));
}

/** Mutex simples (as gravações do diário são sequenciais mesmo com os dois conectores rodando em paralelo). */
class Mutex {
  private fila: Promise<void> = Promise.resolve();
  async executar<T>(f: () => Promise<T>): Promise<T> {
    let liberar!: () => void;
    const anterior = this.fila;
    this.fila = new Promise<void>((r) => (liberar = r));
    await anterior;
    try {
      return await f();
    } finally {
      liberar();
    }
  }
}

export interface OpcoesDiario {
  agora?: () => number;
  /** dias de retenção dos metadados de eventos concluídos/descartados */
  reterConcluidosDias?: number;
  /** compacta depois de N linhas acrescentadas (padrão 5000) */
  compactarAposLinhas?: number;
  /** avisos (sem dados pessoais) */
  aviso?: (msg: string, campos?: Record<string, unknown>) => void;
}

export class Diario {
  private eventos = new Map<string, EventoDiario>();
  private retornos = new Map<string, RetornoDiario>();
  private kv = new Map<string, unknown>();
  private arq: Deno.FsFile | null = null;
  private trava: Deno.FsFile | null = null;
  private readonly mutex = new Mutex();
  private linhasDesdeCompactacao = 0;
  private apagadosDesdeCompactacao = 0;
  private ultimaCompactacao = 0;
  /** linhas ignoradas na leitura (cortadas ou corrompidas) */
  linhasIgnoradas = 0;
  /** eventos cuja cifra não abriu com a chave atual (chave trocada/perdida) */
  cifrasIlegiveis = 0;

  private constructor(
    readonly diretorio: string,
    private readonly chave: CryptoKey,
    private readonly o: Required<Omit<OpcoesDiario, "aviso">> & Pick<OpcoesDiario, "aviso">,
  ) {}

  private get caminho() {
    return `${this.diretorio}/diario.jsonl`;
  }

  static async abrir(diretorio: string, chaveBruta: Uint8Array, o: OpcoesDiario = {}): Promise<Diario> {
    if (chaveBruta.length !== 32) throw new ErroDiario("a chave do diário deve ter 32 bytes");
    await Deno.mkdir(diretorio, { recursive: true, mode: 0o700 });
    const chave = await crypto.subtle.importKey("raw", chaveBruta as BufferSource, { name: "AES-GCM" }, false, ["encrypt", "decrypt"]);
    const d = new Diario(diretorio, chave, {
      agora: o.agora ?? (() => Date.now()),
      reterConcluidosDias: o.reterConcluidosDias ?? 7,
      compactarAposLinhas: o.compactarAposLinhas ?? 5000,
      aviso: o.aviso,
    });
    // trava: um agente por diário
    const trava = await Deno.open(`${diretorio}/diario.lock`, { create: true, write: true, read: true, mode: 0o600 });
    if (!(await trava.tryLock(true))) {
      trava.close();
      throw new ErroDiario(`outro dfp-agente já está usando o diário em ${diretorio}`);
    }
    d.trava = trava;
    try {
      await d.carregar();
      await d.compactar(true);
    } catch (e) {
      d.fechar();
      throw e;
    }
    return d;
  }

  fechar(): void {
    try {
      this.arq?.close();
    } catch { /* já fechado */ }
    this.arq = null;
    try {
      this.trava?.unlockSync();
      this.trava?.close();
    } catch { /* já fechado */ }
    this.trava = null;
  }

  // ------------------------------------------------------------------------------------------------ leitura / gravação
  private aplicar(r: Registro): void {
    switch (r.k) {
      case "ev":
        this.eventos.set(r.e.uuid, { ...r.e });
        break;
      case "st": {
        const e = this.eventos.get(r.u);
        if (e) Object.assign(e, r.m);
        break;
      }
      case "rt":
        this.retornos.set(r.r.ru, { ...r.r });
        break;
      case "rs": {
        const x = this.retornos.get(r.ru);
        if (x) Object.assign(x, r.m);
        break;
      }
      case "kv":
        if (r.v === null) this.kv.delete(r.c);
        else this.kv.set(r.c, r.v);
        break;
      case "rm":
        this.eventos.delete(r.u);
        break;
      case "rr":
        this.retornos.delete(r.ru);
        break;
    }
  }

  private async carregar(): Promise<void> {
    let txt = "";
    try {
      txt = await Deno.readTextFile(this.caminho);
    } catch (e) {
      if (!(e instanceof Deno.errors.NotFound)) throw e;
    }
    const linhas = txt.split("\n");
    for (let i = 0; i < linhas.length; i++) {
      const l = linhas[i];
      if (!l) continue;
      const t = l.lastIndexOf("\t");
      if (t < 0) {
        this.linhasIgnoradas++;
        continue;
      }
      const json = l.slice(0, t);
      if ((await hash16(json)) !== l.slice(t + 1)) {
        this.linhasIgnoradas++;
        continue;
      }
      try {
        this.aplicar(JSON.parse(json) as Registro);
      } catch {
        this.linhasIgnoradas++;
      }
    }
    if (this.linhasIgnoradas) this.o.aviso?.("diário com linhas ignoradas (gravação interrompida ou arquivo danificado)", { quantidade: this.linhasIgnoradas });
  }

  private async linha(r: Registro): Promise<string> {
    const json = JSON.stringify(r);
    return `${json}\t${await hash16(json)}\n`;
  }

  /** acrescenta registros com fsync (uma única gravação) */
  private async gravar(regs: Registro[]): Promise<void> {
    if (!regs.length) return;
    if (!this.arq) this.arq = await Deno.open(this.caminho, { create: true, append: true, mode: 0o600 });
    let txt = "";
    for (const r of regs) txt += await this.linha(r);
    const b = enc.encode(txt);
    let n = 0;
    while (n < b.length) n += await this.arq.write(b.subarray(n));
    await this.arq.syncData();
    for (const r of regs) this.aplicar(r);
    this.linhasDesdeCompactacao += regs.length;
    if (this.linhasDesdeCompactacao >= this.o.compactarAposLinhas) await this.compactar(false);
  }

  /** regrava só o estado vivo (descarta metadados vencidos e cifras apagadas) */
  async compactar(dentro = false): Promise<void> {
    const f = async () => {
      const agora = this.o.agora();
      const limite = agora - this.o.reterConcluidosDias * 86_400_000;
      for (const [u, e] of this.eventos) {
        if ((e.fase === "CONCLUIDO" || e.fase === "DESCARTADO") && (e.concluido_em ?? e.recebido_em) < limite) this.eventos.delete(u);
      }
      for (const [ru, r] of this.retornos) {
        if ((r.entregue_em !== null || r.bloqueado) && (r.entregue_em ?? r.criado_em) < limite) this.retornos.delete(ru);
      }
      let txt = "";
      for (const e of this.eventos.values()) txt += await this.linha({ k: "ev", e });
      for (const r of this.retornos.values()) txt += await this.linha({ k: "rt", r });
      for (const [c, v] of this.kv) txt += await this.linha({ k: "kv", c, v });
      const tmp = `${this.caminho}.tmp`;
      const t = await Deno.open(tmp, { create: true, write: true, truncate: true, mode: 0o600 });
      try {
        const b = enc.encode(txt);
        let n = 0;
        while (n < b.length) n += await t.write(b.subarray(n));
        await t.sync();
      } finally {
        t.close();
      }
      try {
        this.arq?.close();
      } catch { /* já fechado */ }
      this.arq = null;
      await Deno.rename(tmp, this.caminho);
      try {
        const d = await Deno.open(this.diretorio, { read: true });
        try {
          await d.sync();
        } finally {
          d.close();
        }
      } catch { /* sistemas sem fsync de diretório */ }
      this.linhasDesdeCompactacao = 0;
      this.apagadosDesdeCompactacao = 0;
      this.ultimaCompactacao = agora;
    };
    if (dentro) await f();
    else await this.mutex.executar(f);
  }

  /** compacta se houver payloads apagados esperando (LGPD) há mais de 1 h, ou muitos */
  async manutencao(): Promise<void> {
    if (this.apagadosDesdeCompactacao >= 200 || (this.apagadosDesdeCompactacao > 0 && this.o.agora() - this.ultimaCompactacao > 3_600_000)) {
      await this.compactar(false);
    }
  }

  // ------------------------------------------------------------------------------------------------ cifra
  private async cifrar(texto: string, aad: string): Promise<string> {
    const iv = crypto.getRandomValues(new Uint8Array(12));
    const ct = new Uint8Array(await crypto.subtle.encrypt({ name: "AES-GCM", iv, additionalData: enc.encode(aad) }, this.chave, enc.encode(texto)));
    const out = new Uint8Array(12 + ct.length);
    out.set(iv, 0);
    out.set(ct, 12);
    return b64(out);
  }

  private async decifrar(cifra: string, aad: string): Promise<string | null> {
    try {
      const b = deB64(cifra);
      const pt = await crypto.subtle.decrypt({ name: "AES-GCM", iv: b.slice(0, 12), additionalData: enc.encode(aad) }, this.chave, b.slice(12));
      return dec.decode(pt);
    } catch {
      this.cifrasIlegiveis++;
      return null;
    }
  }

  // ------------------------------------------------------------------------------------------------ eventos
  obter(uuid: string): EventoDiario | undefined {
    const e = this.eventos.get(uuid);
    return e ? { ...e } : undefined;
  }

  /**
   * Grava os eventos recebidos (fsync) e diz o que cada um é para o agente:
   *   NOVO      — nunca visto: segue o ciclo normal;
   *   REABERTO  — já visto mas descartado no ack (ADIAR/REJEITADO), ou concluído e o chamador aceita reexecutar
   *               (reabrirConcluido: e-Cidade é idempotente pela chave; leitura do SEI também) — volta a RECEBIDO;
   *   EXISTENTE — já está no diário (reentrega do mesmo pull, ou concluído que não pode ser reexecutado: escrita no SEI).
   */
  registrarEventos(
    lista: { envelope: Record<string, unknown>; conector: string; sistema: "ECIDADE" | "SEI" }[],
    reabrirConcluido: (e: EventoDiario) => boolean = () => false,
  ): Promise<Map<string, "NOVO" | "REABERTO" | "EXISTENTE">> {
    return this.mutex.executar(async () => {
      const regs: Registro[] = [];
      const res = new Map<string, "NOVO" | "REABERTO" | "EXISTENTE">();
      const agora = this.o.agora();
      for (const { envelope: env, conector, sistema } of lista) {
        const uuid = String(env.evento_uuid);
        const atual = this.eventos.get(uuid);
        const texto = JSON.stringify(env);
        if (atual && atual.fase !== "DESCARTADO" && !(atual.fase === "CONCLUIDO" && reabrirConcluido({ ...atual }))) {
          const tentativa = Number(env.tentativa ?? 1);
          if (atual.fase !== "CONCLUIDO" && atual.cifra === null) {
            // payload perdido (cifra ilegível) num evento ainda vivo: regrava o payload, mantém a fase
            regs.push({
              k: "st",
              u: uuid,
              m: { cifra: await this.cifrar(texto, uuid), sha256: await sha256Hex(texto), tentativa_dfp: tentativa },
            });
          } else if (tentativa !== atual.tentativa_dfp) {
            // reentrega (nova reserva no DFP): o próximo ack é desta entrega — com a tentativa antiga o DFP o ignoraria (DEFEITO-J-3)
            regs.push({ k: "st", u: uuid, m: { tentativa_dfp: tentativa } });
          }
          res.set(uuid, "EXISTENTE");
          continue;
        }
        const ent = env.entidade as { id?: string } | null;
        const e: EventoDiario = {
          uuid,
          conector,
          sistema,
          evento: String(env.evento),
          entidade: ent && typeof ent.id === "string" ? ent.id : null,
          sequencia: typeof env.sequencia_entidade === "number" ? env.sequencia_entidade : null,
          chave: String(env.chave_idempotencia ?? ""),
          tentativa_dfp: Number(env.tentativa ?? 1),
          recebido_em: agora,
          sha256: await sha256Hex(texto),
          fase: "RECEBIDO",
          ack: null,
          ack_em: null,
          tentativas: 0,
          primeira_falha_em: null,
          proxima_em: null,
          codigo: null,
          executando_em: null,
          concluido_em: null,
          cifra: await this.cifrar(texto, uuid),
        };
        regs.push({ k: "ev", e });
        res.set(uuid, atual ? "REABERTO" : "NOVO");
      }
      await this.gravar(regs);
      return res;
    });
  }

  /** envelope recebido (decifrado). null se apagado ou ilegível. */
  async envelope(uuid: string): Promise<Record<string, unknown> | null> {
    const e = this.eventos.get(uuid);
    if (!e?.cifra) return null;
    const t = await this.decifrar(e.cifra, uuid);
    return t === null ? null : JSON.parse(t) as Record<string, unknown>;
  }

  /** muda o estado de um evento (fsync) */
  marcar(uuid: string, m: Partial<Omit<EventoDiario, "uuid" | "cifra">>): Promise<void> {
    return this.mutex.executar(async () => {
      if (!this.eventos.has(uuid)) return;
      await this.gravar([{ k: "st", u: uuid, m }]);
    });
  }

  /** marca o ack de vários eventos de uma vez (fsync) */
  marcarAck(itens: { uuid: string; ack: Ack; fase?: Fase; codigo?: string | null; proxima_em?: number | null }[]): Promise<void> {
    return this.mutex.executar(async () => {
      const agora = this.o.agora();
      const regs: Registro[] = [];
      for (const i of itens) {
        if (!this.eventos.has(i.uuid)) continue;
        const m: Partial<EventoDiario> = { ack: i.ack, ack_em: agora };
        if (i.fase) m.fase = i.fase;
        if (i.codigo !== undefined) m.codigo = i.codigo;
        if (i.proxima_em !== undefined) m.proxima_em = i.proxima_em;
        if (i.fase === "DESCARTADO") {
          m.concluido_em = agora;
          m.cifra = null;
        }
        regs.push({ k: "st", u: i.uuid, m: m as Partial<EventoDiario> });
      }
      await this.gravar(regs);
      if (regs.some((r) => r.k === "st" && (r.m as Partial<EventoDiario>).cifra === null)) this.apagadosDesdeCompactacao++;
    });
  }

  /** eventos vivos (não concluídos nem descartados) de um conector, em ordem de chegada e de sequência */
  vivos(conector: string): EventoDiario[] {
    return [...this.eventos.values()]
      .filter((e) => e.conector === conector && e.fase !== "CONCLUIDO" && e.fase !== "DESCARTADO")
      .sort((a, b) => a.recebido_em - b.recebido_em || (a.sequencia ?? 0) - (b.sequencia ?? 0))
      .map((e) => ({ ...e }));
  }

  // ------------------------------------------------------------------------------------------------ retornos
  /**
   * Grava os retornos de um evento (cifrados) e, na MESMA gravação, a fase do evento de origem (EXECUTADO, ou CONCLUIDO
   * quando não há retorno). Retornos espontâneos (varredura, diagnóstico) têm origem null.
   */
  registrarRetornos(
    origem: string | null,
    conector: string,
    retornos: { evento_uuid: string; evento: string }[],
    faseOrigem: Fase = "EXECUTADO",
    extra: Partial<EventoDiario> = {},
  ): Promise<RetornoDiario[]> {
    return this.mutex.executar(async () => {
      const agora = this.o.agora();
      const regs: Registro[] = [];
      const novos: RetornoDiario[] = [];
      let ordem = 0;
      for (const r of this.retornos.values()) ordem = Math.max(ordem, r.ordem);
      for (const ret of retornos) {
        if (this.retornos.has(ret.evento_uuid)) continue; // mesmo retorno determinístico já guardado
        const r: RetornoDiario = {
          ru: ret.evento_uuid,
          origem,
          conector,
          evento: ret.evento,
          ordem: ++ordem,
          criado_em: agora,
          entregue_em: null,
          resultado: null,
          tentativas: 0,
          proxima_em: null,
          bloqueado: null,
          cifra: await this.cifrar(JSON.stringify(ret), ret.evento_uuid),
        };
        regs.push({ k: "rt", r });
        novos.push({ ...r });
      }
      if (origem && this.eventos.has(origem)) {
        const fase = retornos.length || faseOrigem !== "EXECUTADO" ? faseOrigem : "CONCLUIDO";
        const m: Partial<EventoDiario> = { ...extra, fase };
        if (fase === "CONCLUIDO") {
          m.concluido_em = agora;
          m.cifra = null;
        }
        regs.push({ k: "st", u: origem, m });
        if (fase === "CONCLUIDO") this.apagadosDesdeCompactacao++;
      }
      await this.gravar(regs);
      return novos;
    });
  }

  /** retornos ainda não entregues (nem bloqueados) de um conector, na ordem de criação */
  retornosPendentes(conector: string): RetornoDiario[] {
    return [...this.retornos.values()]
      .filter((r) => r.conector === conector && r.entregue_em === null && !r.bloqueado)
      .sort((a, b) => a.ordem - b.ordem)
      .map((r) => ({ ...r }));
  }

  retornosDe(origem: string): RetornoDiario[] {
    return [...this.retornos.values()].filter((r) => r.origem === origem).sort((a, b) => a.ordem - b.ordem).map((r) => ({ ...r }));
  }

  async corpoRetorno(ru: string): Promise<Record<string, unknown> | null> {
    const r = this.retornos.get(ru);
    if (!r?.cifra) return null;
    const t = await this.decifrar(r.cifra, ru);
    return t === null ? null : JSON.parse(t) as Record<string, unknown>;
  }

  /**
   * Resultado da tentativa de entrega de um retorno. Entregue → apaga a cifra e, se era o último do evento de origem,
   * conclui o evento (apagando o envelope).
   */
  marcarRetorno(ru: string, m: { entregue?: boolean; resultado?: string | null; proxima_em?: number | null; bloqueado?: string | null }): Promise<void> {
    return this.mutex.executar(async () => {
      const r = this.retornos.get(ru);
      if (!r) return;
      const agora = this.o.agora();
      const mr: Partial<RetornoDiario> = { tentativas: r.tentativas + 1 };
      if (m.resultado !== undefined) mr.resultado = m.resultado;
      if (m.proxima_em !== undefined) mr.proxima_em = m.proxima_em;
      if (m.bloqueado !== undefined) mr.bloqueado = m.bloqueado;
      if (m.entregue) mr.entregue_em = agora;
      const regs: Registro[] = [{ k: "rs", ru, m: mr }];
      if ((m.entregue || m.bloqueado) && r.origem) {
        const e = this.eventos.get(r.origem);
        const outros = [...this.retornos.values()].filter((x) => x.origem === r.origem && x.ru !== ru && x.entregue_em === null && !x.bloqueado);
        if (e && e.fase === "EXECUTADO" && outros.length === 0) {
          regs.push({ k: "st", u: r.origem, m: { fase: "CONCLUIDO", concluido_em: agora, cifra: null } });
        }
      }
      await this.gravar(regs);
      if (regs.length > 1) this.apagadosDesdeCompactacao++;
    });
  }

  /** volta a enviar os retornos já entregues de um evento (o DFP reentregou um evento que o agente já tinha respondido) */
  reenviarRetornos(origem: string): Promise<number> {
    return this.mutex.executar(async () => {
      const regs: Registro[] = [];
      for (const r of this.retornos.values()) {
        if (r.origem === origem && r.entregue_em !== null && r.cifra !== null && !r.bloqueado) {
          regs.push({ k: "rs", ru: r.ru, m: { entregue_em: null, proxima_em: null } });
        }
      }
      await this.gravar(regs);
      return regs.length;
    });
  }

  // ------------------------------------------------------------------------------------------------ estado (chave-valor)
  estado<T = unknown>(chave: string): T | undefined {
    return this.kv.get(chave) as T | undefined;
  }

  definirEstado(chave: string, valor: unknown): Promise<void> {
    return this.mutex.executar(async () => {
      if (JSON.stringify(this.kv.get(chave) ?? null) === JSON.stringify(valor ?? null)) return;
      await this.gravar([{ k: "kv", c: chave, v: valor ?? null }]);
    });
  }

  /** contagens para "dfp-agente diario" e para o diagnóstico (sem dados) */
  resumo(): Record<string, unknown> {
    const porFase: Record<string, number> = {};
    for (const e of this.eventos.values()) porFase[`${e.sistema}_${e.fase}`] = (porFase[`${e.sistema}_${e.fase}`] ?? 0) + 1;
    const pend = [...this.retornos.values()].filter((r) => r.entregue_em === null && !r.bloqueado).length;
    const bloq = [...this.retornos.values()].filter((r) => r.bloqueado).length;
    return {
      eventos: porFase,
      retornos_pendentes: pend,
      retornos_bloqueados: bloq,
      linhas_ignoradas: this.linhasIgnoradas,
      cifras_ilegiveis: this.cifrasIlegiveis,
    };
  }
}
