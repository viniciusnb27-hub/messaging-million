export const KNOWLEDGE_GAP = "KNOWLEDGE_GAP" as const;

export type UnifiedStatus = "PENDING" | "READY" | "BLOCKED" | "UNAVAILABLE";
export type Readiness = "READY" | "NOT_READY" | "UNKNOWN";

export interface Object360Request {
  requestId: string;
  tenantId: string;
  companyId: string;
  clientId: string;
  productId: string;
  requestedBy: string;
  requestedAt: string;
}

export interface Object360Subject {
  id: string;
  kind: "CLIENT" | "COMPANY" | "PRODUCT" | "PERSON";
  displayName: string;
}

export interface Object360Snapshot {
  request: Object360Request;
  subject: Object360Subject;
  status: UnifiedStatus;
  readiness: Readiness;
  source: "EDEN" | "EVA" | "MIXED";
  facts: readonly Record<string, unknown>[];
  gaps: readonly string[];
}

export function object360Readiness(
  snapshot: Pick<Object360Snapshot, "status" | "gaps">,
): Readiness {
  if (snapshot.gaps.length > 0 || snapshot.status !== "READY") return "NOT_READY";
  return "READY";
}

export function createKnowledgeGap(reason: string): Object360Snapshot {
  return {
    request: {
      requestId: "unknown",
      tenantId: "unknown",
      companyId: "unknown",
      clientId: "unknown",
      productId: "unknown",
      requestedBy: "unknown",
      requestedAt: new Date(0).toISOString(),
    },
    subject: { id: "unknown", kind: "CLIENT", displayName: "Unknown" },
    status: "BLOCKED",
    readiness: "NOT_READY",
    source: "EDEN",
    facts: [],
    gaps: [reason || KNOWLEDGE_GAP],
  };
}
