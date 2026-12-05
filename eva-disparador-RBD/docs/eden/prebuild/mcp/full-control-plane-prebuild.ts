// PREBUILD ONLY — candidate contracts/guards for EVA MCP full control plane.
// Promote by HARVEST/TINY_ADAPT into canonical runtime modules.
// External MCP access and external effects remain OFF by default.

export type McpClientStatus = "DRAFT" | "ACTIVE" | "SHADOW" | "DISABLED" | "RETIRED";
export type McpToolRisk = "READ" | "WRITE" | "EFFECT";
export type McpToolStatus = "DRAFT" | "ACTIVE" | "SHADOW" | "DISABLED" | "RETIRED";
export type McpGrantSubject = "USER" | "AGENT" | "CLIENT";
export type McpCircuitState = "CLOSED" | "OPEN" | "HALF_OPEN";

export interface McpClientRegistryEntry {
  clientId: string;
  clientType: "EVA_INTERNAL" | "CODEX" | "CHATGPT" | "ELEVENLABS" | "PARTNER_FUTURE";
  name: string;
  owner: string;
  status: McpClientStatus;
  authMethod: string;
  allowedTenants: string[];
  allowedProducts: string[];
  allowedTools: string[];
  allowedToolPacks: string[];
  privacyProfile: string;
  rateLimitPolicyId?: string;
  costBudgetPolicyId?: string;
  reviewedAt?: string;
  lastSeenAt?: string;
}

export interface McpToolRegistryEntry {
  toolId: string;
  name: string;
  version: string;
  domain: string;
  owner: string;
  status: McpToolStatus;
  riskClass: McpToolRisk;
  inputSchemaVersion: string;
  outputSchemaVersion: string;
  requiredCapabilities: string[];
  allowedProducts: string[];
  allowedTenants: string[];
  piiClassification: "NONE" | "LOW" | "PII" | "SENSITIVE" | "HEALTH";
  idempotencyRequired: boolean;
  humanApprovalRequired: boolean;
  dryRunSupported: boolean;
  timeoutMs: number;
  maxRetries: number;
  circuitPolicyId?: string;
  handlerRef: string;
  reviewedAt?: string;
}

export interface McpToolPack {
  packId: string;
  name: string;
  version: string;
  owner: string;
  status: McpToolStatus;
  toolIds: string[];
  requiredCapabilities: string[];
  allowedProducts: string[];
  allowedTenants: string[];
  supersedes?: string;
  supersededBy?: string;
  reviewedAt?: string;
}

export interface McpTemporaryGrant {
  grantId: string;
  subjectType: McpGrantSubject;
  subjectId: string;
  toolId?: string;
  packId?: string;
  capability?: string;
  empresaId?: string;
  productId?: string;
  validFrom: string;
  expiresAt: string;
  maxUses: number;
  uses: number;
  approvedBy: string;
  reasonCode: string;
  status: "ACTIVE" | "REVOKED" | "EXPIRED" | "EXHAUSTED";
  revokedAt?: string;
}

export interface McpExecutionBudget {
  maxCostPerTrace?: number;
  maxCostPerClientWindow?: number;
  maxCostPerAgentWindow?: number;
  maxCostPerTenantWindow?: number;
  maxToolCallsPerTrace: number;
  maxEffectsPerTrace: number;
  maxRuntimeMs: number;
  maxConcurrentCalls: number;
  requestsPerMinute: number;
}

export interface McpBudgetUsage {
  estimatedCostThisTrace: number;
  estimatedCostClientWindow: number;
  estimatedCostAgentWindow: number;
  estimatedCostTenantWindow: number;
  toolCallsThisTrace: number;
  effectsThisTrace: number;
  runtimeMs: number;
  concurrentCalls: number;
  requestsThisMinute: number;
}

export interface McpCircuitSnapshot {
  key: string;
  state: McpCircuitState;
  failures: number;
  openedAt?: string;
  halfOpenAt?: string;
  reasonCode?: string;
}

export interface McpInvocationRequest {
  correlationId: string;
  requestId: string;
  clientId: string;
  agentId?: string;
  agentVersion?: string;
  empresaId: string;
  productId: string;
  toolId: string;
  capabilities: string[];
  dryRun: boolean;
  now: string;
}

export type McpExplainWhy = {
  outcome: "ALLOW" | "DENY" | "DRY_RUN" | "REQUIRE_HUMAN";
  reasonCode: string;
  toolId: string;
  correlationId: string;
  policyTier?: string;
  humanActionRequired?: boolean;
};

