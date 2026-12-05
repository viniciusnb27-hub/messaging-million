import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import { describe, expect, it } from "vitest";

const migrationPath = "supabase/migrations/20261103200000_eva_email_aquecimento_teto.sql";
const read = (path: string) => readFile(resolve(process.cwd(), path), "utf8");

describe("e-mail warm-up daily cap contract", () => {
  it("adds the flag OFF with an owner note and a conservative default cap", async () => {
    const sql = await read(migrationPath);
    expect(sql).toContain("-- dono:");
    expect(sql).toMatch(/values \('eva\.email_aquecimento_teto', false\)/);
    expect(sql).toContain("daily_cap integer not null default 200");
    expect(sql).toContain("enable row level security");
  });

  it("keeps the claim signature and only limits marketing", async () => {
    const sql = await read(migrationPath);
    expect(sql).toContain("create or replace function public.claim_email_delivery_outbox(");
    expect(sql).toContain("p_limit integer,");
    expect(sql).toContain("p_worker_id uuid");
    expect(sql).toContain("returns setof public.email_delivery_outbox");
    expect(sql).toContain("ranked.category <> 'marketing'");
    expect(sql).toContain("ranked.remaining is null");
    expect(sql).toContain("ranked.position <= ranked.remaining");
    expect(sql).toContain("eva_external_effect_allowed_internal");
    expect(sql).toContain("for update of outbox skip locked");
    expect(sql).toContain("to service_role;");
  });

  it("counts accepted and in-flight marketing sent today in Sao Paulo time", async () => {
    const sql = await read(migrationPath);
    expect(sql).toContain("'America/Sao_Paulo'");
    expect(sql).toContain("outbox.category = 'marketing'");
    expect(sql).toContain("outbox.accepted_at >= v_day_start");
    expect(sql).toContain("outbox.status = 'sending' and outbox.claimed_at >= v_day_start");
  });

  it("does not touch the delivery worker", async () => {
    const worker = await read("supabase/functions/email-delivery-worker/index.ts");
    expect(worker).not.toContain("eva_email_warmup");
  });
});
