export type ProviderOutcome = "confirmed" | "rejected" | "unknown";

export type ProviderFailureCategory =
  | "validation"
  | "auth"
  | "licensing"
  | "disconnected"
  | "rate_limit"
  | "timeout"
  | "unavailable"
  | "duplicate"
  | "unknown";

export type ProviderResult = {
  outcome: ProviderOutcome;
  httpStatus: number;
  providerCode: string | null;
  messageId: string | null;
  category: "ok" | ProviderFailureCategory;
  message: string;
};

export type ProviderHealthState = "connected" | "connecting" | "disconnected" | "error";

export type ProviderHealthDiagnostic = {
  state: ProviderHealthState;
  category: "ok" | "pending" | ProviderFailureCategory;
  canSend: boolean;
  providerStatus: string | null;
  message: string;
};

export type ProviderFailureInfo = {
  outcome: ProviderOutcome;
  category: ProviderFailureCategory;
  code: string;
  message: string;
  details: string[];
  httpStatus: number;
  sanitizedRaw: string;
  sanitizedBody: unknown;
  providerStatus: string | null;
};

type ProviderBodyInfo = {
  data: unknown;
  sanitized: unknown;
  sanitizedRaw: string;
  providerStatus: string | null;
  summary: string;
  details: string[];
  haystack: string;
};

const SENSITIVE_KEY =
  /(token|api[_-]?key|authorization|secret|password|phone|number|jid|owner|contact|qr|pair|wid)/i;
