import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { rawRpc } from "@/integrations/supabase/rpc";

/**
 * Painel "Pedidos Open Delivery" (Integrações). Lê o resumo dos parceiros e liga ou desliga a
 * integração por empresa. A credencial nunca chega ao navegador: só "gravada ou não".
 */
export const IFOOD_REVIEWS_FLAG = "eva.integration_mobipedidos_ifood_reviews";
export const OD_PEDIDOS_FLAG = "eva.integration_mobipedidos_od_pedidos";

export type OdPartnerRow = {
  channel_code: string;
  display_name: string;
  docs_url: string | null;
  auth_mode: "client_credentials" | "app_token" | "shop_token";
  events_mode: "polling" | "webhook" | "both";
  enabled: boolean;
  configured: boolean;
  credentials: { mask: string; client_id: boolean; client_secret: boolean; access_token: boolean };
  connections: { total: number; active: number; sandbox: number; pending_approval: number };
  last_order_at: string | null;
  last_error_at: string | null;
  max_consecutive_failures: number;
};

export type OdStoreSignal = {
  restaurant_id: string;
  store_name: string;
  channel_code: string;
  last_order_at: string | null;
  last_error_at: string | null;
  last_error_code: string | null;
  consecutive_failures: number;
};

export type OdOverview = {
  generated_at: string;
  od_enabled: boolean;
  partners: OdPartnerRow[];
  stores: OdStoreSignal[];
};

async function call<T>(name: string, args?: Record<string, unknown>): Promise<T> {
  const { data, error } = await rawRpc(name, args);
  if (error) throw new Error(error.message || `eva_mobipedidos_od_rpc_failed:${name}`);
  return data as T;
}

export function useOdOverview() {
  return useQuery({
    queryKey: ["mobipedidos-od-pedidos", "overview"],
    queryFn: () => call<OdOverview>("eva_mobipedidos_od_overview"),
    staleTime: 30_000,
    retry: false,
  });
}

export function useOdFlag(empresaId: string, flagKey: string = OD_PEDIDOS_FLAG) {
  return useQuery({
    queryKey: ["mobipedidos-od-pedidos", "flag", empresaId, flagKey],
    enabled: Boolean(empresaId),
    queryFn: async () => {
      const status = await call<{ flags: { flagKey: string; enabled: boolean }[] }>(
        "eva_admin_feature_flag_status",
        { p_empresa_id: empresaId },
      );
      return status.flags.find((flag) => flag.flagKey === flagKey)?.enabled ?? false;
    },
    retry: false,
  });
}

export function useSetOdFlag(
  empresaId: string,
  flagKey: string = OD_PEDIDOS_FLAG,
  label = "Pedidos Open Delivery",
) {
  const client = useQueryClient();
  return useMutation({
    mutationFn: (enabled: boolean) =>
      call("eva_admin_set_feature_flag", {
        p_empresa_id: empresaId,
        p_flag_key: flagKey,
        p_enabled: enabled,
        p_reason: enabled ? `Liga a integração ${label}` : `Desliga a integração ${label}`,
      }),
    onSuccess: () =>
      client.invalidateQueries({
        queryKey: ["mobipedidos-od-pedidos", "flag", empresaId, flagKey],
      }),
  });
}
