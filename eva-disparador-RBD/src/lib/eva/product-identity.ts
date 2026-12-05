export const EVA_PRODUCT_IDENTITY = {
  name: "EVA",
  company: "Yatta Tecnologia",
  clientPositioning: "IA proprietária da Yatta Tecnologia",
  internalCategory: "Business Operating System + AI Operating Layer",
  canonicalSource: "docs/eden/EDEN-EVA-PRODUCT-IDENTITY-20260818.md",
  operatingLoop: ["SENSE", "CONTEXT", "DECIDE", "PLAN", "EXECUTE", "RECONCILE", "LEARN"],
  controlBoundary: {
    cLevel: "DEFINE_AND_APPROVE",
    eden: "CANONICAL_TRUTH_AND_RULES",
    eva: "CONTEXT_DECISION_COORDINATION",
    policy: "AUTHORIZE_OR_DENY",
    commandBus: "SENSITIVE_MUTATION_GATE",
    finance: "FINANCE_V11_SINGLE_ACTUALS_AUTHORITY",
    evidence: "EVENT_RECEIPT_RECONCILIATION",
  },
  proprietaryQualification:
    "A propriedade refere-se ao produto EVA, sua arquitetura, experiência, regras, memória, orquestração, agentes, workflows, inteligência de negócio e integrações desenvolvidas pela Yatta; não implica propriedade sobre foundation models ou serviços de terceiros.",
  forbiddenClaims: [
    "YATTA_OWNS_THIRD_PARTY_FOUNDATION_MODEL",
    "AI_REPLACES_REQUIRED_LICENSED_PROFESSIONAL",
    "AI_RECOMMENDATION_EQUALS_SENSITIVE_APPROVAL",
    "FORECAST_EQUALS_ACTUAL",
    "SIMULATION_EQUALS_AUTHORIZATION",
    "BANK_BALANCE_EQUALS_PROFIT",
    "PAYMENT_EQUALS_RECOGNIZED_REVENUE",
  ],
} as const;

export type EvaProductIdentity = typeof EVA_PRODUCT_IDENTITY;
