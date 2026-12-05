/**
 * Adaptador de e-mail transacional. Hoje: Resend.
 *
 * Interface de domínio (`EmailProvider`) sem tipo do Resend vazando: quem
 * chama manda remetente, destinatário, assunto, corpo e chave de idempotência
 * e recebe o id da mensagem ou um `EmailProviderError` já classificado.
 *
 * Retentativa: desligada (`NO_RETRY`). Quem retenta é o outbox
 * (`email-delivery-worker`), com a mesma chave de idempotência.
 */
import {
  type FetchLike,
  NO_RETRY,
  type ProviderRuntime,
  ProviderTransportError,
  type RetryPolicy,
  callProvider,
  fetchProvider,
} from "./core.ts";

const RESEND_API_URL = "https://api.resend.com/emails";
const EMAIL_TIMEOUT_MS = 20_000;

export type EmailProviderFailureCategory =
  | "validation"
  | "authentication"
  | "rate_limit"
  | "unavailable"
  | "timeout"
  | "unknown";

export class EmailProviderError extends Error {
  constructor(
    public readonly status: number | null,
    public readonly category: EmailProviderFailureCategory,
    public readonly outcome: "rejected" | "retryable" | "unknown",
    public readonly code: string,
  ) {
    super("Email provider rejected or could not confirm the delivery.");
  }
}

export type EmailMessage = {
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
};

export type EmailSendResult = { providerMessageId: string };

export interface EmailProvider {
  send(message: EmailMessage): Promise<EmailSendResult>;
}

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

async function resendSendOnce(
  fetchImpl: FetchLike,
  apiKey: string,
  input: EmailMessage,
): Promise<EmailSendResult> {
  const headers: Record<string, string> = {
    Authorization: `Bearer ${apiKey}`,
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
    response = await fetchProvider(
      fetchImpl,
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
    if (error instanceof ProviderTransportError && error.kind === "timeout") {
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

/** Implementação real (Resend). */
export function createResendEmailProvider(input: {
  apiKey: string;
  retry?: RetryPolicy;
  runtime?: ProviderRuntime;
}): EmailProvider {
  return {
    send: (message) =>
      callProvider({
        provider: "resend",
        operation: "enviar_email",
        retry: input.retry ?? NO_RETRY,
        runtime: input.runtime,
        attempt: (fetchImpl) => resendSendOnce(fetchImpl, input.apiKey, message),
        classify: (error) =>
          error instanceof EmailProviderError
            ? {
                reasonCode: error.code,
                ...(error.status !== null ? { status: error.status } : {}),
                retryable: error.outcome === "retryable",
              }
            : { reasonCode: "email_adapter_unexpected", retryable: false },
      }),
  };
}

/** Implementação falsa para testes: guarda o que foi enviado, sem rede. */
export type FakeEmailProvider = EmailProvider & {
  sent: EmailMessage[];
  /** Próximos envios falham com estes erros, em ordem. */
  failNext: (...errors: EmailProviderError[]) => void;
};

export function createFakeEmailProvider(): FakeEmailProvider {
  const sent: EmailMessage[] = [];
  const queuedFailures: EmailProviderError[] = [];
  return {
    sent,
    failNext: (...errors) => {
      queuedFailures.push(...errors);
    },
    send: async (message) => {
      const failure = queuedFailures.shift();
      if (failure) throw failure;
      sent.push(message);
      return { providerMessageId: `fake-email-${sent.length}` };
    },
  };
}
