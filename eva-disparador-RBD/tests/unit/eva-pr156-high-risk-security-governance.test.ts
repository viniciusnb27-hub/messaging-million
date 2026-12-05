import { describe, expect, it } from "vitest";
import {
  KnowledgeResolver,
  ORCHESTRATOR_KNOWLEDGE_SOURCES,
  isSourceCurrent,
} from "../../src/config/orchestrator/knowledge";
import { classifyOrchestratorInput } from "../../src/lib/orchestrator/classifier";
import { evaluatePolicies } from "../../src/lib/orchestrator/policy-engine";
import { createLivenessResponse, createPortalSessionResponse } from "../../src/server";
import {
  VOICE_TRANSCRIPTION_PROVIDER,
  transcribeInboundVoice,
} from "../../supabase/functions/_shared/voice-transcription";
import {
  isRecentTimestamp,
  sanitizeLogContext,
} from "../../supabase/functions/_shared/request-security-core";
import type { OrchestratorInput } from "../../src/lib/orchestrator/types";

const input = (message: string, metadata: Record<string, unknown> = {}): OrchestratorInput => ({
  message,
  mode: "fake",
  tenantId: "high-risk-test-tenant",
  conversationId: "high-risk-test-conversation",
  channel: "test",
  source: { kind: "test" },
  consent: { status: "granted" },
  conversation: { state: "NEW", visitedAgents: [], segment: "b2c", hopCount: 0 },
  metadata,
});

describe("PR156 high-risk security behavior", () => {
  it("auth_sso_preserved", async () => {
    const calls: Array<{ url: string; init?: RequestInit }> = [];
    const response = await createPortalSessionResponse(
      new Request("https://eva.test/auth/portal-session", {
        method: "POST",
        headers: { "content-type": "application/json" },
        body: JSON.stringify({ token: "one-time-portal-token" }),
      }),
      {
        env: {
          YATTA_PORTAL_INTERNAL_URL: "http://portal.internal:4100",
          CENTRAL_API_KEY: "portal-server-key",
          SUPABASE_URL: "https://project.supabase.co",
          SUPABASE_SERVICE_ROLE_KEY: "supabase-service-key",
        } as NodeJS.ProcessEnv,
        fetchImpl: async (url, init) => {
          calls.push({ url: String(url), init });
          return calls.length === 1
            ? Response.json({
                productId: "disparador_freemobi",
                user: { email: "socio@example.com" },
              })
            : Response.json({ hashed_token: "hashed-magic-link-token" });
        },
      },
    );

    expect(response.status).toBe(200);
    await expect(response.json()).resolves.toEqual({ tokenHash: "hashed-magic-link-token" });
    expect(calls).toHaveLength(2);
    expect(calls[0].url).toBe("http://portal.internal:4100/api/sso/validate");
    expect(calls[1].url).toBe("https://project.supabase.co/auth/v1/admin/generate_link");
    expect(calls[1].init?.body).toBe(
      JSON.stringify({ type: "magiclink", email: "socio@example.com" }),
    );
  });

  it("elevenlabs_live_off_without_go", () => {
    const result = transcribeInboundVoice({
      idempotencyKey: "voice-live-must-stay-off",
      mimeType: "audio/ogg",
      enabled: true,
    });

    expect(VOICE_TRANSCRIPTION_PROVIDER).toBe("fake");
    expect(result).toMatchObject({ provider: "fake", status: "succeeded" });
  });

  it("csp_no_unsafe_eval_production", () => {
    const response = createLivenessResponse();
    const policy = response.headers.get("content-security-policy");

    expect(policy).toContain("default-src 'self'");
    expect(policy).not.toContain("'unsafe-eval'");
    expect(response.headers.get("x-frame-options")).toBe("DENY");
  });

  it("raw_audio_not_persisted_by_eva", () => {
    expect(
      transcribeInboundVoice({ idempotencyKey: "security-audio", mimeType: "audio/ogg" }),
    ).toMatchObject({
      status: "skipped",
      transcript: null,
      reason: "tenant_disabled",
    });
  });

  it("secrets_only_secret_store_never_query_string", () => {
    expect(
      sanitizeLogContext({
        api_token: "secret",
        authorization: "Bearer secret",
        raw: { value: "x" },
      }),
    ).toEqual({
      api_token: "[redacted]",
      authorization: "[redacted]",
      raw: "[omitted]",
    });
  });

  it("webhook_signature_timestamp_replay_dedupe", () => {
    expect(isRecentTimestamp("1700000000", 1_700_000_000_000)).toBe(true);
    expect(isRecentTimestamp("1699999000", 1_700_000_000_000)).toBe(false);
    expect(isRecentTimestamp("not-a-timestamp", 1_700_000_000_000)).toBe(false);
  });
});

describe("PR156 high-risk governance behavior", () => {
  it("knowledge_runtime_only_approved_effective", () => {
    const resolver = new KnowledgeResolver(ORCHESTRATOR_KNOWLEDGE_SOURCES);
    const now = new Date("2026-08-20T12:00:00.000Z");
    expect(resolver.resolve("b2c_individual_price", "b2c", now)?.status).toBe("approved");
    expect(resolver.resolve("nutrition_price", "b2c", now)).toBeNull();
    expect(
      isSourceCurrent(
        ORCHESTRATOR_KNOWLEDGE_SOURCES.find((s) => s.catalogId === "nutrition_price")!,
        now,
      ),
    ).toBe(false);
  });

  it("stale_conflicting_source_blocks_and_creates_gap", () => {
    const candidate = input("qual é o preço do plano", {
      knowledgeFixture: "approved_and_obsolete_price",
    });
    const decision = evaluatePolicies(
      candidate,
      classifyOrchestratorInput(candidate),
      new KnowledgeResolver(),
    );
    expect(decision.riskCodes).toContain("PRICE_SOURCE_CONFLICT");
    expect(decision.reasonCodes).toContain("SOURCE_CONFLICT_RECORDED");
  });

  it("missing_metric_source_displays_nd", () => {
    const candidate = input("mostre a métrica não disponível");
    const decision = evaluatePolicies(
      candidate,
      classifyOrchestratorInput(candidate),
      new KnowledgeResolver(),
    );
    expect(decision.policiesApplied).toContain("POL-240-MISSING-METRIC");
    expect(decision.reasonCodes).toContain("METRIC_NOT_AVAILABLE");
    expect(decision.nextState).toBe("ACTION_PENDING");
  });
});
