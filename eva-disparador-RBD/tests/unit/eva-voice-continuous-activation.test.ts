import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";
import {
  activationRequest,
  assertOperatorGate,
  assertReady,
  campaignFingerprint,
  deviceIds,
  historyResetRequest,
} from "../../scripts/voice/activate-continuous-voice.mjs";

const sql = readFileSync(
  "supabase/migrations/20260906194854_eva_voice_continuous_activation.sql",
  "utf8",
);
const workflow = readFileSync(".github/workflows/activate-eva-continuous-voice.yml", "utf8");

describe("continuous receptive voice activation", () => {
  it("requires recoverable reset confirmation and exact bounded counts before mutations", () => {
    const env = {
      RESET_CONFIRMATION: "ARCHIVE_MOBIMEDICAL_HISTORY_RECOVERABLY",
      RESET_EXPECTED_CONVERSATIONS: "64",
      RESET_EXPECTED_MESSAGES: "844",
    };
    expect(historyResetRequest("actor", env)).toMatchObject({
      p_expected_conversations: 64,
      p_expected_messages: 844,
    });
    for (const field of Object.keys(env)) {
      expect(() => historyResetRequest("actor", { ...env, [field]: "" })).toThrow();
    }
    for (const value of ["-1", "1.5", "NaN", "1000001"]) {
      expect(() =>
        historyResetRequest("actor", { ...env, RESET_EXPECTED_MESSAGES: value }),
      ).toThrow();
    }
  });
  const sha = "a".repeat(40);
  const ready = { status: "ok", checks: { config: { status: "ok" }, supabase: { status: "ok" } } };
  it("requires exact healthy release evidence", () => {
    expect(() => assertReady(sha, new Headers({ "x-eva-release": sha }), ready)).not.toThrow();
    expect(() =>
      assertReady(sha, new Headers({ "x-eva-release": "b".repeat(40) }), ready),
    ).toThrow();
    expect(() =>
      assertReady(sha, new Headers({ "x-eva-release": sha }), { status: "ok" }),
    ).toThrow();
  });
  it("requires explicit activation, existing-credit budget and runtime verification", () => {
    const gate = {
      GITHUB_REF: "refs/heads/main",
      ACTIVATION_CONFIRMATION: "ENABLE_EVA_CONTINUOUS_VOICE",
      BUDGET_CONFIRMATION: "EXISTING_CREDITS_AUTO_RECHARGE_OFF",
      EVA_SCHEDULER_MODE_VERIFIED: "true",
    };
    expect(() => assertOperatorGate(gate)).not.toThrow();
    for (const field of Object.keys(gate)) {
      expect(() => assertOperatorGate({ ...gate, [field]: "" })).toThrow();
    }
  });
  it("pins the approved agent and four eligible devices, with stable idempotency", () => {
    const request = activationRequest("actor");
    expect(request.p_device_ids).toEqual(deviceIds);
    expect(new Set(deviceIds).size).toBe(4);
    expect(request.p_agent_id).toBe("6bffe308-48d7-45d6-84ab-883035fe3231");
    expect(request.p_idempotency_key).toBe(activationRequest("actor").p_idempotency_key);
    expect(request).not.toHaveProperty("api_key");
  });
  it("detects campaign changes independently of API ordering", () => {
    const rows = [
      { id: "b", status: "paused" },
      { id: "a", status: "pending" },
    ];
    expect(campaignFingerprint(rows)).toBe(campaignFingerprint([...rows].reverse()));
    expect(campaignFingerprint(rows)).not.toBe(
      campaignFingerprint([{ id: "b", status: "completed" }]),
    );
    expect(() => campaignFingerprint([{ id: "b", status: "running" }])).toThrow();
  });
  it("keeps service authentication, real owner and company capability checks", () => {
    expect(sql).toContain("private.eva_is_c_level_owner(p_actor_user_id)");
    expect(sql).toContain("private.eva_effective_capabilities(p_empresa_id, p_actor_user_id)");
    expect(sql).toContain("service_role_required");
    expect(sql).toContain("from public, anon, authenticated");
    expect(sql).toContain("language sql security definer set search_path = pg_catalog");
    expect(sql).not.toContain("set_config");
  });
  it("preserves budgets and records canonical command/event receipts", () => {
    expect(sql).toContain("pg_advisory_xact_lock");
    expect(sql).toContain("voice_activation_idempotency_conflict");
    expect(sql).toContain("public.eva_commands");
    expect(sql).toContain("public.eva_event_ledger");
    expect(sql).not.toMatch(/set\s+used_attempts\s*=/i);
    expect(sql).not.toMatch(/update\s+(?:public\.)?(?:conversations|blast_campaigns)\b/i);
    expect(sql).toContain("v_scope.used_attempts >= v_scope.max_attempts");
  });
  it("does not expand effect policy or overwrite unrelated bindings", () => {
    expect(sql).toContain("voice_activation_reply_effect_disabled");
    expect(sql).not.toMatch(/(?:insert into|update|delete from) private\.eva_external_effect/);
    expect(sql).not.toMatch(/delete from public\.agent_devices/);
    expect(sql).toContain(
      "where agent_id = p_agent_id and device_id = v_device and lifecycle <> 'active'",
    );
    expect(sql).toContain("'mirror_inbound', 'eleven_flash_v2_5', 'opus_48000_64', 600");
  });
  it("terminalizes only stale unclaimed receptive jobs within new scopes", () => {
    expect(sql).toContain("created_at < now() - interval '24 hours'");
    expect(sql).toContain("and claimed_at is null and claim_token is null");
    expect(sql).toContain(
      "and route_kind = 'spontaneous_inbound' and status in ('pending', 'failed')",
    );
    expect(sql).toContain("staleInboundJobsCancelled");
  });
  it("uses pinned SSH read-only verification and no rollback or message send", () => {
    expect(workflow).toContain("StrictHostKeyChecking=yes");
    expect(workflow).toContain("AGENT_REPLIES_ENABLED=true");
    expect(workflow).toContain("OUTBOUND_MESSAGES_ENABLED=false");
    expect(workflow).not.toMatch(
      /docker (?:stop|run|rm)|rollback|send-message|WHATSAPP_CAMPAIGNS_ENABLED=/,
    );
    expect(workflow).toContain("ELEVENLABS_ZERO_RETENTION_MODE=true");
  });
});
