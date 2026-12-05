import { useQuery } from "@tanstack/react-query";
import { evaRpc } from "@/integrations/supabase/rpc";
import {
  parseSystemFailures,
  parseSystemHealth,
  probeApp,
  SYSTEM_HEALTH_APPS,
} from "@/lib/eva/system-health";

const REFRESH_MS = 60_000;

/** Queue, scheduler and chip counts. The RPC refuses anyone but the C-Level owner. */
export function useSystemHealthSnapshot(enabled: boolean) {
  return useQuery({
    queryKey: ["eva-system-health"],
    enabled,
    staleTime: 15_000,
    retry: false,
    refetchInterval: enabled ? REFRESH_MS : false,
    queryFn: async () => {
      const { data, error } = await evaRpc("eva_c_level_system_health");
      if (error) throw new Error(error.message || "eva_c_level_system_health_failed");
      return parseSystemHealth(data);
    },
  });
}

/** Last-24h failures by reason code and the critical items. Owner-only RPC. */
export function useSystemFailures(enabled: boolean) {
  return useQuery({
    queryKey: ["eva-system-failures"],
    enabled,
    staleTime: 15_000,
    retry: false,
    refetchInterval: enabled ? REFRESH_MS : false,
    queryFn: async () => {
      const { data, error } = await evaRpc("eva_c_level_system_failures");
      if (error) throw new Error(error.message || "eva_c_level_system_failures_failed");
      return parseSystemFailures(data);
    },
  });
}

/** `/readyz` and `/releasez` of every app with a published endpoint. */
export function useSystemHealthApps(enabled: boolean) {
  return useQuery({
    queryKey: ["eva-system-health-apps"],
    enabled,
    staleTime: 15_000,
    retry: false,
    refetchInterval: enabled ? REFRESH_MS : false,
    queryFn: () => Promise.all(SYSTEM_HEALTH_APPS.map((app) => probeApp(app))),
  });
}

/** Torre de controle: estado de cada elo do negócio. RPC só para o dono C-Level. */
export function useTorreControle(enabled: boolean) {
  return useQuery({
    queryKey: ["eva-torre-controle"],
    enabled,
    staleTime: 15_000,
    retry: false,
    refetchInterval: enabled ? REFRESH_MS : false,
    queryFn: async () => {
      const { data, error } = await evaRpc("eva_torre_controle_status");
      if (error) throw new Error(error.message || "eva_torre_controle_status_failed");
      return data;
    },
  });
}

/** Saúde dos canais: último estado de cada canal. RPC só para o dono C-Level. */
export function useChannelHealth(enabled: boolean) {
  return useQuery({
    queryKey: ["eva-channel-health"],
    enabled,
    staleTime: 15_000,
    retry: false,
    refetchInterval: enabled ? REFRESH_MS : false,
    queryFn: async () => {
      const { data, error } = await evaRpc("eva_channel_health_status");
      if (error) throw new Error(error.message || "eva_channel_health_status_failed");
      return data;
    },
  });
}