export interface McpInvocationTrace {
  correlationId: string;
  requestId: string;
  callerId: string;
  clientType: McpClientRegistryEntry["clientType"];
  agentId?: string;
  agentVersion?: string;
  toolId: string;
  toolVersion: string;
  empresaId: string;
  productId: string;
  riskClass: McpToolRisk;
  policyOutcome?: string;
  capabilityOutcome: "ALLOW" | "DENY";
  startedAt: string;
  finishedAt?: string;
  latencyMs?: number;
  resultClass?: string;
  reasonCode?: string;
  effectId?: string;
  receiptId?: string;
  estimatedCost?: number;
  actualCost?: number;
  currency?: string;
}

export const MCP_REASON_CODES = [
  "MCP_CLIENT_DISABLED",
  "MCP_AGENT_DISABLED",
  "MCP_TOOL_DISABLED",
  "MCP_TOOL_NOT_ALLOWED",
  "MCP_CAPABILITY_MISSING",
  "MCP_TENANT_DENIED",
  "MCP_PRODUCT_DENIED",
  "MCP_POLICY_DENIED",
  "MCP_PRIVACY_DENIED",
  "MCP_CUSTOMER_OPTOUT",
  "MCP_TEMP_GRANT_REQUIRED",
  "MCP_TEMP_GRANT_EXPIRED",
  "MCP_RATE_LIMITED",
  "MCP_COST_BUDGET_EXCEEDED",
  "MCP_CIRCUIT_OPEN",
  "MCP_DEADLINE_EXCEEDED",
  "MCP_DRY_RUN_UNSUPPORTED",
  "MCP_EXTERNAL_EFFECTS_DISABLED",
  "MCP_DATA_QUALITY_GAP",
  "MCP_STOP_REQUIRED",
  "MCP_ALLOWED",
  "MCP_DRY_RUN",
] as const;

function inScope(allowlist: readonly string[], value: string): boolean {
  return allowlist.length === 0 || allowlist.includes(value);
}

function deny(req: McpInvocationRequest, reasonCode: string): McpExplainWhy {
  return { outcome: "DENY", reasonCode, toolId: req.toolId, correlationId: req.correlationId };
}

export function grantIsUsable(grant: McpTemporaryGrant, req: McpInvocationRequest): boolean {
  if (grant.status !== "ACTIVE") return false;
  const now = Date.parse(req.now);
  if (!Number.isFinite(now)) return false;
  if (now < Date.parse(grant.validFrom) || now >= Date.parse(grant.expiresAt)) return false;
  if (grant.maxUses >= 0 && grant.uses >= grant.maxUses) return false;
  if (grant.empresaId && grant.empresaId !== req.empresaId) return false;
  if (grant.productId && grant.productId !== req.productId) return false;
  if (grant.toolId && grant.toolId !== req.toolId) return false;
  return grant.subjectId === req.clientId || grant.subjectId === req.agentId;
}

export function budgetAllows(budget: McpExecutionBudget, usage: McpBudgetUsage): boolean {
  if (budget.maxCostPerTrace != null && usage.estimatedCostThisTrace > budget.maxCostPerTrace)
    return false;
  if (
    budget.maxCostPerClientWindow != null &&
    usage.estimatedCostClientWindow > budget.maxCostPerClientWindow
  )
    return false;
  if (
    budget.maxCostPerAgentWindow != null &&
    usage.estimatedCostAgentWindow > budget.maxCostPerAgentWindow
  )
    return false;
  if (
    budget.maxCostPerTenantWindow != null &&
    usage.estimatedCostTenantWindow > budget.maxCostPerTenantWindow
  )
    return false;
  if (usage.toolCallsThisTrace >= budget.maxToolCallsPerTrace) return false;
  if (usage.effectsThisTrace >= budget.maxEffectsPerTrace && budget.maxEffectsPerTrace >= 0)
    return false;
  if (usage.runtimeMs >= budget.maxRuntimeMs) return false;
  if (usage.concurrentCalls >= budget.maxConcurrentCalls) return false;
  if (usage.requestsThisMinute >= budget.requestsPerMinute) return false;
  return true;
}

