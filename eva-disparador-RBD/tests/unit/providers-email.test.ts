import { afterEach, describe, expect, it, vi } from "vitest";

vi.mock("../../supabase/functions/_shared/request-security.ts", () => ({
  secureEqual: async (a: string, b: string) => a === b,
}));

import {
  EmailProviderError,
  sendResendEmail,
} from "../../supabase/functions/_shared/email-delivery.ts";
import {
  EmailProviderError as AdapterEmailProviderError,
  createFakeEmailProvider,
  createResendEmailProvider,
} from "../../supabase/functions/_shared/providers/email.ts";
import type { ProviderLogLine } from "../../supabase/functions/_shared/providers/core.ts";

// Cópia fiel do sendResendEmail antes do adaptador (main f5ac1ee2), com o
// fetchWithTimeout de request-security.ts. Serve de gabarito de equivalência.
class HttpError extends Error {
  constructor(
    public readonly status: number,
    public readonly code: string,
    message: string,
  ) {
    super(message);
  }
}
async function fetchWithTimeout(input: string, init: RequestInit, timeoutMs: number) {
  const controller = new AbortController();
  const timeout = setTimeout(() => controller.abort(), timeoutMs);
  try {
    return await fetch(input, { ...init, signal: controller.signal });
  } catch (error) {
    if (error instanceof DOMException && error.name === "AbortError") {
      throw new HttpError(504, "upstream_timeout", "O provedor excedeu o tempo de resposta.");
    }
    throw error;
  } finally {
    clearTimeout(timeout);
  }
}
const RESEND_API_URL = "https://api.resend.com/emails";
const EMAIL_TIMEOUT_MS = 20_000;

function classifyResendFailure(status: number, code: string): EmailProviderError {
  if (status === 400 || status === 404 || status === 422) {
    return new EmailProviderError(
      status,
      "validation",
      "rejected",
      code || "provider_validation_failed",
    );
  }
  if (status === 401 || status === 403) {
    return new EmailProviderError(
      status,
      "authentication",
      "rejected",
      code || "provider_authentication_failed",
    );
  }
  if (status === 429) {
    return new EmailProviderError(
      status,
      "rate_limit",
      "retryable",
      code || "provider_rate_limited",
    );
  }
  if (status >= 500) {
    return new EmailProviderError(
      status,
      "unavailable",
      "retryable",
      code || "provider_unavailable",
    );
  }
  return new EmailProviderError(status, "unknown", "rejected", code || "provider_request_failed");
}

function safeProviderCode(value: unknown): string {
  if (typeof value !== "string") return "provider_request_failed";
  return value.replace(/[^a-zA-Z0-9_.-]/g, "_").slice(0, 100) || "provider_request_failed";
}

async function legacySendResendEmail(input: {
  apiKey: string;
  from: string;
  replyTo?: string | null;
  to: string;
  subject: string;
  html: string;
  text: string;
  idempotencyKey: string;
  unsubscribeUrl?: string | null;
  oneClickUnsubscribeUrl?: string | null;
  tags?: Array<{ name: string; value: string }>;
}): Promise<{ providerMessageId: string | null }> {
  const headers: Record<string, string> = {
    Authorization: `Bearer ${input.apiKey}`,
    "Content-Type": "application/json",
    "Idempotency-Key": input.idempotencyKey,
  };
  const messageHeaders: Record<string, string> = {};
  if (input.oneClickUnsubscribeUrl) {
    messageHeaders["List-Unsubscribe"] = `<${input.oneClickUnsubscribeUrl}>`;
    messageHeaders["List-Unsubscribe-Post"] = "List-Unsubscribe=One-Click";
  }

  let response: Response;
  try {
    response = await fetchWithTimeout(
      RESEND_API_URL,
      {
        method: "POST",
        headers,
        body: JSON.stringify({
          from: input.from,
          to: [input.to],
          subject: input.subject,
          html: input.html,
          text: input.text,
          ...(input.replyTo ? { reply_to: input.replyTo } : {}),
          ...(Object.keys(messageHeaders).length > 0 ? { headers: messageHeaders } : {}),
          ...(input.tags?.length ? { tags: input.tags } : {}),
        }),
      },
      EMAIL_TIMEOUT_MS,
    );
  } catch (error) {
    if (error instanceof HttpError && error.code === "upstream_timeout") {
      throw new EmailProviderError(504, "timeout", "retryable", "provider_timeout");
    }
    throw new EmailProviderError(null, "unknown", "retryable", "provider_unreachable");
  }

  const body = (await response.json().catch(() => ({}))) as Record<string, unknown>;
  if (!response.ok) {
    throw classifyResendFailure(response.status, safeProviderCode(body.name ?? body.message));
  }
  const providerMessageId = typeof body.id === "string" ? body.id : null;
  if (!providerMessageId) {
    throw new EmailProviderError(502, "unknown", "retryable", "provider_missing_message_id");
  }
  return { providerMessageId };
}

