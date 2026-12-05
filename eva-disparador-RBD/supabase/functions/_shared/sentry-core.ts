/**
 * Sentry sem SDK: monta o evento, tira dado pessoal e manda ao endpoint "envelope".
 *
 * Roda igual em Deno (Edge Functions) e Bun/Node (worker). Não importa nada e não lê ambiente:
 * quem usa passa DSN, release e a consulta da flag. Nasce desligado em dois degraus:
 *   1. sem DSN, `createSentryClient` devolve `null` e nenhuma chamada de rede acontece;
 *   2. com DSN, só envia se a flag global `eva.observability_sentry` estiver ligada
 *      (consulta cacheada por 5 min; erro na consulta = desligado).
 *
 * Privacidade: `sendDefaultPii` é sempre falso; CPF, telefone, e-mail, JWT, Bearer e chaves de
 * API são trocados por `[redacted]` no texto, e chaves como authorization, cookie, token, senha,
 * cpf, telefone e e-mail são removidas dos objetos. Corpo de requisição e cabeçalhos nunca vão.
 */

export type SentryDsn = { publicKey: string; host: string; projectId: string; protocol: string };

const SENSITIVE_KEY =
  /authorization|cookie|token|secret|password|passwd|senha|api[-_]?key|apikey|bearer|jwt|otp|cpf|cnpj|phone|telefone|celular|whatsapp|e-?mail|document|body|payload|headers?/i;

