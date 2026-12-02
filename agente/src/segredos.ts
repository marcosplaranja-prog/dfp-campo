// Segredos do agente (síntese §6.8; CRITICA E18): NUNCA no arquivo de configuração.
//
// Cada segredo tem um nome fixo e é procurado, nesta ordem:
//   1. credencial do systemd ($CREDENTIALS_DIRECTORY/<nome>) — LoadCredential=/LoadCredentialEncrypted= na unidade
//      dfp-agente.service: o arquivo de origem fica com o root (0600) e só o processo do agente o vê, em memória;
//   2. variável de ambiente DFP_AGENTE_<NOME EM MAIÚSCULAS> (Docker/Kubernetes: secrets montados como variável);
//   3. arquivo <segredos.diretorio>/<nome> (padrão /etc/dfp-agente/segredos), recusado se outro usuário puder ler
//      (permissão diferente de 0600/0400) ou se não pertencer ao usuário do agente.
// O valor nunca é registrado em log nem devolvido por "verificar" (só a origem: systemd | ambiente | arquivo).
export const NOMES_SEGREDOS = [
  "dfp_segredo_ecidade", // HMAC do conector e-Cidade no DFP (dfp_admin_rotacionar_segredo devolve uma vez)
  "dfp_segredo_sei", // HMAC do conector SEI no DFP
  "ecidade_senha", // senha do papel dfp_agente no PostgreSQL do e-Cidade (agente/sql/papeis.sql)
  "sei_chave_acesso", // IdentificacaoServico (chave de acesso) do serviço no SEI — modo PULL
  "diario_chave", // chave AES-256-GCM do diário local (32 bytes em base64; dfp-agente gerar-chave)
] as const;
export type NomeSegredo = typeof NOMES_SEGREDOS[number];

export type OrigemSegredo = "systemd" | "ambiente" | "arquivo";

export interface Segredo {
  valor: string;
  origem: OrigemSegredo;
}

export interface FonteSegredos {
  /** $CREDENTIALS_DIRECTORY do systemd (padrão: lido do ambiente) */
  diretorioCredenciais?: string | null;
  /** diretório de arquivos de segredo (padrão /etc/dfp-agente/segredos) */
  diretorioSegredos?: string | null;
  /** leitura de variáveis de ambiente (testes) */
  env?: (nome: string) => string | undefined;
  /** uid do processo (testes) */
  uid?: number | null;
}

export class ErroSegredo extends Error {}

function variavel(nome: string): string {
  return "DFP_AGENTE_" + nome.toUpperCase();
}

function lerEnv(nome: string): string | undefined {
  try {
    return Deno.env.get(nome);
  } catch {
    return undefined; // sem permissão de ambiente
  }
}

async function lerArquivo(caminho: string): Promise<string | null> {
  try {
    return await Deno.readTextFile(caminho);
  } catch (e) {
    if (e instanceof Deno.errors.NotFound) return null;
    throw new ErroSegredo(`não foi possível ler o segredo em ${caminho}: ${(e as Error).name}`);
  }
}

function limpar(v: string): string {
  // arquivos costumam terminar com quebra de linha; espaços internos são preservados
  return v.replace(/[\r\n]+$/, "").replace(/^﻿/, "");
}

/** Lê um segredo. null = não configurado em nenhuma das origens. */
export async function lerSegredo(nome: NomeSegredo, f: FonteSegredos = {}): Promise<Segredo | null> {
  const env = f.env ?? lerEnv;
  const dirCred = f.diretorioCredenciais === undefined ? env("CREDENTIALS_DIRECTORY") : f.diretorioCredenciais;
  if (dirCred) {
    const v = await lerArquivo(`${dirCred}/${nome}`);
    if (v !== null && limpar(v)) return { valor: limpar(v), origem: "systemd" };
  }
  const ve = env(variavel(nome));
  if (ve !== undefined && limpar(ve)) return { valor: limpar(ve), origem: "ambiente" };
  const dir = f.diretorioSegredos;
  if (dir) {
    const caminho = `${dir}/${nome}`;
    let st: Deno.FileInfo;
    try {
      st = await Deno.stat(caminho);
    } catch (e) {
      if (e instanceof Deno.errors.NotFound) return null;
      throw new ErroSegredo(`não foi possível ler o segredo em ${caminho}: ${(e as Error).name}`);
    }
    if (!st.isFile) throw new ErroSegredo(`${caminho} não é um arquivo`);
    if (st.mode !== null && (st.mode & 0o077) !== 0) {
      throw new ErroSegredo(`${caminho} pode ser lido por outros usuários (permissão ${(st.mode & 0o777).toString(8)}): use chmod 600`);
    }
    const uid = f.uid === undefined ? (Deno.uid?.() ?? null) : f.uid;
    if (uid !== null && st.uid !== null && st.uid !== uid && uid !== 0) {
      throw new ErroSegredo(`${caminho} pertence a outro usuário (uid ${st.uid}): o dono deve ser o usuário do agente`);
    }
    const v = await lerArquivo(caminho);
    if (v !== null && limpar(v)) return { valor: limpar(v), origem: "arquivo" };
  }
  return null;
}

/** Nome da variável de ambiente de um segredo (para mensagens de ajuda). */
export function variavelDoSegredo(nome: NomeSegredo): string {
  return variavel(nome);
}

/** Chave AES-256 do diário: 32 bytes em base64 (ou 64 caracteres hexadecimais). */
export function decodificarChaveDiario(v: string): Uint8Array<ArrayBuffer> {
  const t = v.trim();
  let b: Uint8Array<ArrayBuffer> | null = null;
  if (/^[0-9a-fA-F]{64}$/.test(t)) {
    b = new Uint8Array(32);
    for (let i = 0; i < 32; i++) b[i] = parseInt(t.slice(i * 2, i * 2 + 2), 16);
  } else {
    try {
      const s = atob(t.replace(/-/g, "+").replace(/_/g, "/"));
      b = Uint8Array.from(s, (c) => c.charCodeAt(0));
    } catch {
      b = null;
    }
  }
  if (!b || b.length !== 32) throw new ErroSegredo("diario_chave deve ter 32 bytes em base64 (gere com: dfp-agente gerar-chave)");
  return b;
}

/** Nova chave aleatória de 32 bytes em base64 (dfp-agente gerar-chave). */
export function gerarChave(): string {
  const b = crypto.getRandomValues(new Uint8Array(32));
  let s = "";
  for (const x of b) s += String.fromCharCode(x);
  return btoa(s);
}
