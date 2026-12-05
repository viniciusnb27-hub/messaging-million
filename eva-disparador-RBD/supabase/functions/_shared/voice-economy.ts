// Voz econômica: funções puras (sem I/O) usadas pelo process-message e pelo cartão ElevenLabs.
// Casam a resposta da Eva com a biblioteca de áudios prontos, separam o dado personalizado que
// precisa ir em texto e decidem se um texto serve como candidato à biblioteca.

export const VOICE_CHARS_PER_SECOND = 14;
export const VOICE_LIBRARY_BUCKET = "eva-voice-library";
export const VOICE_SAMPLE_TEXT =
  "Oi! Eu sou a Eva, da MobiMedical. Sua primeira consulta é grátis, e eu te ajudo a começar agora.";

export type VoiceLibraryItem = {
  id: string;
  text: string;
  path: string;
  bytes?: number | null;
  audioSha256?: string | null;
};

export type VoiceEconomySettings = {
  maxNewAudiosPerDay: number;
  newAudioEveryNMessages: number;
  maxSeconds: number;
  maxCharsPerDay: number;
  promoteAfter: number;
  matchThreshold: number;
  voiceChosen: boolean;
  voiceId: string | null;
};

const DEFAULT_SETTINGS: VoiceEconomySettings = {
  maxNewAudiosPerDay: 50,
  newAudioEveryNMessages: 3,
  maxSeconds: 30,
  maxCharsPerDay: 20000,
  promoteAfter: 5,
  matchThreshold: 0.8,
  voiceChosen: false,
  voiceId: null,
};

const num = (value: unknown, fallback: number) =>
  typeof value === "number" && Number.isFinite(value) ? value : fallback;

export function parseVoiceEconomySettings(data: unknown): VoiceEconomySettings {
  if (!data || typeof data !== "object") return { ...DEFAULT_SETTINGS };
  const d = data as Record<string, unknown>;
  return {
    maxNewAudiosPerDay: num(d.maxNewAudiosPerDay, DEFAULT_SETTINGS.maxNewAudiosPerDay),
    newAudioEveryNMessages: num(d.newAudioEveryNMessages, DEFAULT_SETTINGS.newAudioEveryNMessages),
    maxSeconds: num(d.maxSeconds, DEFAULT_SETTINGS.maxSeconds),
    maxCharsPerDay: num(d.maxCharsPerDay, DEFAULT_SETTINGS.maxCharsPerDay),
    promoteAfter: num(d.promoteAfter, DEFAULT_SETTINGS.promoteAfter),
    matchThreshold: num(d.matchThreshold, DEFAULT_SETTINGS.matchThreshold),
    voiceChosen: d.voiceChosen === true,
    voiceId: typeof d.voiceId === "string" && d.voiceId ? d.voiceId : null,
  };
}

export function parseVoiceLibraryItems(data: unknown): VoiceLibraryItem[] {
  if (!Array.isArray(data)) return [];
  const items: VoiceLibraryItem[] = [];
  for (const row of data) {
    if (!row || typeof row !== "object") continue;
    const r = row as Record<string, unknown>;
    if (typeof r.id !== "string" || typeof r.text !== "string" || typeof r.path !== "string")
      continue;
    items.push({
      id: r.id,
      text: r.text,
      path: r.path,
      bytes: typeof r.bytes === "number" ? r.bytes : null,
      audioSha256: typeof r.audioSha256 === "string" ? r.audioSha256 : null,
    });
  }
  return items;
}

/** Minúsculas, sem acento nem pontuação, espaços únicos. */
export function normalizeVoiceText(value: string): string {
  return String(value ?? "")
    .toLowerCase()
    .normalize("NFD")
    .replace(/[̀-ͯ]/g, "")
    .replace(/[^a-z0-9]+/g, " ")
    .trim();
}

export async function sha256Hex(value: string | Uint8Array): Promise<string> {
  const bytes = typeof value === "string" ? new TextEncoder().encode(value) : value;
  const digest = await crypto.subtle.digest("SHA-256", new Uint8Array(bytes).buffer);
  return Array.from(new Uint8Array(digest), (b) => b.toString(16).padStart(2, "0")).join("");
}

/** Chave de repetição de uma resposta: hash do texto normalizado. */
export const voiceTextKey = (text: string) => sha256Hex(normalizeVoiceText(text));

const LINK = /https?:\/\/|www\./i;
const PERSONAL = /https?:\/\/|www\.|[0-9@]/i;

/** Texto genérico: sem número, link ou e-mail (nome próprio só é pego pela repetição em N conversas). */
export function isGenericVoiceText(text: string): boolean {
  const t = text.trim();
  return t.length >= 3 && t.length <= 240 && !PERSONAL.test(t);
}

