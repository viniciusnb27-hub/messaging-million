import { describe, expect, it } from "vitest";
import {
  executeIntegration360,
  INTEGRATION_360_CATALOG,
  INTEGRATION_360_MODES,
  INTEGRATION_360_STATES,
  planIntegration360,
  summarizeChipWarmups,
} from "../../src/lib/eva/unified/integrations/integration360";

describe("Integration360 governed effect contract", () => {
  it("exposes the C-Level catalogue without claiming provider readiness", () => {
    expect(INTEGRATION_360_CATALOG.map((integration) => integration.id)).toEqual([
      "aiqfome",
      "mobimedical-lsx",
      "salvy",
      "whatsapp",
      "elevenlabs",
      "brasil-api",
      "mcp",
      "chip-warmup",
    ]);
    expect(
      INTEGRATION_360_CATALOG.find((integration) => integration.id === "chip-warmup"),
    ).toMatchObject({
      label: "Yatta Aquecimento",
      domain: "Operação de chips",
    });
  });

  it("summarizes only known chip statuses and leaves unknown statuses unclassified", () => {
    expect(
      summarizeChipWarmups([
        {
          id: "1",
          provider: "evolution",
          instance_name: "a",
          status: "connected",
          created_at: null,
        },
        { id: "2", provider: "evolution", instance_name: "b", status: "warming", created_at: null },
        { id: "3", provider: "evolution", instance_name: "c", status: "error", created_at: null },
        {
          id: "4",
          provider: "evolution",
          instance_name: "d",
          status: "provider_state_new",
          created_at: null,
        },
      ]),
    ).toEqual({ TOTAL: 4, ACTIVE: 1, AVAILABLE: 0, WARMING: 1, READY: 0, BLOCKED: 1 });
  });

  it("exposes exactly the governed modes and states", () => {
    expect(INTEGRATION_360_MODES).toEqual([
      "health_check",
      "read_only_test",
      "dry_run",
      "shadow",
      "safe_replay",
      "canary",
      "synthetic_payload",
    ]);
    expect(INTEGRATION_360_STATES).toEqual(["OFF", "FAKE", "SHADOW", "CANARY", "ACTIVE", "ERROR"]);
  });

  it.each(INTEGRATION_360_MODES)("accepts %s as a non-effect intent", (mode) => {
    expect(planIntegration360({ integrationId: "crm", mode, state: "SHADOW" })).toMatchObject({
      accepted: true,
      dispatch: "BLOCKED",
      effect: "NONE",
    });
  });

  it("rejects ACTIVE and never authorizes live dispatch", () => {
    expect(
      planIntegration360({
        integrationId: "crm",
        mode: "canary",
        state: "ACTIVE",
      }),
    ).toMatchObject({ accepted: false, dispatch: "BLOCKED", effect: "NONE" });
  });

  it("fails closed for missing identity and invalid runtime values", () => {
    expect(
      planIntegration360({ integrationId: " ", mode: "dry_run", state: "FAKE" }),
    ).toMatchObject({ accepted: false, reason: "integration_id_required" });
    expect(
      planIntegration360({
        integrationId: "crm",
        mode: "unknown" as never,
        state: "FAKE",
      }),
    ).toMatchObject({ accepted: false, reason: "unsupported_mode" });
  });

  it("keeps the execution boundary inert", () => {
    const result = executeIntegration360({
      integrationId: "erp",
      mode: "synthetic_payload",
      state: "CANARY",
      payload: { marker: "local-only" },
    });
    expect(result).toMatchObject({
      accepted: true,
      dispatch: "BLOCKED",
      effect: "NONE",
    });
  });
});
