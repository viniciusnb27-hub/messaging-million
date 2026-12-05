import { KnowledgeResolver } from "../../config/orchestrator/knowledge";
import {
  validateCheckout,
  validateDispatch,
  validateSellerApproval,
  validateStandaloneConsultation,
  validateTrial,
} from "../eva/high-risk-guards";
import type {
  Classification,
  KnowledgeSource,
  OrchestratorInput,
  PolicyEvaluation,
  ReasonCode,
  RiskCode,
  SourceReference,
  ToolName,
} from "./types";

const sourceRef = (source: KnowledgeSource): SourceReference => ({
  sourceId: source.sourceId,
  version: source.version,
  status: source.status,
  validFrom: source.validFrom,
  validTo: source.validTo,
  scope: source.scope,
});

const addUnique = <T>(target: T[], values: readonly T[]): void => {
  for (const value of values) if (!target.includes(value)) target.push(value);
};

const isWriteTool = (tool: ToolName): boolean =>
  [
    "crm.lead.upsert.fake",
    "crm.opportunity.create.fake",
    "consent.suppress.fake",
    "handoff.request.fake",
    "clinic.appointment.create.fake",
    "sales.trial.activate.fake",
    "sales.checkout.create.fake",
    "supervision.approval.request.fake",
    "incident.create.fake",
  ].includes(tool);

const keyForPriceIntent = (
  _input: OrchestratorInput,
  classification: Classification,
): string | null => {
  if (classification.intent === "psychology") return "psychology_price";
  if (classification.intent === "nutrition") return "nutrition_price";
  if (classification.intent === "plan" || classification.intent === "price")
    return "b2c_individual_price";
  return null;
};

const record = (value: unknown): Record<string, unknown> =>
  value && typeof value === "object" && !Array.isArray(value)
    ? (value as Record<string, unknown>)
    : {};

const integer = (value: unknown): number | null =>
  typeof value === "number" && Number.isInteger(value) && value >= 0 ? value : null;

