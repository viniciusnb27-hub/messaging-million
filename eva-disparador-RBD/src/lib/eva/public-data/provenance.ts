import type { Evidence, FreshnessClass, PublicDataCapability, SourceClass } from "./types";

export function explainEvidence(evidence: Evidence, usedFor: string): Record<string, unknown> {
  return {
    what: evidence.capability,
    why: usedFor,
    primary_authority: evidence.authority,
    secondary_sources_used:
      evidence.source_class === "TRUSTED_EXTERNAL_REFERENCE" ? [evidence.source_id] : [],
    retrieved_at: evidence.retrieved_at,
    freshness: freshnessFromEvidence(evidence),
    confidence: evidence.confidence,
    conflicts: evidence.conflicts,
    what_eva_used_the_fact_for: usedFor,
    what_eva_did_not_infer: [
      "identity verification",
      "PIX key ownership",
      "Eden policy",
      "automatic financial mutation",
    ],
  };
}

export function freshnessFromEvidence(evidence: Evidence): FreshnessClass {
  const until = Date.parse(evidence.fresh_until);
  return Number.isFinite(until) && until >= Date.now() ? "FRESH_CACHE" : "STALE_ALLOWED";
}

export function createEvidence(input: {
  capability: PublicDataCapability;
  subjectHash: string;
  sourceClass: SourceClass;
  sourceId: string;
  authority: string;
  retrievedAt?: string;
  freshUntil: string;
  traceId: string;
  confidence: Evidence["confidence"];
  warnings?: string[];
  conflicts?: Evidence["conflicts"];
}): Evidence {
  const retrievedAt = input.retrievedAt ?? new Date().toISOString();
  return {
    evidence_id: `${input.capability}:${input.subjectHash}:${retrievedAt}`,
    capability: input.capability,
    subject_hash: input.subjectHash,
    source_class: input.sourceClass,
    source_id: input.sourceId,
    authority: input.authority,
    retrieved_at: retrievedAt,
    source_updated_at: null,
    fresh_until: input.freshUntil,
    normalization_version: "trusted-public-data.v1",
    confidence: input.confidence,
    warnings: input.warnings ?? [],
    conflicts: input.conflicts ?? [],
    trace_id: input.traceId,
  };
}