export function evaluateMcpPreflight(args: {
  client: McpClientRegistryEntry;
  tool: McpToolRegistryEntry;
  req: McpInvocationRequest;
  agentStatus?: "ACTIVE" | "SHADOW" | "DISABLED" | "RETIRED";
  agentAllowedTools?: string[];
  packToolIds?: string[];
  temporaryGrant?: McpTemporaryGrant;
  temporaryGrantRequired?: boolean;
  externalEffectsEnabled: boolean;
  capacityState?: "NORMAL" | "WARNING" | "THROTTLE" | "STOP_RECOMMENDED" | "STOP_REQUIRED";
  circuit?: McpCircuitSnapshot;
  budget?: McpExecutionBudget;
  budgetUsage?: McpBudgetUsage;
}): McpExplainWhy {
  const { client, tool, req } = args;
  if (client.status !== "ACTIVE" && client.status !== "SHADOW")
    return deny(req, "MCP_CLIENT_DISABLED");
  if (args.agentStatus === "DISABLED" || args.agentStatus === "RETIRED")
    return deny(req, "MCP_AGENT_DISABLED");
  if (tool.status !== "ACTIVE" && tool.status !== "SHADOW") return deny(req, "MCP_TOOL_DISABLED");
  if (
    !inScope(client.allowedTenants, req.empresaId) ||
    !inScope(tool.allowedTenants, req.empresaId)
  )
    return deny(req, "MCP_TENANT_DENIED");
  if (
    !inScope(client.allowedProducts, req.productId) ||
    !inScope(tool.allowedProducts, req.productId)
  )
    return deny(req, "MCP_PRODUCT_DENIED");

  const clientToolAllowed =
    client.allowedTools.includes(req.toolId) || (args.packToolIds ?? []).includes(req.toolId);
  if (!clientToolAllowed) return deny(req, "MCP_TOOL_NOT_ALLOWED");
  if (args.agentAllowedTools && !args.agentAllowedTools.includes(req.toolId))
    return deny(req, "MCP_TOOL_NOT_ALLOWED");
  if (!tool.requiredCapabilities.every((cap) => req.capabilities.includes(cap)))
    return deny(req, "MCP_CAPABILITY_MISSING");

  if (
    args.temporaryGrantRequired &&
    (!args.temporaryGrant || !grantIsUsable(args.temporaryGrant, req))
  ) {
    return deny(req, args.temporaryGrant ? "MCP_TEMP_GRANT_EXPIRED" : "MCP_TEMP_GRANT_REQUIRED");
  }
  if (args.capacityState === "STOP_REQUIRED") return deny(req, "MCP_STOP_REQUIRED");
  if (args.circuit?.state === "OPEN") return deny(req, "MCP_CIRCUIT_OPEN");
  if (args.budget && args.budgetUsage && !budgetAllows(args.budget, args.budgetUsage)) {
    if (
      args.budgetUsage.requestsThisMinute >= args.budget.requestsPerMinute ||
      args.budgetUsage.concurrentCalls >= args.budget.maxConcurrentCalls
    )
      return deny(req, "MCP_RATE_LIMITED");
    return deny(req, "MCP_COST_BUDGET_EXCEEDED");
  }
  if (tool.riskClass === "EFFECT" && !args.externalEffectsEnabled)
    return deny(req, "MCP_EXTERNAL_EFFECTS_DISABLED");
  if (req.dryRun && !tool.dryRunSupported) return deny(req, "MCP_DRY_RUN_UNSUPPORTED");
  if (tool.humanApprovalRequired && !req.dryRun)
    return {
      outcome: "REQUIRE_HUMAN",
      reasonCode: "MCP_TEMP_GRANT_REQUIRED",
      toolId: req.toolId,
      correlationId: req.correlationId,
      humanActionRequired: true,
    };

  return {
    outcome: req.dryRun ? "DRY_RUN" : "ALLOW",
    reasonCode: req.dryRun ? "MCP_DRY_RUN" : "MCP_ALLOWED",
    toolId: req.toolId,
    correlationId: req.correlationId,
  };
}

export function minimizePayload(
  payload: Record<string, unknown>,
  allowedKeys: readonly string[],
): Record<string, unknown> {
  const out: Record<string, unknown> = {};
  for (const key of allowedKeys)
    if (Object.prototype.hasOwnProperty.call(payload, key)) out[key] = payload[key];
  return out;
}

export const DEFAULT_MCP_BUDGET: McpExecutionBudget = {
  maxCostPerTrace: 0,
  maxToolCallsPerTrace: 20,
  maxEffectsPerTrace: 0,
  maxRuntimeMs: 30_000,
  maxConcurrentCalls: 4,
  requestsPerMinute: 60,
};

export const DEFAULT_TOOL_PACKS = [
  "PACK_EDEN_READ",
  "PACK_SELLER_READ",
  "PACK_SELLER_OPERATIONAL",
  "PACK_SUPERVISOR",
  "PACK_CRM_MANAGER",
  "PACK_FINANCE_READ",
  "PACK_FINANCE_ADMIN",
  "PACK_C_LEVEL_READ",
  "PACK_ORCHESTRA",
  "PACK_ELEVENLABS_SALES",
] as const;

export const EXTERNAL_MCP_DEFAULTS = {
  codex: false,
  chatgpt: false,
  elevenlabs: false,
  partner: false,
  externalEffects: false,
} as const;
