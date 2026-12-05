import fs from "node:fs";
import path from "node:path";
import { describe, expect, it } from "vitest";
import { saveAgentClinicConfig, type ClinicConfigClient } from "@/lib/agent-clinic-config";

type Call = { op: string; values?: Record<string, unknown>; column?: string; value?: string };

function fakeClient(existingRows: number, failUpdate = false) {
  const calls: Call[] = [];
  const client: ClinicConfigClient = {
    from: () => ({
      update(values) {
        calls.push({ op: "update", values });
        return {
          eq(column, value) {
            calls.push({ op: "eq", column, value });
            return {
              select: async () =>
                failUpdate
                  ? { data: null, error: { message: "boom" } }
                  : {
                      data: Array.from({ length: existingRows }, (_, i) => ({ id: i })),
                      error: null,
                    },
            };
          },
        };
      },
      insert: async (values) => {
        calls.push({ op: "insert", values });
        return { error: null };
      },
    }),
  };
  return { client, calls };
}

describe("saveAgentClinicConfig", () => {
  it("updates an existing row without sending agent_id in the UPDATE", async () => {
    const { client, calls } = fakeClient(1);
    const result = await saveAgentClinicConfig(client, "agent-1", {
      agent_id: "agent-1",
      enabled: true,
    });
    expect(result.error).toBeNull();
    expect(calls).toEqual([
      { op: "update", values: { enabled: true } },
      { op: "eq", column: "agent_id", value: "agent-1" },
    ]);
  });

  it("inserts with agent_id only when the agent has no row yet", async () => {
    const { client, calls } = fakeClient(0);
    await saveAgentClinicConfig(client, "agent-2", { enabled: false });
    expect(calls.at(-1)).toEqual({ op: "insert", values: { enabled: false, agent_id: "agent-2" } });
  });

  it("returns the update error and does not insert", async () => {
    const { client, calls } = fakeClient(0, true);
    const result = await saveAgentClinicConfig(client, "agent-3", { enabled: true });
    expect(result.error).toEqual({ message: "boom" });
    expect(calls.some((call) => call.op === "insert")).toBe(false);
  });

  it("the agent wizard no longer upserts agent_clinic_config", () => {
    const source = fs.readFileSync(
      path.resolve(__dirname, "../../src/pages/AgentWizard.tsx"),
      "utf8",
    );
    expect(source).not.toMatch(/agent_clinic_config"\)\s*\.upsert\(/);
    expect(source).toContain("saveAgentClinicConfig(");
  });
});
