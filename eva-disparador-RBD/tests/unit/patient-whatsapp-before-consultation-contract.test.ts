import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import { describe, expect, it } from "vitest";

const read = (path: string) => readFile(resolve(process.cwd(), path), "utf8");

describe("WhatsApp-first patient access before consultation", () => {
  it("does not gate OTP candidates or issuance on a provider completion receipt", async () => {
    const migration = await read(
      "supabase/migrations/20260922122109_eva_patient_whatsapp_first_access_before_consultation.sql",
    );
    expect(migration).toContain("alter column completion_receipt_id drop not null");
    expect(migration).toContain("guest_state='FIRST_CONSULTATION_PENDING'");
    expect(migration).toContain("beforeFirstConsultation");
    expect(migration).not.toContain("join private.eva_clinic_provider_completion_receipts c");
    expect(migration).not.toContain(
      "if not found then return jsonb_build_object('outcome','NOT_COMPLETED')",
    );
  });

  it("supports phone-native Auth while retaining the existing email path", async () => {
    const request = await read("supabase/functions/eva-patient-first-access-request/index.ts");
    const login = await read("supabase/functions/eva-auth-login/index.ts");
    const migration = await read(
      "supabase/migrations/20260922122109_eva_patient_whatsapp_first_access_before_consultation.sql",
    );
    expect(request).toContain("eva_patient_first_access_auth_user_lookup_phone");
    expect(request).toContain("phone_confirm: true");
    expect(request).toContain("eva_patient_first_access_otp_bind_phone_account");
    expect(request).toContain(
      'if (userId && lookup.reservedUserId !== userId)\n      return neutral(request, 202, "existing_account_not_reserved");',
    );
    expect(login).toContain("signInWithPassword(");
    expect(login).toContain("phone ? { phone, password }");
    expect(migration).toContain("eva_auth_login_resolve_identifier");
    expect(migration).toContain("u.phone_confirmed_at is not null");
    expect(migration).toContain("then v_auth_phone else null");
  });

  it("keeps aliases server-side and never derives a password from CPF or phone", async () => {
    const request = await read("supabase/functions/eva-patient-first-access-request/index.ts");
    expect(request).toContain("weakAlias");
    expect(request).toContain('[cpf, email, email.split("@")[0]]');
    expect(request).toContain('String(context.phone ?? "")');
    expect(request).not.toContain("password: cpf");
    expect(request).not.toContain("password: phone");
  });
});
