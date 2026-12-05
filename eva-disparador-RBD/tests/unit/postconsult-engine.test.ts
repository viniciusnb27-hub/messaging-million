import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import { describe, expect, it } from "vitest";

const read = (path: string) => readFile(resolve(process.cwd(), path), "utf8");

describe("eva-postconsult-engine contract", () => {
  it("is gated, leased and uses the guarded outbox path", async () => {
    const src = await read("supabase/functions/eva-postconsult-engine/index.ts");
    expect(src).toContain("requireInternalRequest");
    expect(src).toContain("OUTBOUND_MESSAGES_ENABLED");
    expect(src).toContain("acquire_job_lease");
    expect(src).toContain("eva_whatsapp_contact_blocked");
    expect(src).toContain("readBlacklistRows");
    expect(src).toContain("deliverTextMessage");
    expect(src).toContain("idempotencyKey: `postconsult:${touchId}`");
    // claim antes de qualquer envio (at-most-once)
    expect(src.indexOf("eva_postconsult_claim")).toBeLessThan(src.indexOf("deliverTextMessage("));
  });

  it("the scheduler keeps the three jobs off by default", async () => {
    const env = await read("deploy/env/scheduler.env.example");
    for (const name of [
      "EVA_POSTCONSULT_ENGINE_ENABLED",
      "EVA_CONVERSATION_INSIGHTS_WORKER_ENABLED",
      "EVA_CONVERSATION_OUTCOMES_WORKER_ENABLED",
    ]) {
      expect(env).toMatch(new RegExp(`^${name}=false$`, "m"));
    }
  });

  it("the migrations create every flag disabled and the 8h-20h window", async () => {
    const sql = await read(
      "supabase/migrations/20261027180000_eva_indicacao_pesquisa_resultado.sql",
    );
    expect(sql).toMatch(/'eva\.referral_request', false/);
    expect(sql).toMatch(/'eva\.satisfaction_survey', false/);
    expect(sql).toMatch(/'eva\.conversation_outcomes_events', false/);
    expect(sql).toContain("v_hour < 8 or v_hour >= 20");
    expect(sql).toContain("'channel', 'INDICACAO'");
  });
});