const message = {
  from: "Eva <eva@exemplo.com.br>",
  replyTo: "suporte@exemplo.com.br",
  to: "paciente@exemplo.com.br",
  subject: "Assunto",
  html: "<p>Olá</p>",
  text: "Olá",
  idempotencyKey: "outbox-1",
  oneClickUnsubscribeUrl: "https://exemplo.com.br/sair?t=1",
  tags: [{ name: "campanha", value: "c1" }],
};

type Scenario = { name: string; fetch: () => Promise<Response> };
const json = (status: number, body: unknown) => async () =>
  new Response(JSON.stringify(body), { status, headers: { "content-type": "application/json" } });

const scenarios: Scenario[] = [
  { name: "aceito", fetch: json(200, { id: "msg_1" }) },
  { name: "sem id", fetch: json(200, {}) },
  { name: "422 validação", fetch: json(422, { name: "validation_error" }) },
  { name: "404", fetch: json(404, { message: "não achou / rota" }) },
  { name: "401", fetch: json(401, {}) },
  { name: "403", fetch: json(403, { name: "restricted_api_key" }) },
  { name: "429", fetch: json(429, { name: "rate_limit_exceeded" }) },
  { name: "500", fetch: json(500, {}) },
  { name: "503 corpo não-JSON", fetch: async () => new Response("<html>", { status: 503 }) },
  { name: "302 inesperado", fetch: json(302, {}) },
  {
    name: "timeout",
    fetch: async () => {
      throw new DOMException("aborted", "AbortError");
    },
  },
  {
    name: "rede fora",
    fetch: async () => {
      throw new TypeError("fetch failed");
    },
  },
];

type Captured = { url: string; init: RequestInit };
async function run(fn: () => Promise<unknown>, scenario: Scenario) {
  const calls: Captured[] = [];
  vi.stubGlobal("fetch", async (url: string, init: RequestInit) => {
    calls.push({ url, init });
    return scenario.fetch();
  });
  try {
    return { ok: await fn(), calls };
  } catch (error) {
    const e = error as EmailProviderError;
    return {
      error: { status: e.status, category: e.category, outcome: e.outcome, code: e.code },
      isEmailError: error instanceof EmailProviderError,
      calls,
    };
  }
}
const requestView = (calls: Captured[]) =>
  calls.map(({ url, init }) => ({
    url,
    method: init.method,
    headers: init.headers,
    body: JSON.parse(String(init.body)),
  }));

afterEach(() => {
  vi.unstubAllGlobals();
  vi.restoreAllMocks();
});

describe("adaptador de e-mail (Resend): equivalência com o código anterior", () => {
  it.each(scenarios)("$name: mesma requisição e mesmo resultado", async (scenario) => {
    vi.spyOn(console, "error").mockImplementation(() => undefined);
    const input = { apiKey: "re_teste", ...message };
    const before = await run(() => legacySendResendEmail(input), scenario);
    const after = await run(() => sendResendEmail(input), scenario);

    expect(after.calls).toHaveLength(1);
    expect(requestView(after.calls)).toEqual(requestView(before.calls));
    expect(after.ok).toEqual(before.ok);
    expect(after.error).toEqual(before.error);
    expect(after.isEmailError).toBe(before.isEmailError);
  });

  it("mantém a mesma classe de erro para quem importa de email-delivery.ts", () => {
    expect(EmailProviderError).toBe(AdapterEmailProviderError);
  });

  it("omite reply_to, headers e tags quando não vêm", async () => {
    const minimal = { ...message, replyTo: null, oneClickUnsubscribeUrl: null, tags: [] };
    const scenario = scenarios[0]!;
    const before = await run(() => legacySendResendEmail({ apiKey: "k", ...minimal }), scenario);
    const after = await run(() => sendResendEmail({ apiKey: "k", ...minimal }), scenario);
    expect(requestView(after.calls)).toEqual(requestView(before.calls));
    expect(requestView(after.calls)[0]!.body).not.toHaveProperty("reply_to");
  });
});