const PATTERNS: Array<[RegExp, string]> = [
  [/\beyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{4,}\.[A-Za-z0-9_-]{4,}/g, "[redacted]"],
  [/bearer\s+[A-Za-z0-9._~+/=-]{8,}/gi, "Bearer [redacted]"],
  [/\b(sk|pk|rk)_(live|test)_[A-Za-z0-9]{8,}/g, "[redacted]"],
  [/\bEAA[A-Za-z0-9]+/g, "[redacted]"],
  [/\bya29\.[\w-]+/g, "[redacted]"],
  [/(?<![\w/])1\/\/[\w-]+/g, "[redacted]"],
  [/\bsb_secret_[\w-]+/g, "[redacted]"],
  [/\$aact_[\w$-]+/g, "[redacted]"],
  [/([?&;\s](?:access_token|token|apikey|api_key|key|secret)=)[^&\s"']+/gi, "$1[redacted]"],
  [/[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}/g, "[redacted]"],
  [/\b\d{3}\.?\d{3}\.?\d{3}-?\d{2}\b/g, "[redacted]"],
  [/\b\d{2}\.?\d{3}\.?\d{3}\/?\d{4}-?\d{2}\b/g, "[redacted]"],
  [/(?:\+?55\s?)?\(?\b\d{2}\)?\s?9?\d{4}[-\s]?\d{4}\b/g, "[redacted]"],
  [/\b\d{10,15}\b/g, "[redacted]"],
];

export function scrubText(value: string): string {
  let text = value.slice(0, 2000);
  for (const [pattern, replacement] of PATTERNS) text = text.replace(pattern, replacement);
  return text;
}

export function scrubValue(value: unknown, depth = 0): unknown {
  if (typeof value === "string") return scrubText(value);
  if (value === null || typeof value === "number" || typeof value === "boolean") return value;
  if (depth >= 4) return "[truncated]";
  if (Array.isArray(value)) return value.slice(0, 20).map((item) => scrubValue(item, depth + 1));
  if (typeof value === "object") {
    const result: Record<string, unknown> = {};
    for (const [key, item] of Object.entries(value as Record<string, unknown>).slice(0, 40)) {
      if (SENSITIVE_KEY.test(key)) continue;
      result[key] = scrubValue(item, depth + 1);
    }
    return result;
  }
  return undefined;
}

export function parseSentryDsn(raw: string | undefined | null): SentryDsn | null {
  const text = raw?.trim();
  if (!text) return null;
  try {
    const url = new URL(text);
    const projectId = url.pathname.split("/").filter(Boolean).pop() ?? "";
    if (!url.username || !projectId || !/^https?:$/.test(url.protocol)) return null;
    return { publicKey: url.username, host: url.host, projectId, protocol: url.protocol };
  } catch {
    return null;
  }
}

export type SentryContext = {
  /** Etiquetas curtas e sem dado pessoal: função, rota, fila. */
  tags?: Record<string, string>;
  /** Texto fixo do evento quando não há exceção (ex.: "fn: event/reason"). */
  message?: string;
  /** Agrupamento: mesmo valor = mesmo problema. */
  fingerprint?: string[];
  level?: "fatal" | "error" | "warning" | "info";
};

export type SentryClientOptions = {
  dsn: string | undefined | null;
  release: string;
  environment: string;
  /** "edge" | "worker" | "scheduler" | "web" */
  runtime: string;
  /** Flag global `eva.observability_sentry`. Chamada só quando há DSN. */
  isFlagOn: () => Promise<boolean>;
  fetchImpl?: typeof fetch;
  now?: () => number;
  flagTtlMs?: number;
};

export type SentryClient = {
  captureException(error: unknown, context?: SentryContext): Promise<void>;
  captureMessage(message: string, context?: SentryContext): Promise<void>;
};

function eventId(): string {
  return crypto.randomUUID().replaceAll("-", "");
}

function errorFrames(stack: string | undefined) {
  if (!stack) return undefined;
  const frames = stack
    .split("\n")
    .slice(1, 30)
    .map((line) => {
      const match = /\(?([^()\s]+):(\d+):(\d+)\)?$/.exec(line.trim());
      return match
        ? {
            filename: scrubText(match[1]),
            lineno: Number(match[2]),
            colno: Number(match[3]),
            function: scrubText(
              line
                .trim()
                .replace(/^at\s+/, "")
                .split(" ")[0] ?? "?",
            ),
          }
        : null;
    })
    .filter((frame): frame is NonNullable<typeof frame> => frame !== null)
    .reverse();
  return frames.length > 0 ? { frames } : undefined;
}

export function buildSentryEvent(
  options: Pick<SentryClientOptions, "release" | "environment" | "runtime">,
  error: unknown,
  context: SentryContext = {},
  timestamp = Date.now(),
) {
  const isError = error instanceof Error;
  const name = isError ? error.name : "Error";
  const rawMessage = isError ? error.message : typeof error === "string" ? error : "";
  const value = scrubText(context.message ?? rawMessage ?? "");
  const tags = scrubValue({ runtime: options.runtime, ...(context.tags ?? {}) }) as Record<
    string,
    unknown
  >;
  return {
    event_id: eventId(),
    timestamp: timestamp / 1000,
    platform: "javascript",
    level: context.level ?? "error",
    release: options.release,
    environment: options.environment,
    tags,
    ...(context.fingerprint ? { fingerprint: context.fingerprint } : {}),
    exception: {
      values: [
        {
          type: scrubText(name),
          value,
          ...(isError ? { stacktrace: errorFrames(error.stack) } : {}),
        },
      ],
    },
    // Nunca enviamos usuário, IP, cabeçalhos nem corpo.
    sdk: { name: "eva.sentry-lite", version: "1.0.0" },
  };
}

/** `null` quando não há DSN válido: o chamador não paga nada. */
export function createSentryClient(options: SentryClientOptions): SentryClient | null {
  const dsn = parseSentryDsn(options.dsn);
  if (!dsn) return null;
  const doFetch = options.fetchImpl ?? fetch;
  const now = options.now ?? Date.now;
  const ttl = options.flagTtlMs ?? 5 * 60_000;
  let flag: { value: boolean; at: number } | null = null;
  const endpoint = `${dsn.protocol}//${dsn.host}/api/${dsn.projectId}/envelope/?sentry_key=${dsn.publicKey}&sentry_version=7`;

  async function enabled(): Promise<boolean> {
    if (flag && now() - flag.at < ttl) return flag.value;
    let value = false;
    try {
      value = (await options.isFlagOn()) === true;
    } catch {
      value = false;
    }
    flag = { value, at: now() };
    return value;
  }

  async function send(error: unknown, context?: SentryContext): Promise<void> {
    try {
      if (!(await enabled())) return;
      const event = buildSentryEvent(options, error, context, now());
      const body = [
        JSON.stringify({ event_id: event.event_id, sent_at: new Date(now()).toISOString() }),
        JSON.stringify({ type: "event" }),
        JSON.stringify(event),
      ].join("\n");
      const response = await doFetch(endpoint, {
        method: "POST",
        headers: { "Content-Type": "application/x-sentry-envelope" },
        body,
        signal: AbortSignal.timeout(3_000),
      });
      await response.body?.cancel();
    } catch {
      /* observabilidade nunca muda a resposta do negócio */
    }
  }

  return {
    captureException: (error, context) => send(error, context),
    captureMessage: (message, context) => send(new Error(message), { ...context, message }),
  };
}

/** Lê a flag global pela RPC pública `eva_observability_sentry_enabled` (só um booleano). */
export function flagFromSupabase(
  supabaseUrl: string | undefined,
  apiKey: string | undefined,
  fetchImpl: typeof fetch = fetch,
  /** Token do usuário logado (front). Sem ele usa a própria chave (service_role nas Edges). */
  getBearer?: () => Promise<string | null | undefined>,
): () => Promise<boolean> {
  return async () => {
    const url = supabaseUrl?.replace(/\/+$/, "");
    if (!url || !apiKey) return false;
    const bearer = getBearer ? await getBearer() : apiKey;
    if (!bearer) return false;
    const response = await fetchImpl(`${url}/rest/v1/rpc/eva_observability_sentry_enabled`, {
      method: "POST",
      headers: {
        apikey: apiKey,
        Authorization: `Bearer ${bearer}`,
        "Content-Type": "application/json",
      },
      body: "{}",
      signal: AbortSignal.timeout(2_000),
    });
    if (!response.ok) {
      await response.body?.cancel();
      return false;
    }
    return (await response.json()) === true;
  };
}
