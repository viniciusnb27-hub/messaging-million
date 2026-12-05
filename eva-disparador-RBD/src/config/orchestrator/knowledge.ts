import type { KnowledgeSource, Segment, SourceReference } from "../../lib/orchestrator/types";

export const ORCHESTRATOR_KNOWLEDGE_VERSION = "2026.10.07.2";

/**
 * Stable, non-PII keys for the seller governance source. The actual team and
 * supervisor identities are resolved by the governed configuration layer, not
 * embedded in orchestrator code or an agent response.
 */
export const SELLER_GOVERNANCE_CONFIGURATION_KEYS = {
  defaultTeamId: "seller.default_team_id",
  defaultSupervisorId: "seller.default_supervisor_id",
} as const;

export const ORCHESTRATOR_KNOWLEDGE_SOURCES: readonly KnowledgeSource[] = [
  {
    catalogId: "positioning",
    sourceId: "mobi-positioning-approved",
    title: "Posicionamento oficial MobiMedical",
    version: "2026.08.15.1",
    status: "approved",
    validFrom: "2026-08-15",
    validTo: null,
    scope: [],
    data: {
      companyType: "policlínica médica digital",
      positioning: "Saúde Digital. Cuidado Real.",
      partnershipModel: "parcerias tecnológicas, assistenciais e comerciais",
      whiteLabel: false,
    },
  },
  {
    catalogId: "brand",
    sourceId: "mobi-brand-governance-approved",
    title: "Governança da identidade MobiMedical",
    version: "2026.08.15.1",
    status: "approved",
    validFrom: "2026-08-15",
    validTo: null,
    scope: [],
    data: {
      useOfficialLogoFile: true,
      redrawLogo: false,
      distortLogo: false,
      paletteAuthority: "official_brand_assets",
      platformUiIsNotBrandAuthority: true,
    },
  },
  {
    catalogId: "b2c_individual_price",
    sourceId: "mobi-commercial-b2c-individual-approved",
    title: "Plano individual B2C",
    version: "2026.08.15.1",
    status: "approved",
    validFrom: "2026-08-15",
    validTo: null,
    scope: ["b2c", "mei_personal"],
    data: { amountCents: 3990, currency: "BRL", billingPeriod: "monthly" },
  },
  {
    catalogId: "psychology_price",
    sourceId: "mobi-commercial-psychology-approved",
    title: "Consulta de Psicologia para assinante elegível",
    version: "2026.08.15.1",
    status: "approved",
    validFrom: "2026-08-15",
    validTo: null,
    scope: ["b2c", "mei_personal"],
    data: {
      amountCents: 4990,
      currency: "BRL",
      unit: "consultation",
      condition: "assinante elegível do plano de R$ 39,90 por mês",
      includedWithoutCost: false,
    },
  },
  {
    catalogId: "b2c_dual_price",
    sourceId: "mobi-commercial-b2c-dual-approved",
    title: "Plano dual B2C",
    version: "2026.08.15.1",
    status: "approved",
    validFrom: "2026-08-15",
    validTo: null,
    scope: ["b2c", "mei_personal"],
    data: { amountCents: 5990, currency: "BRL", billingPeriod: "monthly", coveredPeople: 2 },
  },
  {
    catalogId: "b2c_family_price",
    sourceId: "mobi-commercial-b2c-family-approved",
    title: "Plano familiar B2C",
    version: "2026.10.07.2",
    status: "approved",
    validFrom: "2026-10-07",
    validTo: null,
    scope: ["b2c", "mei_personal"],
    data: { amountCents: 8990, currency: "BRL", billingPeriod: "monthly", coveredPeople: 3 },
  },
  {
    catalogId: "trial_pa_offer",
    sourceId: "mobi-trial-pa-approved",
    title: "Trial de pronto atendimento MobiMedical",
    version: "2026.08.18.1",
    status: "approved",
    validFrom: "2026-08-18",
    validTo: null,
    scope: ["b2c", "mei_personal"],
    data: {
      durationDays: 7,
      freePaConsultationLimit: 1,
      durationAuthority: "offer_registry",
    },
  },
  {
    catalogId: "b2b_combo_price",
    sourceId: "mobi-commercial-b2b-combo-approved",
    title: "Combo NR-1 + pronto atendimento 24/7",
    version: "2026.08.15.1",
    status: "approved",
    validFrom: "2026-08-15",
    validTo: null,
    scope: ["mei_team", "small_business", "enterprise", "institutional"],
    data: { amountCents: 4990, currency: "BRL", unit: "life", offerBindingRequired: true },
  },
  {
    catalogId: "b2b_nr1_price",
    sourceId: "mobi-commercial-b2b-nr1-approved",
    title: "NR-1 somente",
    version: "2026.08.15.1",
    status: "approved",
    validFrom: "2026-08-15",
    validTo: null,
    scope: ["mei_team", "small_business", "enterprise", "institutional"],
    data: { amountCents: 2990, currency: "BRL", unit: "life", offerBindingRequired: true },
  },
  {
    catalogId: "b2b_scale_prices",
    sourceId: "mobi-commercial-b2b-scale-approved",
    title: "Escala B2B por vidas",
    version: "2026.08.15.1",
    status: "approved",
    validFrom: "2026-08-15",
    validTo: null,
    scope: ["mei_team", "small_business", "enterprise", "institutional"],
    data: {
      offerBindingRequired: true,
      tiers: [
        { greaterThanLives: 6, amountCents: 2490 },
        { greaterThanLives: 25, amountCents: 2190 },
        { greaterThanLives: 50, amountCents: 1990 },
        { greaterThanLives: 500, amountCents: 1290 },
        { greaterThanLives: 1000, amountCents: 990 },
      ],
    },
  },
  {
    catalogId: "nutrition_price",
    sourceId: "mobi-commercial-nutrition-pending",
    title: "Preço de Nutrição pendente de fonte comercial vigente",
    version: "pending",
    status: "missing",
    validFrom: "2026-08-15",
    validTo: null,
    scope: ["b2c", "mei_personal"],
    data: {},
  },
  {
    catalogId: "medical_247",
    sourceId: "mobi-coverage-pa-247-approved",
    title: "Pronto atendimento médico digital 24/7",
    version: "2026.08.15.1",
    status: "approved",
    validFrom: "2026-08-15",
    validTo: null,
    scope: ["b2c", "mei_personal", "mei_team", "small_business", "enterprise"],
    data: {
      service: "pronto atendimento médico digital",
      availability: "24/7",
      appliesAutomaticallyToPsychology: false,
      appliesAutomaticallyToNutrition: false,
      appliesAutomaticallyToAllSpecialties: false,
    },
  },
  {
    catalogId: "return_policy",
    sourceId: "mobi-return-policy-approved",
    title: "Regra de retorno do pronto atendimento",
    version: "2026.08.15.1",
    status: "approved",
    validFrom: "2026-08-15",
    validTo: null,
    scope: ["b2c", "mei_personal", "mei_team", "small_business", "enterprise"],
    data: { freeUntilDays: 30, requiresClinicalRecommendation: true, origin: "pronto_atendimento" },
  },
  {
    catalogId: "clinical_limits",
    sourceId: "mobi-clinical-limits-approved",
    title: "Limites clínicos e de emergência",
    version: "2026.08.15.1",
    status: "approved",
    validFrom: "2026-08-15",
    validTo: null,
    scope: [],
    data: {
      diagnosesByAgent: false,
      prescriptionsByAgent: false,
      certificatesGuaranteed: false,
      emergencyReplacement: false,
      professionalEvaluationRequired: true,
    },
  },
  {
    catalogId: "white_label",
    sourceId: "mobi-partnership-white-label-approved",
    title: "Política de parceria e white label",
    version: "2026.08.15.1",
    status: "approved",
    validFrom: "2026-08-15",
    validTo: null,
    scope: ["partner", "small_business", "enterprise", "institutional"],
    data: { whiteLabel: false, partnershipModelsAvailable: true },
  },
  {
    catalogId: "institutional_integrations",
    sourceId: "mobi-institutional-integrations-approved",
    title: "Limites de integrações institucionais",
    version: "2026.08.15.1",
    status: "approved",
    validFrom: "2026-08-15",
    validTo: null,
    scope: ["institutional"],
    data: {
      automaticEsusIntegrationProven: false,
      automaticSusIntegrationProven: false,
      technicalAssessmentRequired: true,
      genericConsumerPriceAllowed: false,
    },
  },
  {
    catalogId: "nr1",
    sourceId: "mobi-nr1-complementary-approved",
    title: "Posicionamento complementar da solução NR-1",
    version: "2026.08.15.1",
    status: "approved",
    validFrom: "2026-08-15",
    validTo: null,
    scope: ["mei_team", "small_business", "enterprise", "institutional"],
    data: {
      complementary: true,
      replacesPgr: false,
      replacesPcmso: false,
      guaranteesCompliance: false,
    },
  },
  {
    catalogId: "seller_governance",
    sourceId: "mobi-seller-governance-approved",
    title: "Governança dos vendedores Home Office PJ",
    version: "2026.08.15.1",
    status: "approved",
    validFrom: "2026-08-15",
    validTo: null,
    scope: [],
    data: {
      defaultTeamConfigKey: SELLER_GOVERNANCE_CONFIGURATION_KEYS.defaultTeamId,
      defaultSupervisorConfigKey: SELLER_GOVERNANCE_CONFIGURATION_KEYS.defaultSupervisorId,
      currentEmploymentType: "home_office_pj",
      selfRegistrationNeedsApproval: true,
      discountNeedsSupervision: true,
    },
  },
  {
    catalogId: "finance_flags",
    sourceId: "eva-finance-flags-protected",
    title: "Proteção das flags financeiras",
    version: "2026.08.15.1",
    status: "approved",
    validFrom: "2026-08-15",
    validTo: null,
    scope: [],
    data: { financePostingAllowedByAgent: false, salesCommissionAllowedByAgent: false },
  },
  {
    catalogId: "north_star",
    sourceId: "mobi-commercial-north-star-approved",
    title: "North Star comercial",
    version: "2026.08.15.1",
    status: "approved",
    validFrom: "2026-08-15",
    validTo: null,
    scope: [],
    data: { metric: "vidas pagantes, corretamente cadastradas e ativas" },
  },
  {
    catalogId: "obsolete_b2c_price",
    sourceId: "mobi-commercial-b2c-obsolete",
    title: "Preço antigo de referência",
    version: "2026.07.01.1",
    status: "obsolete",
    validFrom: "2026-07-01",
    validTo: "2026-08-14",
    scope: ["b2c"],
    data: { amountCents: 2990, currency: "BRL" },
  },
];

