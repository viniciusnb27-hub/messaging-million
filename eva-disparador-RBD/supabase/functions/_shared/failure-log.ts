/**
 * One structured line per failure path of an Edge Function.
 *
 * Every refusal, decoy, swallowed catch and 5xx writes the same JSON shape:
 *
 *   {"level":"error","event":"<what failed>","function":"<edge>","reason_code":"<why>", ...}
 *
 * so the operator can filter the function logs by `reason_code` instead of
 * guessing why a patient saw a neutral 202 or a generic 503.
 *
 * Privacy is enforced here, not at the call site: keys that can carry personal
 * data (CPF, name, phone, e-mail, token, OTP, body, message...) are dropped,
 * and string values that look like a phone/CPF, an e-mail or a JWT are
 * replaced. Error messages are never logged; `failureReason` only keeps stable
 * codes (HttpError.code, PostgREST/Postgres code, our own snake_case codes).
 *
 * Besides the log line, the same (function, event, reason_code, status) is
 * counted in the database ledger read by the C-Level health panel
 * (`eva_edge_failure_record`). That write is fire-and-forget, bounded to 2 s,
 * registered with EdgeRuntime.waitUntil and never affects the response. The
 * ledger starts off: it runs only with EVA_FAILURE_LEDGER_ENABLED=true, after
 * the migration that creates `eva_edge_failure_record` is applied.
 *
 * Every line also carries `message`: one sentence in Portuguese, in plain
 * language, saying what happened, why and (when there is one) what to do. The
 * call site passes `message`; when it does not, the sentence comes from the
 * catalog in `failure-messages.ts` by reason code. The sentence never carries
 * personal data. A CI test blocks new call sites without `message` (legacy
 * ones are listed in a baseline).
 */

import { failureSentence } from "./failure-messages.ts";
import { captureEdgeFailure } from "./sentry.ts";

export type FailureContextValue = string | number | boolean | null | undefined;
export type FailureContext = Record<string, FailureContextValue>;

export type FailureLogInput = {
  /** Edge Function name, e.g. "asaas-webhook". */
  fn: string;
  /** What failed, snake_case, e.g. "asaas_webhook_rejected". */
  event: string;
  /** Why, a stable code, e.g. "invalid_webhook_auth" or "rpc_error_pgrst116". */
  reason: string;
  /** HTTP status answered to the caller, when there is one. */
  status?: number | null;
  /** Sentence in Portuguese for the owner: what happened, why and what to do. No personal data. */
  message?: string;
  context?: FailureContext;
};

const CODE = /^[a-z0-9][a-z0-9_.:-]{0,79}$/;
const KEY = /^[a-z][a-z0-9_]{0,47}$/;
const RESERVED_KEYS = new Set([
  "level",
  "event",
  "message",
  "function",
  "reason_code",
  "status",
  "at",
]);
const PII_KEY =
  /(cpf|cnpj|document|phone|telefone|whatsapp_number|number|nome|name|e_?mail|token|secret|password|senha|otp|authorization|cookie|body|payload|message|content|text|caption|address|endereco|birth|nascimento|url|link|ip_addr|^ip$|_ip$)/i;
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

/** Normalises any candidate into a short, log-safe reason code. */
export function normalizeReasonCode(value: unknown, fallback = "unclassified"): string {
  if (typeof value !== "string" && typeof value !== "number") return fallback;
  // Provider codes can echo a phone, CPF, e-mail or JWT: the same rule as safeValue.
  const raw = String(value);
  if ((raw.match(/\d/g)?.length ?? 0) >= 8 || /@/.test(raw) || /eyJ[A-Za-z0-9_-]{8,}/.test(raw))
    return fallback;
  const normalized = String(value)
    .trim()
    .toLowerCase()
    .replace(/[^a-z0-9_.:-]+/g, "_")
    .replace(/^_+|_+$/g, "")
    .slice(0, 80);
  return CODE.test(normalized) ? normalized : fallback;
}

function safeValue(value: FailureContextValue): string | number | boolean | null | undefined {
  if (value === undefined) return undefined;
  if (value === null || typeof value === "boolean") return value;
  if (typeof value === "number") return Number.isFinite(value) ? value : null;
  const text = value.trim().replace(/[\r\n\t]+/g, " ");
  if (UUID.test(text)) return text;
  // A run of 8+ digits is a phone, CPF or card: never log it.
  if (/\d[\d .()/-]{7,}\d/.test(text) && (text.match(/\d/g)?.length ?? 0) >= 8) return "[redacted]";
  if (/@/.test(text) || /eyJ[A-Za-z0-9_-]{8,}/.test(text) || /bearer\s/i.test(text))
    return "[redacted]";
  return text.slice(0, 120);
}

/** The sentence for the log line: the call site's own, else the catalog's; never personal data. */
export function failureMessage(message: string | undefined, reason: string, event: string): string {
  const own = typeof message === "string" ? message.trim().replace(/s+/g, " ") : "";
  if (own && safeValue(own) !== "[redacted]") return own.slice(0, 400);
  return failureSentence(reason, event);
}

/** Drops keys that can carry personal data and anything that is not a primitive. */
export function sanitizeFailureContext(context: FailureContext | undefined): FailureContext {
  const result: FailureContext = {};
  if (!context) return result;
  for (const [key, value] of Object.entries(context)) {
    if (!KEY.test(key) || RESERVED_KEYS.has(key) || PII_KEY.test(key)) continue;
    if (value !== null && !["string", "number", "boolean", "undefined"].includes(typeof value))
      continue;
    const safe = safeValue(value);
    if (safe !== undefined) result[key] = safe;
  }
  return result;
}

