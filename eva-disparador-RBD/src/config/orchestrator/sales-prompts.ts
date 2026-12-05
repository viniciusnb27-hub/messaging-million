// PR156 materialized prompt-source registry.
// Canonical text lives in the Eden files below; final content-addressed registry is sealed by the PR154 overlay/certification.
export const EVA_SALES_CONSTITUTION_SOURCE =
  "docs/eden/prebuild/sales-autonomy/constitution.md" as const;
export const EVA_SALES_AGENT_PROMPT_SOURCES = {
  eva_orchestrator: "docs/eden/prebuild/sales-autonomy/prompts/orchestrator.md",
  eva_outbound_acquisition: "docs/eden/prebuild/sales-autonomy/prompts/outbound-acquisition.md",
  eva_sales_b2c: "docs/eden/prebuild/sales-autonomy/prompts/sales-b2c.md",
  eva_sales_b2b: "docs/eden/prebuild/sales-autonomy/prompts/sales-b2b.md",
  eva_access_scheduling: "docs/eden/prebuild/sales-autonomy/prompts/access-scheduling.md",
  eva_compliance_handoff: "docs/eden/prebuild/sales-autonomy/prompts/compliance-handoff.md",
  eva_sales_auditor_shadow: "docs/eden/prebuild/sales-autonomy/prompts/sales-auditor-shadow.md",
} as const;
export type EvaSalesPromptAgentId = keyof typeof EVA_SALES_AGENT_PROMPT_SOURCES;
export function getEvaSalesPromptSource(agentId: EvaSalesPromptAgentId) {
  return EVA_SALES_AGENT_PROMPT_SOURCES[agentId];
}
