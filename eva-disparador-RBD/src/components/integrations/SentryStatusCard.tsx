import { useQuery } from "@tanstack/react-query";
import { Bug } from "lucide-react";
import { GlassCard, StatusBadge } from "@/components/eva";
import { LoadingState } from "@/components/eva/ds";
import { Button } from "@/components/ui/button";
import { isFrontSentryConfigured, sessionBearer } from "@/lib/sentry";
import { flagFromSupabase } from "../../../supabase/functions/_shared/sentry-core";

/** Chave do cartão no catálogo de Integrações. */
export const SENTRY_INTEGRATION_KEY = "sentry";

/**
 * Cartão "Sentry" de /admin/integracoes. Mostra só configurado ou não configurado (DSN do front
 * presente no build) e se a opção Sentry em Ajustes está ligada. Nunca expõe o DSN.
 */
export function SentryStatusCard() {
  const configured = isFrontSentryConfigured();
  const flag = useQuery({
    queryKey: ["eva", "observability-sentry-flag"],
    enabled: configured,
    staleTime: 60_000,
    queryFn: flagFromSupabase(
      import.meta.env.VITE_SUPABASE_URL,
      import.meta.env.VITE_SUPABASE_PUBLISHABLE_KEY,
      fetch,
      sessionBearer,
    ),
  });
  const active = configured && flag.data === true;

  return (
    <GlassCard className="flex h-full min-h-36 flex-col p-5" data-testid="integration-card-sentry">
      <div className="flex items-center gap-3">
        <div className="grid size-10 shrink-0 place-items-center rounded-2xl border border-primary/20 bg-primary/10 text-primary">
          <Bug className="size-5" aria-hidden="true" />
        </div>
        <h2 className="text-base font-semibold">Sentry</h2>
      </div>
      <p className="mt-3 flex-1 text-sm leading-6 text-muted-foreground">
        Avisa o time quando a tela, uma função ou o worker quebra. Sem dados pessoais. Só liga com a
        chave (DSN) configurada e a opção Sentry em Ajustes ligada.
      </p>
      {configured && flag.isLoading ? (
        <LoadingState rows={1} label="Lendo o estado do Sentry" />
      ) : (
        <div className="mt-4 flex flex-wrap items-center gap-2">
          <StatusBadge tone={configured ? "success" : "neutral"} className="w-fit">
            {configured ? "Configurado" : "Não configurado"}
          </StatusBadge>
          {configured && flag.isError ? (
            <>
              <StatusBadge tone="neutral" className="w-fit">
                Sem leitura
              </StatusBadge>
              <Button
                type="button"
                variant="outline"
                size="sm"
                className="min-h-11"
                onClick={() => void flag.refetch()}
              >
                Tentar novamente
              </Button>
            </>
          ) : (
            <StatusBadge tone={active ? "success" : "neutral"} className="w-fit">
              {active ? "Ligado" : "Desligado"}
            </StatusBadge>
          )}
        </div>
      )}
    </GlassCard>
  );
}
