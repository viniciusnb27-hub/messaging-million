import { useQuery } from "@tanstack/react-query";
import { useCallback, useRef } from "react";
import { useTenantRuntime } from "../../config/TenantRuntime";
import { newIdempotencyKey } from "../../lib/receivable-operations";
import { fetchInstallments, fetchPlans } from "./service";

export function useReceivablePlans() {
  const { tenant } = useTenantRuntime();
  return useQuery({
    queryKey: ["receivable-operation-plans", tenant.slug],
    queryFn: fetchPlans,
  });
}

export function useReceivableInstallments(planId: string) {
  const { tenant } = useTenantRuntime();
  return useQuery({
    queryKey: ["receivable-operation-installments", tenant.slug, planId],
    queryFn: () => fetchInstallments(planId),
    enabled: Boolean(planId),
  });
}

/**
 * Mantém a mesma chave enquanto o conteúdo enviado for o mesmo (retentativa
 * segura) e gera outra quando o operador muda os dados ou após sucesso.
 */
export function useIdempotencyKey(prefix: string) {
  const current = useRef<{ key: string; fingerprint: string } | null>(null);
  const keyFor = useCallback(
    (payload: unknown) => {
      const fingerprint = JSON.stringify(payload, (_key, value: unknown) =>
        typeof value === "bigint" ? value.toString() : value,
      );
      if (!current.current || current.current.fingerprint !== fingerprint) {
        current.current = { key: newIdempotencyKey(prefix), fingerprint };
      }
      return current.current.key;
    },
    [prefix],
  );
  const reset = useCallback(() => {
    current.current = null;
  }, []);
  return { keyFor, reset };
}
