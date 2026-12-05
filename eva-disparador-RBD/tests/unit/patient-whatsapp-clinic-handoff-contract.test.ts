import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import { describe, expect, it } from "vitest";

const readProjectFile = (path: string) => readFile(resolve(process.cwd(), path), "utf8");

describe("patient WhatsApp clinic guest handoff contract", () => {
  it("creates only a service-role, one-time guest boundary", async () => {
    const migration = await readProjectFile(
      "supabase/migrations/20260915133043_eva_patient_whatsapp_clinic_guest_handoff.sql",
    );

    expect(migration).toContain("private.eva_patient_whatsapp_clinic_guest_handoffs");
    expect(migration).toContain("challenge_id uuid not null unique");
    expect(migration).toContain("guest_state text not null default 'FIRST_CONSULTATION_PENDING'");
    expect(migration).toContain("auth.role() is distinct from 'service_role'");
    expect(migration).toContain("CLINIC_HANDOFF_REDEEMED");
    expect(migration).toContain(
      "grant execute on function public.eva_patient_whatsapp_clinic_handoff_redeem",
    );
    expect(migration).toContain("to service_role");
    expect(migration).toContain("from public, anon, authenticated");
  });

  it("uses CPF only as a hashed, self-asserted guest identity proof", async () => {
    const migration = await readProjectFile(
      "supabase/migrations/20260915133043_eva_patient_whatsapp_clinic_guest_handoff.sql",
    );

    expect(migration).toContain("private.eva_clinic_valid_cpf(v_cpf_digits)");
    expect(migration).toContain("cpf_sha256");
    expect(migration).toContain("CPF_SELF_ASSERTED");
    expect(migration).toContain("identityEvidence', 'CPF_SELF_ASSERTED'");
    expect(migration).not.toContain("inviteUserByEmail");
    expect(migration).not.toContain("auth.users");
    expect(migration).not.toContain("eva_clinic_provider_bindings");
    expect(migration).not.toContain("eva_clinic_entitlements");
    expect(migration).not.toContain("eva_clinic_appointment_requests");
  });

  it("keeps the Edge boundary HMAC-authenticated and free of browser Auth", async () => {
    const edge = await readProjectFile("supabase/functions/eva-patient-clinic-handoff/index.ts");

    expect(edge).toContain("...configuredPatientBrowserOrigins(),");
    expect(edge).toContain("validChallengeSignature");
    expect(edge).toContain('action: z.literal("confirm_identity")');
    expect(edge).toContain("eva_patient_whatsapp_clinic_handoff_redeem");
    expect(edge).toContain("sessionStorage only");
    expect(edge).toContain("function neutralResponse");
    expect(edge).toContain("{ ...neutral, handoffToken }");
    expect(edge).not.toContain('"Set-Cookie"');
    expect(edge).not.toContain("inviteUserByEmail");
    expect(edge).not.toContain("signUp");
    expect(edge).not.toContain("auth.admin");
  });
});
