import { describe, expect, it } from "vitest";
import {
  assertDispatchFence,
  dispatchAuthorityEvidence,
  resolveDispatchAuthority,
} from "../../workers/eva-queue/src/dispatch-authority";

describe("dispatch single authority", () => {
  it("fails closed when no active consumer exists", () => {
    const decision = resolveDispatchAuthority([
      { consumerKey: "legacy", state: "disabled", generation: 1 },
    ]);
    expect(decision).toEqual({
      allowed: false,
      owner: null,
      generation: null,
      reason: "disabled",
    });
  });

  it("accepts exactly one shadow authority", () => {
    const decision = resolveDispatchAuthority([
      { consumerKey: "legacy", state: "disabled", generation: 1 },
      { consumerKey: "eva-queue", state: "shadow", generation: 4 },
    ]);
    expect(decision).toEqual({
      allowed: true,
      owner: "eva-queue",
      generation: 4,
      reason: "single_shadow_authority",
    });
    expect(() => assertDispatchFence(decision, "eva-queue", 4)).not.toThrow();
  });

  it("rejects competing active consumers", () => {
    const decision = resolveDispatchAuthority([
      { consumerKey: "legacy", state: "fake", generation: 2 },
      { consumerKey: "eva-queue", state: "shadow", generation: 3 },
    ]);
    expect(decision.allowed).toBe(false);
    expect(decision.reason).toBe("competing_authorities");
    expect(() => assertDispatchFence(decision, "eva-queue", 3)).toThrow(
      "eva_dispatch_authority_fence_rejected",
    );
  });

  it("rejects invalid generation and redacts owner in evidence", () => {
    const decision = resolveDispatchAuthority([
      { consumerKey: "eva-queue", state: "real", generation: 0 },
    ]);
    expect(decision.reason).toBe("invalid_generation");
    expect(dispatchAuthorityEvidence(decision)).toEqual({
      allowed: false,
      ownerConfigured: false,
      generationConfigured: false,
      reason: "invalid_generation",
    });
  });
});