export const containsLink = (text: string) => LINK.test(text);

export const maxCharsForSeconds = (seconds: number) =>
  Math.max(0, Math.floor(seconds * VOICE_CHARS_PER_SECOND));

function sentences(text: string): string[] {
  return text
    .split(/(?<=[.!?\n])\s+/u)
    .map((s) => s.trim())
    .filter(Boolean);
}

/** Frases que carregam dado do cliente: link, número, valor ou e-mail. Vão em texto. */
export function personalizedRemainder(text: string): string {
  return sentences(text)
    .filter((s) => PERSONAL.test(s))
    .join(" ")
    .trim();
}

/** A fala da Eva sem as frases com dado personalizado. */
export function spokenPart(text: string): string {
  return sentences(text)
    .filter((s) => !PERSONAL.test(s))
    .join(" ")
    .trim();
}

function bigrams(normalized: string): Set<string> {
  const words = normalized.split(" ").filter(Boolean);
  const out = new Set<string>(words);
  for (let i = 0; i + 1 < words.length; i += 1) out.add(`${words[i]}_${words[i + 1]}`);
  return out;
}

/** Coeficiente de Dice (0 a 1) sobre palavras e pares de palavras. */
export function voiceSimilarity(a: string, b: string): number {
  const x = bigrams(normalizeVoiceText(a));
  const y = bigrams(normalizeVoiceText(b));
  if (x.size === 0 || y.size === 0) return 0;
  let shared = 0;
  for (const token of x) if (y.has(token)) shared += 1;
  return (2 * shared) / (x.size + y.size);
}

export type VoiceLibraryMatch = { item: VoiceLibraryItem; score: number };

/** Melhor item da biblioteca para a resposta; null quando nenhum passa do limiar. */
export function findLibraryMatch(
  text: string,
  items: readonly VoiceLibraryItem[],
  threshold: number,
): VoiceLibraryMatch | null {
  const spoken = spokenPart(text);
  if (!spoken) return null;
  let best: VoiceLibraryMatch | null = null;
  for (const item of items) {
    const score = voiceSimilarity(spoken, item.text);
    if (score >= threshold && (!best || score > best.score)) best = { item, score };
  }
  return best;
}

export function bytesToDataUrl(bytes: Uint8Array, mime = "audio/ogg"): string {
  let binary = "";
  const chunk = 0x8000;
  for (let i = 0; i < bytes.length; i += chunk) {
    binary += String.fromCharCode(...bytes.subarray(i, i + chunk));
  }
  return `data:${mime};base64,${btoa(binary)}`;
}

export function dataUrlToBytes(value: string): Uint8Array {
  const base64 = value.split(",", 2)[1] ?? "";
  const binary = atob(base64);
  return Uint8Array.from(binary, (c) => c.charCodeAt(0));
}

/** Escolhe vozes em português quando a conta informa o idioma; sem informação, mantém todas. */
export type ElevenVoice = {
  voiceId: string;
  name: string;
  category: string | null;
  description: string | null;
  language: string | null;
  gender: string | null;
  isPortuguese: boolean;
};

export function parseElevenLabsVoices(payload: unknown): ElevenVoice[] {
  const voices = (payload as { voices?: unknown })?.voices;
  if (!Array.isArray(voices)) return [];
  const out: ElevenVoice[] = [];
  for (const raw of voices) {
    if (!raw || typeof raw !== "object") continue;
    const v = raw as Record<string, unknown>;
    if (typeof v.voice_id !== "string" || typeof v.name !== "string") continue;
    const labels = (v.labels && typeof v.labels === "object" ? v.labels : {}) as Record<
      string,
      unknown
    >;
    const verified = Array.isArray(v.verified_languages)
      ? (v.verified_languages as Array<Record<string, unknown>>)
      : [];
    const language = typeof labels.language === "string" ? labels.language : null;
    const isPortuguese =
      /^(pt|por)/i.test(language ?? "") ||
      verified.some((l) => /^pt/i.test(String(l?.language ?? l?.locale ?? ""))) ||
      /portugu|brasil|brazil|pt-br/i.test(
        `${v.name} ${typeof v.description === "string" ? v.description : ""}`,
      );
    out.push({
      voiceId: v.voice_id,
      name: v.name,
      category: typeof v.category === "string" ? v.category : null,
      description: typeof v.description === "string" ? v.description : null,
      language,
      gender: typeof labels.gender === "string" ? labels.gender : null,
      isPortuguese,
    });
  }
  return out.sort(
    (a, b) => Number(b.isPortuguese) - Number(a.isPortuguese) || a.name.localeCompare(b.name),
  );
}
