import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import { describe, expect, it } from "vitest";
import { EvaOrchestratorM0 } from "../../src/lib/orchestrator/engine";

const readProjectFile = (path: string) => readFile(resolve(process.cwd(), path), "utf8");

const baseInput = {
  message: "Pode me explicar o plano?",
  mode: "shadow" as const,
  tenantId: "tenant-contract",
  conversationId: "conversation-contract",
  channel: "test" as const,
  source: { kind: "inbound" },
  consent: { status: "granted" as const },
};

describe("commercial authority and human-control contract", () => {
  it("blocks customer-facing AI work while an authoritative human control is active", () => {
    const result = new EvaOrchestratorM0({ idFactory: () => "human-control-trace" }).run({
      ...baseInput,
      conversation: { controlMode: "HUMAN" },
    });

    expect(result.decision.action).toBe("block");
    expect(result.decision.nextState).toBe("HANDOFF_REQUESTED");
    expect(result.decision.requestedTools).toEqual([]);
    expect(result.decision.policiesApplied).toContain("POL-035-HUMAN-CONTROL");
    expect(result.decision.reasonCodes).toContain("HUMAN_CONTROL_ACTIVE");
  });

  it("accepts a return to AI only when an authoritative return observation includes evidence", () => {
    const result = new EvaOrchestratorM0({ idFactory: () => "human-return-trace" }).run({
      ...baseInput,
      conversation: {
        controlMode: "HUMAN",
        humanReturnAccepted: true,
        humanReturnEvidenceId: "audit-event-1",
      },
    });

    expect(result.decision.policiesApplied).not.toContain("POL-035-HUMAN-CONTROL");
    expect(result.decision.action).toBe("respond");
  });

  it("adds commercial fields and a command-bus mutation without a seller requirement or external effects", async () => {
    const migration = await readProjectFile(
      "supabase/migrations/20260828113000_eva_commercial_authority_contract.sql",
    );

    expect(migration).toContain("add column if not exists operational_owner");
    expect(migration).toContain("add column if not exists sale_actor");
    expect(migration).toContain("add column if not exists commercial_attribution");
    expect(migration).toContain("eva_command_submit");
    expect(migration).toContain("commercial_authority_set");
    expect(migration).toContain("'externalEffects', false");
    expect(migration).not.toContain("checkout_url");
    expect(migration).not.toContain("assigned_seller_id is not null");
  });
});
