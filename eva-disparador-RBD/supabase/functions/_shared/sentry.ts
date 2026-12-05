/**
 * Sentry nas Edge Functions. Desligado por padrão: precisa de SENTRY_DSN no ambiente da Edge E
 * da flag `eva.observability_sentry` ligada. Sem DSN não há chamada de rede nem custo.
 *
 * Dois pontos de uso:
 *   - `captureEdgeFailure`: chamado por `logFailure` (todo 5xx/catch estruturado já passa lá);
 *   - `withSentry(handler, "nome")`: embrulha o handler de `Deno.serve` e captura exceção que
 *     escapou, devolvendo 500 neutro (o mesmo comportamento do runtime) sem vazar detalhe.
 */

import { createSentryClient, flagFromSupabase, type SentryClient } from "./sentry-core.ts";

type EdgeRuntimeLike = { waitUntil?: (task: Promise<unknown>) => void };

function env(name: string): string | undefined {
  const deno = (globalThis as { Deno?: { env?: { get(name: string): string | undefined } } }).Deno;
  try {
    return deno?.env?.get(name)?.trim() || undefined;
  } catch {
    return undefined;
  }
}

let cached: { dsn: string; client: SentryClient | null } | null = null;

export function edgeSentryClient(): SentryClient | null {
  const dsn = env("SENTRY_DSN");
  if (!dsn) return null;
  if (cached?.dsn === dsn) return cached.client;
  const client = createSentryClient({
    dsn,
    release: env("EVA_RELEASE_SHA") ?? env("GIT_SHA") ?? "unknown",
    environment: env("SENTRY_ENVIRONMENT") ?? "production",
    runtime: "edge",
    isFlagOn: flagFromSupabase(
      env("SUPABASE_URL"),
      env("SUPABASE_SERVICE_ROLE_KEY") ?? env("SUPABASE_ANON_KEY"),
    ),
  });
  cached = { dsn, client };
  return client;
}

function keepAlive(task: Promise<unknown>): void {
  const runtime = (globalThis as { EdgeRuntime?: EdgeRuntimeLike }).EdgeRuntime;
  try {
    runtime?.waitUntil?.(task);
  } catch {
    /* melhor esforço */
  }
}

/** Falha já estruturada (função, evento, motivo): vira um evento agrupado por esses três. */
export function captureEdgeFailure(row: {
  fn: string;
  event: string;
  reason: string;
  status?: number | null;
}): void {
  try {
    const client = edgeSentryClient();
    if (!client) return;
    const message = `${row.fn}: ${row.event} / ${row.reason}`;
    keepAlive(
      client.captureMessage(message, {
        tags: {
          edge_function: row.fn,
          failure_event: row.event,
          reason_code: row.reason,
          ...(typeof row.status === "number" ? { http_status: String(row.status) } : {}),
        },
        fingerprint: [row.fn, row.event, row.reason],
      }),
    );
  } catch {
    /* nunca muda a resposta */
  }
}

/** Exceção que escapou do handler. */
export function captureEdgeException(error: unknown, fn: string): void {
  try {
    const client = edgeSentryClient();
    if (!client) return;
    keepAlive(client.captureException(error, { tags: { edge_function: fn } }));
  } catch {
    /* nunca muda a resposta */
  }
}

export function withSentry(
  handler: (request: Request, ...rest: unknown[]) => Response | Promise<Response>,
  fn: string,
): (request: Request, ...rest: unknown[]) => Promise<Response> {
  return async (request, ...rest) => {
    try {
      return await handler(request, ...rest);
    } catch (error) {
      captureEdgeException(error, fn);
      throw error;
    }
  };
}
