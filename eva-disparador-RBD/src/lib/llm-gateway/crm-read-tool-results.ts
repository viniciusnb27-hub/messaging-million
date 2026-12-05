import { LLM_MCP_READ_TOOL_NAMES, type LlmMcpReadToolName } from "./mcp-read-contract";

export type CrmReadToolResult = {
  tool: Extract<LlmMcpReadToolName, `crm_${string}`>;
  empresaId: string;
  status: "AVAILABLE" | "UNAVAILABLE" | "EMPTY";
  source: string;
  freshness: string | null;
  data: Record<string, unknown>;
  readOnly: true;
  externalEffects: false;
  piiMode: "DENY" | "MINIMIZE";
};

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;
const ISO = /^\d{4}-\d{2}-\d{2}T/;
const CRM_TOOLS: Set<string> = new Set(
  LLM_MCP_READ_TOOL_NAMES.filter((name) => name.startsWith("crm_")),
);
const COMMON = new Set([
  "id",
  "leadId",
  "customerId",
  "conversationId",
  "campaignId",
  "agentId",
  "ownerId",
  "empresaId",
  "count",
  "total",
  "sent",
  "remaining",
  "responses",
  "closedClients",
  "priority",
  "confidence",
  "deadline",
  "state",
  "stage",
  "status",
  "available",
  "origin",
  "source",
  "freshness",
]);
const TOOL_KEYS: Record<string, Set<string>> = {
  crm_control_tower: new Set([
    ...COMMON,
    "leads",
    "deliveries",
    "handoffs",
    "checkouts",
    "journeys",
    "metrics",
  ]),
  crm_customer360_minimized: new Set([
    ...COMMON,
    "pipelineStage",
    "sellerId",
    "lastEventAt",
    "currentMoment",
  ]),
  crm_delivery_summary: new Set([...COMMON, "delivered", "failed", "pending", "events"]),
  crm_handoff_summary: new Set([...COMMON, "queued", "active", "completed", "jobs"]),
  crm_checkout_summary: new Set([...COMMON, "started", "paid", "activated", "abandoned"]),
  crm_journey_summary: new Set([...COMMON, "active", "completed", "paused", "journeys"]),
};
const FORBIDDEN =
  /(?:name|email|phone|mobile|message|content|body|text|prompt|address|cpf|cnpj|token|secret|password|price|amount|paymentMethod|clinical|audio|media)/i;

function safeValue(value: unknown, key: string, tool: string): unknown {
  if (FORBIDDEN.test(key)) throw new Error("LLM_MCP_RESULT_PII_FORBIDDEN");
  if (value === null || typeof value === "boolean" || typeof value === "number") return value;
  if (typeof value === "string") {
    if (key.endsWith("Id") || key === "id" || key === "empresaId") {
      if (!UUID.test(value)) throw new Error("LLM_MCP_RESULT_ID_INVALID");
      return value;
    }
    if (key.toLowerCase().endsWith("at") || key === "freshness" || key === "deadline") {
      if (!ISO.test(value)) throw new Error("LLM_MCP_RESULT_TIMESTAMP_INVALID");
      return value;
    }
    if (value.length > 120) throw new Error("LLM_MCP_RESULT_STRING_TOO_LONG");
    return value;
  }
  if (Array.isArray(value)) return value.map((item) => safeValue(item, key, tool));
  if (typeof value === "object") {
    const result: Record<string, unknown> = {};
    for (const [childKey, childValue] of Object.entries(value))
      result[childKey] = safeValue(childValue, childKey, tool);
    return result;
  }
  throw new Error("LLM_MCP_RESULT_VALUE_INVALID");
}

export function validateCrmReadToolResult(input: unknown): CrmReadToolResult {
  if (!input || typeof input !== "object" || Array.isArray(input))
    throw new Error("LLM_MCP_RESULT_INVALID");
  const value = input as Record<string, unknown>;
  const tool = typeof value.tool === "string" ? value.tool : "";
  if (!CRM_TOOLS.has(tool) || !TOOL_KEYS[tool]) throw new Error("LLM_MCP_RESULT_TOOL_INVALID");
  const crmTool = tool as CrmReadToolResult["tool"];
  if (typeof value.empresaId !== "string" || !UUID.test(value.empresaId))
    throw new Error("LLM_MCP_RESULT_TENANT_INVALID");
  if (value.readOnly !== true || value.externalEffects !== false)
    throw new Error("LLM_MCP_RESULT_EFFECTS_FORBIDDEN");
  if (value.piiMode !== "DENY" && value.piiMode !== "MINIMIZE")
    throw new Error("LLM_MCP_RESULT_PII_MODE_INVALID");
  if (typeof value.source !== "string" || !value.source || value.source.length > 120)
    throw new Error("LLM_MCP_RESULT_SOURCE_INVALID");
  if (
    value.freshness !== null &&
    (typeof value.freshness !== "string" || !ISO.test(value.freshness))
  )
    throw new Error("LLM_MCP_RESULT_FRESHNESS_INVALID");
  if (value.status !== "AVAILABLE" && value.status !== "UNAVAILABLE" && value.status !== "EMPTY")
    throw new Error("LLM_MCP_RESULT_STATUS_INVALID");
  if (!value.data || typeof value.data !== "object" || Array.isArray(value.data))
    throw new Error("LLM_MCP_RESULT_DATA_INVALID");
  const data: Record<string, unknown> = {};
  for (const [key, child] of Object.entries(value.data as Record<string, unknown>)) {
    if (!TOOL_KEYS[crmTool].has(key)) throw new Error("LLM_MCP_RESULT_FIELD_FORBIDDEN");
    data[key] = safeValue(child, key, tool);
  }
  return {
    tool: crmTool,
    empresaId: value.empresaId,
    status: value.status as CrmReadToolResult["status"],
    source: value.source,
    freshness: value.freshness as string | null,
    data,
    readOnly: true,
    externalEffects: false,
    piiMode: value.piiMode as CrmReadToolResult["piiMode"],
  };
}
