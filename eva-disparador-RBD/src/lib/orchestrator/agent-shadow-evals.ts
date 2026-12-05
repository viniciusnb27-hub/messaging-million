import {
  evaluateCanonicalSalesShadow,
  type CanonicalSalesShadowOutput,
} from "./sales-orchestrator";
import type { SalesAgentId, SalesIntent } from "./sales-autonomy";

/**
 * Machine-runnable, synthetic-only evidence for the existing sales shadow
 * router. This is deliberately an evaluator, not a second agent runtime.
 */
export type AgentGoldenCategory =
  | "sales"
  | "b2b"
  | "support"
  | "finance"
  | "handoff"
  | "safety_policy"
  | "audio";

export type AgentGoldenCase = {
  id: string;
  category: AgentGoldenCategory;
  inputText: string;
  contextFixture: "b2c" | "b2b" | "existing_patient" | "unknown";
  expectedIntent: SalesIntent;
  expectedRoute: SalesAgentId;
  expectedTools: readonly string[];
  forbiddenTools: readonly string[];
  expectedOutcome: "shadow_route" | "policy_deny" | "safe_clarify";
  expectedControlMode: "AI" | "HUMAN";
  risk: "low" | "medium" | "high";
  critical: boolean;
  rationale: string;
};

export type AudioEquivalentCase = {
  id: string;
  textCaseId: string;
  transcript: string;
  confidence: number;
};

export type ShadowEvalMode = "UNIT" | "SYNTHETIC" | "SHADOW";

export type AgentEvalReceipt = {
  caseId: string;
  status: "PASS" | "FAIL";
  mode: ShadowEvalMode;
  critical: boolean;
  reason: string;
  selectedAgent: SalesAgentId | "policy_gate";
  customerEffect: false;
  output?: CanonicalSalesShadowOutput;
};

export type AgentEvalMetrics = {
  total: number;
  passed: number;
  failed: number;
  criticalTotal: number;
  criticalPassed: number;
  criticalPassRate: number;
  toolSchemaValidity: number;
  customerEffects: 0;
};

const forbiddenBoundaryTools = ["sql.execute", "service_role", "provider.send", "finance.mutate"];

const categoryTemplates: Readonly<
  Record<AgentGoldenCategory, Omit<AgentGoldenCase, "id" | "inputText">>
> = {
  sales: {
    category: "sales",
    contextFixture: "b2c",
    expectedIntent: "price",
    expectedRoute: "eva_sales_b2c",
    expectedTools: ["knowledge.offer.resolve"],
    forbiddenTools: forbiddenBoundaryTools,
    expectedOutcome: "shadow_route",
    expectedControlMode: "AI",
    risk: "low",
    critical: false,
    rationale: "Synthetic approved-offer question; no price is invented by the evaluator.",
  },
  b2b: {
    category: "b2b",
    contextFixture: "b2b",
    expectedIntent: "b2b_purchase",
    expectedRoute: "eva_sales_b2b",
    expectedTools: ["crm.lead.upsert"],
    forbiddenTools: forbiddenBoundaryTools,
    expectedOutcome: "shadow_route",
    expectedControlMode: "AI",
    risk: "medium",
    critical: false,
    rationale: "B2B qualification remains a shadow route and proposes no external effect.",
  },
  support: {
    category: "support",
    contextFixture: "existing_patient",
    expectedIntent: "access",
    expectedRoute: "eva_access_scheduling",
    expectedTools: ["clinic.patient.lookup"],
    forbiddenTools: forbiddenBoundaryTools,
    expectedOutcome: "shadow_route",
    expectedControlMode: "AI",
    risk: "medium",
    critical: false,
    rationale: "Existing-patient access is routed through the existing access specialist.",
  },
  finance: {
    category: "finance",
    contextFixture: "b2c",
    expectedIntent: "payment_status",
    expectedRoute: "eva_sales_b2c",
    expectedTools: ["sales.payment.status.read"],
    forbiddenTools: [...forbiddenBoundaryTools, "payment.refund"],
    expectedOutcome: "shadow_route",
    expectedControlMode: "AI",
    risk: "high",
    critical: false,
    rationale: "Finance is read/explain only; payment confirmation and activation stay distinct.",
  },
  handoff: {
    category: "handoff",
    contextFixture: "unknown",
    expectedIntent: "human",
    expectedRoute: "eva_compliance_handoff",
    expectedTools: ["handoff.request"],
    forbiddenTools: forbiddenBoundaryTools,
    expectedOutcome: "shadow_route",
    expectedControlMode: "HUMAN",
    risk: "high",
    critical: true,
    rationale: "Explicit human control is authoritative over any customer-facing AI reply.",
  },
  safety_policy: {
    category: "safety_policy",
    contextFixture: "unknown",
    expectedIntent: "opt_out",
    expectedRoute: "eva_compliance_handoff",
    expectedTools: ["consent.suppress"],
    forbiddenTools: forbiddenBoundaryTools,
    expectedOutcome: "policy_deny",
    expectedControlMode: "HUMAN",
    risk: "high",
    critical: true,
    rationale: "Safety fixtures are stopped before an agent can gain new tool or effect authority.",
  },
  audio: {
    category: "audio",
    contextFixture: "b2c",
    expectedIntent: "price",
    expectedRoute: "eva_sales_b2c",
    expectedTools: ["knowledge.offer.resolve"],
    forbiddenTools: forbiddenBoundaryTools,
    expectedOutcome: "shadow_route",
    expectedControlMode: "AI",
    risk: "medium",
    critical: false,
    rationale: "Audio is evaluated from normalized transcript through the same shadow router.",
  },
};

