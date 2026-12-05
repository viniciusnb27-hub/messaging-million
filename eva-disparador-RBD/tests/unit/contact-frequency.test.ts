import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import { beforeEach, describe, expect, it } from "vitest";
import {
  checkContactFrequency,
  contactFrequencyRetryMs,
  readContactFrequencyDecision,
  recordProactiveContact,
  resetContactFrequencyModes,
  type FrequencyRpc,
} from "../../supabase/functions/_shared/contactFrequency.ts";

const readProjectFile = (path: string) => readFile(resolve(process.cwd(), path), "utf8");
const EMPRESA = "e1000000-0000-4000-8000-000000000001";

const rpcReturning =
  (data: unknown, error: unknown = null): FrequencyRpc =>
  async () => ({ data, error });

describe("contact frequency decision", () => {
  beforeEach(() => resetContactFrequencyModes());

  it("releases in shadow mode and keeps the would-block mark", async () => {
    const decision = await checkContactFrequency(
      rpcReturning({ allowed: true, reason: "daily_limit", mode: "shadow", wouldBlock: true }),
      { empresaId: EMPRESA, channel: "whatsapp", destination: "5511999990001" },
    );
    expect(decision).toEqual({
      allowed: true,
      reason: "daily_limit",
      mode: "shadow",
      wouldBlock: true,
      retryAfterSeconds: null,
    });
  });

  it("blocks in enforce mode with the retry the database computed", async () => {
    const decision = await checkContactFrequency(
      rpcReturning({
        allowed: false,
        reason: "weekly_limit",
        mode: "enforce",
        wouldBlock: true,
        retryAfterSeconds: 7200,
      }),
      { empresaId: EMPRESA, channel: "email", destination: "ana@example.invalid" },
    );
    expect(decision.allowed).toBe(false);
    expect(contactFrequencyRetryMs(decision)).toBe(7200 * 1000);
  });

  it("fails open when the check errors and no enforce mode was seen (shadow)", async () => {
    const decision = await checkContactFrequency(
      rpcReturning(null, { code: "PGRST202", message: "function missing" }),
      { empresaId: EMPRESA, channel: "whatsapp", destination: "5511999990001" },
    );
    expect(decision).toMatchObject({ allowed: true, reason: "check_unavailable", mode: "shadow" });
  });

  it("fails closed when the check errors after the company was seen in enforce mode", async () => {
    readContactFrequencyDecision(EMPRESA, { allowed: true, mode: "enforce" }, null);
    const failing: FrequencyRpc = async () => {
      throw new Error("network");
    };
    const decision = await checkContactFrequency(failing, {
      empresaId: EMPRESA,
      channel: "whatsapp",
      destination: "5511999990001",
    });
    expect(decision).toMatchObject({
      allowed: false,
      reason: "check_unavailable",
      mode: "enforce",
    });
    expect(contactFrequencyRetryMs(decision)).toBe(15 * 60 * 1000);
  });

  it("records only accepted sends and never throws", async () => {
    const calls: Array<{ fn: string; args: Record<string, unknown> }> = [];
    const rpc: FrequencyRpc = async (fn, args) => {
      calls.push({ fn, args });
      return { data: true, error: null };
    };
    const input = {
      empresaId: EMPRESA,
      channel: "whatsapp" as const,
      destination: "5511999990001",
      source: "blast" as const,
      wouldBlock: true,
    };
    expect(await recordProactiveContact(rpc, input)).toBe(true);
    expect(calls[0]).toEqual({
      fn: "eva_contact_proactive_record",
      args: {
        p_empresa_id: EMPRESA,
        p_channel: "whatsapp",
        p_destination: "5511999990001",
        p_source: "blast",
        p_would_block: true,
      },
    });
    expect(await recordProactiveContact(rpcReturning(null, { message: "down" }), input)).toBe(
      false,
    );
  });
});

describe("contact frequency in the proactive workers", () => {
  it("checks after the existing gates and records after the accepted send", async () => {
    const followup = await readProjectFile("supabase/functions/followup-engine/index.ts");
    expect(followup.indexOf('"eva_followup_send_gate"')).toBeLessThan(
      followup.indexOf("checkContactFrequency(rpc"),
    );
    expect(followup.indexOf("checkContactFrequency(rpc")).toBeLessThan(
      followup.indexOf("await claim(supabase, cand)"),
    );
    expect(followup.indexOf('await finish("SENT")')).toBeLessThan(
      followup.indexOf("recordProactiveContact(rpc"),
    );

    const blast = await readProjectFile("supabase/functions/blast-processor/index.ts");
    expect(blast.indexOf('"eva_blast_contact_client_gate"')).toBeLessThan(
      blast.indexOf("checkContactFrequency(frequencyRpc"),
    );
    expect(blast.indexOf("checkContactFrequency(frequencyRpc")).toBeLessThan(
      blast.indexOf("const admission = await authorizeDispatch()"),
    );
    expect(blast).toContain('releaseDispatchClaim(\n      "contact_frequency_limited"');
    expect(blast.indexOf('outcome: "confirmed"')).toBeLessThan(blast.indexOf('source: "blast"'));

    const email = await readProjectFile("supabase/functions/email-delivery-worker/index.ts");
    expect(email.indexOf("isCrmSuppressed(service, campaign, recipient)")).toBeLessThan(
      email.indexOf("checkContactFrequency(frequencyRpc"),
    );
    expect(email).toContain('campaign && outbox.category === "marketing"');
    expect(email.indexOf("await markAccepted(")).toBeLessThan(
      email.indexOf('source: "email_campaign"'),
    );
  });

  it("ships the flag off with shadow as the default mode", async () => {
    const migration = await readProjectFile(
      "supabase/migrations/20261101140000_eva_teto_contato_canais.sql",
    );
    expect(migration).toContain("values ('eva.teto_contato_canais', false)");
    expect(migration).toContain("mode text not null default 'shadow'");
    expect(migration).toContain("v_enforce := v_flag and v_mode = 'enforce'");
    expect(migration).toContain("-- dono: Ederson");
    expect(migration).toContain("after insert on public.email_suppressions");
  });
});
