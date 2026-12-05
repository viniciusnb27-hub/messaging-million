import { describe, expect, it } from "vitest";
import {
  CHIP_IN_AGENT_MESSAGE,
  chipsInSalesRotation,
  ROTATION_LIFECYCLES,
} from "../../supabase/functions/_shared/chipSalesRotation.ts";

function fakeClient(rows: { device_id: string }[], error: unknown = null) {
  const calls: [string, string, unknown][] = [];
  const query = {
    select: () => query,
    in: (column: string, values: unknown) => {
      calls.push(["in", column, values]);
      return calls.filter(([kind]) => kind === "in").length >= 2
        ? Promise.resolve({ data: rows, error })
        : query;
    },
  };
  return { client: { from: (table: string) => (calls.push(["from", table, null]), query) }, calls };
}

describe("chipsInSalesRotation", () => {
  it("devolve só os chips com agente ativo ou em drenagem", async () => {
    const { client, calls } = fakeClient([{ device_id: "a" }, { device_id: "a" }]);
    const found = await chipsInSalesRotation(client, ["a", "b"]);
    expect([...found]).toEqual(["a"]);
    expect(calls).toContainEqual(["from", "agent_devices", null]);
    expect(calls).toContainEqual(["in", "device_id", ["a", "b"]]);
    expect(calls).toContainEqual(["in", "lifecycle", ROTATION_LIFECYCLES]);
    expect(ROTATION_LIFECYCLES).toEqual(["active", "draining"]);
  });

  it("sem chips, nem consulta", async () => {
    const { client, calls } = fakeClient([]);
    expect((await chipsInSalesRotation(client, [])).size).toBe(0);
    expect(calls).toEqual([]);
  });

  it("repassa o erro do banco", async () => {
    const { client } = fakeClient([], new Error("boom"));
    await expect(chipsInSalesRotation(client, ["a"])).rejects.toThrow("boom");
  });

  it("a mensagem é clara, em português", () => {
    expect(CHIP_IN_AGENT_MESSAGE).toContain("Em uso por agente");
  });
});
