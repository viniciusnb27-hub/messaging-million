/**
 * Regras do assistente "Nova campanha" (sem React): passos, ritmo, estimativa
 * diária, lista de contatos e horário de início em Brasília. O banco refaz
 * todas as travas (opt-out, supressão, limite por chip) na hora de iniciar.
 */
import { normalizeBrazilianWhatsAppPhone } from "@/lib/whatsapp-phone";
import {
  composeOpening,
  expandSpintax,
  OPENING_MAX_CHARS,
  spintaxVariantCount,
  type OpeningIssue,
} from "../../../../supabase/functions/_shared/blastCompliance";

export const WIZARD_STEPS = [
  { key: "product", title: "Produto" },
  { key: "audience", title: "Público" },
  { key: "message", title: "Mensagem" },
  { key: "sending", title: "Envio" },
  { key: "review", title: "Revisar e iniciar" },
] as const;
export type WizardStepKey = (typeof WIZARD_STEPS)[number]["key"];

/** Ritmo por número: intervalo entre duas mensagens do mesmo chip. */
export const PACE_OPTIONS = [
  {
    key: "calm",
    label: "Devagar",
    intervalSeconds: 180,
    hint: "1 mensagem a cada 3 min por número",
  },
  {
    key: "normal",
    label: "Normal",
    intervalSeconds: 90,
    hint: "1 mensagem a cada 1 min 30 s por número",
  },
  {
    key: "fast",
    label: "Mais rápido",
    intervalSeconds: 45,
    hint: "1 mensagem a cada 45 s por número",
  },
] as const;
export type PaceKey = (typeof PACE_OPTIONS)[number]["key"];

export function paceByKey(key: PaceKey) {
  return PACE_OPTIONS.find((option) => option.key === key) ?? PACE_OPTIONS[1];
}

export function paceKeyFor(intervalSeconds: number): PaceKey {
  let best: PaceKey = "normal";
  let distance = Number.POSITIVE_INFINITY;
  for (const option of PACE_OPTIONS) {
    const d = Math.abs(option.intervalSeconds - intervalSeconds);
    if (d < distance) {
      distance = d;
      best = option.key;
    }
  }
  return best;
}

export const WEEKDAYS = [
  { iso: 1, short: "Seg" },
  { iso: 2, short: "Ter" },
  { iso: 3, short: "Qua" },
  { iso: 4, short: "Qui" },
  { iso: 5, short: "Sex" },
  { iso: 6, short: "Sáb" },
  { iso: 7, short: "Dom" },
] as const;

function minutes(hhmm: string): number | null {
  const match = /^(\d{1,2}):(\d{2})$/.exec(hhmm.trim());
  if (!match) return null;
  const h = Number(match[1]);
  const m = Number(match[2]);
  if (h > 23 || m > 59) return null;
  return h * 60 + m;
}

/** Disparo frio só entre 8h e 20h (Brasília): o processador e o banco impõem o mesmo limite. */
export const SEND_WINDOW_MIN = "08:00";
export const SEND_WINDOW_MAX = "20:00";

export function validWindow(start: string, end: string): boolean {
  const a = minutes(start);
  const b = minutes(end);
  return a !== null && b !== null && b > a && a >= 8 * 60 && b <= 20 * 60;
}

/**
 * Quantas mensagens cabem por dia: o menor entre o que o horário comporta no
 * ritmo escolhido (cada número envia no próprio intervalo) e a soma das cotas
 * diárias dos números (o limite por chip continua valendo no banco).
 */
export function estimateDaily(input: {
  intervalSeconds: number;
  chips: number;
  windowStart: string;
  windowEnd: string;
  dailyLimits: number[];
}): number {
  const a = minutes(input.windowStart);
  const b = minutes(input.windowEnd);
  if (a === null || b === null || b <= a || input.chips <= 0 || input.intervalSeconds <= 0)
    return 0;
  const byWindow = Math.floor(((b - a) * 60) / input.intervalSeconds) * input.chips;
  const byLimits = input.dailyLimits.reduce((sum, limit) => sum + Math.max(0, limit), 0);
  return Math.max(0, Math.min(byWindow, byLimits || byWindow));
}

/** Dias úteis de envio até terminar a lista (arredonda para cima). */
export function estimateDays(contacts: number, perDay: number): number | null {
  if (contacts <= 0) return 0;
  if (perDay <= 0) return null;
  return Math.ceil(contacts / perDay);
}

export type ParsedContact = {
  phone: string;
  name: string;
  formatted: string;
  valid: boolean;
  customVars?: Record<string, string>;
};

export type ParsedList = {
  contacts: ParsedContact[];
  valid: number;
  invalid: number;
  duplicates: number;
};

