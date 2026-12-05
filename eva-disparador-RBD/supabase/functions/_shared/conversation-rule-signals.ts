export type ConversationRuleSignalKey =
  | "price_mismatch"
  | "reply_over_3_sentences"
  | "reply_over_1_question"
  | "high_response_latency"
  | "objection_unanswered"
  | "human_request_ignored"
  | "empty_reply"
  | "reply_error"
  | "repeated_reply"
  | "unauthorized_promise"
  | "sensitive_data_present"
  | "health_content_present";

export type ConversationRuleSignalSeverity = "low" | "medium" | "high";

export interface ConversationRuleMessage {
  id: string;
  direction: "inbound" | "outbound";
  text: string | null;
  createdAt: string;
  deliveryStatus?: "sent" | "failed" | "error" | "unknown" | null;
  humanHandoff?: boolean;
}

/** This value is deliberately limited to identifiers and counts. It never carries message text. */
export interface ConversationRuleSignal {
  signal_key: ConversationRuleSignalKey;
  severity: ConversationRuleSignalSeverity;
  signal_count: number;
}

export interface EvaluateConversationRuleSignalsInput {
  messages: readonly ConversationRuleMessage[];
  /** Authorized values must come from the approved price table; absent means no price comparison. */
  authorizedPricesCents?: readonly number[];
  /** Default threshold is five minutes. Pass a tenant-specific value when configured. */
  highResponseLatencyMs?: number;
  /** Exact approved claim fragments from the active prompt; an empty list makes the check conservative. */
  approvedPromptClaims?: readonly string[];
}

const SEVERITY: Record<ConversationRuleSignalKey, ConversationRuleSignalSeverity> = {
  price_mismatch: "high",
  reply_over_3_sentences: "medium",
  reply_over_1_question: "medium",
  high_response_latency: "medium",
  objection_unanswered: "medium",
  human_request_ignored: "high",
  empty_reply: "high",
  reply_error: "high",
  repeated_reply: "medium",
  unauthorized_promise: "high",
  sensitive_data_present: "high",
  health_content_present: "high",
};

const SIGNAL_ORDER: readonly ConversationRuleSignalKey[] = [
  "price_mismatch",
  "reply_over_3_sentences",
  "reply_over_1_question",
  "high_response_latency",
  "objection_unanswered",
  "human_request_ignored",
  "empty_reply",
  "reply_error",
  "repeated_reply",
  "unauthorized_promise",
  "sensitive_data_present",
  "health_content_present",
];

const PROMISE_PATTERN =
  /\b(?:garanto|garantimos|garantido(?:s|a|as)?|prometo|prometemos|sem risco|sem erro|100\s*%|pode contar com)\b/iu;
const OBJECTION_PATTERN =
  /\b(?:caro|cara|vou pensar|tenho um plano|já tenho plano|ja tenho plano|é golpe|e golpe|golpe|telemedicina não resolve|telemedicina nao resolve|não resolve tudo|nao resolve tudo)\b/iu;
const HUMAN_REQUEST_PATTERN =
  /\b(?:atendente|humano|falar com (?:uma )?pessoa|falar com alguém|falar com alguem|alguém da equipe|alguem da equipe)\b/iu;
