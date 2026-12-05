export type SalvyProviderStatus = "pending" | "active" | "blocked" | "canceled";

export type SalvyInventoryLifecycle =
  | "discovered"
  | "available"
  | "reserved"
  | "allocated"
  | "activation_pending"
  | "active"
  | "quarantined"
  | "not_seen"
  | "cancelled"
  | "unknown";

export type NormalizedSalvyAccount = {
  providerResourceId: string;
  e164: string | null;
  name: string | null;
  providerStatus: string;
  lifecycleStatus: SalvyInventoryLifecycle;
  canceledAt: string | null;
  cancelReason: string | null;
  costCenter: string | null;
  employeeId: string | null;
  customFields: Record<string, unknown>;
};

const lifecycleByProviderStatus: Record<SalvyProviderStatus, SalvyInventoryLifecycle> = {
  pending: "activation_pending",
  active: "active",
  blocked: "quarantined",
  canceled: "cancelled",
};

function nullableString(value: unknown): string | null {
  return typeof value === "string" && value.trim() ? value.trim() : null;
}

function safeCustomFields(value: unknown): Record<string, unknown> {
  if (Array.isArray(value)) {
    return Object.fromEntries(
      value.flatMap((item) => {
        if (!item || typeof item !== "object" || Array.isArray(item)) return [];
        const field = item as Record<string, unknown>;
        const key = typeof field.label === "string" ? field.label.trim() : "";
        const fieldValue = field.value;
        if (
          !key ||
          key.length > 80 ||
          /(token|secret|password|authorization|sms|code|otp|credential)/i.test(key) ||
          !["string", "number", "boolean"].includes(typeof fieldValue)
        ) {
          return [];
        }
        return [[key, fieldValue]];
      }),
    );
  }
  if (!value || typeof value !== "object") return {};
  return Object.fromEntries(
    Object.entries(value as Record<string, unknown>).filter(
      ([key, field]) =>
        key.length <= 80 &&
        !/(token|secret|password|authorization|sms|code|otp|credential)/i.test(key) &&
        ["string", "number", "boolean"].includes(typeof field),
    ),
  );
}

export function mapSalvyLifecycle(status: unknown): SalvyInventoryLifecycle {
  const normalized = String(status ?? "")
    .trim()
    .toLowerCase() as SalvyProviderStatus;
  return lifecycleByProviderStatus[normalized] ?? "unknown";
}

export function normalizeSalvyAccounts(payload: unknown): {
  accounts: NormalizedSalvyAccount[];
  duplicateProviderResourceIds: string[];
  invalidCount: number;
} {
  if (!Array.isArray(payload))
    return { accounts: [], duplicateProviderResourceIds: [], invalidCount: 1 };

  const seen = new Set<string>();
  const duplicates = new Set<string>();
  const accounts: NormalizedSalvyAccount[] = [];
  let invalidCount = 0;

  for (const item of payload) {
    if (!item || typeof item !== "object") {
      invalidCount += 1;
      continue;
    }
    const account = item as Record<string, unknown>;
    const providerResourceId = nullableString(account.id);
    const providerStatus = nullableString(account.status);
    if (!providerResourceId || !providerStatus) {
      invalidCount += 1;
      continue;
    }
    if (seen.has(providerResourceId)) duplicates.add(providerResourceId);
    seen.add(providerResourceId);
    accounts.push({
      providerResourceId,
      e164: nullableString(account.phoneNumber),
      name: nullableString(account.name),
      providerStatus,
      lifecycleStatus: mapSalvyLifecycle(providerStatus),
      canceledAt: nullableString(account.canceledAt),
      cancelReason: nullableString(account.cancelReason),
      costCenter: nullableString(account.costCenter),
      employeeId: nullableString(account.employeeId),
      customFields: safeCustomFields(account.customFields),
    });
  }

  return {
    accounts,
    duplicateProviderResourceIds: [...duplicates].sort(),
    invalidCount,
  };
}

export type ActivationAutomationDecision =
  | { state: "completed"; reason: "provider_verification_confirmed" }
  | { state: "requires_operator"; reason: "provider_verification_adapter_unavailable" }
  | { state: "blocked"; reason: "external_effect_disabled" | "number_not_active" };

/**
 * UAZAPI's documented phone pairing flow returns a pair code for the WhatsApp
 * app; it does not expose an endpoint that accepts the SMS verification code
 * received by a Salvy virtual number (rechecked against UAZAPI 2.6.7). Never
 * promote an activation to completed without provider confirmation; the only
 * confirmation available is UAZAPI reporting the instance connected with the
 * allocated number, recorded by eva_salvy_activation_confirm_connected.
 */
export function decideActivationAutomation(input: {
  externalEffectEnabled: boolean;
  numberLifecycle: SalvyInventoryLifecycle;
  providerVerificationConfirmed: boolean;
}): ActivationAutomationDecision {
  if (!input.externalEffectEnabled) return { state: "blocked", reason: "external_effect_disabled" };
  if (input.numberLifecycle !== "active") return { state: "blocked", reason: "number_not_active" };
  if (input.providerVerificationConfirmed)
    return { state: "completed", reason: "provider_verification_confirmed" };
  return { state: "requires_operator", reason: "provider_verification_adapter_unavailable" };
}
