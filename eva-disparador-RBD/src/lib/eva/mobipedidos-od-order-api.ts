import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { rawRpc } from "@/integrations/supabase/rpc";

/**
 * Order API Open Delivery do MobiPedidos (painel da Diretoria). As RPCs ainda não estão no catálogo
 * gerado do banco de produção, então a chamada passa pelo `rawRpc` e as formas ficam aqui.
 */
async function call<T>(name: string, args: Record<string, unknown>): Promise<T> {
  const { data, error } = await rawRpc(name, args);
  if (error) throw new Error(error.message || `eva_mobipedidos_od_rpc_failed:${name}`);
  return data as T;
}

export type OdPartner = {
  code: string;
  name: string;
  kind: "pdv" | "integrator" | "crm";
  maturity: "listed" | "in_development";
  notes: string | null;
};

export type OdCredential = {
  id: string;
  partner_code: string;
  partner_name: string;
  label: string | null;
  environment: "sandbox" | "production";
  client_id: string;
  /** Segredo sempre mascarado: o valor real só aparece na criação. */
  secret_mask: string;
  webhook_url: string | null;
  status: "active" | "revoked";
  locked: boolean;
  created_at: string;
  revoked_at: string | null;
  last_used_at: string | null;
  last_success_at: string | null;
  last_error_at: string | null;
  last_error_status: number | null;
  consecutive_failures: number;
};

export type OdOrderApiOverview = {
  generated_at: string;
  restaurant: { id: string; name: string };
  platform_enabled: boolean;
  store_enabled: boolean;
  partners: OdPartner[];
  credentials: OdCredential[];
};

export type OdCreatedCredential = {
  id: string;
  client_id: string;
  client_secret: string;
  merchant_id: string;
  environment: string;
  partner_code: string;
};

export type OdCreateInput = {
  restaurantId: string;
  partnerCode: string;
  environment: "sandbox" | "production";
  label: string;
  webhookUrl: string;
};

const ERRORS: [code: string, message: string][] = [
  ["MP-BACKOFFICE-403", "Você não tem acesso a esta ação."],
  ["MP-BACKOFFICE-404", "Loja não encontrada. Atualize a tela."],
  ["MP-OD-503-DISABLED", "A Order API está desligada na plataforma. Fale com o gestor."],
  [
    "MP-OD-409-ACTIVE_EXISTS",
    "Esta loja já tem credencial ativa para este app neste ambiente. Revogue a atual antes.",
  ],
  [
    "MP-OD-400-PAYLOAD",
    "Confira o app, o ambiente e o endereço de retorno (precisa ser https com domínio).",
  ],
  ["MP-OD-404-CREDENTIAL", "Credencial não encontrada. Atualize a tela."],
  ["MP-OD-404-STORE", "Loja não encontrada. Atualize a tela."],
];

export function describeOdError(error: unknown): string {
  const text = error instanceof Error ? error.message : String(error ?? "");
  const hit = ERRORS.find(([code]) => text.includes(code));
  return hit ? hit[1] : "Não foi possível concluir. Tente de novo em instantes.";
}

const key = (restaurantId: string | null) => ["mobipedidos-od-order-api", restaurantId];

export function useOdOrderApiOverview(restaurantId: string | null) {
  return useQuery({
    queryKey: key(restaurantId),
    queryFn: () =>
      call<OdOrderApiOverview>("eva_mobipedidos_od_order_api_overview", {
        p_restaurant_id: restaurantId,
      }),
    enabled: Boolean(restaurantId),
    staleTime: 15_000,
    retry: false,
  });
}

export function useOdSetEnabled(restaurantId: string) {
  const client = useQueryClient();
  return useMutation({
    mutationFn: (enabled: boolean) =>
      call<{ store_enabled: boolean }>("eva_mobipedidos_od_order_api_set_enabled", {
        p_restaurant_id: restaurantId,
        p_enabled: enabled,
      }),
    onSuccess: () => client.invalidateQueries({ queryKey: key(restaurantId) }),
  });
}

export function useOdCreateCredential() {
  const client = useQueryClient();
  return useMutation({
    mutationFn: (input: OdCreateInput) =>
      call<OdCreatedCredential>("eva_mobipedidos_od_order_api_credential_create", {
        p_restaurant_id: input.restaurantId,
        p_partner_code: input.partnerCode,
        p_environment: input.environment,
        p_label: input.label.trim() || null,
        p_webhook_url: input.webhookUrl.trim() || null,
      }),
    onSuccess: (_data, input) => client.invalidateQueries({ queryKey: key(input.restaurantId) }),
  });
}

export function useOdRevokeCredential(restaurantId: string) {
  const client = useQueryClient();
  return useMutation({
    mutationFn: (credentialId: string) =>
      call<{ id: string; status: string }>("eva_mobipedidos_od_order_api_credential_revoke", {
        p_credential_id: credentialId,
      }),
    onSuccess: () => client.invalidateQueries({ queryKey: key(restaurantId) }),
  });
}
