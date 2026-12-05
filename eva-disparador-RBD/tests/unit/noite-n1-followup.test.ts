import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import { describe, expect, it } from "vitest";
import { renderFollowupTemplate } from "../../supabase/functions/_shared/followup-engine.ts";

const read = (path: string) => readFile(resolve(process.cwd(), path), "utf8");
const MIGRATION = "supabase/migrations/20261027160000_eva_noite_n1_followup_endurecimento.sql";
const BASE = "supabase/migrations/20261025190400_eva_followup_engine.sql";

describe("noite N1: follow-up automático", () => {
  it("item 1: three different lead_no_reply messages at 1h, 24h and 72h", async () => {
    const base = await read(BASE);
    expect(base).toContain("lead_steps_minutes integer[] not null default '{60,1440,4320}'");
    const bodies = [...base.matchAll(/'lead_no_reply', (\d), '([^']+)'/g)].map((m) => m[2]);
    expect(bodies).toHaveLength(3);
    expect(new Set(bodies).size).toBe(3);
  });

  it("item 2: payment recovery has a 30 min and a 24 h step, both carrying the link", async () => {
    const base = await read(BASE);
    const migration = await read(MIGRATION);
    expect(base).toContain("payment_delay_minutes integer not null default 30");
    expect(migration).toContain("payment_reminder_minutes integer not null default 1440");
    expect(migration).toContain("(null, 'payment_abandoned', 2,");
    const reminder = renderFollowupTemplate(
      "Oi{{nome}}! Passando para lembrar do seu link de pagamento: {{link}}. Se não quiser mais mensagens, responda SAIR.",
      { nome: " Ana", link: "https://www.asaas.com/i/x" },
    );
    expect(reminder).toContain("https://www.asaas.com/i/x");
    expect(reminder).toContain("SAIR");
  });

  it("item 3: the incomplete-signup reminder exists and fires once per registration", async () => {
    const base = await read(BASE);
    expect(base).toContain("'signup_incomplete', 1,");
    expect(base).toContain("t.touch_kind = 'signup_incomplete' and t.subject_ref = ch.id::text");
  });

  it("everything stays off: no migration or scheduler default turns sending on", async () => {
    const migration = await read(MIGRATION);
    expect(migration).not.toMatch(/enabled\s*=\s*true/i);
    expect(migration).not.toMatch(/insert into private\.eva_followup_settings\s*\([^)]*enabled/i);
    const scheduler = await read("scripts/eva-scheduler.mjs");
    expect(scheduler).toContain('env.EVA_FOLLOWUP_ENGINE_ENABLED === "true"');
  });

  it("the 8h-20h window and the chip ceiling are enforced by the database gate", async () => {
    const migration = await read(MIGRATION);
    expect(migration).toContain("followup_window_8_20");
    expect(migration).toContain("greatest(s.business_start, time '08:00')");
    expect(migration).toContain("least(s.business_end, time '20:00')");
    expect(migration).toContain("max_per_chip_day integer not null default 30");
    expect(migration).toContain("eva_chip_pool_capacity");
    expect(migration).toMatch(/revoke all on function public\.eva_followup_send_gate\(uuid\)/);
    expect(migration).toContain(
      "grant execute on function public.eva_followup_send_gate(uuid) to service_role",
    );
    expect(migration).toContain("set search_path = ''");
  });

  it("the Edge asks the gate BEFORE reserving the touch and fails closed", async () => {
    const source = await read("supabase/functions/followup-engine/index.ts");
    const gate = source.indexOf('"eva_followup_send_gate"');
    expect(gate).toBeGreaterThan(-1);
    expect(gate).toBeLessThan(source.indexOf("await claim("));
    expect(source).toContain("gateError ||");
    expect(source).toContain("allowed !== true");
    expect(source).toContain("deferred");
  });

  it("delivery goes through the existing outbox with an idempotency key per touch", async () => {
    const source = await read("supabase/functions/followup-engine/index.ts");
    expect(source).toContain("deliverTextMessage(");
    expect(source).toContain("idempotencyKey: `followup-engine:${touchId}`");
    expect(source).toContain('source: "followup"');
  });
});
