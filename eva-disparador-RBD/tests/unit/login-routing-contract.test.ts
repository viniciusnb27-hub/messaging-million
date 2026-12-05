import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import { describe, expect, it } from "vitest";
import { safeNextPath } from "../../src/pages/Login";

const readProjectFile = (path: string) => readFile(resolve(process.cwd(), path), "utf8");

describe("direct EVA login routing contract", () => {
  it("uses the direct EVA Supabase login instead of the legacy portal", async () => {
    const auth = await readProjectFile("src/hooks/useAuth.ts");
    const login = await readProjectFile("src/pages/Login.tsx");

    expect(login).toContain("Acesse sua saúde");
    expect(login).toContain("CPF, CNPJ, celular ou e-mail");
    expect(login).toContain("useAuth");
    expect(login).toContain("signIn(identifier, password)");
    expect(login).not.toMatch(/www\.yattatecnologia\.com/i);
    expect(login).not.toMatch(/open=disparador_freemobi/i);
    expect(login).not.toMatch(/gestor-usuarios/i);
    expect(login).not.toMatch(/window\.location\.replace/);
    expect(auth).toContain("/functions/v1/eva-auth-login");
    expect(auth).not.toMatch(/sso_token|portal-session|verifyOtp/i);
    expect(auth).not.toMatch(/erro=crm-sso/);
  });

  it("keeps post-login redirects constrained to internal EVA paths", async () => {
    const login = await readProjectFile("src/pages/Login.tsx");

    expect(login).toContain("function safeNextPath");
    expect(login).toContain('!requested.startsWith("/")');
    expect(login).toContain('const EVA_ORIGIN = "https://crm.yattatecnologia.com"');
    expect(login).toContain("new URL(requested, EVA_ORIGIN)");
    expect(login).toContain("resolved.origin !== EVA_ORIGIN");
    expect(login).toContain("navigate(nextPath, { replace: true })");
  });

  it("rejects encoded backslash redirects", () => {
    expect(safeNextPath("?next=/%5C%5Cevil.example")).toBe("/");
    expect(safeNextPath("?next=/\\\\evil.example")).toBe("/");
    expect(safeNextPath("?next=/%09//evil.example")).toBe("/");
    expect(safeNextPath("?next=/%0A//evil.example")).toBe("/");
    expect(safeNextPath("?next=/%0D//evil.example")).toBe("/");
    expect(safeNextPath("?next=/financeiro/gestao")).toBe("/financeiro/gestao");
    expect(safeNextPath("?next=/financeiro/gestao?period=2026-08#approvals")).toBe(
      "/financeiro/gestao?period=2026-08#approvals",
    );
  });

  it("automatically binds the first authorized operation", async () => {
    const selection = await readProjectFile("src/lib/empresa-selection.ts");
    const routes = await readProjectFile("src/components/ProtectedRoute.tsx");

    expect(selection).toContain("ensureSelectedEmpresaId");
    expect(selection).toContain("availableIds.includes(selected)");
    expect(routes).toContain("ensureSelectedEmpresaId");
  });

  it("keeps Marketplace capability-gated without promoting it to global navigation", async () => {
    const layout = await readProjectFile("src/components/AppLayout.tsx");
    const routes = await readProjectFile("src/components/ProtectedRoute.tsx");
    const nav = await readProjectFile("src/components/eva/nav.ts");

    expect(layout).toContain("hasExecutiveShellAccess");
    expect(routes).toContain('location.pathname === "/marketplace"');
    expect(nav).not.toContain("Marketplace · Em desenvolvimento");
    expect(nav).not.toContain('href: "/marketplace"');
  });
});
