import type { PatientPlanCode } from "./patient-plan-selection";

/** Only what the public page shows: no offer, tenant, LSX or contract IDs. */
export type PatientPublicPlan = {
  planCode: PatientPlanCode;
  amountCents: number;
  totalLives: number;
  dependentSlots: number;
};

const CODES: readonly PatientPlanCode[] = [
  "INDIVIDUAL",
  "DUAL",
  "FAMILY",
  "FAMILY_PLUS_1",
  "FAMILY_PLUS_2",
  "COMPANY_1",
  "COMPANY_2",
  "COMPANY_3",
  "COMPANY_4",
];

/** Keeps only well-formed rows; anything unexpected is dropped, not shown. */
export function parsePatientPublicPlans(value: unknown): PatientPublicPlan[] {
  const rows =
    value && typeof value === "object" && Array.isArray((value as { plans?: unknown }).plans)
      ? ((value as { plans: unknown[] }).plans as unknown[])
      : [];
  const seen = new Set<string>();
  const plans: PatientPublicPlan[] = [];
  for (const row of rows) {
    if (!row || typeof row !== "object") continue;
    const { planCode, amountCents, totalLives } = row as Record<string, unknown>;
    if (
      typeof planCode !== "string" ||
      !CODES.includes(planCode as PatientPlanCode) ||
      seen.has(planCode) ||
      !Number.isInteger(amountCents) ||
      (amountCents as number) <= 0 ||
      !Number.isInteger(totalLives) ||
      (totalLives as number) < 1 ||
      (totalLives as number) > (planCode.startsWith("FAMILY_PLUS_") ? 5 : 4)
    )
      continue;
    seen.add(planCode);
    plans.push({
      planCode: planCode as PatientPlanCode,
      amountCents: amountCents as number,
      totalLives: totalLives as number,
      dependentSlots: (totalLives as number) - 1,
    });
  }
  return plans;
}

export function formatPlanPrice(amountCents: number): string {
  return `R$ ${(amountCents / 100).toFixed(2).replace(".", ",")}`;
}

/** One card on the public page. Empresa 1–4 vidas is one card priced per life. */
export type PatientPublicPlanCard = {
  planCode: PatientPlanCode;
  name: string;
  priceLabel: string;
  lives: string;
  detail: string;
  /** Familiar: price of each additional person, only when the catalogue offers it. */
  extra?: string;
};

/**
 * Familiar + pessoa adicional comes only from the approved catalogue: the price
 * per person is FAMILY_PLUS_1 minus FAMILY, and FAMILY_PLUS_2 must add the same
 * again. Anything inconsistent shows nothing rather than a guessed price.
 */
function familyExtraLabel(byCode: Map<PatientPlanCode, PatientPublicPlan>): string | undefined {
  const family = byCode.get("FAMILY");
  const plus1 = byCode.get("FAMILY_PLUS_1");
  if (!family || !plus1 || plus1.totalLives !== family.totalLives + 1) return undefined;
  const perPerson = plus1.amountCents - family.amountCents;
  if (perPerson <= 0) return undefined;
  const plus2 = byCode.get("FAMILY_PLUS_2");
  const upTo =
    plus2 &&
    plus2.totalLives === family.totalLives + 2 &&
    plus2.amountCents === family.amountCents + 2 * perPerson
      ? 2
      : 1;
  return `+ ${formatPlanPrice(perPerson)} por pessoa adicional (até ${upTo})`;
}

export function patientPublicPlanCards(
  plans: readonly PatientPublicPlan[],
): PatientPublicPlanCard[] {
  const byCode = new Map(plans.map((plan) => [plan.planCode, plan]));
  const cards: PatientPublicPlanCard[] = [];
  const individual = byCode.get("INDIVIDUAL");
  if (individual)
    cards.push({
      planCode: "INDIVIDUAL",
      name: "Individual",
      priceLabel: `${formatPlanPrice(individual.amountCents)} por mês`,
      lives: "1 pessoa",
      detail: "Só você.",
    });
  const dual = byCode.get("DUAL");
  if (dual)
    cards.push({
      planCode: "DUAL",
      name: "Duplo",
      priceLabel: `${formatPlanPrice(dual.amountCents)} por mês`,
      lives: `${dual.totalLives} pessoas`,
      detail: "Você e mais 1 pessoa da família.",
    });
  const family = byCode.get("FAMILY");
  if (family)
    cards.push({
      planCode: "FAMILY",
      name: "Familiar",
      priceLabel: `${formatPlanPrice(family.amountCents)} por mês`,
      lives: `${family.totalLives} pessoas`,
      detail: `Você e mais ${family.dependentSlots} pessoas da família.`,
      extra: familyExtraLabel(byCode),
    });
  const company = byCode.get("COMPANY_1");
  const companyMax = Math.max(
    0,
    ...plans.filter((plan) => plan.planCode.startsWith("COMPANY_")).map((plan) => plan.totalLives),
  );
  // Tabela nova da Empresa (flag eva.proposta_empresa_preco_faixa): o preço não é mais o mesmo por vida.
  const perLife = plans
    .filter((plan) => plan.planCode.startsWith("COMPANY_"))
    .every((plan) => !company || plan.amountCents === company.amountCents * plan.totalLives);
  if (company)
    cards.push({
      planCode: "COMPANY_1",
      name: "Empresa",
      priceLabel: perLife
        ? `${formatPlanPrice(company.amountCents)} por vida, por mês`
        : `A partir de ${formatPlanPrice(company.amountCents)} por mês`,
      lives: companyMax > 1 ? `1 a ${companyMax} vidas` : "1 vida",
      detail: "Cobrança no CNPJ da empresa. Quem contrata entra como a primeira vida.",
    });
  return cards;
}

/**
 * The plan chosen on the public page travels to the plan selector after login.
 * Per tab only; a blocked storage just means the selector starts on Individual.
 */
const CHOSEN_PLAN_KEY = "eva-patient-chosen-plan";

export function rememberChosenPatientPlan(planCode: PatientPlanCode) {
  try {
    window.sessionStorage.setItem(CHOSEN_PLAN_KEY, planCode);
  } catch {
    // Storage blocked: the selector simply starts on Individual.
  }
}

export function rememberChosenPatientPlanFromUrl(search: string) {
  const value = new URLSearchParams(search).get("plano");
  if (value && CODES.includes(value as PatientPlanCode))
    rememberChosenPatientPlan(value as PatientPlanCode);
}

export function readChosenPatientPlan(): PatientPlanCode | null {
  try {
    const value = window.sessionStorage.getItem(CHOSEN_PLAN_KEY);
    return value && CODES.includes(value as PatientPlanCode) ? (value as PatientPlanCode) : null;
  } catch {
    return null;
  }
}

export function forgetChosenPatientPlan() {
  try {
    window.sessionStorage.removeItem(CHOSEN_PLAN_KEY);
  } catch {
    // Nothing to clean when storage is blocked.
  }
}

/** `/login?cadastro=1&plano=DUAL`: opens "Quero ser cliente" with the plan remembered. */
export function patientSignupHref(planCode: PatientPlanCode): string {
  return `/login?cadastro=1&plano=${encodeURIComponent(planCode)}`;
}
