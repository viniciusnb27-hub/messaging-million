// PAYMENT_OVERDUE / PAYMENT_DELETED on the installment (migration
// 20261026160000). The webhook stores both events in the inbox and the worker
// holds them without posting; this step then marks a pending installment
// overdue, or opens a review alert for a deleted charge. Database only, no
// provider call. Off unless EVA_ASAAS_INSTALLMENT_EVENTS_MODE=apply.

type Service = {
  rpc(
    name: string,
    parameters: Record<string, unknown>,
  ): PromiseLike<{ data: unknown; error: unknown }>;
};

export type AsaasInstallmentEventsReceipt =
  | { enabled: false; externalEffects: false; configError?: string }
  | {
      enabled: true;
      checked: number;
      outcomes: Record<string, number>;
      externalEffects: false;
    };

export const ASAAS_INSTALLMENT_EVENTS_LIMIT = 50;

export async function runAsaasInstallmentEvents(dependencies: {
  service: Service;
  env(name: string): string | undefined;
  empresaId: string;
}): Promise<AsaasInstallmentEventsReceipt> {
  const mode = dependencies.env("EVA_ASAAS_INSTALLMENT_EVENTS_MODE")?.trim() || "off";
  if (mode === "off") return { enabled: false, externalEffects: false };
  if (mode !== "apply")
    return {
      enabled: false,
      externalEffects: false,
      configError: "asaas_installment_events_mode_invalid",
    };
  const { data, error } = await dependencies.service.rpc(
    "eva_finance_asaas_installment_events_apply",
    { p_empresa_id: dependencies.empresaId, p_limit: ASAAS_INSTALLMENT_EVENTS_LIMIT },
  );
  if (error) throw error;
  const body = data && typeof data === "object" && !Array.isArray(data) ? data : null;
  const checked = (body as Record<string, unknown> | null)?.checked;
  const outcomes = (body as Record<string, unknown> | null)?.outcomes;
  if (
    !Number.isSafeInteger(checked) ||
    (checked as number) < 0 ||
    !outcomes ||
    typeof outcomes !== "object" ||
    Array.isArray(outcomes) ||
    !Object.entries(outcomes).every(
      ([key, value]) => /^[a-z_]{1,40}$/.test(key) && Number.isSafeInteger(value),
    )
  )
    throw new Error("asaas_installment_events_receipt_invalid");
  return {
    enabled: true,
    checked: checked as number,
    outcomes: outcomes as Record<string, number>,
    externalEffects: false,
  };
}
