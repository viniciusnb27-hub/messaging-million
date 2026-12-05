import type { MobiMedicalPlanOffer } from "@/lib/eva/mobimedical-plan-offers";

type PatientCatalogPlanTerms = {
  readonly label: string;
  readonly amountCents: number;
  /** Empresa 2 a 4 vidas: preço novo (flag eva.proposta_empresa_preco_faixa, 20261031260000). */
  readonly bandAmountCents?: number;
  readonly providerPlanId: number;
  readonly legacyId: string;
};

// Plans the patient portal can sell. Empresa 1 vida costs the same as
// Individual, so the approver picks the plan when the price matches both.
// Empresa 2 a 4 vidas also matches the new price; the database decides by the
// flag which of the two prices the C-level approval accepts.
export const PATIENT_CATALOG_PLANS = {
  INDIVIDUAL: {
    label: "Individual",
    amountCents: 3990,
    providerPlanId: 203,
    legacyId: "pa_individual",
  },
  DUAL: { label: "Duplo", amountCents: 5990, providerPlanId: 204, legacyId: "pa_duplo" },
  FAMILY: { label: "Familiar", amountCents: 8990, providerPlanId: 206, legacyId: "pa_familiar" },
  COMPANY_1: {
    label: "Empresa 1 vida",
    amountCents: 3990,
    providerPlanId: 203,
    legacyId: "pa_empresa_1",
  },
  COMPANY_2: {
    label: "Empresa 2 vidas",
    amountCents: 7980,
    bandAmountCents: 5990,
    providerPlanId: 203,
    legacyId: "pa_empresa_2",
  },
  COMPANY_3: {
    label: "Empresa 3 vidas",
    amountCents: 11970,
    bandAmountCents: 8990,
    providerPlanId: 203,
    legacyId: "pa_empresa_3",
  },
  COMPANY_4: {
    label: "Empresa 4 vidas",
    amountCents: 15960,
    bandAmountCents: 10890,
    providerPlanId: 203,
    legacyId: "pa_empresa_4",
  },
} as const satisfies Record<string, PatientCatalogPlanTerms>;
export type PatientCatalogPlanCode = keyof typeof PATIENT_CATALOG_PLANS;

export function patientCatalogPlanChoices(plan: MobiMedicalPlanOffer): PatientCatalogPlanCode[] {
  if (plan.billingInterval !== "monthly" || plan.commercialState !== "ATIVO") return [];
  const choices = (Object.keys(PATIENT_CATALOG_PLANS) as PatientCatalogPlanCode[]).filter(
    (code) => {
      const terms: PatientCatalogPlanTerms = PATIENT_CATALOG_PLANS[code];
      return terms.amountCents === plan.amountCents || terms.bandAmountCents === plan.amountCents;
    },
  );
  // A historical offer named by its legacy id is unambiguous.
  const named = choices.find((code) => PATIENT_CATALOG_PLANS[code].legacyId === plan.legacyId);
  return named ? [named] : choices;
}
