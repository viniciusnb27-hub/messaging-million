// PREBUILD ONLY — candidate tests for EVA MCP control plane.
import { describe, expect, it } from "vitest";
import {
  DEFAULT_MCP_BUDGET,
  budgetAllows,
  evaluateMcpPreflight,
  grantIsUsable,
  minimizePayload,
  type McpClientRegistryEntry,
  type McpInvocationRequest,
  type McpTemporaryGrant,
  type McpToolRegistryEntry,
} from "./full-control-plane-prebuild";

const client: McpClientRegistryEntry = {
  clientId: "eva-internal",
  clientType: "EVA_INTERNAL",
  name: "EVA internal",
  owner: "eva",
  status: "ACTIVE",
  authMethod: "internal",
  allowedTenants: ["empresa-a"],
  allowedProducts: ["MOBIMEDICAL"],
  allowedTools: ["crm.get_lead"],
  allowedToolPacks: [],
  privacyProfile: "DEFAULT_MINIMIZE",
};
const tool: McpToolRegistryEntry = {
  toolId: "crm.get_lead",
  name: "Get lead",
  version: "1",
  domain: "CRM",
  owner: "eva",
  status: "ACTIVE",
  riskClass: "READ",
  inputSchemaVersion: "1",
  outputSchemaVersion: "1",
  requiredCapabilities: ["crm.read"],
  allowedProducts: ["MOBIMEDICAL"],
  allowedTenants: ["empresa-a"],
  piiClassification: "PII",
  idempotencyRequired: false,
  humanApprovalRequired: false,
  dryRunSupported: true,
  timeoutMs: 5000,
  maxRetries: 1,
  handlerRef: "crm.get_lead",
};
const req: McpInvocationRequest = {
  correlationId: "corr-1",
  requestId: "req-1",
  clientId: "eva-internal",
  agentId: "seller-agent",
  agentVersion: "1",
  empresaId: "empresa-a",
  productId: "MOBIMEDICAL",
  toolId: "crm.get_lead",
  capabilities: ["crm.read"],
  dryRun: false,
  now: "2026-08-17T23:00:00-03:00",
};

describe("EVA MCP full control plane prebuild", () => {
  it("allows scoped read", () =>
    expect(
      evaluateMcpPreflight({
        client,
        tool,
        req,
        agentStatus: "ACTIVE",
        agentAllowedTools: ["crm.get_lead"],
        externalEffectsEnabled: false,
      }).outcome,
    ).toBe("ALLOW"));
  it("denies disabled client", () =>
    expect(
      evaluateMcpPreflight({
        client: { ...client, status: "DISABLED" },
        tool,
        req,
        externalEffectsEnabled: false,
      }).reasonCode,
    ).toBe("MCP_CLIENT_DISABLED"));
  it("denies disabled agent", () =>
    expect(
      evaluateMcpPreflight({
        client,
        tool,
        req,
        agentStatus: "DISABLED",
        externalEffectsEnabled: false,
      }).reasonCode,
    ).toBe("MCP_AGENT_DISABLED"));
  it("denies cross tenant", () =>
    expect(
      evaluateMcpPreflight({
        client,
        tool,
        req: { ...req, empresaId: "empresa-b" },
        externalEffectsEnabled: false,
      }).reasonCode,
    ).toBe("MCP_TENANT_DENIED"));
  it("denies cross product", () =>
    expect(
      evaluateMcpPreflight({
        client,
        tool,
        req: { ...req, productId: "FREEMOBI" },
        externalEffectsEnabled: false,
      }).reasonCode,
    ).toBe("MCP_PRODUCT_DENIED"));
  it("denies missing capability", () =>
    expect(
      evaluateMcpPreflight({
        client,
        tool,
        req: { ...req, capabilities: [] },
        externalEffectsEnabled: false,
      }).reasonCode,
    ).toBe("MCP_CAPABILITY_MISSING"));
  it("denies tool outside agent allowlist", () =>
    expect(
      evaluateMcpPreflight({
        client,
        tool,
        req,
        agentAllowedTools: [],
        externalEffectsEnabled: false,
      }).reasonCode,
    ).toBe("MCP_TOOL_NOT_ALLOWED"));
  it("keeps EFFECT off by default", () =>
    expect(
      evaluateMcpPreflight({
        client,
        tool: { ...tool, riskClass: "EFFECT", idempotencyRequired: true },
        req,
        externalEffectsEnabled: false,
      }).reasonCode,
    ).toBe("MCP_EXTERNAL_EFFECTS_DISABLED"));
  it("blocks STOP_REQUIRED", () =>
    expect(
      evaluateMcpPreflight({
        client,
        tool,
        req,
        capacityState: "STOP_REQUIRED",
        externalEffectsEnabled: false,
      }).reasonCode,
    ).toBe("MCP_STOP_REQUIRED"));
  it("blocks open circuit", () =>
    expect(
      evaluateMcpPreflight({
        client,
        tool,
        req,
        circuit: { key: "crm", state: "OPEN", failures: 5 },
        externalEffectsEnabled: false,
      }).reasonCode,
    ).toBe("MCP_CIRCUIT_OPEN"));
  it("blocks rate limit", () =>
    expect(
      evaluateMcpPreflight({
        client,
        tool,
        req,
        externalEffectsEnabled: false,
        budget: DEFAULT_MCP_BUDGET,
        budgetUsage: {
          estimatedCostThisTrace: 0,
          estimatedCostClientWindow: 0,
          estimatedCostAgentWindow: 0,
          estimatedCostTenantWindow: 0,
          toolCallsThisTrace: 0,
          effectsThisTrace: 0,
          runtimeMs: 0,
          concurrentCalls: 0,
          requestsThisMinute: 60,
        },
      }).reasonCode,
    ).toBe("MCP_RATE_LIMITED"));
  it("temporary grant expires/exhausts", () => {
    const grant: McpTemporaryGrant = {
      grantId: "g1",
      subjectType: "CLIENT",
      subjectId: req.clientId,
      toolId: req.toolId,
      validFrom: "2026-08-17T22:00:00-03:00",
      expiresAt: "2026-08-18T00:00:00-03:00",
      maxUses: 1,
      uses: 0,
      approvedBy: "c-level",
      reasonCode: "APPROVED",
      status: "ACTIVE",
    };
    expect(grantIsUsable(grant, req)).toBe(true);
    expect(grantIsUsable({ ...grant, uses: 1 }, req)).toBe(false);
  });
  it("minimizes payload", () =>
    expect(minimizePayload({ name: "A", cpf: "secret", stage: "NEW" }, ["name", "stage"])).toEqual({
      name: "A",
      stage: "NEW",
    }));
  it("cost budget fails closed", () =>
    expect(
      budgetAllows(DEFAULT_MCP_BUDGET, {
        estimatedCostThisTrace: 1,
        estimatedCostClientWindow: 0,
        estimatedCostAgentWindow: 0,
        estimatedCostTenantWindow: 0,
        toolCallsThisTrace: 0,
        effectsThisTrace: 0,
        runtimeMs: 0,
        concurrentCalls: 0,
        requestsThisMinute: 0,
      }),
    ).toBe(false));
});