const asDate = (value: string) => new Date(`${value}T00:00:00.000Z`);
export const isSourceCurrent = (source: KnowledgeSource, now: Date): boolean => {
  if (source.status !== "approved") return false;
  if (asDate(source.validFrom).getTime() > now.getTime()) return false;
  if (source.validTo && asDate(source.validTo).getTime() < now.getTime()) return false;
  return true;
};
export const sourceAppliesToSegment = (source: KnowledgeSource, segment: Segment): boolean =>
  source.scope.length === 0 || source.scope.includes(segment);
export class KnowledgeResolver {
  constructor(
    private readonly sources: readonly KnowledgeSource[] = ORCHESTRATOR_KNOWLEDGE_SOURCES,
  ) {}
  findAll(key: string) {
    return this.sources.filter((s) => s.catalogId === key);
  }
  resolve(key: string, segment: Segment, now = new Date()) {
    return (
      this.findAll(key)
        .filter((s) => sourceAppliesToSegment(s, segment))
        .filter((s) => isSourceCurrent(s, now))
        .sort((a, b) => b.version.localeCompare(a.version))[0] ?? null
    );
  }
  inspect(key: string, segment: Segment) {
    return this.findAll(key).filter((s) => sourceAppliesToSegment(s, segment));
  }
  snapshot(refs: readonly SourceReference[]) {
    const canonical = refs
      .map((ref) => `${ref.sourceId}@${ref.version}`)
      .sort()
      .join("|");
    return canonical || `empty@${ORCHESTRATOR_KNOWLEDGE_VERSION}`;
  }
}