/** Linhas da planilha → contatos com telefone de WhatsApp válido, sem repetidos. */
export function parseContactRows(rows: Array<Record<string, unknown>>): ParsedList {
  const seen = new Set<string>();
  let duplicates = 0;
  let invalid = 0;
  const contacts: ParsedContact[] = [];
  for (const row of rows) {
    const keys = Object.keys(row);
    const phoneKey = keys.find((k) =>
      /phone|telefone|celular|whatsapp|numero|número|fone/i.test(k),
    );
    const nameKey = keys.find((k) => /name|nome/i.test(k));
    const phone = phoneKey ? String(row[phoneKey] ?? "").trim() : "";
    const name = nameKey ? String(row[nameKey] ?? "").trim() : "";
    const normalized = phone ? normalizeBrazilianWhatsAppPhone(phone) : null;
    if (!normalized || !normalized.ok) {
      invalid += 1;
      continue;
    }
    if (seen.has(normalized.canonical)) {
      duplicates += 1;
      continue;
    }
    seen.add(normalized.canonical);
    const customVars: Record<string, string> = {};
    for (const [key, value] of Object.entries(row)) {
      if (
        key !== phoneKey &&
        key !== nameKey &&
        value !== null &&
        value !== undefined &&
        String(value).trim()
      )
        customVars[key] = String(value).trim();
    }
    contacts.push({
      phone,
      name,
      formatted: normalized.canonical,
      valid: true,
      customVars: Object.keys(customVars).length ? customVars : undefined,
    });
  }
  return { contacts, valid: contacts.length, invalid, duplicates };
}

/** "AAAA-MM-DD" + "HH:MM" em Brasília (UTC-3 fixo desde 2019) → ISO em UTC. */
export function saoPauloToIso(date: string, time: string): string | null {
  const d = /^(\d{4})-(\d{2})-(\d{2})$/.exec(date);
  const t = minutes(time);
  if (!d || t === null) return null;
  const utc = Date.UTC(
    Number(d[1]),
    Number(d[2]) - 1,
    Number(d[3]),
    Math.floor(t / 60) + 3,
    t % 60,
  );
  return Number.isFinite(utc) ? new Date(utc).toISOString() : null;
}

export function defaultCampaignName(productLabel: string, now: Date = new Date()): string {
  const day = now.toLocaleDateString("pt-BR", {
    timeZone: "America/Sao_Paulo",
    day: "2-digit",
    month: "2-digit",
  });
  return `${productLabel} · ${day}`;
}

/** "Comercial MobiMedical" → "MobiMedical": o produto como o dono chama. */
export function productLabel(
  pipelineName: string | null | undefined,
  productKey: string | null | undefined,
): string {
  const name = (pipelineName ?? "").replace(/^comercial\s+/i, "").trim();
  if (name) return name;
  const key = (productKey ?? "").trim();
  if (/^mobimedical$/i.test(key)) return "MobiMedical";
  return key ? key.charAt(0).toUpperCase() + key.slice(1).toLowerCase() : "Produto";
}

/** A mensagem como o contato vai ver (variáveis trocadas por exemplo). */
export function renderWhatsAppPreview(
  template: string,
  vars: { contactName?: string; agentName?: string | null; companyName?: string | null } = {},
): string {
  return template
    .replace(/\{\{\s*nome_contato\s*\}\}/g, vars.contactName ?? "Maria")
    .replace(/\{\{\s*nome_agente\s*\}\}/g, vars.agentName?.trim() || "Eva")
    .replace(/\{\{\s*empresa\s*\}\}/g, vars.companyName?.trim() || "sua empresa");
}

/**
 * A primeira mensagem como o contato vai receber: spintax {a|b|c} pela primeira opção, empresa
 * identificada e "responda SAIR" completados (o disparo faz o mesmo na hora de enviar), com o
 * tamanho final e os avisos. O limite é o do disparo seguro (320 caracteres).
 */
export function openingPreview(
  template: string,
  vars: { contactName?: string; agentName?: string | null; companyName?: string | null } = {},
): { text: string; length: number; issues: OpeningIssue[]; variants: number } {
  const filled = renderWhatsAppPreview(template, vars);
  const composed = composeOpening(
    expandSpintax(filled, (options) => options[0]),
    {
      agentName: vars.agentName,
      companyName: vars.companyName,
    },
  );
  return {
    text: composed.text,
    length: composed.text.length,
    issues: composed.issues,
    variants: spintaxVariantCount(template),
  };
}

export { OPENING_MAX_CHARS };

export const MAX_VARIATIONS = 3;
export const MAX_MESSAGE_LENGTH = 1000;

export function cleanVariations(messages: string[]): string[] {
  return messages
    .map((message) => message.trim())
    .filter(Boolean)
    .slice(0, MAX_VARIATIONS);
}

/** Motivo para não salvar as variações da mensagem, ou null se estão boas. */
export function agentMessagesIssue(messages: string[]): string | null {
  const clean = cleanVariations(messages);
  if (clean.length === 0) return "Escreva ao menos uma mensagem.";
  if (clean.some((message) => message.length > MAX_MESSAGE_LENGTH)) {
    return `Cada mensagem pode ter até ${MAX_MESSAGE_LENGTH} caracteres.`;
  }
  return null;
}

export function variationLetter(index: number): string {
  return String.fromCharCode(65 + index);
}
