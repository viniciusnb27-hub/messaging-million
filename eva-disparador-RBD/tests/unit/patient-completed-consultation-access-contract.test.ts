import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import { describe, expect, it } from "vitest";

const readProjectFile = (path: string) => readFile(resolve(process.cwd(), path), "utf8");

describe("completed consultation first-access contract", () => {
  it("requires an exact, persisted provider completion receipt before an OTP can be issued", async () => {
    const migration = await readProjectFile(
      "supabase/migrations/20260919133822_eva_patient_completed_consultation_first_access.sql",
    );

    expect(migration).toContain("private.eva_clinic_provider_completion_receipts");
    expect(migration).toContain("handoff_id uuid not null unique");
    expect(migration).toContain("and a.status = 'completed'");
    expect(migration).toContain("where c.handoff_id = v_handoff.id");
    expect(migration).toContain(
      "guest_state = 'FIRST_CONSULTATION_PENDING' and expires_at > now()",
    );
    expect(migration).not.toContain("fetch(");
  });

  it("keeps first-access completion server-authoritative and free of provider delivery", async () => {
    const edge = await readProjectFile(
      "supabase/functions/eva-patient-first-access-request/index.ts",
    );

    expect(edge).toContain("eva_patient_first_access_otp_context");
    expect(edge).toContain("auth.admin.createUser");
    expect(edge).not.toContain("sendText(");
    expect(edge).not.toContain("randomOtp");
  });

  it("resolves exactly one CPF, CNPJ, cell phone, or e-mail alias server-side", async () => {
    const migration = await readProjectFile(
      "supabase/migrations/20260919133822_eva_patient_completed_consultation_first_access.sql",
    );
    const login = await readProjectFile("supabase/functions/eva-auth-login/index.ts");
    const auth = await readProjectFile("src/hooks/useAuth.ts");

    expect(migration).toContain("eva_auth_login_resolve_identifier");
    expect(migration).toContain("p.cpf_digits = v_digits or p.cnpj_digits = v_digits");
    expect(migration).toContain(
      "regexp_replace(coalesce(p.phone, ''), '[^0-9]', '', 'g') = v_digits",
    );
    expect(login).toContain('"eva_auth_login_resolve_identifier"');
    expect(auth).toContain("/^\\d{10,15}$/");
    expect(login).toContain("Credenciais invalidas.");
  });
});
