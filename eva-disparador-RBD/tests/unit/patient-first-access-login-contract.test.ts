import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import { describe, expect, it } from "vitest";

const readProjectFile = (path: string) => readFile(resolve(process.cwd(), path), "utf8");

describe("patient first-access login contract", () => {
  it("keeps account lookup neutral and away from browser Auth mutations", async () => {
    const auth = await readProjectFile("src/hooks/useAuth.ts");
    const edge = await readProjectFile("supabase/functions/eva-patient-account-lookup/index.ts");
    expect(auth).toContain("const requestPatientAccessLookup");
    expect(auth).toContain('supabase.functions.invoke("eva-patient-account-lookup"');
    expect(auth).not.toContain("supabase.auth.signUp");
    expect(edge).toContain("eva_auth_login_resolve_identifier");
    expect(edge).toContain("return neutral(request)");
    expect(edge).not.toContain("auth.admin.createUser");
    expect(edge).not.toContain("message_delivery_outbox");
  });

  it("puts CPF or cellphone ahead of e-mail on the patient access screen", async () => {
    const login = await readProjectFile("src/pages/Login.tsx");
    expect(login).toContain("Acesse sua saúde");
    expect(login).toContain("CPF ou celular");
    expect(login).toMatch(/No cadastro novo, use o celular\s+confirmado/);
    expect(login).toContain("Informar CPF ou celular");
    expect(login).toContain("Quero me cadastrar");
    expect(login).not.toContain('id="eva-first-access-email"');
  });

  it("uses confirmed phone as the login identifier after direct self-registration", async () => {
    const login = await readProjectFile("src/pages/Login.tsx");
    const auth = await readProjectFile("src/hooks/useAuth.ts");
    const authFunction = await readProjectFile("supabase/functions/eva-auth-login/index.ts");
    const registrationMigration = await readProjectFile(
      "supabase/migrations/20260928180813_eva_patient_self_registration.sql",
    );
    const identityMigration = await readProjectFile(
      "supabase/migrations/20260922122109_eva_patient_whatsapp_first_access_before_consultation.sql",
    );

    expect(login).toContain("signIn(registration.phone, registration.password)");
    expect(auth).toContain("JSON.stringify({ identifier: normalizedIdentifier, password })");
    expect(authFunction).toContain("auth.signInWithPassword(");
    expect(authFunction).toContain("phone ? { phone, password } : { email, password }");
    expect(registrationMigration).toContain("c.full_name,null,c.phone,null,null,'client'");
    expect(identityMigration).toContain("regexp_replace(coalesce(x.phone,''),'[^0-9]','','g')=d");
  });

  it("keeps recovery on the purpose-bound WhatsApp OTP contract", async () => {
    const auth = await readProjectFile("src/hooks/useAuth.ts");
    const login = await readProjectFile("src/pages/Login.tsx");
    expect(auth).toContain('action: "password_recovery"');
    expect(auth).toContain("eva-patient-password-recovery");
    expect(auth).toContain("data?.completed !== true");
    expect(login).toContain("recoveryChallenge");
    expect(login).toContain("Recuperar senha pelo WhatsApp");
  });
});
