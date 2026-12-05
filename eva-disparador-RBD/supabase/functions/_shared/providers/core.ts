/**
 * Base comum dos adaptadores de provedor externo (Asaas, LSX, UAZAPI, Salvy,
 * Resend, OpenAI, Meta/Google).
 *
 * Cada adaptador expõe uma interface de domínio e usa `callProvider` para a
 * chamada HTTP. Aqui ficam, num lugar só:
 *   - timeout por tentativa (AbortController);
 *   - retentativa opcional com recuo exponencial, só para falhas que o
 *     adaptador classificar como retentáveis;
 *   - uma linha de log JSON por falha (message em português, code em inglês, context), sem dado pessoal.
 *
 * O padrão é `maxAttempts: 1` (sem retentativa), para que migrar um chamador
 * para o adaptador não mude o comportamento. Quem retenta hoje (outbox, fila)
 * continua retentando lá.
 *
 * Sem dependência de Deno: roda igual na Edge Function, no worker Node e no
 * vitest. O `fetch`, o relógio e o log são injetáveis para teste sem rede.
 */

export type ProviderName =
  | "asaas"
  | "lsx"
  | "uazapi"
  | "salvy"
  | "resend"
  | "brasilnfe"
  | "openai"
  | "meta"
  | "google";

export type FetchLike = (input: string, init: RequestInit) => Promise<Response>;

export type ProviderLogLine = {
  level: "warn" | "error";
  /** Frase completa em português dizendo o que aconteceu. */
  message: string;
  /** Código estável em inglês. */
  code: string;
  context: {
    provider: ProviderName;
    operation: string;
    attempt: number;
    max_attempts: number;
    status?: number;
  };
};

export type ProviderLogger = (line: ProviderLogLine) => void;

export type RetryPolicy = {
  /** Total de tentativas, contando a primeira. 1 = sem retentativa. */
  maxAttempts: number;
  /** Espera antes da 2ª tentativa; dobra a cada nova tentativa. */
  baseDelayMs: number;
  /** Teto da espera entre tentativas. */
  maxDelayMs: number;
};

export const NO_RETRY: RetryPolicy = { maxAttempts: 1, baseDelayMs: 0, maxDelayMs: 0 };

export type ProviderRuntime = {
  fetch?: FetchLike;
  logger?: ProviderLogger;
  sleep?: (ms: number) => Promise<void>;
};

/** Falha de transporte: o provedor não respondeu (timeout ou rede). */
export class ProviderTransportError extends Error {
  constructor(public readonly kind: "timeout" | "unreachable") {
    super(
      kind === "timeout"
        ? "O provedor excedeu o tempo de resposta."
        : "Não foi possível falar com o provedor.",
    );
  }
}

/** Log padrão: uma linha JSON no stderr. Nunca lança. */
export const defaultProviderLogger: ProviderLogger = (line) => {
  try {
    console.error(JSON.stringify(line));
  } catch {
    /* log nunca muda a resposta do negócio */
  }
};

const defaultSleep = (ms: number) => new Promise<void>((resolve) => setTimeout(resolve, ms));

export function retryDelayMs(policy: RetryPolicy, attempt: number): number {
  return Math.min(policy.maxDelayMs, policy.baseDelayMs * 2 ** Math.max(0, attempt - 1));
}

/** Uma tentativa com timeout. Converte aborto e erro de rede em ProviderTransportError. */
export async function fetchProvider(
  fetchImpl: FetchLike,
  url: string,
  init: RequestInit,
  timeoutMs: number,
): Promise<Response> {
  const controller = new AbortController();
  const timeout = setTimeout(() => controller.abort(), timeoutMs);
  try {
    return await fetchImpl(url, { ...init, signal: controller.signal });
  } catch (error) {
    if (
      controller.signal.aborted ||
      (error instanceof Error && (error.name === "AbortError" || error.name === "TimeoutError"))
    ) {
      throw new ProviderTransportError("timeout");
    }
    throw new ProviderTransportError("unreachable");
  } finally {
    clearTimeout(timeout);
  }
}

export type ProviderFailureView = {
  reasonCode: string;
  status?: number;
  retryable: boolean;
};

/**
 * Executa `attempt` com a política de retentativa. `classify` traduz o erro
 * lançado em código estável e diz se vale tentar de novo. Cada falha gera uma
 * linha de log; a última falha é relançada sem alteração.
 */
export async function callProvider<T>(input: {
  provider: ProviderName;
  operation: string;
  retry?: RetryPolicy;
  runtime?: ProviderRuntime;
  attempt: (fetchImpl: FetchLike) => Promise<T>;
  classify: (error: unknown) => ProviderFailureView;
}): Promise<T> {
  const policy = input.retry ?? NO_RETRY;
  const maxAttempts = Math.max(1, Math.floor(policy.maxAttempts));
  const fetchImpl = input.runtime?.fetch ?? ((url, init) => fetch(url, init));
  const logger = input.runtime?.logger ?? defaultProviderLogger;
  const sleep = input.runtime?.sleep ?? defaultSleep;

  for (let attempt = 1; ; attempt += 1) {
    try {
      return await input.attempt(fetchImpl);
    } catch (error) {
      const view = input.classify(error);
      const willRetry = view.retryable && attempt < maxAttempts;
      try {
        logger({
          level: willRetry ? "warn" : "error",
          code: view.reasonCode,
          message: willRetry
            ? `Falha ao chamar ${input.provider} (${input.operation}); vou tentar de novo (tentativa ${attempt + 1} de ${maxAttempts}).`
            : `Falha ao chamar ${input.provider} (${input.operation}) na tentativa ${attempt} de ${maxAttempts}.`,
          context: {
            provider: input.provider,
            operation: input.operation,
            attempt,
            max_attempts: maxAttempts,
            ...(typeof view.status === "number" ? { status: view.status } : {}),
          },
        });
      } catch {
        /* log nunca muda a resposta do negócio */
      }
      if (!willRetry) throw error;
      await sleep(retryDelayMs(policy, attempt));
    }
  }
}
