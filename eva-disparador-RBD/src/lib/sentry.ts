import { supabase } from "@/integrations/supabase/client";
import {
  flagFromSupabase,
  parseSentryDsn,
  scrubText,
  scrubValue,
} from "../../supabase/functions/_shared/sentry-core";

/**
 * Sentry do front (todas as áreas: C-Level, vendedor, paciente, MobiPedidos, admin).
 * Desligado por padrão: precisa de VITE_SENTRY_DSN no build E da flag global
 * `eva.observability_sentry` ligada. Sem DSN nada é baixado nem chamado (o SDK vem por import
 * dinâmico só depois das duas condições). sem dado pessoal por padrão (`dataCollection` tudo desligado) e todo evento passa por
 * `beforeSend`, que tira CPF, telefone, e-mail, tokens e cabeçalhos.
 */

type SentryModule = typeof import("@sentry/react");

let started: Promise<SentryModule | null> | null = null;

/** A leitura da flag exige login (anon fica fechado no banco): usa o token da sessão. */
export async function sessionBearer(): Promise<string | null> {
  const { data } = await supabase.auth.getSession();
  return data.session?.access_token ?? null;
}

function waitForSession(): Promise<void> {
  return new Promise((resolve) => {
    void sessionBearer().then((token) => {
      if (token) return resolve();
      const { data } = supabase.auth.onAuthStateChange((_event, session) => {
        if (!session) return;
        data.subscription.unsubscribe();
        resolve();
      });
    });
  });
}

export function isFrontSentryConfigured(): boolean {
  return parseSentryDsn(import.meta.env.VITE_SENTRY_DSN) !== null;
}

export function startFrontSentry(): Promise<SentryModule | null> {
  if (started) return started;
  started = (async () => {
    if (typeof window === "undefined" || !isFrontSentryConfigured()) return null;
    try {
      await waitForSession();
      const on = await flagFromSupabase(
        import.meta.env.VITE_SUPABASE_URL,
        import.meta.env.VITE_SUPABASE_PUBLISHABLE_KEY,
        fetch,
        sessionBearer,
      )();
      if (!on) return null;
      const Sentry = await import("@sentry/react");
      Sentry.init({
        dsn: import.meta.env.VITE_SENTRY_DSN,
        release: import.meta.env.VITE_EVA_RELEASE_SHA || "unknown",
        environment: import.meta.env.VITE_SENTRY_ENVIRONMENT || "production",
        // v11 trocou sendDefaultPii por dataCollection: tudo que pode ter dado pessoal fica fora.
        dataCollection: {
          userInfo: false,
          cookies: false,
          httpHeaders: false,
          httpBodies: [],
          urlQueryParams: false,
          stackFrameVariables: false,
        },
        tracesSampleRate: 0,
        replaysSessionSampleRate: 0,
        replaysOnErrorSampleRate: 0,
        maxBreadcrumbs: 20,
        // Breadcrumbs de console e de fetch/xhr carregam texto e URL com dado pessoal.
        integrations: (defaults) =>
          defaults.filter((i) => !["Breadcrumbs", "BrowserSession"].includes(i.name)),
        beforeBreadcrumb: () => null,
        beforeSend(event) {
          delete event.user;
          delete event.request;
          delete event.contexts?.device;
          event.message = event.message ? scrubText(event.message) : event.message;
          for (const exception of event.exception?.values ?? []) {
            if (exception.value) exception.value = scrubText(exception.value);
          }
          event.extra = event.extra ? (scrubValue(event.extra) as typeof event.extra) : event.extra;
          event.tags = event.tags ? (scrubValue(event.tags) as typeof event.tags) : event.tags;
          return event;
        },
      });
      return Sentry;
    } catch {
      return null;
    }
  })();
  return started;
}

/** Chamado pelo error boundary do roteador. Sem Sentry ligado é um no-op. */
export function captureFrontError(error: unknown): void {
  if (!started) return;
  void started.then((Sentry) => Sentry?.captureException(error));
}
