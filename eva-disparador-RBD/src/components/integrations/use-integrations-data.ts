import { useCallback, useMemo, useState } from "react";
import { useQuery, useQueryClient } from "@tanstack/react-query";
import { supabase } from "@/integrations/supabase/client";
import { fetchAdsIntegrationsStatus, testAdsConnection } from "@/lib/eva/ads-integrations";
import {
  badgeCounts,
  canVerify,
  integrationBadge,
  INTEGRATIONS,
  loadVerifyHistory,
  recordCheck,
  saveVerifyHistory,
  summarizeBadges,
  uniqueVerifiers,
  verifierId,
  verifyAll,
  type CheckOutcome,
  type IntegrationBadge,
  type IntegrationDefinition,
  type IntegrationSignals,
  type IntegrationVerifier,
  type VerifyHistory,
} from "@/lib/eva/integrations/integration-catalog";
import {
  useAsaasConnectionCheck,
  useEvaIntegrationsReadiness,
  useIntegrationConnectionCheck,
  useIntegrationLastEvents,
} from "@/lib/eva/v11/api";
import { integrationReasonText } from "@/lib/eva/v11/integration-connections";
import { fetchWarmupOverview } from "@/lib/eva/warmup-client";

export type AiqfomeSnapshot = {
  integrationId: "aiqfome";
  cities: number;
  stores: number;
  observations: number;
  enrichmentVersions: number;
  openReviews: number;
  catalogIngestEnabled: boolean;
  enrichmentIngestEnabled: boolean;
  lastRun: { status: string; finishedAt: string | null } | null;
  externalEffects: false;
};

export function useAiqfomeSnapshot(enabled: boolean) {
  return useQuery({
    queryKey: ["aiqfome-integration-status"],
    enabled,
    retry: false,
    staleTime: 30_000,
    queryFn: async (): Promise<AiqfomeSnapshot> => {
      const { data, error } = await supabase.functions.invoke("aiqfome-integration-status", {
        body: { action: "status" },
      });
      if (error || data?.integrationId !== "aiqfome" || data.externalEffects !== false)
        throw new Error("Não foi possível consultar esta fonte agora.");
      return data;
    },
  });
}

export function useWarmupOverview(empresaId: string | null | undefined) {
  return useQuery({
    queryKey: ["eva-v11", "warmup-overview", empresaId],
    enabled: Boolean(empresaId),
    retry: false,
    staleTime: 30_000,
    queryFn: async () => {
      const overview = await fetchWarmupOverview(empresaId!);
      if (!overview || !Array.isArray(overview.pool))
        throw new Error("Não foi possível ler o aquecimento agora.");
      return overview;
    },
  });
}

export function useAdsStatus(empresaId: string | null | undefined) {
  return useQuery({
    queryKey: ["eva-v11", "ads-integrations", empresaId],
    enabled: Boolean(empresaId),
    retry: false,
    staleTime: 30_000,
    queryFn: () => fetchAdsIntegrationsStatus(empresaId!),
  });
}

/**
 * Tudo que a tela de Integrações sabe: selos, testes feitos aqui e o botão "Verificar tudo".
 * Os testes são só leitura no servidor (não enviam, não cobram, não compram).
 */
