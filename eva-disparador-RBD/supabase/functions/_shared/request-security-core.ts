import { resolvePatientOrigin } from "./patient-origin.ts";

const REDACTED_KEY =
  /(authorization|cookie|password|secret|token|api[_-]?key|phone|cpf|email|content|body|message|media|qr)/i;

export type PublicError = {
  code: string;
  message: string;
};

const FIRST_PARTY_BROWSER_ORIGINS = ["https://crm.yattatecnologia.com"] as const;

export function browserOriginAllowList(
  configuredOrigins: string | null | undefined,
  configuredPatientOrigin?: string | null,
): string {
  return [
    configuredOrigins?.trim(),
    ...FIRST_PARTY_BROWSER_ORIGINS,
    resolvePatientOrigin(configuredPatientOrigin),
  ]
    .filter(Boolean)
    .join(",");
}

export function isAllowedBrowserOrigin(origin: string | null, allowedOrigins: string): boolean {
  if (!origin) return false;

  const allowList = allowedOrigins
    .split(",")
    .map((item) => item.trim().replace(/\/$/, ""))
    .filter(Boolean);
  const normalizedOrigin = origin.replace(/\/$/, "");

  return (
    allowList.includes(normalizedOrigin) ||
    /^http:\/\/(localhost|127\.0\.0\.1)(:\d+)?$/.test(normalizedOrigin)
  );
}

export function isRecentTimestamp(
  value: string | null,
  now = Date.now(),
  toleranceMs = 5 * 60 * 1000,
): boolean {
  if (!value || !/^\d{10,13}$/.test(value)) return false;
  const raw = Number(value);
  const timestampMs = value.length === 10 ? raw * 1000 : raw;

  return Number.isFinite(timestampMs) && Math.abs(now - timestampMs) <= toleranceMs;
}

export function safeError(error: unknown): PublicError {
  if (
    error instanceof Error &&
    "status" in error &&
    typeof (error as { status: unknown }).status === "number"
  ) {
    const typed = error as Error & { status: number; code?: string };
    if (typed.status >= 400 && typed.status < 500) {
      return { code: typed.code ?? "bad_request", message: typed.message };
    }
  }

  return { code: "internal_error", message: "Ocorreu um erro interno." };
}

export function sanitizeLogContext(context: Record<string, unknown>): Record<string, unknown> {
  return Object.fromEntries(
    Object.entries(context).map(([key, value]) => {
      if (REDACTED_KEY.test(key)) return [key, "[redacted]"];
      if (typeof value === "string") return [key, value.slice(0, 120)];
      if (typeof value === "number" || typeof value === "boolean" || value === null)
        return [key, value];
      return [key, "[omitted]"];
    }),
  );
}

export const INTERNAL_SECRET_CACHE_TTL_MS = 60_000;
const INTERNAL_SECRET_CACHE_MAX_ENTRIES = 16;

/**
 * Cache em memória só do resultado POSITIVO da verificação do segredo interno, para não ir ao
 * banco a cada chamada de worker. Resultado negativo ou erro nunca é guardado.
 */
export function createInternalSecretCache(
  ttlMs: number = INTERNAL_SECRET_CACHE_TTL_MS,
  now: () => number = Date.now,
) {
  const validUntil = new Map<string, number>();
  return {
    isValid(secret: string): boolean {
      const expiresAt = validUntil.get(secret);
      if (expiresAt === undefined) return false;
      if (expiresAt <= now()) {
        validUntil.delete(secret);
        return false;
      }
      return true;
    },
    remember(secret: string): void {
      if (validUntil.size >= INTERNAL_SECRET_CACHE_MAX_ENTRIES && !validUntil.has(secret)) {
        const oldest = validUntil.keys().next().value;
        if (oldest !== undefined) validUntil.delete(oldest);
      }
      validUntil.set(secret, now() + ttlMs);
    },
    clear(): void {
      validUntil.clear();
    },
  };
}
