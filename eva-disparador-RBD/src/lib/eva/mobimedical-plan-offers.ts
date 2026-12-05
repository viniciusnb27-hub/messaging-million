import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { supabase } from "@/integrations/supabase/client";
import {
  PATIENT_CATALOG_PLANS,
  type PatientCatalogPlanCode,
} from "@/lib/eva/mobimedical-patient-catalog-plans";

export const MOBIMEDICAL_PLAN_OFFERS_QUERY_KEY = "mobimedical-plan-offers";
export const MOBIMEDICAL_PRODUCT_ID = "60b8234a-cc43-4976-81ed-2919b3fde541";
export type BillingInterval = "monthly" | "annual" | "one_time";
export type CommercialState = "ATIVO" | "PAUSADO" | "PENDENTE DE LIBERACAO";
export type MobiMedicalPlanOffer = {
  id: string;
  name: string;
  amountCents: number;
  billingInterval: BillingInterval;
  legacySource: string | null;
  legacyId: string | null;
  commercialState: CommercialState;
};
export type MobiMedicalPlanSnapshot = {
  plans: MobiMedicalPlanOffer[];
  permissions: { canManage: boolean; canActivate: boolean; canBindPatientCatalog?: boolean };
};
export type PlanCommand =
  | {
      action: "upsert";
      offer_id?: string;
      name: string;
      amount_cents: number;
      billing_interval: BillingInterval;
      idempotency_key: string;
      reason: string;
    }
  | { action: "pause"; offer_id: string; idempotency_key: string; reason: string }
  | {
      action: "activate";
      offer_id: string;
      version: string;
      idempotency_key: string;
      reason: string;
    }
  | {
      action: "approve_patient_catalog";
      offer_id: string;
      plan_code: PatientCatalogPlanCode;
      idempotency_key: string;
      reason: string;
    };
type FunctionResponse<T> = { ok?: boolean; result?: T; externalEffects?: false };
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;

function commandError(error: unknown) {
  return error instanceof Error
    ? error
    : new Error("Não foi possível concluir o comando do plano.");
}

export async function fetchMobiMedicalPlanOffers(
  empresaId: string,
): Promise<MobiMedicalPlanSnapshot> {
  const { data, error } = await supabase.functions.invoke<
    FunctionResponse<MobiMedicalPlanSnapshot>
  >("eva-finance-mobimedical-plan-offers", { body: { action: "snapshot", empresa_id: empresaId } });
  if (
    error ||
    data?.ok !== true ||
    !Array.isArray(data.result?.plans) ||
    typeof data.result.permissions?.canManage !== "boolean" ||
    typeof data.result.permissions?.canActivate !== "boolean" ||
    data.externalEffects !== false
  )
    throw commandError(error ?? new Error("Snapshot comercial não verificado."));
  return data.result;
}

export async function executeMobiMedicalPlanCommand(empresaId: string, command: PlanCommand) {
  const { data, error } = await supabase.functions.invoke<FunctionResponse<unknown>>(
    "eva-finance-mobimedical-plan-offers",
    { body: { ...command, empresa_id: empresaId } },
  );
  if (error || data?.ok !== true || data.externalEffects !== false)
    throw commandError(error ?? new Error("Comando comercial não confirmado."));
  if (command.action === "approve_patient_catalog") {
    const result = data.result as any;
    const expectedProviderPlan = PATIENT_CATALOG_PLANS[command.plan_code]?.providerPlanId;
    if (
      !result ||
      !UUID.test(result.bindingCommandId) ||
      result.providerPlanId !== expectedProviderPlan ||
      result.catalogVersion !== "mobimedical-20261007-v2" ||
      result.planCode !== command.plan_code
    )
      throw commandError(new Error("Vínculo do catálogo não foi confirmado pelo servidor."));
  }
  return data.result;
}

export function useMobiMedicalPlanOffers(empresaId?: string) {
  const queryClient = useQueryClient();
  const query = useQuery({
    queryKey: [MOBIMEDICAL_PLAN_OFFERS_QUERY_KEY, empresaId],
    enabled: Boolean(empresaId),
    retry: false,
    queryFn: () => fetchMobiMedicalPlanOffers(empresaId!),
  });
  const command = useMutation({
    mutationFn: (input: PlanCommand) => {
      if (!empresaId) throw new Error("Selecione uma empresa antes de alterar um plano.");
      return executeMobiMedicalPlanCommand(empresaId, input);
    },
    onSuccess: () =>
      queryClient.invalidateQueries({ queryKey: [MOBIMEDICAL_PLAN_OFFERS_QUERY_KEY, empresaId] }),
  });
  return { query, command };
}
