export const DISPATCH_AUTHORITY_STATES = ["disabled", "shadow", "fake", "real"] as const;
export type DispatchAuthorityState = (typeof DISPATCH_AUTHORITY_STATES)[number];

export type DispatchConsumerCandidate = {
  consumerKey: string;
  state: DispatchAuthorityState;
  generation: number;
};

export type DispatchAuthorityDecision = {
  allowed: boolean;
  owner: string | null;
  generation: number | null;
  reason:
    | "disabled"
    | "single_shadow_authority"
    | "single_fake_authority"
    | "single_real_authority"
    | "competing_authorities"
    | "invalid_generation";
};

const isActive = (state: DispatchAuthorityState): boolean => state !== "disabled";

export function resolveDispatchAuthority(
  candidates: readonly DispatchConsumerCandidate[],
): DispatchAuthorityDecision {
  const active = candidates.filter((candidate) => isActive(candidate.state));

  if (active.length === 0) {
    return { allowed: false, owner: null, generation: null, reason: "disabled" };
  }

  if (
    active.some(
      (candidate) => !Number.isSafeInteger(candidate.generation) || candidate.generation < 1,
    )
  ) {
    return { allowed: false, owner: null, generation: null, reason: "invalid_generation" };
  }

  if (active.length !== 1) {
    return { allowed: false, owner: null, generation: null, reason: "competing_authorities" };
  }

  const authority = active[0];
  return {
    allowed: true,
    owner: authority.consumerKey,
    generation: authority.generation,
    reason:
      authority.state === "shadow"
        ? "single_shadow_authority"
        : authority.state === "fake"
          ? "single_fake_authority"
          : "single_real_authority",
  };
}

export function assertDispatchFence(
  decision: DispatchAuthorityDecision,
  consumerKey: string,
  generation: number,
): void {
  if (!decision.allowed || decision.owner !== consumerKey || decision.generation !== generation) {
    throw new Error("eva_dispatch_authority_fence_rejected");
  }
}

export function dispatchAuthorityEvidence(
  decision: DispatchAuthorityDecision,
): Record<string, unknown> {
  return {
    allowed: decision.allowed,
    ownerConfigured: decision.owner !== null,
    generationConfigured: decision.generation !== null,
    reason: decision.reason,
  };
}
