import { describe, expect, it } from "vitest";
import {
  KNOWLEDGE_GAP,
  createKnowledgeGap,
  explainFromEden,
  object360Readiness,
  type EdenExplainRequest,
} from "../../src/lib/eva/unified";

const request: EdenExplainRequest = {
  requestId: "req-1",
  tenantId: "tenant-1",
  companyId: "company-1",
  clientId: "client-1",
  productId: "product-1",
  requestedBy: "user-1",
  requestedAt: "2026-08-21T12:00:00.000Z",
  question: "Por que este cliente está bloqueado?",
  subjectId: "client-1",
};

describe("unified Object360 and Eden Explain contracts", () => {
  it("keeps readiness fail-closed when status or knowledge gaps are not ready", () => {
    expect(object360Readiness({ status: "BLOCKED", gaps: [] })).toBe("NOT_READY");
    expect(object360Readiness({ status: "READY", gaps: [KNOWLEDGE_GAP] })).toBe("NOT_READY");
    expect(object360Readiness({ status: "READY", gaps: [] })).toBe("READY");
  });

  it("returns KNOWLEDGE_GAP instead of inventing an explanation", () => {
    const result = explainFromEden(request, { answer: "", ruleIds: [] });
    expect(result).toMatchObject({ status: "BLOCKED", readiness: "NOT_READY", answer: null });
    expect(result.gaps).toEqual([KNOWLEDGE_GAP, "EDEN_EXPLAIN_PARTIAL"]);
  });

  it("requires a rule and preserves Eden evidence for a ready explanation", () => {
    const result = explainFromEden(request, {
      answer: "A política vigente exige revisão manual.",
      ruleIds: ["policy.manual-review"],
      evidence: ["eden://policy/manual-review"],
    });
    expect(result.status).toBe("READY");
    expect(result.readiness).toBe("UNKNOWN");
    expect(result.ruleIds).toEqual(["policy.manual-review"]);
    expect(result.evidence).toEqual(["eden://policy/manual-review"]);
  });

  it("marks an explanation partial instead of inventing its missing operational context", () => {
    const result = explainFromEden(request, {
      answer: "A política vigente exige revisão manual.",
      ruleIds: ["policy.manual-review"],
      why: "O cadastro não contém a evidência exigida.",
      change: "N/D",
      impact: "A solicitação permanece bloqueada.",
      recommendation: "Anexar a evidência e solicitar nova análise.",
      permittedAction: "Solicitar revisão",
      approval: "Maker-checker conforme policy",
    });
    expect(result.readiness).toBe("UNKNOWN");
    expect(result.gaps).toEqual(["EDEN_EXPLAIN_PARTIAL"]);
    expect(result.explain.what).toContain("revisão manual");
    expect(result.explain.ruleOrSource).toContain("policy.manual-review");
  });

  it("creates a blocked Object360 snapshot for missing knowledge", () => {
    const result = createKnowledgeGap("customer rule missing");
    expect(result.status).toBe("BLOCKED");
    expect(result.readiness).toBe("NOT_READY");
    expect(result.facts).toEqual([]);
    expect(result.gaps).toEqual(["customer rule missing"]);
  });
});
