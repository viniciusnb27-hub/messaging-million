import { evaluateRuntimeMessageInShadow, type RuntimeConversationSnapshot } from "./shadow-hook";
import {
  SALES_AGENT_CATALOG,
  SALES_AGENT_IDS,
  routeSalesIntent,
  validateSalesAutonomyCatalog,
  type SalesAgentId,
  type SalesContextEnvelope,
  type SalesIntent,
} from "./sales-autonomy";

export const M0_TO_CANONICAL_AGENT: Readonly<Record<string, SalesAgentId>> = {
  eva_reception_router: "eva_orchestrator",
  eva_b2c_sales: "eva_sales_b2c",
  eva_b2b_sales: "eva_sales_b2b",
  eva_access_scheduling: "eva_access_scheduling",
  eva_compliance_handoff: "eva_compliance_handoff",
  legacy_specialist: "legacy_sales_monolith_v1",
};

export type CanonicalSalesShadowInput = RuntimeConversationSnapshot & {
  inboundOrigin?: "outbound" | "inbound" | "internal";
  canonicalIntent?: SalesIntent;
  customerKind?: SalesContextEnvelope["customerKind"];
};

export type CanonicalSalesShadowOutput = {
  shouldAffectLegacyFlow: false;
  selectedAgent: SalesAgentId;
  legacySelectedAgent: string;
  auditorAgent: "eva_sales_auditor_shadow";
  auditorCustomerEffect: false;
  traceId: string;
  intent: string;
  reasonCodes: string[];
  riskCodes: string[];
  requestedTools: string[];
};

function inferCanonicalIntent(input: CanonicalSalesShadowInput, legacyIntent: string): SalesIntent {
  if (input.canonicalIntent) return input.canonicalIntent;
  const map: Record<string, SalesIntent> = {
    price: "price",
    plan: input.customerKind === "b2b" ? "b2b_purchase" : "b2c_purchase",
    b2b: "b2b_purchase",
    institutional: "b2b_purchase",
    nr1: "b2b_purchase",
    access: "access",
    scheduling: "scheduling",
    human: "human",
    opt_out: "opt_out",
    emergency: "emergency",
    discount: "discount",
    clinical_detail: "clinical_detail",
    unknown: "unknown",
  };
  if (input.inboundOrigin === "outbound" && legacyIntent === "unknown") return "outbound_reply";
  return map[legacyIntent] ?? "unknown";
}

export function evaluateCanonicalSalesShadow(
  input: CanonicalSalesShadowInput,
): CanonicalSalesShadowOutput {
  validateSalesAutonomyCatalog();
  const legacy = evaluateRuntimeMessageInShadow(input);
  const canonicalIntent = inferCanonicalIntent(input, legacy.intent);
  const mappedLegacyAgent =
    M0_TO_CANONICAL_AGENT[legacy.selectedAgent] ?? "legacy_sales_monolith_v1";
  const selectedAgent = routeSalesIntent({
    intent: canonicalIntent,
    customerKind:
      input.customerKind ??
      (legacy.segment === "existing_patient"
        ? "existing_patient"
        : legacy.segment === "b2c" || legacy.segment === "mei_personal"
          ? "b2c"
          : legacy.segment === "unknown"
            ? "unknown"
            : "b2b"),
    inboundOrigin: input.inboundOrigin ?? "inbound",
    currentAgentId: mappedLegacyAgent,
    enabledAgents: SALES_AGENT_IDS,
  });

  const definition = SALES_AGENT_CATALOG.find((agent) => agent.id === selectedAgent);
  if (!definition) throw new Error(`canonical_sales_agent_missing:${selectedAgent}`);

  return {
    shouldAffectLegacyFlow: false,
    selectedAgent,
    legacySelectedAgent: legacy.selectedAgent,
    auditorAgent: "eva_sales_auditor_shadow",
    auditorCustomerEffect: false,
    traceId: legacy.traceId,
    intent: canonicalIntent,
    reasonCodes: [...legacy.reasonCodes, "CANONICAL_SALES_ALIAS_APPLIED"],
    riskCodes: legacy.riskCodes,
    requestedTools: legacy.requestedTools,
  };
}