const TOKEN_PATTERN =
  /((?:api[_-]?key|token|authorization|admintoken|instance[_-]?token)\s*[:=]\s*"?)([^",\s}]+)("?)/gi;
const PHONE_PATTERN = /\b\d{10,15}\b/g;
const MAX_STRING_LENGTH = 240;
const MAX_OBJECT_DEPTH = 5;

function truncate(value: string, max = MAX_STRING_LENGTH): string {
  const normalized = value.trim();
  return normalized.length > max ? `${normalized.slice(0, max - 3)}...` : normalized;
}

function redactLooseText(value: string): string {
  return truncate(
    value.replace(TOKEN_PATTERN, "$1[redacted]$3").replace(PHONE_PATTERN, "[redacted]"),
  );
}

function sanitizeString(value: string, key?: string): string {
  if (key && SENSITIVE_KEY.test(key)) return "[redacted]";
  return redactLooseText(value);
}

export function sanitizeProviderData(value: unknown, key?: string, depth = 0): unknown {
  if (value === null || typeof value === "number" || typeof value === "boolean") return value;
  if (typeof value === "string") return sanitizeString(value, key);
  if (depth >= MAX_OBJECT_DEPTH) return "[omitted]";

  if (Array.isArray(value)) {
    return value.slice(0, 20).map((item) => sanitizeProviderData(item, key, depth + 1));
  }

  if (value && typeof value === "object") {
    return Object.fromEntries(
      Object.entries(value as Record<string, unknown>)
        .slice(0, 40)
        .map(([entryKey, entryValue]) => [
          entryKey,
          sanitizeProviderData(entryValue, entryKey, depth + 1),
        ]),
    );
  }

  return "[omitted]";
}

function tryParseJson(rawText: string): unknown {
  if (!rawText.trim()) return {};
  try {
    return JSON.parse(rawText);
  } catch {
    return { raw: rawText };
  }
}

function collectStrings(value: unknown, buffer: string[], depth = 0): void {
  if (buffer.length >= 20 || depth >= MAX_OBJECT_DEPTH) return;
  if (typeof value === "string") {
    const trimmed = value.trim();
    if (trimmed) buffer.push(trimmed);
    return;
  }
  if (typeof value === "number" || typeof value === "boolean") {
    buffer.push(String(value));
    return;
  }
  if (Array.isArray(value)) {
    for (const entry of value) collectStrings(entry, buffer, depth + 1);
    return;
  }
  if (value && typeof value === "object") {
    for (const [entryKey, entryValue] of Object.entries(value as Record<string, unknown>)) {
      if (/(message|error|reason|detail|description|status|state|code)/i.test(entryKey)) {
        collectStrings(entryValue, buffer, depth + 1);
      }
    }
  }
}

function extractStringField(value: unknown, path: string[]): string | null {
  let current = value;
  for (const key of path) {
    if (!current || typeof current !== "object") return null;
    current = (current as Record<string, unknown>)[key];
  }
  return typeof current === "string" && current.trim() ? current.trim() : null;
}

function extractBooleanField(value: unknown, path: string[]): boolean | null {
  let current = value;
  for (const key of path) {
    if (!current || typeof current !== "object") return null;
    current = (current as Record<string, unknown>)[key];
  }
  return typeof current === "boolean" ? current : null;
}

function extractProviderStatus(value: unknown): string | null {
  for (const path of [
    ["instance", "state"],
    ["instance", "status"],
    ["instance", "connectionStatus"],
    ["connectionStatus"],
    ["state"],
    ["status"],
  ]) {
    const match = extractStringField(value, path);
    if (match) return match;
  }

  const loggedIn = extractBooleanField(value, ["loggedIn"]);
  if (loggedIn === true) return "connected";
  if (loggedIn === false) return "disconnected";
  return null;
}

function extractProviderCode(value: unknown): string | null {
  for (const path of [
    ["code"],
    ["errorCode"],
    ["statusCode"],
    ["error", "code"],
    ["response", "code"],
  ]) {
    const match = extractStringField(value, path);
    if (match) return truncate(match, 64);
  }
  return null;
}

function buildProviderBodyInfo(rawText: string): ProviderBodyInfo {
  const data = tryParseJson(rawText);
  const sanitized = sanitizeProviderData(data);
  const strings: string[] = [];
  collectStrings(data, strings);
  if (strings.length === 0 && rawText.trim()) strings.push(rawText.trim());

  return {
    data,
    sanitized,
    sanitizedRaw:
      typeof sanitized === "string" ? sanitized : JSON.stringify(sanitized ?? {}, null, 0),
    providerStatus: extractProviderStatus(data),
    summary: strings[0] ? truncate(redactLooseText(strings[0])) : "",
    details: strings.slice(0, 4).map((entry) => truncate(redactLooseText(entry))),
    haystack: `${rawText}\n${strings.join("\n")}`.toLowerCase(),
  };
}

function classifyCategory(status: number | null, haystack: string): ProviderFailureCategory {
  if (/timeout|timed out|aborterror|aborted/.test(haystack)) return "timeout";
  if (
    /licen[cs]|subscription|assinatura|plano|payment required|quota exceeded by license/.test(
      haystack,
    )
  ) {
    return "licensing";
  }
  if (status === 401 || status === 403) return "auth";
  if (
    /unauthori|forbidden|invalid api(?:key)?|invalid token|token invalid|apikey invalid|auth/.test(
      haystack,
    )
  ) {
    return "auth";
  }
  if (status === 429 || /rate.?limit|too many requests|throttl|quota exceeded/.test(haystack)) {
    return "rate_limit";
  }
  if (/duplic|already exists|already exist|j[a\u00e1] existe|existente/.test(haystack)) {
    return "duplicate";
  }
  if (
    /disconnect|not connected|connection closed|logged out|logout|session closed|qr code|pair code|instance offline|device offline/.test(
      haystack,
    )
  ) {
    return "disconnected";
  }
  if (status === 400 || status === 404 || status === 405 || status === 422) return "validation";
  if (
    (typeof status === "number" && status >= 500) ||
    /unavailable|bad gateway|gateway timeout|service unavailable|network error|fetch failed|socket hang up|econn|enotfound|dns/.test(
      haystack,
    )
  ) {
    return "unavailable";
  }
  return "unknown";
}

function outcomeFromCategory(category: ProviderFailureCategory): ProviderOutcome {
  return category === "timeout" || category === "unavailable" ? "unknown" : "rejected";
}

function messageFromCategory(category: ProviderFailureCategory): string {
  switch (category) {
    case "validation":
      return "Provider rejected the request payload.";
    case "auth":
      return "Provider authentication failed.";
    case "licensing":
      return "Provider license is inactive or unavailable.";
    case "disconnected":
      return "Provider device is disconnected.";
    case "rate_limit":
      return "Provider rate limit reached.";
    case "timeout":
      return "Provider request timed out.";
    case "unavailable":
      return "Provider is unavailable.";
    case "duplicate":
      return "Provider reported a duplicate resource.";
    default:
      return "Provider request failed.";
  }
}

function statusFromCategory(
  category: ProviderFailureCategory,
  status: number | null | undefined,
): number {
  if (typeof status === "number" && status >= 100) return status;
  switch (category) {
    case "validation":
      return 400;
    case "auth":
      return 401;
    case "licensing":
      return 403;
    case "disconnected":
    case "duplicate":
      return 409;
    case "rate_limit":
      return 429;
    case "timeout":
      return 504;
    case "unavailable":
      return 503;
    default:
      return 502;
  }
}

export function normalizeProviderFailure(input: {
  status?: number | null;
  rawText?: string;
  error?: unknown;
}): ProviderFailureInfo {
  const rawText =
    typeof input.rawText === "string"
      ? input.rawText
      : input.error instanceof Error
        ? input.error.message
        : String(input.error ?? "");
  const bodyInfo = buildProviderBodyInfo(rawText);
  const errorHaystack =
    input.error instanceof Error
      ? `${input.error.name} ${input.error.message}`.toLowerCase()
      : String(input.error ?? "").toLowerCase();
  const category = classifyCategory(input.status ?? null, `${bodyInfo.haystack}\n${errorHaystack}`);

  return {
    outcome: outcomeFromCategory(category),
    category,
    code: extractProviderCode(bodyInfo.data) ?? category,
    message: bodyInfo.summary || messageFromCategory(category),
    details: bodyInfo.details,
    httpStatus: statusFromCategory(category, input.status),
    sanitizedRaw: bodyInfo.sanitizedRaw,
    sanitizedBody: bodyInfo.sanitized,
    providerStatus: bodyInfo.providerStatus,
  };
}

export function normalizeProviderHealth(provider: string | null | undefined, payload: unknown) {
  const providerName = String(provider ?? "").toLowerCase();
  const providerStatus = extractProviderStatus(payload);
  const haystack = buildProviderBodyInfo(JSON.stringify(payload ?? {})).haystack;

  const evolutionConnected = providerName === "evolution" && providerStatus === "open";
  const genericConnected =
    providerStatus === "connected" ||
    providerStatus === "open" ||
    extractBooleanField(payload, ["loggedIn"]) === true;
  if (evolutionConnected || genericConnected) {
    return {
      state: "connected" as const,
      category: "ok" as const,
      canSend: true,
      providerStatus,
      message: "Provider connected.",
    };
  }

  const hasQr =
    extractStringField(payload, ["instance", "qrcode", "base64"]) ||
    extractStringField(payload, ["instance", "qrcode"]) ||
    extractStringField(payload, ["qrcode", "base64"]) ||
    extractStringField(payload, ["qrcode"]) ||
    extractStringField(payload, ["qrCode"]);
  const hasPairCode =
    extractStringField(payload, ["instance", "paircode"]) ||
    extractStringField(payload, ["paircode"]) ||
    extractStringField(payload, ["pairingCode"]) ||
    extractStringField(payload, ["code"]);
  if (
    /connecting|initializing|pair|scan|qrcode|qr code|sync/.test(
      String(providerStatus ?? "").toLowerCase(),
    ) ||
    hasQr ||
    hasPairCode
  ) {
    return {
      state: "connecting" as const,
      category: "pending" as const,
      canSend: false,
      providerStatus,
      message: "Provider is waiting for WhatsApp pairing.",
    };
  }

  if (
    /disconnect|close|closed|logout|offline/.test(String(providerStatus ?? "").toLowerCase()) ||
    /disconnect|logged out|offline|session closed/.test(haystack)
  ) {
    return {
      state: "disconnected" as const,
      category: "disconnected" as const,
      canSend: false,
      providerStatus,
      message: "Provider is disconnected.",
    };
  }

  return {
    state: "error" as const,
    category: "unknown" as const,
    canSend: false,
    providerStatus,
    message: "Provider health is unknown.",
  };
}

export function extractProviderMessageId(payload: unknown): string | null {
  const candidates = [
    extractStringField(payload, ["messageid"]),
    extractStringField(payload, ["messageId"]),
    extractStringField(payload, ["id"]),
    extractStringField(payload, ["key", "id"]),
    extractStringField(payload, ["data", "id"]),
    extractStringField(payload, ["message", "key", "id"]),
  ];
  return candidates.find(Boolean) ?? null;
}

export function extractProviderToken(payload: unknown): string | null {
  if (!payload || typeof payload !== "object") return null;
  const object = payload as Record<string, unknown>;

  for (const key of ["token", "apikey", "apiKey", "instanceToken", "hash"]) {
    const rawValue = object[key];
    if (typeof rawValue === "string" && rawValue.trim()) return rawValue.trim();
    if (rawValue && typeof rawValue === "object") {
      const nested = extractProviderToken(rawValue);
      if (nested) return nested;
    }
  }

  for (const nested of Object.values(object)) {
    if (nested && typeof nested === "object") {
      const token = extractProviderToken(nested);
      if (token) return token;
    }
  }

  return null;
}

export function parseProviderBody(rawText: string) {
  return buildProviderBodyInfo(rawText);
}
