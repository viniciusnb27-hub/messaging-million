import {
  createSentryClient,
  flagFromSupabase,
  type SentryClient,
} from "../../../supabase/functions/_shared/sentry-core";

/**
 * Sentry do worker. Desligado por padrão: precisa de SENTRY_DSN e da flag global
 * `eva.observability_sentry`. Sem DSN devolve null e nada é chamado.
 */
export function createWorkerSentry(config: {
  supabaseUrl: string;
  serviceRoleKey: string;
  releaseSha: string;
}): SentryClient | null {
  return createSentryClient({
    dsn: process.env.SENTRY_DSN,
    release: config.releaseSha,
    environment: process.env.SENTRY_ENVIRONMENT?.trim() || "production",
    runtime: "worker",
    isFlagOn: flagFromSupabase(config.supabaseUrl, config.serviceRoleKey),
  });
}
