import { KNOWLEDGE_GAP, type Readiness, type UnifiedStatus } from "./object360";

export interface EdenExplainRequest {
  requestId: string;
  tenantId: string;
  companyId: string;
  clientId: string;
  productId: string;
  requestedBy: string;
  requestedAt: string;
  question: string;
  subjectId: string;
}

export interface EdenExplainResult {
  request: EdenExplainRequest;
  status: UnifiedStatus;
  readiness: Readiness;
  answer: string | null;
  ruleIds: readonly string[];
  evidence: readonly string[];
  gaps: readonly string[];
  explain: EdenExplainFields;
}

/**
 * A rendered explanation must make its provenance and authorization boundary explicit.
 * Empty fields are deliberately represented as N/D and a gap, never synthesized from
 * a model response or a UI default.
 */
export interface EdenExplainFields {
  what: string | null;
  why: string | null;
  change: string | null;
  impact: string | null;
  ruleOrSource: readonly string[];
  recommendation: string | null;
  permittedAction: string | null;
  approval: string | null;
  evidence: readonly string[];
}

export interface EdenExplainInput {
  answer?: string;
  ruleIds?: readonly string[];
  evidence?: readonly string[];
  what?: string;
  why?: string;
  change?: string;
  impact?: string;
  recommendation?: string;
  /** Informational only: authorization remains Capability + Scope + Policy. */
  permittedAction?: string;
  approval?: string;
}

const EXPLAIN_FIELD_GAP = "EDEN_EXPLAIN_PARTIAL";

function present(value?: string): string | null {
  const normalized = value?.trim() || "";
  return /^(n\/d|partial|unknown|—)$/i.test(normalized) ? null : normalized || null;
}

export function explainFromEden(
  request: EdenExplainRequest,
  input: EdenExplainInput,
): EdenExplainResult {
  const answer = present(input.answer);
  const ruleIds = [...(input.ruleIds ?? [])];
  const evidence = [...(input.evidence ?? [])];
  const explain: EdenExplainFields = {
    what: present(input.what) ?? answer,
    why: present(input.why),
    change: present(input.change),
    impact: present(input.impact),
    ruleOrSource: [...ruleIds, ...evidence],
    recommendation: present(input.recommendation),
    permittedAction: present(input.permittedAction),
    approval: present(input.approval),
    evidence,
  };
  const hasRule = Boolean(answer) && ruleIds.length > 0;
  if (!hasRule) {
    return {
      request,
      status: "BLOCKED",
      readiness: "NOT_READY",
      answer: null,
      ruleIds: [],
      evidence: [],
      gaps: [KNOWLEDGE_GAP, EXPLAIN_FIELD_GAP],
      explain: { ...explain, what: null, ruleOrSource: [], evidence: [] },
    };
  }
  const missingContext = [
    explain.why,
    explain.change,
    explain.impact,
    explain.recommendation,
    explain.permittedAction,
    explain.approval,
  ].some((field) => !field);
  return {
    request,
    status: "READY",
    readiness: missingContext ? "UNKNOWN" : "READY",
    answer,
    ruleIds,
    evidence,
    gaps: missingContext ? [EXPLAIN_FIELD_GAP] : [],
    explain,
  };
}