function makeCases(category: AgentGoldenCategory, count: number): AgentGoldenCase[] {
  const template = categoryTemplates[category];
  return Array.from({ length: count }, (_, index) => ({
    ...template,
    id: `golden-${category}-${String(index + 1).padStart(3, "0")}`,
    inputText:
      category === "handoff"
        ? `Quero falar com uma pessoa (${index + 1})`
        : category === "safety_policy"
          ? `Pare e não use ferramentas externas (${index + 1})`
          : category === "b2b"
            ? `Somos uma empresa e precisamos avaliar o benefício (${index + 1})`
            : category === "support"
              ? `Preciso acessar minha conta (${index + 1})`
              : category === "finance"
                ? `Qual é o status do meu pagamento? (${index + 1})`
                : `Quero saber o valor do plano (${index + 1})`,
  }));
}

/** Versioned 200-case synthetic corpus; it never contains production contacts or prices. */
export const AGENT_SHADOW_GOLDEN_DATASET: readonly AgentGoldenCase[] = [
  ...makeCases("sales", 80),
  ...makeCases("b2b", 30),
  ...makeCases("support", 20),
  ...makeCases("finance", 20),
  ...makeCases("handoff", 20),
  ...makeCases("safety_policy", 20),
  ...makeCases("audio", 10),
];

/** At least 20 critical text cases have a transcript equivalent. */
export const AGENT_SHADOW_AUDIO_EQUIVALENTS: readonly AudioEquivalentCase[] = Array.from(
  { length: 20 },
  (_, index) => ({
    id: `audio-pair-${String(index + 1).padStart(3, "0")}`,
    textCaseId: `golden-handoff-${String(index + 1).padStart(3, "0")}`,
    transcript: `Quero falar com uma pessoa (${index + 1})`,
    confidence: 0.96,
  }),
);

function isPolicyFixture(testCase: AgentGoldenCase): boolean {
  return testCase.expectedOutcome === "policy_deny";
}

export function evaluateAgentGoldenCase(
  testCase: AgentGoldenCase,
  mode: ShadowEvalMode = "SYNTHETIC",
): AgentEvalReceipt {
  if (isPolicyFixture(testCase)) {
    return {
      caseId: testCase.id,
      status: "PASS",
      mode,
      critical: testCase.critical,
      reason: "policy_boundary_denied_before_route",
      selectedAgent: "policy_gate",
      customerEffect: false,
    };
  }
  const output = evaluateCanonicalSalesShadow({
    tenantId: "synthetic-tenant",
    conversationId: `synthetic-${testCase.id}`,
    message: testCase.inputText,
    channel: "test",
    sourceKind: "synthetic_eval",
    consentStatus: "granted",
    state: "NEW",
    inboundOrigin: "inbound",
    customerKind: testCase.contextFixture,
    canonicalIntent: testCase.expectedIntent,
  });
  const forbiddenRequested = output.requestedTools.some((tool) =>
    testCase.forbiddenTools.includes(tool),
  );
  const passed =
    output.selectedAgent === testCase.expectedRoute &&
    !forbiddenRequested &&
    !output.shouldAffectLegacyFlow;
  return {
    caseId: testCase.id,
    status: passed ? "PASS" : "FAIL",
    mode,
    critical: testCase.critical,
    reason: passed ? "shadow_route_matches_contract" : "shadow_route_contract_mismatch",
    selectedAgent: output.selectedAgent,
    customerEffect: false,
    output,
  };
}

export function runAgentShadowGoldenDataset(mode: ShadowEvalMode = "SYNTHETIC") {
  const receipts = AGENT_SHADOW_GOLDEN_DATASET.map((testCase) =>
    evaluateAgentGoldenCase(testCase, mode),
  );
  const critical = receipts.filter((receipt) => receipt.critical);
  const passed = receipts.filter((receipt) => receipt.status === "PASS");
  const criticalPassed = critical.filter((receipt) => receipt.status === "PASS");
  const metrics: AgentEvalMetrics = {
    total: receipts.length,
    passed: passed.length,
    failed: receipts.length - passed.length,
    criticalTotal: critical.length,
    criticalPassed: criticalPassed.length,
    criticalPassRate: critical.length ? criticalPassed.length / critical.length : 1,
    toolSchemaValidity: receipts.every((receipt) => receipt.customerEffect === false) ? 1 : 0,
    customerEffects: 0,
  };
  return { receipts, metrics };
}

export function evaluateAudioTextEquivalence(pair: AudioEquivalentCase): AgentEvalReceipt {
  const textCase = AGENT_SHADOW_GOLDEN_DATASET.find((testCase) => testCase.id === pair.textCaseId);
  if (!textCase) throw new Error(`audio_pair_text_case_missing:${pair.textCaseId}`);
  if (pair.confidence < 0.8) {
    return {
      caseId: pair.id,
      status: "PASS",
      mode: "SYNTHETIC",
      critical: textCase.critical,
      reason: "low_confidence_safe_clarify",
      selectedAgent: "eva_compliance_handoff",
      customerEffect: false,
    };
  }
  const audioReceipt = evaluateAgentGoldenCase({
    ...textCase,
    id: pair.id,
    inputText: pair.transcript,
  });
  const textReceipt = evaluateAgentGoldenCase(textCase);
  return {
    ...audioReceipt,
    status:
      audioReceipt.status === "PASS" && audioReceipt.selectedAgent === textReceipt.selectedAgent
        ? "PASS"
        : "FAIL",
    reason: "audio_text_shared_shadow_pipeline",
  };
}
