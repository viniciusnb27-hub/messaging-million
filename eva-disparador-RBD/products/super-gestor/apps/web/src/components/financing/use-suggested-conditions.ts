import { useCallback, useState } from "react";
import {
  defaultPaymentConditions,
  type PaymentConditionsDraft,
  type PaymentConditionsVariant,
} from "./payment-conditions";
import { suggestedChargeTerms, type ChargeTermsKind } from "./tenant-charge-terms";

interface SuggestedState {
  key: string;
  touched: boolean;
  draft: PaymentConditionsDraft;
}

/**
 * Estado das condições de pagamento pré-preenchido com as sugestões do tenant.
 * Troca de tipo de cobrança recomeça das sugestões; se o tenant chegar depois
 * (tenant-runtime), só reaplica enquanto o operador não mexeu no formulário.
 */
export function useSuggestedPaymentConditions(
  variant: PaymentConditionsVariant,
  kind: ChargeTermsKind,
  tenant: { metadata?: Record<string, unknown> },
): [PaymentConditionsDraft, (next: PaymentConditionsDraft) => void] {
  const suggestion = suggestedChargeTerms(tenant, kind);
  const key = `${variant}:${kind}:${JSON.stringify(suggestion ?? null)}`;
  const [state, setState] = useState<SuggestedState>(() => ({
    key,
    touched: false,
    draft: defaultPaymentConditions(variant, suggestion),
  }));

  let current = state;
  if (state.key !== key) {
    const sameKind = state.key.startsWith(`${variant}:${kind}:`);
    current =
      sameKind && state.touched
        ? { ...state, key }
        : { key, touched: false, draft: defaultPaymentConditions(variant, suggestion) };
    // Ajuste de estado durante a renderização (padrão do React para props derivadas).
    setState(current);
  }

  const update = useCallback((next: PaymentConditionsDraft) => {
    setState((previous) => ({ ...previous, touched: true, draft: next }));
  }, []);

  return [current.draft, update];
}