describe("adaptador de e-mail: retry, timeout e log", () => {
  it("não retenta por padrão e registra a falha em português, sem dado pessoal", async () => {
    const lines: ProviderLogLine[] = [];
    const fetch = vi.fn(json(500, {}));
    const provider = createResendEmailProvider({
      apiKey: "re_teste",
      runtime: { fetch, logger: (line) => lines.push(line) },
    });

    await expect(provider.send(message)).rejects.toMatchObject({
      code: "provider_request_failed",
      category: "unavailable",
    });
    expect(fetch).toHaveBeenCalledTimes(1);
    expect(lines).toEqual([
      expect.objectContaining({
        level: "error",
        code: "provider_request_failed",
        context: {
          provider: "resend",
          operation: "enviar_email",
          status: 500,
          attempt: 1,
          max_attempts: 1,
        },
      }),
    ]);
    expect(lines[0]!.message).toContain("Falha ao chamar resend (enviar_email)");
    expect(JSON.stringify(lines)).not.toContain("paciente@exemplo.com.br");
  });

  it("retenta só o que é retentável quando a política pede", async () => {
    const sleeps: number[] = [];
    const fetch = vi
      .fn()
      .mockImplementationOnce(json(429, {}))
      .mockImplementationOnce(json(503, {}))
      .mockImplementationOnce(json(200, { id: "msg_3" }));
    const provider = createResendEmailProvider({
      apiKey: "k",
      retry: { maxAttempts: 3, baseDelayMs: 100, maxDelayMs: 150 },
      runtime: { fetch, logger: () => undefined, sleep: async (ms) => void sleeps.push(ms) },
    });

    await expect(provider.send(message)).resolves.toEqual({ providerMessageId: "msg_3" });
    expect(fetch).toHaveBeenCalledTimes(3);
    expect(sleeps).toEqual([100, 150]);
  });

  it("não retenta rejeição definitiva mesmo com política de retry", async () => {
    const fetch = vi.fn(json(422, {}));
    const provider = createResendEmailProvider({
      apiKey: "k",
      retry: { maxAttempts: 3, baseDelayMs: 1, maxDelayMs: 1 },
      runtime: { fetch, logger: () => undefined, sleep: async () => undefined },
    });
    await expect(provider.send(message)).rejects.toMatchObject({ outcome: "rejected" });
    expect(fetch).toHaveBeenCalledTimes(1);
  });

  it("aborta a chamada que passa do tempo e devolve timeout retentável", async () => {
    vi.useFakeTimers();
    try {
      const fetch = (_url: string, init: RequestInit) =>
        new Promise<Response>((_resolve, reject) => {
          init.signal?.addEventListener("abort", () =>
            reject(new DOMException("aborted", "AbortError")),
          );
        });
      const provider = createResendEmailProvider({
        apiKey: "k",
        runtime: { fetch, logger: () => undefined },
      });
      const assertion = expect(provider.send(message)).rejects.toMatchObject({
        status: 504,
        category: "timeout",
        outcome: "retryable",
        code: "provider_timeout",
      });
      await vi.advanceTimersByTimeAsync(20_000);
      await assertion;
    } finally {
      vi.useRealTimers();
    }
  });
});

describe("adaptador de e-mail: implementação falsa", () => {
  it("guarda o envio e falha quando mandado", async () => {
    const fake = createFakeEmailProvider();
    await expect(fake.send(message)).resolves.toEqual({ providerMessageId: "fake-email-1" });
    fake.failNext(new AdapterEmailProviderError(429, "rate_limit", "retryable", "x"));
    await expect(fake.send(message)).rejects.toMatchObject({ code: "x" });
    expect(fake.sent).toEqual([message]);
  });
});
