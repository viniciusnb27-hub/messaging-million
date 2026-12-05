import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import { describe, expect, it } from "vitest";

const read = (path: string) => readFile(resolve(process.cwd(), path), "utf8");

describe("WhatsApp password recovery purpose", () => {
  it("selects and revalidates the unique active receptive route without changing historical migrations", async () => {
    const sql = await read(
      "supabase/migrations/20260922162136_eva_patient_password_recovery_active_receptive_route.sql",
    );
    expect(sql).toContain("when count(*) = 1");
    expect(sql).toContain("binding.lifecycle = 'active'");
    expect(sql).toContain("agent.type = 'receptive'");
    expect(sql).toContain("agent.status = 'active'");
    expect(sql).toContain("assignment.empresa_id = p_empresa_id");
    expect(sql).toContain("agent.empresa_id = p_empresa_id");
    expect(sql).toContain("from public, anon, authenticated, service_role");
    expect(
      sql.match(
        /c.device_id = private.eva_patient_password_recovery_select_active_receptive_device\(c.empresa_id\)/g,
      ),
    ).toHaveLength(3);
    expect(sql).not.toContain("default_agent_id");
  });

  it("uses a private purpose-bound challenge with rate limits and atomic consumption", async () => {
    const migration = await read(
      "supabase/migrations/20260922122506_eva_patient_whatsapp_password_recovery_purpose.sql",
    );
    expect(migration).toContain("eva_patient_password_recovery_challenges");
    expect(migration).toContain(
      "status in ('ISSUED','PASSWORD_UPDATE_CLAIMED','CONSUMED','EXPIRED','REVOKED')",
    );
    expect(migration).toContain(">=3");
    expect(migration).toContain(">=10");
    expect(migration).toContain("status='CONSUMED'");
    expect(migration).toContain("PASSWORD_UPDATE_CLAIMED");
    expect(migration).toContain("interval '10 minutes'");
    expect(migration).toContain("v_auth_phone<>regexp_replace(coalesce(p.phone");
    expect(migration).toContain("pg_advisory_xact_lock");
    expect(migration).toContain("p_otp_sha256 is null");
    expect(migration).toContain("v_lead_count<>1");
    expect(migration).toContain("otp_sha256");
    expect(migration).toContain("v_auth_phone is distinct from c.phone");
    expect(migration).toContain("a.empresa_id=c.empresa_id and a.released_at is null");
    expect(migration).not.toContain("p_password");
  });

  it("reuses the existing OTP worker and outbox without exposing plaintext codes", async () => {
    const worker = await read("supabase/functions/eva-patient-first-access-otp-worker/index.ts");
    const lookup = await read("supabase/functions/eva-patient-account-lookup/index.ts");
    const recovery = await read("supabase/functions/eva-patient-password-recovery/index.ts");
    expect(worker).toContain("eva_patient_password_recovery_candidates");
    expect(worker).toContain("eva_patient_password_recovery_issue");
    expect(worker).toContain("eva_patient_password_recovery_delivery_record");
    expect(worker).toContain('purpose === "PASSWORD_RECOVERY"');
    expect(worker).not.toContain("console.log(plain");
    expect(lookup).toContain('payload.action === "password_recovery"');
    expect(recovery).toContain("eva_patient_password_recovery_verify");
    expect(recovery).toContain("updateUserById");
    expect(recovery).toContain("eva_patient_password_recovery_consume");
    const inventory = JSON.parse(await read("supabase/functions/inventory.json"));
    expect(inventory.functions["eva-patient-password-recovery"].auth_mode).toBe(
      "purpose_bound_otp",
    );
    expect(worker).toContain("deliveryGeneration");
    expect(worker).toContain("recorded !== true");
  });
});
