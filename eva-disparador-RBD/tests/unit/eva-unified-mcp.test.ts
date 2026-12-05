import { describe, expect, it } from "vitest";
import {
  createGovernedMcpEnvelope,
  evaluateGovernedMcpCommand,
  KNOWN_READ_ONLY_TOOLS,
} from "@/lib/eva/unified/mcp";

const policy = { tenantId: "tenant-a", allowedTenants: ["tenant-a"] } as const;
const command = (overrides: Record<string, unknown> = {}) => ({
  kind: "mcp.command",
  tool: "finance_summary",
  tenantId: "tenant-a",
  input: { scenario: "base" },
  ...overrides,
});

describe("governed unified MCP contract", () => {
  it("allows only known read-only commands with the matching tenant", () => {
    expect(KNOWN_READ_ONLY_TOOLS).toEqual(["echo", "finance_summary", "academy_snapshot"]);
    expect(evaluateGovernedMcpCommand(command(), policy)).toMatchObject({
      allowed: true,
      reason: "allowed_read_only",
      externalEffects: false,
      envelope: {
        kind: "mcp.command",
        tool: "finance_summary",
        tenantId: "tenant-a",
        externalEffects: false,
      },
    });
  });

  it("denies unknown tools, cross-tenant commands, and non-command envelopes", () => {
    expect(evaluateGovernedMcpCommand(command({ tool: "run_sql" }), policy).reason).toBe(
      "unknown_tool",
    );
    expect(evaluateGovernedMcpCommand(command({ tenantId: "tenant-b" }), policy).reason).toBe(
      "tenant_not_allowed",
    );
    expect(evaluateGovernedMcpCommand({ tool: "finance_summary" }, policy).reason).toBe(
      "command_only",
    );
  });

  it("blocks generic SQL, payment, provider, and mutation-shaped inputs", () => {
    for (const input of [
      { sql: "select 1" },
      { paymentId: "p1" },
      { provider: "asaas" },
      { mutation: true },
    ]) {
      expect(evaluateGovernedMcpCommand(command({ input }), policy)).toMatchObject({
        allowed: false,
        reason: "unsafe_capability",
        externalEffects: false,
        envelope: null,
      });
    }
  });

  it("is deny-by-default when disabled or tenant policy is absent", () => {
    expect(evaluateGovernedMcpCommand(command(), { ...policy, enabled: false }).reason).toBe(
      "mcp_disabled",
    );
    expect(
      evaluateGovernedMcpCommand(command(), { tenantId: "tenant-b", allowedTenants: [] }).reason,
    ).toBe("tenant_not_allowed");
    expect(createGovernedMcpEnvelope(command({ tool: "payment" }), policy)).toBeNull();
  });
});