/**
 * A stable reason for an unknown thrown value, never its message text unless
 * the message itself is one of our snake_case codes.
 */
export function failureReason(error: unknown, fallback = "unexpected"): string {
  if (error === null || error === undefined) return fallback;
  if (typeof error === "string") return normalizeReasonCode(error, fallback);
  if (typeof error !== "object") return fallback;
  const value = error as Record<string, unknown>;
  const name = typeof value.name === "string" ? value.name : "";
  if (name === "TimeoutError") return "timeout";
  if (name === "AbortError") return "aborted";
  const message = typeof value.message === "string" ? value.message.trim() : "";
  const messageIsCode = /^[a-z][a-z0-9_]{2,79}$/.test(message);
  const code = typeof value.code === "string" || typeof value.code === "number" ? value.code : null;
  // Postgres "raise exception 'patient_x'" arrives as P0001 + the code in the message.
  if (code === "P0001" && messageIsCode) return normalizeReasonCode(message, fallback);
  if (code !== null && String(code).length > 0) return normalizeReasonCode(code, fallback);
  if (typeof value.category === "string") return normalizeReasonCode(value.category, fallback);
  if (messageIsCode) return normalizeReasonCode(message, fallback);
  if (typeof value.status === "number") return `http_${value.status}`;
  return name ? normalizeReasonCode(name, fallback) : fallback;
}

/** `prefix` alone, or `prefix_<reason>` when the error carries a stable code. */
export function prefixedReason(prefix: string, error: unknown): string {
  const reason = failureReason(error, "");
  return normalizeReasonCode(reason ? `${prefix}_${reason}` : prefix);
}

type EdgeRuntimeLike = { waitUntil?: (task: Promise<unknown>) => void };

function env(name: string): string | undefined {
  const deno = (globalThis as { Deno?: { env?: { get(name: string): string | undefined } } }).Deno;
  try {
    return deno?.env?.get(name)?.trim() || undefined;
  } catch {
    return undefined;
  }
}

/** Counts one failure in the database ledger only (no log line). Never throws. */
export function countFailureInLedger(row: {
  fn: string;
  event: string;
  reason: string;
  status?: number | null;
}): void {
  if (env("EVA_FAILURE_LEDGER_ENABLED") !== "true") return;
  const runtime = (globalThis as { EdgeRuntime?: EdgeRuntimeLike }).EdgeRuntime;
  const url = env("SUPABASE_URL")?.replace(/\/+$/, "");
  const key = env("SUPABASE_SERVICE_ROLE_KEY");
  if (typeof runtime?.waitUntil !== "function" || !url || !key) return;
  let task: Promise<unknown>;
  try {
    task = startLedgerWrite(url, key, row);
  } catch {
    return;
  }
  try {
    runtime.waitUntil(task);
  } catch {
    /* the log line is the record of last resort */
  }
}

function startLedgerWrite(
  url: string,
  key: string,
  row: { fn: string; event: string; reason: string; status?: number | null },
): Promise<unknown> {
  return fetch(`${url}/rest/v1/rpc/eva_edge_failure_record`, {
    method: "POST",
    headers: {
      apikey: key,
      Authorization: `Bearer ${key}`,
      "Content-Type": "application/json",
    },
    body: JSON.stringify({
      p_function_name: normalizeReasonCode(row.fn, "unknown_function"),
      p_event: normalizeReasonCode(row.event, "edge_failure"),
      p_reason_code: normalizeReasonCode(row.reason),
      p_http_status:
        typeof row.status === "number" && Number.isInteger(row.status) ? row.status : null,
    }),
    signal: AbortSignal.timeout(2_000),
  })
    .then(async (response) => {
      await response.body?.cancel();
    })
    .catch(() => undefined);
}

/** Writes the structured failure line (and counts it in the ledger). Never throws. */
export function logFailure(input: FailureLogInput): void {
  try {
    const fn = normalizeReasonCode(input.fn, "unknown_function");
    const event = normalizeReasonCode(input.event, "edge_failure");
    const reason = normalizeReasonCode(input.reason);
    const status =
      typeof input.status === "number" && Number.isInteger(input.status) ? input.status : null;
    console.error(
      JSON.stringify({
        level: "error",
        event,
        function: fn,
        reason_code: reason,
        message: failureMessage(input.message, reason, event),
        ...(status !== null ? { status } : {}),
        ...sanitizeFailureContext(input.context),
      }),
    );
    countFailureInLedger({ fn, event, reason, status });
    captureEdgeFailure({ fn, event, reason, status });
  } catch {
    /* logging must never change the business answer */
  }
}

/** Binds the function name once: `const fail = failureLogger("asaas-webhook")`. */
export function failureLogger(fn: string) {
  return (
    event: string,
    reason: string,
    input: { status?: number | null; message?: string; context?: FailureContext } = {},
  ) => logFailure({ fn, event, reason, ...input });
}

/** Edge name from the request path (`/functions/v1/<name>` or `/<name>`). */
export function functionNameFromRequest(request: Request): string {
  try {
    const segments = new URL(request.url).pathname.split("/").filter(Boolean);
    const index = segments.indexOf("v1");
    const candidate = index >= 0 ? segments[index + 1] : segments[0];
    return normalizeReasonCode(candidate, "unknown_function");
  } catch {
    return "unknown_function";
  }
}
