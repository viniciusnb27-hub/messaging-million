import { useCallback, useState } from "react";
import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import type { TenantConfig } from "@yatta/tenant-config";
import { useTenantRuntime } from "../../config/TenantRuntime";
import {
  fetchPaymentSettings,
  isPaymentGateway,
  resolveOrganizationId,
  setPaymentGateway,
  storeAsaasCredentials,
  type PaymentGateway,
  type SetPaymentGatewayInput,
  type StoreAsaasCredentialsInput,
} from "../../lib/payment-settings";

type TenantGatewaySource = {
  integrations?: Partial<Pick<TenantConfig["integrations"], "paglog" | "asaas">>;
  payments?: { gateway?: unknown };
};

/**
 * MANUAL (cobrança sem gateway externo, baixa feita pela equipe) só é oferecido
 * a quem tem a integração alternativa ligada no tenant. A chave do tenant
 * continua `integrations.paglog` até o schema dos tenants ser renomeado.
 */
export function tenantOffersManual(tenant: TenantGatewaySource): boolean {
  return tenant.integrations?.paglog?.enabled !== false;
}

/**
 * Gateway inicial do parceiro quando ainda não há linha em
 * organization_payment_settings (modo mock e banco recém-provisionado).
 *
 * O padrão genérico do EVA Flow é o Asaas. MANUAL só vale quando o tenant
 * traz `payments.gateway = MANUAL` e a integração alternativa está ligada (ex.:
 * Luto); o schema preenche MANUAL por omissão, então só isso não basta.
 */
export function tenantDefaultGateway(tenant: TenantGatewaySource): PaymentGateway {
  const configured = tenant.payments?.gateway;
  if (!isPaymentGateway(configured)) return "ASAAS";
  if (configured === "MANUAL" && !tenantOffersManual(tenant)) return "ASAAS";
  return configured;
}

export function paymentSettingsQueryKey(tenantSlug: string) {
  return ["payment-settings", tenantSlug] as const;
}

export function usePaymentSettings() {
  const { tenant } = useTenantRuntime();
  const fallbackGateway = tenantDefaultGateway(tenant);
  return useQuery({
    queryKey: paymentSettingsQueryKey(tenant.slug),
    queryFn: async () => {
      const organizationId = await resolveOrganizationId(tenant.slug);
      return fetchPaymentSettings(organizationId, fallbackGateway);
    },
  });
}

export function useSetPaymentGateway() {
  const { tenant } = useTenantRuntime();
  const queryClient = useQueryClient();
  return useMutation({
    mutationFn: (input: SetPaymentGatewayInput) => setPaymentGateway(input),
    onSuccess: () =>
      queryClient.invalidateQueries({ queryKey: paymentSettingsQueryKey(tenant.slug) }),
  });
}

/**
 * Grava a chave do Asaas sem passar pelo cache de mutações do React Query,
 * que guardaria a chave em `variables`. A chave só vive no estado do
 * formulário até o envio.
 */
export function useStoreAsaasCredentials() {
  const { tenant } = useTenantRuntime();
  const queryClient = useQueryClient();
  const [isPending, setIsPending] = useState(false);
  const save = useCallback(
    async (input: StoreAsaasCredentialsInput) => {
      setIsPending(true);
      try {
        await storeAsaasCredentials(input);
        await queryClient.invalidateQueries({ queryKey: paymentSettingsQueryKey(tenant.slug) });
      } finally {
        setIsPending(false);
      }
    },
    [queryClient, tenant.slug],
  );
  return { save, isPending };
}
