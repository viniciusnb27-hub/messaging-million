import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import { describe, expect, it } from "vitest";

const readProjectFile = (path: string) => readFile(resolve(process.cwd(), path), "utf8");

describe("Supabase-only authentication contract", () => {
  it("uses one Supabase login function and never restores a central session", async () => {
    const auth = await readProjectFile("src/hooks/useAuth.ts");
    const login = await readProjectFile("src/pages/Login.tsx");

    expect(auth).toContain("/functions/v1/eva-auth-login");
    expect(auth).toContain("supabase.auth.setSession");
    expect(auth).not.toMatch(
      /central[-_ ]?(auth|session|sso|portal|admin|users?)|yattaSso|sharedSession|sso_token|portal-session|verifyOtp/i,
    );
    expect(login).not.toMatch(
      /www\.yattatecnologia\.com|open=disparador_freemobi|gestor[-_ ]?usuarios|central[-_ ]?(auth|session|sso|portal|admin|users?)|sso_token|portal-session|verifyOtp/i,
    );
  });

  it("manages users through the protected Supabase Edge Function", async () => {
    const admin = await readProjectFile("src/pages/AdminUsersPage.tsx");
    const adminFunction = await readProjectFile("supabase/functions/admin-create-user/index.ts");

    expect(admin).toContain('supabase.functions.invoke("admin-create-user"');
    expect(admin).not.toContain("/central-admin-users");
    expect(adminFunction).toContain('from("eva_identity_profiles")');
    expect(adminFunction).toContain("cpf_digits: cpfDigits");
    expect(adminFunction).toContain('identity_source: "supabase"');
  });

  it("does not deploy the retired central bridge or duplicate CPF login", async () => {
    const compose = await readProjectFile("docker-compose.vps.yml");
    const config = await readProjectFile("supabase/config.toml");

    expect(compose).not.toMatch(/central-bridge/i);
    expect(config).toContain("[functions.eva-auth-login]\nverify_jwt = false");
    expect(config).not.toMatch(/cpf-password-login/);
    // Decisão do dono de 26/10 (item 7): bridge-sync-user fica no repositório só como
    // resposta 410 "Função desativada", sem login, perfil ou chamada ao banco.
    const bridge = await readProjectFile("supabase/functions/bridge-sync-user/index.ts");
    expect(bridge).toContain("status: 410");
    expect(bridge).toContain("Função desativada.");
    expect(bridge).not.toMatch(/createClient|Deno\.env|auth\.|password/);
  });

  it("authorizes platform visibility from Supabase roles only", async () => {
    const accessMigration = await readProjectFile(
      "supabase/migrations/20260729184000_supabase_only_platform_access.sql",
    );

    expect(accessMigration).toContain("public.user_roles");
    expect(accessMigration).toContain("'admin', 'c_level'");
    expect(accessMigration).not.toMatch(/central_user|platform_viewers/i);
  });
});
