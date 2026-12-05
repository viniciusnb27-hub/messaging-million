import { describe, expect, it } from "vitest";
import {
  createNotionCandidateChange,
  isNotionWebhookReplay,
  notionOAuthReadiness,
  recordNotionCandidateEdenCommit,
  reviewNotionCandidateChange,
} from "../../src/lib/eva/notion-governance";
import {
  isRecentNotionWebhookTimestamp,
  verifyNotionWebhookSignature,
} from "../../supabase/functions/_shared/notion-governance";

const sha = (suffix: string) => `${"a".repeat(63)}${suffix}`;

const validCandidate = () =>
  createNotionCandidateChange({
    sourceEventId: "notion-event-001",
    sensitiveDomain: "price",
    ruleKey: "price_policy_demo",
    sourceVersion: "2026-08-20",
    sourceHash: sha("1"),
    proposedHash: sha("2"),
    diff: { before: "R$ 10", after: "R$ 20" },
    submittedBy: "maker@eva.test",
  });

describe("Notion governed candidate changes", () => {
  it("[HIGH_RISK:notion_candidate_change_for_sensitive_rules] keeps a sensitive Notion edit as a candidate with hash lineage", () => {
    const result = validCandidate();
    expect(result).toMatchObject({ accepted: true, candidate: { state: "PENDING_POLICY_REVIEW" } });
    if (!result.accepted) throw new Error("candidate must be accepted");
    expect(result.candidate.externalEffects).toBe(false);
    expect(result.candidate.sourceHash).toHaveLength(64);
  });

  it("denies unknown sensitive domains and malformed lineage instead of widening authority", () => {
    expect(
      createNotionCandidateChange({
        sourceEventId: "notion-event-002",
        sensitiveDomain: "unknown_domain",
        ruleKey: "rule_key",
        sourceVersion: "v1",
        sourceHash: sha("1"),
        proposedHash: sha("2"),
        diff: {},
        submittedBy: "maker@eva.test",
      }),
    ).toMatchObject({ accepted: false, reason: "sensitive_domain_not_allowlisted" });
  });

  it("requires an independent C-Level review before an Eden commit can be recorded", () => {
    const created = validCandidate();
    if (!created.accepted) throw new Error("candidate must be accepted");
    expect(
      reviewNotionCandidateChange(created.candidate, {
        actor: "maker@eva.test",
        actorIsCLevel: true,
        decision: "APPROVE_FOR_EDEN_REVIEW",
        reason: "looks good",
      }),
    ).toMatchObject({ accepted: false, reason: "maker_checker_required" });

    const reviewed = reviewNotionCandidateChange(created.candidate, {
      actor: "reviewer@eva.test",
      actorIsCLevel: true,
      decision: "APPROVE_FOR_EDEN_REVIEW",
      reason: "policy approved; canonical commit still required",
    });
    expect(reviewed).toMatchObject({
      accepted: true,
      candidate: { state: "PENDING_EDEN_REVIEW" },
      requiredNextStep: "EDEN_COMMIT",
    });
    if (!reviewed.accepted) throw new Error("review must be accepted");
    expect(
      recordNotionCandidateEdenCommit(reviewed.candidate, {
        actor: "reviewer@eva.test",
        actorIsCLevel: true,
        edenCommitSha: "f".repeat(40),
      }),
    ).toMatchObject({ accepted: true, candidate: { state: "EDEN_COMMITTED" } });
  });
});

describe("Notion OAuth and webhook boundaries", () => {
  it("fails closed while server-side OAuth configuration is absent", () => {
    expect(notionOAuthReadiness({})).toEqual({
      state: "EXTERNAL_AUTH_PENDING",
      serverSideOnly: true,
      oauthStartAllowed: false,
      providerNetworkAllowed: false,
      externalEffects: false,
    });
    expect(
      notionOAuthReadiness({
        NOTION_OAUTH_CLIENT_ID: "client-id",
        NOTION_OAUTH_CLIENT_SECRET: "server-secret",
        NOTION_OAUTH_REDIRECT_URI: "https://eva.example/oauth/notion",
      }),
    ).toMatchObject({ state: "CONFIGURED_AWAITING_USER_AUTH", oauthStartAllowed: false });
  });

  it("validates signed fresh webhook input and rejects missing-secret/replay input", async () => {
    const timestamp = String(Math.floor(Date.now() / 1000));
    const rawBody = '{"event_id":"notion-event-001"}';
    const secret = "notion-webhook-secret";
    const key = await crypto.subtle.importKey(
      "raw",
      new TextEncoder().encode(secret),
      { name: "HMAC", hash: "SHA-256" },
      false,
      ["sign"],
    );
    const bytes = new Uint8Array(
      await crypto.subtle.sign("HMAC", key, new TextEncoder().encode(`${timestamp}.${rawBody}`)),
    );
    const signature = [...bytes].map((byte) => byte.toString(16).padStart(2, "0")).join("");
    await expect(
      verifyNotionWebhookSignature({ timestamp, rawBody, signature, secret }),
    ).resolves.toBe(true);
    await expect(
      verifyNotionWebhookSignature({ timestamp, rawBody, signature, secret: undefined }),
    ).resolves.toBe(false);
    expect(isRecentNotionWebhookTimestamp("1699999000", 1_700_000_000_000)).toBe(false);
    expect(isNotionWebhookReplay("notion-event-001", new Set(["notion-event-001"]))).toBe(true);
    expect(isNotionWebhookReplay("notion-event-002", new Set(["notion-event-001"]))).toBe(false);
  });
});