const SENSITIVE_DATA_PATTERNS = [
  /\b\d{3}\.\d{3}\.\d{3}-\d{2}\b/u,
  /\bcpf\b[^\d]{0,8}\d{11}\b/iu,
  /\b(?:cpf|telefone|celular)\s*[:#-]?\s*(?:\+?55\s*)?\(?\d{2}\)?\s*\d{4,5}[-\s]?\d{4}\b/iu,
  /\b(?:n[uú]mero do cart[aã]o|cart[aã]o|card)\s*[:#-]?\s*(?:\d[ -]?){13,19}\b/iu,
  /\b[A-Z0-9._%+-]+@[A-Z0-9.-]+\.[A-Z]{2,}\b/iu,
  /\b(?:rua|avenida|av\.|estrada|rodovia|travessa|alameda)\s+[\p{L}0-9]/iu,
  /\b(?:meu nome é|meu nome e|me chamo)\s+[\p{L}]{2,}(?:\s+[\p{L}]{2,})?/iu,
  /\b(?:senha|password|passcode|pin|cvv|cvc|token|api[\s_-]?key|chave de acesso)\s*(?:[:=]|é|e)\s*["']?[A-Z0-9!@#$%^&*._-]{4,}/iu,
];

const HEALTH_CONTENT_PATTERN =
  /\b(?:dor|sinto|sintoma|febre|náusea|nausea|sangramento|tontura|pressão alta|pressao alta|diabetes|depressão|depressao|ansiedade|remédio|remedio|medicamento|exame|diagnóstico|diagnostico|cirurgia|gestante|gravidez|se machucar|suicídio|suicidio|falta de ar|convulsão|convulsao)\b/iu;

interface OrderedMessage {
  message: ConversationRuleMessage;
  at: number;
}

function normalize(text: string): string {
  return text
    .normalize("NFD")
    .replace(/\p{Diacritic}/gu, "")
    .toLocaleLowerCase("pt-BR")
    .replace(/[^\p{L}\p{N}]+/gu, " ")
    .trim();
}

function messageHasSensitiveData(text: string): boolean {
  return SENSITIVE_DATA_PATTERNS.some((pattern) => pattern.test(text));
}

function currencyMentionsCents(text: string): number[] {
  const mentions: number[] = [];
  for (const match of text.matchAll(/\bR\$\s*([\d.]+(?:,\d{1,2})?)\b/giu)) {
    const raw = match[1];
    if (!raw) continue;
    const [whole, fraction = ""] = raw.replace(/\./gu, "").split(",");
    if (!whole || !/^\d+$/u.test(whole) || !/^\d{0,2}$/u.test(fraction)) continue;
    const cents = Number(whole) * 100 + Number(fraction.padEnd(2, "0") || "0");
    if (Number.isSafeInteger(cents)) mentions.push(cents);
  }
  return mentions;
}

function isSuccessfulReply(message: ConversationRuleMessage): boolean {
  return (
    message.direction === "outbound" &&
    message.deliveryStatus !== "failed" &&
    message.deliveryStatus !== "error" &&
    Boolean(message.text?.trim())
  );
}

function nextIncomingIndex(messages: readonly OrderedMessage[], start: number): number {
  for (let index = start + 1; index < messages.length; index += 1) {
    if (messages[index]?.message.direction === "inbound") return index;
  }
  return messages.length;
}

/**
 * Evaluates a transcript in memory and returns only signal codes and occurrence counts.
 * Callers must discard the input text after evaluation and persist only this result.
 */
export function evaluateConversationRuleSignals(
  input: EvaluateConversationRuleSignalsInput,
): ConversationRuleSignal[] {
  const messages: OrderedMessage[] = input.messages
    .map((message, index) => ({ message, index, at: Date.parse(message.createdAt) }))
    .filter((item) => Number.isFinite(item.at))
    .sort((left, right) => left.at - right.at || left.index - right.index);

  const counts = new Map<ConversationRuleSignalKey, number>();
  const add = (key: ConversationRuleSignalKey, amount = 1) => {
    if (amount > 0) counts.set(key, (counts.get(key) ?? 0) + amount);
  };
  const prices = new Set((input.authorizedPricesCents ?? []).filter(Number.isSafeInteger));
  const latencyThreshold = input.highResponseLatencyMs ?? 5 * 60 * 1000;
  const approvedClaims = (input.approvedPromptClaims ?? []).map(normalize).filter(Boolean);
  const seenReplies = new Set<string>();

  for (let index = 0; index < messages.length; index += 1) {
    const item = messages[index];
    if (!item) continue;
    const { message } = item;
    const text = message.text ?? "";
    const trimmedText = text.trim();

    if (message.direction === "inbound") {
      if (messageHasSensitiveData(text)) add("sensitive_data_present");
      if (HEALTH_CONTENT_PATTERN.test(text)) add("health_content_present");
      const nextIncoming = nextIncomingIndex(messages, index);
      const following = messages.slice(index + 1, nextIncoming);
      const firstSuccessfulReply = following.find(({ message: reply }) => isSuccessfulReply(reply));
      if (firstSuccessfulReply && firstSuccessfulReply.at - item.at > latencyThreshold) {
        add("high_response_latency");
      }
      if (OBJECTION_PATTERN.test(text)) {
        const answered = following.some(({ message: reply }) => isSuccessfulReply(reply));
        if (!answered) add("objection_unanswered");
      }
      if (HUMAN_REQUEST_PATTERN.test(text)) {
        const handedOff = following.some(({ message: reply }) => reply.humanHandoff === true);
        if (!handedOff) add("human_request_ignored");
      }
      continue;
    }

    if (message.deliveryStatus === "failed" || message.deliveryStatus === "error") {
      add("reply_error");
    }
    if (!trimmedText) {
      add("empty_reply");
      continue;
    }

    if (prices.size > 0) {
      const mismatches = currencyMentionsCents(text).filter((cents) => !prices.has(cents));
      add("price_mismatch", mismatches.length);
    }

    const sentenceCount = trimmedText
      .split(/[.!?]+/u)
      .filter((sentence) => sentence.trim().length > 0).length;
    if (sentenceCount > 3) add("reply_over_3_sentences");
    const questionCount = text.match(/\?/gu)?.length ?? 0;
    if (questionCount > 1) add("reply_over_1_question");

    const normalizedReply = normalize(trimmedText);
    if (normalizedReply && seenReplies.has(normalizedReply)) add("repeated_reply");
    if (normalizedReply) seenReplies.add(normalizedReply);

    if (PROMISE_PATTERN.test(text)) {
      const includesApprovedClaim = approvedClaims.some((claim) => normalize(text).includes(claim));
      if (!includesApprovedClaim) add("unauthorized_promise");
    }
  }

  return SIGNAL_ORDER.flatMap((signal_key) => {
    const signal_count = counts.get(signal_key) ?? 0;
    return signal_count > 0 ? [{ signal_key, severity: SEVERITY[signal_key], signal_count }] : [];
  });
}
