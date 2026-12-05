import { beforeEach, describe, expect, it, vi } from "vitest";
import academySnapshotTool from "@/lib/mcp/tools/academy-snapshot";
import financeSummaryTool from "@/lib/mcp/tools/finance-summary";

const empresaId = "11111111-1111-4111-8111-111111111111";
const context = {
  getToken: () => "delegated-user-token",
} as never;

describe("authenticated EVA MCP read tools", () => {
  beforeEach(() => {
    process.env.SUPABASE_URL = "https://cuzhggjtfamlhdvbzafj.supabase.co";
    process.env.SUPABASE_PUBLISHABLE_KEY = "sb_publishable_test";
  });

  it("forwards the delegated token to finance without exposing it", async () => {
    const fetchImpl = vi.spyOn(globalThis, "fetch").mockResolvedValue(Response.json({ ok: true }));
    const result = await financeSummaryTool.handler(
      { empresaId, productKey: null, scenario: "base", periodMonth: "2026-08" },
      context,
    );

    expect(fetchImpl).toHaveBeenCalledWith(
      expect.stringContaining("/rest/v1/rpc/"),
      expect.objectContaining({
        method: "POST",
        headers: expect.objectContaining({ Authorization: "Bearer delegated-user-token" }),
      }),
    );
    expect(JSON.stringify(result)).not.toContain("delegated-user-token");
    fetchImpl.mockRestore();
  });

  it("keeps finance and Academy on read-only RPCs", async () => {
    const fetchImpl = vi.spyOn(globalThis, "fetch").mockResolvedValue(Response.json({ ok: true }));
    await financeSummaryTool.handler(
      { empresaId, productKey: null, scenario: "base", periodMonth: "2026-08" },
      context,
    );
    await academySnapshotTool.handler({ empresaId }, context);

    expect(fetchImpl).toHaveBeenCalledTimes(4);
    for (const [, init] of fetchImpl.mock.calls) {
      expect(init?.method).toBe("POST");
      expect(String(init?.body)).not.toMatch(/insert|update|delete|payment|payout/i);
    }
    fetchImpl.mockRestore();
  });

  it("enforces a persisted DENY policy before invoking the tool", async () => {
    const fetchImpl = vi.spyOn(globalThis, "fetch").mockResolvedValue(
      Response.json({
        policies: [
          {
            server_key: "eva-mcp",
            tool_name: "finance_summary",
            state_mode: "DENY",
            enabled: false,
          },
        ],
      }),
    );

    await expect(
      financeSummaryTool.handler(
        { empresaId, productKey: null, scenario: "base", periodMonth: "2026-08" },
        context,
      ),
    ).rejects.toThrow("MCP_TOOL_DENIED_BY_POLICY");
    expect(fetchImpl).toHaveBeenCalledTimes(1);
    expect(fetchImpl.mock.calls[0]?.[0]).toContain("/rpc/eva_mcp_control_snapshot");
    fetchImpl.mockRestore();
  });

  it("fails closed when an MCP call has no delegated token", async () => {
    const noToken = { getToken: () => undefined } as never;
    await expect(academySnapshotTool.handler({ empresaId }, noToken)).rejects.toThrow(
      "MCP_AUTH_REQUIRED",
    );
  });
});