export function useIntegrationsData(empresaId: string | null | undefined) {
  const queryClient = useQueryClient();
  const readiness = useEvaIntegrationsReadiness(empresaId);
  const ads = useAdsStatus(empresaId);
  const warmup = useWarmupOverview(empresaId);
  const aiqfome = useAiqfomeSnapshot(Boolean(empresaId));
  const lastEvents = useIntegrationLastEvents(empresaId);
  const asaasCheck = useAsaasConnectionCheck(empresaId);
  const connectionCheck = useIntegrationConnectionCheck(empresaId);

  const [checks, setChecks] = useState<Record<string, CheckOutcome | undefined>>({});
  const [history, setHistory] = useState<VerifyHistory>(() => loadVerifyHistory());
  const [running, setRunning] = useState<string | null>(null);
  const [summary, setSummary] = useState<string | null>(null);

  const runVerifier = useCallback(
    async (verifier: IntegrationVerifier): Promise<CheckOutcome> => {
      if (verifier.kind === "asaas") {
        const result = await asaasCheck.mutateAsync();
        return {
          state: result?.ok ? "verified" : "error",
          checkedAt: result?.checkedAt,
          message: result?.ok
            ? "Chave aceita pelo Asaas."
            : "O Asaas não aceitou a chave cadastrada.",
        };
      }
      if (verifier.kind === "connection") {
        const result = await connectionCheck.mutateAsync(verifier.provider);
        return {
          state: result.state,
          checkedAt: result.checkedAt,
          message: integrationReasonText(result.reason),
        };
      }
      if (verifier.kind === "ads") {
        const result = await testAdsConnection(empresaId!, verifier.channel);
        return { state: result.state, message: result.message };
      }
      throw new Error("Sem teste para esta integração.");
    },
    [asaasCheck, connectionCheck, empresaId],
  );

  /** Testa um cartão (botão "Testar conexão"). Respeita o limite por hora. */
  const verifyOne = useCallback(
    async (item: IntegrationDefinition) => {
      const id = verifierId(item.verifier);
      if (!id || !empresaId) return;
      if (!canVerify(history, id)) {
        setChecks((current) => ({
          ...current,
          [id]: {
            state: current[id]?.state ?? "error",
            message: "Você já testou várias vezes nesta hora. Tente de novo mais tarde.",
          },
        }));
        return;
      }
      const nextHistory = recordCheck(history, id);
      setHistory(nextHistory);
      saveVerifyHistory(nextHistory);
      setRunning(id);
      try {
        const outcome = await runVerifier(item.verifier);
        setChecks((current) => ({ ...current, [id]: outcome }));
        if (item.verifier.kind === "ads")
          void queryClient.invalidateQueries({ queryKey: ["eva-v11", "ads-integrations"] });
      } catch (error) {
        setChecks((current) => ({
          ...current,
          [id]: {
            state: "error",
            message:
              error instanceof Error && error.message
                ? error.message
                : "Não foi possível testar agora.",
          },
        }));
      } finally {
        setRunning(null);
      }
    },
    [empresaId, history, queryClient, runVerifier],
  );

  const signals: IntegrationSignals = useMemo(
    () => ({
      checks,
      ads: ads.data,
      voice: readiness.data?.voice ? { state: readiness.data.voice.state } : undefined,
      automind: warmup.data
        ? {
            enabled: warmup.data.automindEnabled,
            hasError: warmup.data.pool.some((member) => member.automind.status === "error"),
          }
        : undefined,
      leadBase: aiqfome.data
        ? {
            catalogEnabled: aiqfome.data.catalogIngestEnabled,
            enrichmentEnabled: aiqfome.data.enrichmentIngestEnabled,
          }
        : null,
    }),
    [checks, ads.data, readiness.data?.voice, warmup.data, aiqfome.data],
  );

  const badges = useMemo(() => {
    const map = {} as Record<string, IntegrationBadge>;
    for (const item of INTEGRATIONS) map[item.key] = integrationBadge(item, signals);
    return map;
  }, [signals]);

  const verifyEverything = useCallback(async () => {
    if (!empresaId) return;
    setRunning("all");
    setSummary(null);
    try {
      const result = await verifyAll(runVerifier, history);
      setHistory(result.history);
      saveVerifyHistory(result.history);
      const merged = { ...checks, ...result.outcomes };
      setChecks(merged);
      await queryClient.invalidateQueries({ queryKey: ["eva-v11", "ads-integrations"] });
      const finalBadges = INTEGRATIONS.map((item) =>
        integrationBadge(item, { ...signals, checks: merged }),
      );
      const notes: string[] = [];
      if (result.skippedByLimit.length)
        notes.push(
          `${result.skippedByLimit.length} pulada${result.skippedByLimit.length > 1 ? "s" : ""} pelo limite por hora`,
        );
      if (result.couldNotRun.length)
        notes.push(
          `${result.couldNotRun.length} não ${result.couldNotRun.length > 1 ? "puderam" : "pôde"} ser testada${result.couldNotRun.length > 1 ? "s" : ""}`,
        );
      setSummary([summarizeBadges(finalBadges), ...notes].join(" · "));
    } finally {
      setRunning(null);
    }
  }, [checks, empresaId, history, queryClient, runVerifier, signals]);

  return {
    readiness,
    ads,
    warmup,
    aiqfome,
    lastEvents,
    checks,
    badges,
    counts: badgeCounts(INTEGRATIONS.map((item) => badges[item.key])),
    running,
    summary,
    verifyOne,
    verifyEverything,
    verifierCount: uniqueVerifiers().length,
  };
}

export type IntegrationsData = ReturnType<typeof useIntegrationsData>;
