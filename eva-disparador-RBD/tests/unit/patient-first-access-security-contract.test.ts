import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import { describe, expect, it } from "vitest";

const readProjectFile = (path: string) => readFile(resolve(process.cwd(), path), "utf8");

describe("patient first-access security contract", () => {
  it("keeps the WhatsApp handoff signed, short-lived, and free of clinical or financial effects", async () => {
    const migration = await readProjectFile(
      "supabase/migrations/20260915062033_eva_patient_first_access_whatsapp.sql",
    );
    const processor = await readProjectFile("supabase/functions/process-message/index.ts");

    expect(migration).toContain("now() + interval '20 minutes'");
    expect(migration).toContain("auth.role() is distinct from 'service_role'");
    expect(migration).toContain(
      "grant execute on function public.eva_patient_first_access_whatsapp_issue",
    );
    expect(migration).not.toContain("eva_clinic_entitlements");
    expect(migration).not.toContain("eva_clinic_provider_bindings");
    expect(processor).toContain("signPatientFirstAccessChallenge");
    expect(processor).toContain("${configuredPatientOrigin()}/entrada-clinica?challenge=");
  });

  it("completes only through signed OTP, CPF and password checks", async () => {
    const edge = await readProjectFile(
      "supabase/functions/eva-patient-first-access-request/index.ts",
    );
    expect(edge).toContain("validChallenge");
    expect(edge).toContain("eva_patient_first_access_otp_context");
    expect(edge).toContain("email_confirm: false");
    expect(edge).toContain("weakAlias");
    expect(edge).toContain("eva_patient_first_access_otp_reserve_user");
    expect(edge).not.toContain("listUsers");
    expect(edge).toContain("password: z.string().min(12)");
  });

  it("keeps OTP delivery private, default-off and hash-only", async () => {
    const worker = await readProjectFile(
      "supabase/functions/eva-patient-first-access-otp-worker/index.ts",
    );
    const migration = await readProjectFile(
      "supabase/migrations/20260919195500_eva_patient_transactional_otp_p0_forward_fix.sql",
    );
    expect(worker).toContain("EVA_PATIENT_FIRST_ACCESS_OTP_DELIVERY_ENABLED");
    expect(worker).toContain("crypto.getRandomValues");
    expect(worker).toContain("eva_patient_first_access_otp_issue");
    expect(worker).toContain("clinic_first_access_otp");
    expect(worker).not.toContain("console.log(plain");
    expect(migration).toContain("otp_sha256");
    expect(migration).toContain("provider_completion_receipts");
    expect(worker).toContain("eva_patient_first_access_otp_delivery_record");
    expect(migration).not.toContain("'apiToken'");
    expect(migration).not.toContain("'instanceToken'");
    expect(migration).not.toContain("'adminToken'");
    expect(worker).toContain("getDeviceCredentials");
    expect(worker).toContain("} catch (error) {");
    expect(worker).toContain(
      "const status = error instanceof HttpError && error.status < 500 ? error.status : 503;",
    );
  });

  it("reconciles the delivery columns only after the private OTP table exists", async () => {
    const historicalDelivery = await readProjectFile(
      "supabase/migrations/20260919110510_eva_patient_transactional_otp_delivery.sql",
    );
    const forwardFix = await readProjectFile(
      "supabase/migrations/20260919201132_eva_patient_otp_delivery_columns_forward_fix.sql",
    );

    expect(historicalDelivery).toContain(
      "to_regclass('private.eva_patient_first_access_otp_challenges')",
    );
    expect(forwardFix).toContain("OTP challenge table must exist before delivery columns");
    for (const column of ["delivery_outbox_id", "delivery_claimed_at", "bound_user_id"]) {
      expect(forwardFix).toContain(column);
    }
  });

  it("uses a dedicated challenge secret consistently and fails closed when absent", async () => {
    const issuer = await readProjectFile("supabase/functions/process-message/index.ts");
    const handoff = await readProjectFile("supabase/functions/eva-patient-clinic-handoff/index.ts");
    const completion = await readProjectFile(
      "supabase/functions/eva-patient-first-access-request/index.ts",
    );
    for (const source of [issuer, handoff, completion]) {
      expect(source).toContain("EVA_PATIENT_FIRST_ACCESS_CHALLENGE_SECRET");
    }
    expect(completion).toContain('Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")?.trim()');
    expect(completion).not.toContain('const secret = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")');
  });

  it("keeps a verified OTP recoverable only until its expiry", async () => {
    const recovery = await readProjectFile(
      "supabase/migrations/20260919142125_eva_patient_first_access_otp_verified_recovery.sql",
    );
    expect(recovery).toContain("v_otp.status = 'ISSUED'");
    expect(recovery).toContain("v_otp.status not in ('VERIFIED', 'COMPLETED')");
    expect(recovery).toContain("v_otp.expires_at <= now()");
    expect(recovery).toContain("reservedUserId");
  });

  it("allows browser calls only from the dedicated patient host", async () => {
    const edge = await readProjectFile(
      "supabase/functions/eva-patient-first-access-request/index.ts",
    );

    expect(edge).toContain("...configuredPatientBrowserOrigins(),");
    expect(edge).toContain("const allowedBrowserOrigins = new Set(");
    expect(edge).toContain("function firstAccessPreflight");
    expect(edge).toContain('"Access-Control-Allow-Origin"');
  });

  it("reconciles a lead only from one closed, archived conversation and keeps the serving agent receptive", async () => {
    const migration = await readProjectFile(
      "supabase/migrations/20260915082704_eva_patient_first_access_reconcile_closed_conversation.sql",
    );

    expect(migration).toContain("if v_closed_lead_count <> 1 then");
    expect(migration).toContain("prior.status = 'closed'");
    expect(migration).toContain("prior.archived_at is not null");
    expect(migration).toContain("set conversation_id = p_conversation_id");
    expect(migration).toContain("and a.type = 'receptive'");
    expect(migration).not.toContain("eva_clinic_entitlements");
    expect(migration).not.toContain("eva_clinic_provider_bindings");
  });

  it("captures a missing CRM e-mail only after the protected challenge is claimed", async () => {
    const migration = await readProjectFile(
      "supabase/migrations/20260915124111_eva_patient_first_access_capture_email.sql",
    );

    expect(migration).toContain("v_challenge.status <> 'ISSUED'");
    expect(migration).toContain("for update;");
    expect(migration).toContain("set primary_email = v_email");
    expect(migration).toContain("elsif lower(btrim(v_lead.primary_email)) <> v_email then");
    expect(migration).not.toContain("email_confirm");
  });
});