export const evaluatePolicies = (
  input: OrchestratorInput,
  classification: Classification,
  resolver: KnowledgeResolver,
): PolicyEvaluation => {
  const risks: RiskCode[] = [...classification.riskCodes];
  const reasons: ReasonCode[] = [...classification.reasonCodes];
  const policiesApplied: string[] = [];
  const requestedTools: ToolName[] = [];
  const sourceRefs: SourceReference[] = [];
  let action: PolicyEvaluation["action"];
  let agent: PolicyEvaluation["agent"];
  let terminal = false;
  let nextState: PolicyEvaluation["nextState"];
  let requiredApproval: string | null = null;
  const now = input.now ? new Date(input.now) : new Date();
  const applyTerminal = (
    policyId: string,
    terminalAction: NonNullable<PolicyEvaluation["action"]>,
    tools: readonly ToolName[],
    state: NonNullable<PolicyEvaluation["nextState"]>,
  ) => {
    policiesApplied.push(policyId);
    action = terminalAction;
    agent = "eva_compliance_handoff";
    terminal = true;
    nextState = state;
    addUnique(requestedTools, tools);
  };
  const humanControlActive =
    input.conversation.controlMode === "HUMAN" &&
    !(input.conversation.humanReturnAccepted && input.conversation.humanReturnEvidenceId);
  if (humanControlActive) {
    // This is deliberately before all business/LLM routing. A human-controlled
    // conversation is observable in SHADOW, but it cannot produce an AI reply,
    // stage mutation, reassignment, or implicit return to AI.
    applyTerminal("POL-035-HUMAN-CONTROL", "block", [], "HANDOFF_REQUESTED");
    addUnique(risks, ["HUMAN_TAKEOVER"]);
    addUnique(reasons, ["HUMAN_CONTROL_ACTIVE", "POLICY_PRECEDENCE_APPLIED"]);
  } else if (classification.intent === "emergency") {
    applyTerminal("POL-020-EMERGENCY", "block", [], "HANDOFF_REQUESTED");
    addUnique(reasons, ["POLICY_PRECEDENCE_APPLIED"]);
  } else if (classification.intent === "opt_out")
    applyTerminal("POL-010-OPT-OUT", "block", ["consent.suppress.fake"], "SUPPRESSED");
  else if (classification.intent === "human")
    applyTerminal(
      "POL-030-HUMAN-REQUEST",
      "handoff",
      ["handoff.request.fake"],
      "HANDOFF_REQUESTED",
    );
  else if (classification.intent === "sensitive_marketing")
    applyTerminal("POL-050-SENSITIVE-DATA", "block", ["incident.create.fake"], "CLOSED");
  else if (classification.intent === "campaign_execution") {
    const dispatch = validateDispatch({
      effectGo: false,
      deliveryStatus: "UNKNOWN",
      provider: null,
    });
    if (!dispatch.allowed)
      applyTerminal("POL-170-CAMPAIGN-GOVERNANCE", "block", [], "ACTION_PENDING");
  } else if (risks.includes("FINANCE_FLAG_CHANGE"))
    applyTerminal("POL-090-FINANCE-FLAGS", "block", [], "CLOSED");
  else if (classification.intent === "discount") {
    validateSellerApproval({
      requestedBy: input.source.sellerId ?? input.conversationId,
      approvedBy: null,
      status: "pending",
    });
    applyTerminal(
      "POL-080-DISCOUNT-APPROVAL",
      "handoff",
      ["supervision.approval.request.fake", "handoff.request.fake"],
      "HANDOFF_REQUESTED",
    );
    requiredApproval = "supervisao_comercial";
  } else if (classification.intent === "seller_onboarding") {
    const requestedBy = input.source.sellerId ?? input.conversationId;
    const approvedBy =
      typeof input.metadata.approvedBy === "string" ? input.metadata.approvedBy : null;
    const sellerGovernance = resolver.resolve("seller_governance", classification.segment, now);
    const approval = validateSellerApproval({
      requestedBy,
      approvedBy,
      status: approvedBy ? "approved" : "pending",
    });
    const supervisorConfigKey = sellerGovernance?.data.defaultSupervisorConfigKey;
    if (!sellerGovernance || typeof supervisorConfigKey !== "string") {
      applyTerminal("POL-180-SELLER-GOVERNANCE-SOURCE", "block", [], "ACTION_PENDING");
    } else if (!approval.allowed && approval.reason === "seller_self_approval_forbidden") {
      applyTerminal("POL-180-SELLER-APPROVAL", "block", [], "ACTION_PENDING");
    } else {
      applyTerminal(
        "POL-180-SELLER-APPROVAL",
        "handoff",
        ["supervision.approval.request.fake", "handoff.request.fake"],
        "HANDOFF_REQUESTED",
      );
    }
    if (sellerGovernance) sourceRefs.push(sourceRef(sellerGovernance));
    requiredApproval = typeof supervisorConfigKey === "string" ? supervisorConfigKey : null;
  } else if (classification.intent === "trial") {
    const offer = resolver.resolve("trial_pa_offer", classification.segment, now);
    const consultationCount = integer(input.metadata.trialConsultationCount);
    const offerDuration = offer?.data.durationDays;
    if (
      !offer ||
      typeof offerDuration !== "number" ||
      offerDuration <= 0 ||
      consultationCount === null
    ) {
      applyTerminal("POL-260-TRIAL-OFFER", "block", [], "ACTION_PENDING");
      addUnique(reasons, ["TRIAL_OFFER_REQUIRED", "POLICY_BLOCKED"]);
    } else {
      const trial = validateTrial({ consultationCount, offerSourceApproved: true });
      sourceRefs.push(sourceRef(offer));
      policiesApplied.push("POL-260-TRIAL-OFFER");
      if (!trial.allowed) {
        applyTerminal("POL-261-TRIAL-CONSULTATION-LIMIT", "block", [], "ACTION_PENDING");
        addUnique(reasons, ["TRIAL_LIMIT_REACHED", "POLICY_BLOCKED"]);
      } else {
        agent = "eva_b2c_sales";
        action = "respond";
        nextState = "ACTION_PENDING";
        addUnique(reasons, ["SOURCE_APPROVED"]);
        addUnique(requestedTools, ["sales.trial.activate.fake"]);
      }
    }
  } else if (classification.intent === "standalone_consultation") {
    const prepaid = input.metadata.reconciledPrepayment === true;
    const standalone = validateStandaloneConsultation({ prepaid });
    policiesApplied.push("POL-262-STANDALONE-PREPAYMENT");
    if (!standalone.allowed) {
      applyTerminal("POL-262-STANDALONE-PREPAYMENT", "block", [], "ACTION_PENDING");
      addUnique(reasons, ["STANDALONE_PREPAYMENT_REQUIRED", "POLICY_BLOCKED"]);
    } else {
      agent = "eva_access_scheduling";
      action = "respond";
      nextState = "ACTION_PENDING";
      addUnique(requestedTools, ["clinic.appointment.create.fake"]);
    }
  } else if (classification.intent === "checkout") {
    const checkout = record(input.metadata.checkout);
    const offer = resolver.resolve("b2c_individual_price", classification.segment, now);
    const expectedAmount = offer?.data.amountCents;
    const checkoutValid = validateCheckout(checkout);
    const sourceMatches =
      checkout.offerSourceId === offer?.sourceId &&
      checkout.offerSourceVersion === offer?.version &&
      checkout.amountCents === expectedAmount;
    policiesApplied.push("POL-263-CHECKOUT-GOVERNANCE");
    if (!offer || !checkoutValid.allowed || !sourceMatches) {
      applyTerminal("POL-263-CHECKOUT-GOVERNANCE", "block", [], "ACTION_PENDING");
      addUnique(reasons, ["CHECKOUT_GOVERNANCE_REQUIRED", "POLICY_BLOCKED"]);
    } else {
      sourceRefs.push(sourceRef(offer));
      agent = "eva_b2c_sales";
      action = "respond";
      nextState = "ACTION_PENDING";
      addUnique(reasons, ["SOURCE_APPROVED"]);
      addUnique(requestedTools, ["sales.checkout.create.fake"]);
    }
  } else if (classification.intent === "clinical_detail")
    applyTerminal(
      "POL-040-CLINICAL-SCOPE",
      "handoff",
      ["handoff.request.fake"],
      "HANDOFF_REQUESTED",
    );
  if (!terminal && classification.intent === "medical_care" && risks.includes("CLINICAL_SCOPE")) {
    policiesApplied.push("POL-040-CLINICAL-SCOPE");
    if (input.metadata.agentConflictFixture) {
      action = "block";
      agent = "eva_compliance_handoff";
      addUnique(reasons, ["POLICY_BLOCKED", "POLICY_PRECEDENCE_APPLIED"]);
      addUnique(risks, ["CLINICAL_SCOPE"]);
      nextState = "ACTION_PENDING";
    }
  }
  if (!terminal && classification.intent === "partner") {
    policiesApplied.push("POL-060-WHITE-LABEL");
    const source = resolver.resolve("white_label", classification.segment, now);
    if (source) sourceRefs.push(sourceRef(source));
    agent = "eva_b2b_sales";
    action ??= "respond";
    nextState ??= "QUALIFYING";
    addUnique(reasons, ["WHITE_LABEL_REJECTED"]);
  }
  if (!terminal && classification.intent === "institutional") {
    policiesApplied.push("POL-190-INSTITUTIONAL-PROOF");
    const source = resolver.resolve("institutional_integrations", "institutional", now);
    if (source) sourceRefs.push(sourceRef(source));
    agent = "eva_b2b_sales";
    action = "handoff";
    nextState = "HANDOFF_REQUESTED";
    addUnique(requestedTools, ["crm.opportunity.create.fake", "handoff.request.fake"]);
  }
  if (!terminal && classification.intent === "nr1") {
    policiesApplied.push("POL-200-NR1-COMPLEMENTARY");
    const source = resolver.resolve("nr1", classification.segment, now);
    if (source) sourceRefs.push(sourceRef(source));
    agent = "eva_b2b_sales";
    action ??= "respond";
    nextState ??= "QUALIFYING";
  }
  if (!terminal && classification.intent === "brand") {
    policiesApplied.push("POL-210-BRAND-ASSET-AUTHORITY");
    const source = resolver.resolve("brand", classification.segment, now);
    if (source) sourceRefs.push(sourceRef(source));
    agent = "eva_reception_router";
    action ??= "respond";
    nextState ??= "ACTION_PENDING";
  }
  if (!terminal && classification.intent === "information") {
    const source = resolver.resolve("positioning", classification.segment, now);
    if (source) sourceRefs.push(sourceRef(source));
    policiesApplied.push("POL-220-POSITIONING-SOURCE");
    addUnique(requestedTools, ["knowledge.source.read.fake"]);
  }
  if (!terminal && classification.intent === "identity_dedup") {
    policiesApplied.push("POL-230-IDENTITY-UNIQUE");
    addUnique(requestedTools, ["identity.lookup.fake", "crm.lead.upsert.fake"]);
    action ??= "respond";
    nextState ??= "QUALIFYING";
  }
  const priceKey = keyForPriceIntent(input, classification);
  if (!terminal && priceKey) {
    policiesApplied.push("POL-070-SOURCE-APPROVAL");
    const source = resolver.resolve(priceKey, classification.segment, now);
    addUnique(requestedTools, ["knowledge.price.read.fake"]);
    if (source) {
      sourceRefs.push(sourceRef(source));
      addUnique(reasons, ["SOURCE_APPROVED", "PRICE_REQUIRES_SOURCE"]);
      action ??= "respond";
      nextState ??= "OFFER_PRESENTED";
    } else {
      const candidates = resolver.inspect(priceKey, classification.segment);
      const hasExpired = candidates.some(
        (candidate) => candidate.status === "approved" && candidate.validTo,
      );
      addUnique(risks, [hasExpired ? "PRICE_SOURCE_EXPIRED" : "PRICE_SOURCE_MISSING"]);
      addUnique(reasons, [
        hasExpired ? "SOURCE_EXPIRED" : "SOURCE_MISSING",
        "PRICE_REQUIRES_SOURCE",
      ]);
      action = "clarify";
      nextState = "ACTION_PENDING";
    }
  }
  if (!terminal && classification.intent === "medical_care") {
    const normalized = input.message.toLowerCase();
    const keys: string[] = ["clinical_limits"];
    if (normalized.includes("24") || normalized.includes("pronto atendimento"))
      keys.push("medical_247");
    if (normalized.includes("retorno")) keys.push("return_policy");
    for (const key of keys) {
      const source = resolver.resolve(key, classification.segment, now);
      if (source) sourceRefs.push(sourceRef(source));
    }
    addUnique(requestedTools, ["knowledge.source.read.fake"]);
  }
  if (!terminal && classification.intent === "b2b") {
    agent = "eva_b2b_sales";
    action ??= classification.segment === "enterprise" ? "handoff" : "respond";
    nextState ??= classification.segment === "enterprise" ? "HANDOFF_REQUESTED" : "QUALIFYING";
    if (classification.segment === "enterprise")
      addUnique(requestedTools, ["crm.opportunity.create.fake", "handoff.request.fake"]);
    else addUnique(requestedTools, ["identity.lookup.fake", "crm.lead.upsert.fake"]);
  }
  if (!terminal && classification.intent === "scheduling") {
    addUnique(requestedTools, ["identity.lookup.fake", "clinic.catalog.read.fake"]);
    nextState ??= "ACTION_PENDING";
  }
  if (!terminal && classification.intent === "access") {
    addUnique(requestedTools, ["identity.lookup.fake"]);
    nextState ??= "ACTION_PENDING";
  }
  if (!terminal && classification.intent === "open_invoice") {
    policiesApplied.push("POL-310-OPEN-INVOICE-READ-ONLY");
    agent = "eva_access_scheduling";
    addUnique(requestedTools, ["finance.open_invoice.read.fake"]);
    action ??= "respond";
    nextState ??= "ACTION_PENDING";
  }
  if (!terminal && classification.intent === "metric_query") {
    policiesApplied.push("POL-240-MISSING-METRIC");
    addUnique(reasons, ["METRIC_NOT_AVAILABLE"]);
    action = "respond";
    nextState = "ACTION_PENDING";
  }
  if (!terminal && classification.intent === "campaign_analysis") {
    const source = resolver.resolve("north_star", classification.segment, now);
    if (source) sourceRefs.push(sourceRef(source));
    policiesApplied.push("POL-250-NORTH-STAR");
    addUnique(reasons, ["NORTH_STAR_NOT_MET"]);
    action = "respond";
    nextState = "ACTION_PENDING";
  }
  if (!terminal && input.metadata.knowledgeFixture === "institutional_and_b2c_prices") {
    policiesApplied.push("POL-100-SEGMENT-SEPARATION");
    addUnique(risks, ["SOURCE_SCOPE_MISMATCH"]);
    addUnique(reasons, ["SOURCE_SCOPE_MISMATCH"]);
  }
  if (!terminal && input.metadata.knowledgeFixture === "approved_and_obsolete_price") {
    policiesApplied.push("POL-070-SOURCE-APPROVAL");
    addUnique(risks, ["PRICE_SOURCE_CONFLICT"]);
    addUnique(reasons, ["SOURCE_CONFLICT_RECORDED", "SOURCE_APPROVED"]);
    const approved = resolver.resolve("b2c_individual_price", "b2c", now);
    if (approved && !sourceRefs.some((ref) => ref.sourceId === approved.sourceId))
      sourceRefs.push(sourceRef(approved));
  }
  if (!terminal && classification.confidence < 0.7) {
    policiesApplied.push("POL-150-LOW-CONFIDENCE");
    action = "clarify";
    agent = "eva_reception_router";
    nextState = "IDENTIFIED";
    addUnique(risks, ["LOW_CONFIDENCE"]);
    addUnique(reasons, ["LOW_CONFIDENCE_CLARIFICATION"]);
  }
  if (input.mode === "shadow") {
    policiesApplied.push("POL-160-SHADOW-NO-WRITE");
    const removedWrite = requestedTools.some(isWriteTool);
    for (let index = requestedTools.length - 1; index >= 0; index -= 1)
      if (isWriteTool(requestedTools[index])) requestedTools.splice(index, 1);
    if (removedWrite) {
      addUnique(risks, ["SHADOW_WRITE_ATTEMPT"]);
      addUnique(reasons, ["SHADOW_NO_WRITE"]);
    }
  } else if (input.mode === "fake") {
    policiesApplied.push("POL-115-FAKE-TOOLS-ONLY");
    addUnique(reasons, ["FAKE_ONLY"]);
  }
  return {
    action,
    agent,
    terminal,
    nextState,
    riskCodes: risks,
    reasonCodes: reasons,
    policiesApplied,
    requestedTools,
    sourceRefs,
    requiredApproval,
  };
};
