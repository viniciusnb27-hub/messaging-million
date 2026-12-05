export type EvidenceSource = "command" | "event" | "test" | "ci" | "release";

export type EvidenceReceipt = {
  id: string;
  kind: "command" | "event";
  releaseSha: string;
  source: EvidenceSource;
  freshness: string;
  externalEffects: false;
  payload?: Readonly<Record<string, unknown>>;
};

export type EvidenceGate = {
  id: string;
  passed: boolean;
  releaseSha: string;
  source: EvidenceSource;
  freshness: string;
  externalEffects: false;
};

export type UnifiedEvidence = {
  releaseSha: string;
  source: EvidenceSource;
  freshness: string;
  externalEffects: false;
  commandReceipt: EvidenceReceipt;
  eventReceipt: EvidenceReceipt;
  gates: readonly EvidenceGate[];
};

export type EvidenceValidation =
  | { valid: true; evidence: UnifiedEvidence }
  | { valid: false; reason: string };

function nonEmpty(value: string): boolean {
  return value.trim().length > 0;
}

function validFreshness(value: string): boolean {
  return nonEmpty(value) && !Number.isNaN(Date.parse(value));
}

function validReceipt(
  receipt: EvidenceReceipt,
  releaseSha: string,
  kind: EvidenceReceipt["kind"],
): boolean {
  return (
    nonEmpty(receipt.id) &&
    receipt.kind === kind &&
    receipt.releaseSha === releaseSha &&
    nonEmpty(receipt.source) &&
    validFreshness(receipt.freshness) &&
    receipt.externalEffects === false
  );
}

export function validateUnifiedEvidence(input: UnifiedEvidence): EvidenceValidation {
  if (!nonEmpty(input.releaseSha)) return { valid: false, reason: "release_sha_required" };
  if (input.externalEffects !== false)
    return { valid: false, reason: "external_effects_forbidden" };
  if (!nonEmpty(input.source) || !validFreshness(input.freshness)) {
    return { valid: false, reason: "invalid_source_or_freshness" };
  }
  if (!validReceipt(input.commandReceipt, input.releaseSha, "command")) {
    return { valid: false, reason: "invalid_command_receipt" };
  }
  if (!validReceipt(input.eventReceipt, input.releaseSha, "event")) {
    return { valid: false, reason: "invalid_event_receipt" };
  }
  if (input.gates.length === 0) return { valid: false, reason: "gates_required" };
  if (
    input.gates.some(
      (gate) =>
        !nonEmpty(gate.id) ||
        !gate.passed ||
        gate.releaseSha !== input.releaseSha ||
        !nonEmpty(gate.source) ||
        !validFreshness(gate.freshness) ||
        gate.externalEffects !== false,
    )
  ) {
    return { valid: false, reason: "invalid_gate" };
  }
  return { valid: true, evidence: input };
}

export function createUnifiedEvidence(input: UnifiedEvidence): UnifiedEvidence {
  const result = validateUnifiedEvidence(input);
  if (!result.valid) throw new Error(`invalid_unified_evidence:${result.reason}`);
  return result.evidence;
}
