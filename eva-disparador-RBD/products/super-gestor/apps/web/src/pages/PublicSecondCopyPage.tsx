import { useCallback, useMemo } from "react";
import {
  SecondCopyPortal,
  buildMockVehicleReceivables,
  receivablesState as secondCopyReceivablesState,
  validateIdentifier,
  type PaymentGateway,
  type PaymentMethod,
  type PortalInvoke,
  type PublicReceivable,
} from "../components/second-copy";
import type { TenantConfig } from "@yatta/tenant-config";
import { useTenantRuntime } from "../config/TenantRuntime";
import { cruzeiroLifePaymentReceivables } from "../data/cruzeiro-life-payment-mock-data";
import { env } from "../lib/env";
import { supabase } from "../lib/supabase";

/** CPF ou CNPJ com dígitos verificadores válidos. */
export function isDemoIdentifierValid(value: string) {
  return validateIdentifier(value).valid;
}

export function receivablesState(receivables: readonly PublicReceivable[]) {
  return secondCopyReceivablesState(receivables);
}

const invokePortal: PortalInvoke = async (name, options) => {
  const response = await supabase.functions.invoke(name, options);
  return { data: response.data as unknown, error: response.error as unknown };
};

function tenantGateway(tenant: unknown): PaymentGateway {
  const gateway = (tenant as { payments?: { gateway?: unknown } }).payments?.gateway;
  return gateway === "ASAAS" ? "ASAAS" : "MANUAL";
}

/**
 * Parcelas fictícias do modo demonstração: Cruzeiro Life tem as suas; tenants de
 * veículos (venda parcelada e/ou locação semanal) recebem parcelas de carro.
 */
export function demoReceivablesFor(
  tenant: Pick<TenantConfig, "slug" | "modules">,
  today = new Date(),
): PublicReceivable[] {
  if (tenant.slug === "luto-cruzeiro") {
    return cruzeiroLifePaymentReceivables.map((item) => ({ ...item }));
  }
  const sales = tenant.modules.includes("vehicle_sales");
  const rentals = tenant.modules.includes("vehicle_rentals");
  // Parcelas de carro só para tenants de veículos.
  if (!sales && !rentals) return [];
  return buildMockVehicleReceivables(today, { sales, rentals });
}

export function PublicSecondCopyPage() {
  const { tenant } = useTenantRuntime();
  const portal = tenant.publicPaymentPortal;
  const allowedMethods: readonly PaymentMethod[] = portal?.allowedMethods ?? ["PIX", "BOLETO"];

  const mockReceivables = useCallback(
    (): PublicReceivable[] => demoReceivablesFor(tenant),
    [tenant],
  );

  const flow = useMemo(
    () => ({
      mode: env.useMocks ? ("mock" as const) : ("live" as const),
      invoke: invokePortal,
      tenantSlug: tenant.slug,
      gateway: tenantGateway(tenant),
      tokenMinutes: portal?.tokenMinutes ?? 15,
      mockReceivables,
    }),
    [mockReceivables, portal?.tokenMinutes, tenant],
  );

  return (
    <SecondCopyPortal
      key={tenant.slug}
      branding={tenant.branding}
      allowedMethods={allowedMethods}
      flow={flow}
    />
  );
}
