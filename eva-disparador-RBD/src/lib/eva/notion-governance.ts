/**
 * Runtime guard for the Notion governed-knowledge boundary.
 *
 * Notion is an operational surface, never a canonical authority. This module
 * deliberately models only the internal, effect-free part of the flow; an
 * OAuth grant is a separate user/workspace action and must not be initiated
 * by the application while its server-side configuration is incomplete.
 */

export const NOTION_SENSITIVE_DOMAINS = [
  "price",
  "commission",
  "policy",
  "security",
  "product",
  "finance",
  "identity",
  "tenant_capability",
  "consent",
  "privacy",
  "business_rule",
] as const;

export type NotionSensitiveDomain = (typeof NOTION_SENSITIVE_DOMAINS)[number];
export type CandidateState =
  | "PENDING_POLICY_REVIEW"
  | "PENDING_EDEN_REVIEW"
  | "REJECTED"
  | "EDEN_COMMITTED";

export type NotionCandidateChange = {
  sourceEventId: string;
  sensitiveDomain: NotionSensitiveDomain;
  ruleKey: string;
  sourceVersion: string;
  sourceHash: string;
  proposedHash: string;
  diff: Record<string, unknown>;
  submittedBy: string;
  state: CandidateState;
  externalEffects: false;
};

export type CandidateCreation =
  | { accepted: true; candidate: NotionCandidateChange }
  | { accepted: false; reason: string; externalEffects: false };

const SHA256_HEX = /^[a-f0-9]{64}$/;
const SAFE_KEY = /^[a-z][a-z0-9_:.\-/]{2,159}$/;
const SAFE_ACTOR = /^[a-zA-Z0-9_@.:-]{3,200}$/;

const isRecord = (value: unknown): value is Record<string, unknown> =>
  Boolean(value) && typeof value === "object" && !Array.isArray(value);

export const isNotionSensitiveDomain = (value: unknown): value is NotionSensitiveDomain =>
  typeof value === "string" && (NOTION_SENSITIVE_DOMAINS as readonly string[]).includes(value);

export const createNotionCandidateChange = (input: {
  sourceEventId: string;
  sensitiveDomain: unknown;
  ruleKey: string;
  sourceVersion: string;
  sourceHash: string;
  proposedHash: string;
  diff: unknown;
  submittedBy: string;
}): CandidateCreation => {
  if (!isNotionSensitiveDomain(input.sensitiveDomain))
    return { accepted: false, reason: "sensitive_domain_not_allowlisted", externalEffects: false };
  if (!SAFE_KEY.test(input.sourceEventId) || !SAFE_KEY.test(input.ruleKey))
    return { accepted: false, reason: "invalid_candidate_lineage", externalEffects: false };
  if (!input.sourceVersion.trim() || !SAFE_ACTOR.test(input.submittedBy))
    return {
      accepted: false,
      reason: "invalid_candidate_actor_or_version",
      externalEffects: false,
    };
  if (!SHA256_HEX.test(input.sourceHash) || !SHA256_HEX.test(input.proposedHash))
    return { accepted: false, reason: "invalid_candidate_hash", externalEffects: false };
  if (!isRecord(input.diff))
    return { accepted: false, reason: "invalid_candidate_diff", externalEffects: false };

  return {
    accepted: true,
    candidate: {
      sourceEventId: input.sourceEventId,
      sensitiveDomain: input.sensitiveDomain,
      ruleKey: input.ruleKey,
      sourceVersion: input.sourceVersion.trim(),
      sourceHash: input.sourceHash,
      proposedHash: input.proposedHash,
      diff: input.diff,
      submittedBy: input.submittedBy,
      state: "PENDING_POLICY_REVIEW",
      externalEffects: false,
    },
  };
};

export const reviewNotionCandidateChange = (
  candidate: NotionCandidateChange,
  review: {
    actor: string;
    actorIsCLevel: boolean;
    decision: "APPROVE_FOR_EDEN_REVIEW" | "REJECT";
    reason: string;
  },
):
  | { accepted: true; candidate: NotionCandidateChange; requiredNextStep: "EDEN_COMMIT" | null }
  | { accepted: false; reason: string; externalEffects: false } => {
  if (candidate.state !== "PENDING_POLICY_REVIEW")
    return { accepted: false, reason: "candidate_not_reviewable", externalEffects: false };
  if (!review.actorIsCLevel || !SAFE_ACTOR.test(review.actor))
    return { accepted: false, reason: "clevel_review_required", externalEffects: false };
  if (candidate.submittedBy === review.actor)
    return { accepted: false, reason: "maker_checker_required", externalEffects: false };
  if (!review.reason.trim())
    return { accepted: false, reason: "review_reason_required", externalEffects: false };

  const state: CandidateState =
    review.decision === "APPROVE_FOR_EDEN_REVIEW" ? "PENDING_EDEN_REVIEW" : "REJECTED";
  return {
    accepted: true,
    candidate: { ...candidate, state },
    requiredNextStep: state === "PENDING_EDEN_REVIEW" ? "EDEN_COMMIT" : null,
  };
};

export const recordNotionCandidateEdenCommit = (
  candidate: NotionCandidateChange,
  commit: { actor: string; actorIsCLevel: boolean; edenCommitSha: string },
):
  | { accepted: true; candidate: NotionCandidateChange; edenCommitSha: string }
  | { accepted: false; reason: string; externalEffects: false } => {
  if (candidate.state !== "PENDING_EDEN_REVIEW")
    return { accepted: false, reason: "eden_review_not_approved", externalEffects: false };
  if (!commit.actorIsCLevel || !SAFE_ACTOR.test(commit.actor))
    return { accepted: false, reason: "clevel_commit_record_required", externalEffects: false };
  if (!/^[a-f0-9]{40}$/i.test(commit.edenCommitSha))
    return { accepted: false, reason: "invalid_eden_commit_sha", externalEffects: false };

  return {
    accepted: true,
    candidate: { ...candidate, state: "EDEN_COMMITTED" },
    edenCommitSha: commit.edenCommitSha.toLowerCase(),
  };
};

export const notionOAuthReadiness = (environment: Record<string, string | undefined>) => {
  const configured = [
    environment.NOTION_OAUTH_CLIENT_ID,
    environment.NOTION_OAUTH_CLIENT_SECRET,
    environment.NOTION_OAUTH_REDIRECT_URI,
  ].every((value) => Boolean(value?.trim()));

  return {
    state: configured ? "CONFIGURED_AWAITING_USER_AUTH" : "EXTERNAL_AUTH_PENDING",
    serverSideOnly: true,
    oauthStartAllowed: false,
    providerNetworkAllowed: false,
    externalEffects: false,
  } as const;
};

export const isNotionWebhookReplay = (
  eventId: string,
  seenEventIds: ReadonlySet<string>,
): boolean => !SAFE_KEY.test(eventId) || seenEventIds.has(eventId);
