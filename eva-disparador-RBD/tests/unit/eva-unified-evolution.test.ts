import { describe, expect, it } from "vitest";
import {
  createEvolutionState,
  createSyntheticEvolutionRun,
  destroyDataset,
  evaluateEnvironment,
  markOrphan,
  transition,
} from "../../src/lib/eva/unified/evolution";

const passport = {
  id: "cp-1",
  changeId: "change-1",
  owner: "luna",
  purpose: "experiment",
  risk: "LOW" as const,
  createdAt: "2026-01-01T00:00:00Z",
  expiresAt: "2026-01-02T00:00:00Z",
  approvals: ["owner"],
  rollbackPlan: "revert",
  datasetIds: ["ds-1"],
};
const env = (environment: "HML" | "SHADOW" | "CANARY") => ({
  id: `env-${environment}`,
  environment,
  createdAt: "2026-01-01T01:00:00Z",
  expiresAt: "2026-01-01T02:00:00Z",
  owner: "luna",
  status: "ACTIVE" as const,
});

describe("EVA unified evolution lab", () => {
  it("provides a governed synthetic HML run for human testing", () => {
    const state = createSyntheticEvolutionRun("2026-01-01T00:00:00Z");
    expect(state.stage).toBe("HML");
    expect(state.status).toBe("ACTIVE");
    expect(state.passport.datasetIds).toEqual(["dataset:synthetic:cp-176"]);
    expect(state.environment?.status).toBe("ACTIVE");
  });

  it("advances only LAB -> HML -> SHADOW -> CANARY -> PROMOTION", () => {
    let state = createEvolutionState(passport);
    state = transition(state, {
      type: "ADVANCE",
      at: "2026-01-01T01:00:00Z",
      environment: env("HML"),
    });
    state = transition(state, {
      type: "ADVANCE",
      at: "2026-01-01T01:01:00Z",
      environment: env("SHADOW"),
    });
    state = transition(state, {
      type: "ADVANCE",
      at: "2026-01-01T01:02:00Z",
      environment: env("CANARY"),
    });
    expect(transition(state, { type: "PROMOTE", at: "2026-01-01T01:03:00Z" }).status).toBe(
      "PROMOTED",
    );
  });

  it("fails closed on skips, paused state, and promotion before canary", () => {
    const state = createEvolutionState(passport);
    expect(() =>
      transition(state, { type: "ADVANCE", at: "now", environment: env("SHADOW") }),
    ).toThrow("INVALID_STAGE_TRANSITION");
    const paused = transition(state, { type: "PAUSE", at: "now", reason: "metric" });
    expect(() =>
      transition(paused, { type: "ADVANCE", at: "now", environment: env("HML") }),
    ).toThrow("EVOLUTION_PAUSED");
    expect(() => transition(state, { type: "PROMOTE", at: "now" })).toThrow(
      "PROMOTION_REQUIRES_CANARY",
    );
  });

  it("supports rollback and deterministic environment orphan/TTL evaluation", () => {
    const state = createEvolutionState(passport);
    expect(
      transition(state, { type: "ROLLBACK", at: "2026-01-01T01:00:00Z", reason: "regression" })
        .status,
    ).toBe("ROLLED_BACK");
    expect(evaluateEnvironment(env("HML"), "2026-01-01T02:00:00Z").status).toBe("EXPIRED");
    expect(markOrphan(env("HML"), "2026-01-01T01:30:00Z", []).status).toBe("ORPHANED");
  });

  it("issues a destruction receipt and enforces dataset TTL", () => {
    const dataset = {
      id: "ds-1",
      passportId: "cp-1",
      createdAt: "2026-01-01T00:00:00Z",
      expiresAt: "2026-01-02T00:00:00Z",
      status: "ACTIVE" as const,
    };
    expect(() => destroyDataset(dataset, "2026-01-01T12:00:00Z", "TTL_EXPIRED")).toThrow(
      "DATASET_TTL_NOT_EXPIRED",
    );
    expect(destroyDataset(dataset, "2026-01-02T00:00:00Z", "TTL_EXPIRED")).toMatchObject({
      datasetId: "ds-1",
      passportId: "cp-1",
      reason: "TTL_EXPIRED",
    });
  });
});
