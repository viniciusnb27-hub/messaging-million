// Source contract, NOT a PostgreSQL execution proof (the CI database job applies it).
import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";

const sql = readFileSync(
  "supabase/migrations/20261101400000_eva_patient_registration_login_ambiguous_delivery.sql",
  "utf8",
);
const login = readFileSync(
  "supabase/migrations/20261029470000_eva_patient_login_ambiguous_delivery_verify.sql",
  "utf8",
);

describe("first WhatsApp code of a sign-up that found an existing account (30/10)", () => {
  it("wraps the current command once, keeping the chain below it", () => {
    expect(sql).toContain(
      "alter function private.eva_patient_auth_command(text,jsonb)\n  rename to eva_patient_auth_command_pre_registration_login_ambiguous;",
    );
    expect(sql).toContain(
      "return private.eva_patient_auth_command_pre_registration_login_ambiguous(p_action,p_payload);",
    );
    expect(sql).toContain("security definer set search_path=''");
    expect(sql).toMatch(/SECURITY DEFINER \(justificativa\)/);
    expect(sql).toContain(
      "revoke all on function private.eva_patient_auth_command(text,jsonb) from public,anon,authenticated;",
    );
    expect(sql).toContain(
      "grant execute on function private.eva_patient_auth_command(text,jsonb) to service_role;",
    );
    expect(sql).toContain("is distinct from 'service_role'");
  });

  it("rearms only a failed WhatsApp verify of this browser, still valid and not locked", () => {
    for (const guard of [
      "p_action='verify_reserve'",
      "n.delivery_channel='WHATSAPP'",
      "n.status='FAILED'",
      "n.user_id is not null",
      "n.attempts<5",
      "n.verify_lease is null",
      "n.expires_at>now()",
      "n.browser_hash=v_browser",
    ])
      expect(sql).toContain(guard);
  });

  it("accepts the sign-up send key only when it is the latest send and stayed ambiguous", () => {
    expect(sql).toContain("order by h.created_at desc\n              limit 1");
    expect(sql).toContain(
      "last_send.idempotency_key like 'patient-native-registration:'||n.token_hash||':%'",
    );
    expect(sql).toContain("last_send.status='delivery_unknown'");
    expect(sql).toContain("last_send.source='clinic_first_access_otp'");
    // The login code keeps its own rule (27/10); this layer does not widen it.
    expect(login).toContain("o.idempotency_key='patient-native-auth:'||n.token_hash");
  });

  it("puts the challenge back to FAILED when the layer below refuses the attempt", () => {
    expect(sql).toContain("if coalesce(v_result->>'lease','')='' then");
    expect(sql).toContain(
      "set status='FAILED'\n         where token_hash=v_hash and status='SENT' and verify_lease is null;",
    );
  });
});
