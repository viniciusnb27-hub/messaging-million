// @vitest-environment jsdom
import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import { beforeEach, describe, expect, it } from "vitest";

import {
  clearSelectedEmpresaId,
  ensureSelectedEmpresaId,
  getSelectedEmpresaId,
  setSelectedEmpresaId,
} from "@/lib/empresa-selection";

const readProjectFile = (path: string) => readFile(resolve(process.cwd(), path), "utf8");

describe("frozen EVA direct Supabase authentication regression contract", () => {
  beforeEach(() => {
    window.localStorage.clear();
    window.sessionStorage.clear();
  });

  it("keeps the EVA login route as a direct CPF/email and password form", async () => {
    const login = await readProjectFile("src/pages/Login.tsx");

    expect(login).toContain('id="eva-login-identifier"');
    expect(login).toContain("setIdentifier(event.target.value)");
    expect(login).toContain('autoComplete="username"');
    expect(login).toContain('autoComplete="current-password"');
    expect(login).toContain("signIn(identifier, password)");
    expect(login).not.toMatch(
      /YATTA_PORTAL_URL|open=disparador_freemobi|window\.location\.replace\(portalUrl\)/,
    );
  });

  it("accepts only local deep links and routes authentication through eva-auth-login", async () => {
    const auth = await readProjectFile("src/hooks/useAuth.ts");
    const login = await readProjectFile("src/pages/Login.tsx");

    expect(login).toContain('requested.startsWith("/")');
    expect(login).toContain('const EVA_ORIGIN = "https://crm.yattatecnologia.com"');
    expect(login).toContain("new URL(requested, EVA_ORIGIN)");
    expect(login).toContain("resolved.origin !== EVA_ORIGIN");
    expect(auth).toContain("/functions/v1/eva-auth-login");
    expect(auth).toContain("supabase.auth.setSession");
    expect(auth).not.toMatch(
      /shouldDeferAuthBootstrap|portalBootstrapPending|portal-session|verifyOtp|magiclink/i,
    );
  });

  it("fails authentication locally without falling back to Portal or Central Auth", async () => {
    const auth = await readProjectFile("src/hooks/useAuth.ts");

    expect(auth).toContain("Credenciais invalidas.");
    expect(auth).toContain("PASSWORD_RESET_REQUIRED");
    expect(auth).not.toMatch(
      /failPortalBootstrap|erro=crm-sso|central[-_ ]?(auth|session|sso|portal)/i,
    );
  });

  it("preserves a valid empresa selection for the authenticated user", () => {
    setSelectedEmpresaId("user-1", "empresa-b");

    expect(ensureSelectedEmpresaId("user-1", ["empresa-a", "empresa-b"])).toBe("empresa-b");
    expect(getSelectedEmpresaId("user-1")).toBe("empresa-b");
  });

  it("replaces a stale empresa selection with the first authorized empresa only", () => {
    setSelectedEmpresaId("user-1", "empresa-removida");

    expect(ensureSelectedEmpresaId("user-1", ["empresa-b", "empresa-c"])).toBe("empresa-b");
    expect(getSelectedEmpresaId("user-1")).toBe("empresa-b");
    expect(getSelectedEmpresaId("user-2")).toBeNull();
  });

  it("clears selection from both browser stores only for the active user", () => {
    setSelectedEmpresaId("user-1", "empresa-a");
    setSelectedEmpresaId("user-2", "empresa-b");

    clearSelectedEmpresaId("user-1");

    expect(getSelectedEmpresaId("user-1")).toBeNull();
    expect(getSelectedEmpresaId("user-2")).toBe("empresa-b");
  });
});
