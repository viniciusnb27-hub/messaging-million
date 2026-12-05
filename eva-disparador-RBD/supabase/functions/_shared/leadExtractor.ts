// Extrator determinístico de campos do lead (regex + último campo pedido). Roda no simulador
// (src/pages/SimulatorPage.tsx) e no servidor (process-message): fonte única, sem rede.

export type LeadField = "name" | "cpf" | "email" | "birth_date";

const CPF_RE = /(?<!\d)(\d{3}\.?\d{3}\.?\d{3}-?\d{2})(?!\d)/;
const CPF_LOOSE_RE = /(?<!\d)(\d{11})(?!\d)/;
const EMAIL_RE = /[\w.+-]+@[\w-]+\.[\w.-]+/;
const DATE_BR_RE = /(?<!\d)(\d{2})[/-](\d{2})[/-](\d{4})(?!\d)/;
const DATE_ISO_RE = /(?<!\d)(\d{4})[/-](\d{2})[/-](\d{2})(?!\d)/;
const NAME_INTRO_RE = /(?:meu nome (?:é|eh|e)|me chamo|sou (?:o|a))\s+([\p{L} ]{4,60})/iu;

export function detectAskedField(assistantText: string): LeadField | null {
  const t = (assistantText || "").toLowerCase();
  if (/\bcpf\b/.test(t)) return "cpf";
  if (/(data de nascimento|nascimento|aniversário|aniversario|dd\/mm)/.test(t)) return "birth_date";
  if (/(e[- ]?mail|email)/.test(t)) return "email";
  if (/(nome completo|seu nome|qual (?:o )?seu nome|me diga (?:o )?seu nome)/.test(t))
    return "name";
  return null;
}

export function extractFromUserMessage(
  text: string,
  expectedField?: LeadField | null,
): { field: LeadField; value: string } | null {
  const raw = (text || "").trim();
  if (!raw) return null;

  // CPF: try masked first, then bare 11 digits
  const cpfMatch = raw.match(CPF_RE) || raw.match(CPF_LOOSE_RE);
  if (cpfMatch) {
    const digits = cpfMatch[1].replace(/\D/g, "");
    if (digits.length === 11) return { field: "cpf", value: digits };
  }

  // Email
  const emailMatch = raw.match(EMAIL_RE);
  if (emailMatch) return { field: "email", value: emailMatch[0].toLowerCase() };

  // Date
  const iso = raw.match(DATE_ISO_RE);
  if (iso) return { field: "birth_date", value: `${iso[1]}-${iso[2]}-${iso[3]}` };
  const br = raw.match(DATE_BR_RE);
  if (br) return { field: "birth_date", value: `${br[3]}-${br[2]}-${br[1]}` };

  // Name: only when we're expecting it or the user introduced themselves
  const intro = raw.match(NAME_INTRO_RE);
  if (intro) {
    const cleaned = intro[1].trim().replace(/\s+/g, " ");
    if (cleaned.split(" ").filter(Boolean).length >= 2) return { field: "name", value: cleaned };
  }
  if (expectedField === "name") {
    const cleaned = raw
      .replace(/[^\p{L} ]/gu, " ")
      .trim()
      .replace(/\s+/g, " ");
    const parts = cleaned.split(" ").filter((w) => w.length >= 2);
    if (
      parts.length >= 2 &&
      parts.length <= 6 &&
      !/^(sim|nao|não|ok|certo|claro|isso|correto)$/i.test(parts[0])
    ) {
      return { field: "name", value: parts.join(" ") };
    }
  }

  return null;
}

export type CaptureRunResult = {
  captured: Partial<Record<LeadField, string>>;
  askedField: LeadField | null;
  needsLLMFallback: boolean;
};

export function runHybridCapture(
  history: Array<{ role: string; content: string }>,
  requiredFields: string[],
  currentLeadData: Record<string, string>,
): CaptureRunResult {
  const captured: Partial<Record<LeadField, string>> = {};

  const lastUser = [...history].reverse().find((m) => m.role === "user");
  const lastAssistantBeforeUser = (() => {
    const idx = history.length - 1 - [...history].reverse().findIndex((m) => m.role === "user");
    for (let i = idx - 1; i >= 0; i--) if (history[i].role === "assistant") return history[i];
    return null;
  })();

  const asked = lastAssistantBeforeUser ? detectAskedField(lastAssistantBeforeUser.content) : null;

  if (lastUser) {
    const hit = extractFromUserMessage(lastUser.content, asked);
    if (hit && !currentLeadData[hit.field]) captured[hit.field] = hit.value;
  }

  const merged: Record<string, string> = {
    ...currentLeadData,
    ...(captured as Record<string, string>),
  };
  const stillMissing = requiredFields.filter((f) => !merged[f]);
  // Fallback only if we still miss something AND the assistant already asked at least once
  // for that field in the conversation.
  const askedFieldsAllHistory = new Set<LeadField>();
  for (const m of history) {
    if (m.role === "assistant") {
      const a = detectAskedField(m.content);
      if (a) askedFieldsAllHistory.add(a);
    }
  }
  const needsLLMFallback = stillMissing.some((f) => askedFieldsAllHistory.has(f as LeadField));

  return { captured, askedField: asked, needsLLMFallback };
}
