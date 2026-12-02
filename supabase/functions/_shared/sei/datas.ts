// Datas do SEI: o SeiWS usa "dd/mm/aaaa" e "dd/mm/aaaa hh:mm:ss" no horário LOCAL do servidor, sem fuso (sei-ws.md §4).
// O DFP trabalha com ISO 8601 com fuso do município. O fuso vem do nome IANA (ex.: "America/Sao_Paulo") ou do deslocamento
// em minutos (ex.: -180, tirado do "ocorrido_em" do envelope). Sem dependências (Intl).

export type Fuso = string | number;

const formatadores = new Map<string, Intl.DateTimeFormat>();

function formatador(fuso: string): Intl.DateTimeFormat {
  let f = formatadores.get(fuso);
  if (!f) {
    f = new Intl.DateTimeFormat("en-US", {
      timeZone: fuso, hourCycle: "h23", year: "numeric", month: "2-digit", day: "2-digit", hour: "2-digit", minute: "2-digit", second: "2-digit",
    });
    formatadores.set(fuso, f);
  }
  return f;
}

/** deslocamento (minutos, ex.: -180) do fuso no instante dado */
export function deslocamentoMinutos(instante: Date, fuso: Fuso): number {
  if (typeof fuso === "number") return fuso;
  const p: Record<string, number> = {};
  for (const x of formatador(fuso).formatToParts(instante)) if (x.type !== "literal") p[x.type] = Number(x.value);
  const local = Date.UTC(p.year, p.month - 1, p.day, p.hour === 24 ? 0 : p.hour, p.minute, p.second);
  return Math.round((local - Math.floor(instante.getTime() / 1000) * 1000) / 60000);
}

/** deslocamento de um ISO 8601 com fuso ("…-03:00" → -180; "Z" → 0); null sem fuso */
export function deslocamentoDoIso(iso: string | undefined | null): number | null {
  const m = /([+-])(\d{2}):?(\d{2})$|Z$/.exec(String(iso ?? "").trim());
  if (!m) return null;
  if (m[0] === "Z") return 0;
  return (m[1] === "-" ? -1 : 1) * (Number(m[2]) * 60 + Number(m[3]));
}

function partesLocais(instante: Date, fuso: Fuso) {
  const d = new Date(instante.getTime() + deslocamentoMinutos(instante, fuso) * 60000);
  return { a: d.getUTCFullYear(), m: d.getUTCMonth() + 1, d: d.getUTCDate(), h: d.getUTCHours(), mi: d.getUTCMinutes(), s: d.getUTCSeconds() };
}

const p2 = (n: number) => String(n).padStart(2, "0");

/** "dd/mm/aaaa" no fuso */
export function dataSei(instante: Date, fuso: Fuso): string {
  const x = partesLocais(instante, fuso);
  return `${p2(x.d)}/${p2(x.m)}/${x.a}`;
}

/** "dd/mm/aaaa hh:mm:ss" no fuso */
export function dataHoraSei(instante: Date, fuso: Fuso): string {
  const x = partesLocais(instante, fuso);
  return `${p2(x.d)}/${p2(x.m)}/${x.a} ${p2(x.h)}:${p2(x.mi)}:${p2(x.s)}`;
}

/** ISO 8601 com o deslocamento do fuso ("2026-12-01T14:35:00-03:00") */
export function isoComFuso(instante: Date, fuso: Fuso): string {
  const x = partesLocais(instante, fuso);
  const off = deslocamentoMinutos(instante, fuso);
  const sinal = off < 0 ? "-" : "+";
  const a = Math.abs(off);
  return `${x.a}-${p2(x.m)}-${p2(x.d)}T${p2(x.h)}:${p2(x.mi)}:${p2(x.s)}${sinal}${p2(Math.floor(a / 60))}:${p2(a % 60)}`;
}

/** instante (ms) de "dd/mm/aaaa[ hh:mm[:ss]]" no fuso; null se inválido */
export function epochDeDataHoraSei(texto: string | undefined | null, fuso: Fuso): number | null {
  const m = /^(\d{2})\/(\d{2})\/(\d{4})(?:[ T](\d{2}):(\d{2})(?::(\d{2}))?)?$/.exec(String(texto ?? "").trim());
  if (!m) return null;
  const [d, mo, a, h, mi, s] = [Number(m[1]), Number(m[2]), Number(m[3]), Number(m[4] ?? 0), Number(m[5] ?? 0), Number(m[6] ?? 0)];
  if (mo < 1 || mo > 12 || d < 1 || d > 31 || h > 23 || mi > 59 || s > 59) return null;
  const local = Date.UTC(a, mo - 1, d, h, mi, s);
  const chk = new Date(local);
  if (chk.getUTCDate() !== d || chk.getUTCMonth() !== mo - 1) return null;
  // duas passadas: o deslocamento depende do instante (horário de verão de outros fusos)
  let off = deslocamentoMinutos(new Date(local), fuso);
  off = deslocamentoMinutos(new Date(local - off * 60000), fuso);
  return local - off * 60000;
}

/** instante (ms) de um ISO 8601; null se inválido */
export function epochDeIso(iso: string | undefined | null): number | null {
  if (!iso) return null;
  const t = Date.parse(String(iso));
  return Number.isFinite(t) ? t : null;
}

/** "aaaa-mm-dd" → "dd/mm/aaaa" (já em dd/mm/aaaa: mantém) */
export function dataIsoParaSei(texto: string | undefined | null): string | null {
  const v = String(texto ?? "").trim();
  if (/^\d{2}\/\d{2}\/\d{4}$/.test(v)) return v;
  const m = /^(\d{4})-(\d{2})-(\d{2})/.exec(v);
  return m ? `${m[3]}/${m[2]}/${m[1]}` : null;
}
