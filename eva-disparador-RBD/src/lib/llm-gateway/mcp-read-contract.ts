import { redactChatContent } from "./structured-output";

export const LLM_MCP_READ_TOOL_NAMES = [
  "crm_control_tower",
  "crm_customer360_minimized",
  "crm_delivery_summary",
  "crm_handoff_summary",
  "crm_checkout_summary",
  "crm_journey_summary",
  "eden_rules",
] as const;

export type LlmMcpReadToolName = (typeof LLM_MCP_READ_TOOL_NAMES)[number];

export type LlmMcpReadRequest = {
  tool: LlmMcpReadToolName;
  empresaId: string;
  arguments: Record<string, unknown>;
  readOnly: true;
  externalEffects: false;
  piiMode: "DENY" | "MINIMIZE";
};

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;

function assertEmpresaId(value: string): void {
  if (!UUID.test(value)) throw new Error("LLM_MCP_EMPRESA_ID_INVALID");
}

function boundedInteger(value: unknown, fallback: number, maximum: number): number {
  const resolved = value === undefined ? fallback : value;
  if (!Number.isInteger(resolved) || (resolved as number) < 1 || (resolved as number) > maximum) {
    throw new Error("LLM_MCP_LIMIT_INVALID");
  }
  return resolved as number;
}

function asRecord(value: unknown): Record<string, unknown> {
  if (!value || typeof value !== "object" || Array.isArray(value)) {
    throw new Error("LLM_MCP_ARGUMENTS_INVALID");
  }
  return value as Record<string, unknown>;
}

function normalizeArguments(tool: LlmMcpReadToolName, value: unknown): Record<string, unknown> {
  const args = asRecord(value);
  if (tool === "crm_control_tower") {
    return { limit: boundedInteger(args.limit, 20, 100) };
  }
  if (tool === "crm_customer360_minimized") {
    const customerId = typeof args.customerId === "string" ? args.customerId : "";
    if (!UUID.test(customerId)) throw new Error("LLM_MCP_CUSTOMER_ID_INVALID");
    return { customerId };
  }
  if (
    tool === "crm_delivery_summary" ||
    tool === "crm_handoff_summary" ||
    tool === "crm_checkout_summary" ||
    tool === "crm_journey_summary" ||
    tool === "eden_rules"
  ) {
    return { limit: boundedInteger(args.limit, 20, 100) };
  }
  throw new Error("LLM_MCP_TOOL_NOT_SUPPORTED");
}

/**
 * Pure, fail-closed contract between a future LLM gateway and EVA's existing
 * authenticated MCP server. It does not perform a network call, carry a token,
 * or expose any write/action tool to the model.
 */
export function createLlmMcpReadRequest(input: {
  tool: string;
  empresaId: string;
  arguments: unknown;
  localTenantAuthorized: boolean;
  shadowMode: boolean;
}): LlmMcpReadRequest {
  if (!input.localTenantAuthorized || !input.shadowMode) {
    throw new Error("LLM_MCP_SHADOW_AUTHORIZATION_REQUIRED");
  }
  if (!(LLM_MCP_READ_TOOL_NAMES as readonly string[]).includes(input.tool)) {
    throw new Error("LLM_MCP_TOOL_NOT_ALLOWED");
  }
  assertEmpresaId(input.empresaId);
  const tool = input.tool as LlmMcpReadToolName;
  return {
    tool,
    empresaId: input.empresaId,
    arguments: normalizeArguments(tool, input.arguments),
    readOnly: true,
    externalEffects: false,
    piiMode: tool === "crm_customer360_minimized" ? "MINIMIZE" : "DENY",
  };
}
