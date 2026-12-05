import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import { describe, expect, it } from "vitest";
import { safeNextPath } from "../../scripts/portal-source/direct-eva-v1/app/page";

const readProjectFile = (path: string) => readFile(resolve(process.cwd(), path), "utf8");

describe("central Portal direct EVA entry", () => {
  it("opens the direct EVA login without creating a Portal session or SSO token", async () => {
    const entry = await readProjectFile("scripts/portal-source/direct-eva-v1/app/page.tsx");

    expect(entry).toContain('const EVA_LOGIN_URL = "https://crm.yattatecnologia.com/login"');
    expect(entry).toContain("window.location.replace(target)");
    expect(entry).not.toMatch(
      /centralRequest|api\/auth\/login|api\/sso\/token|sso_token|portal-session/i,
    );
  });

  it("preserves only a local EVA deep link", async () => {
    const entry = await readProjectFile("scripts/portal-source/direct-eva-v1/app/page.tsx");

    expect(entry).toContain('const EVA_ORIGIN = "https://crm.yattatecnologia.com"');
    expect(entry).toContain("new URL(requested, EVA_ORIGIN)");
    expect(entry).toContain("resolved.origin === EVA_ORIGIN");
    expect(entry).toContain('url.searchParams.set("next", next)');
  });

  it("rejects backslash redirects after query decoding", () => {
    expect(safeNextPath("?next=/%5C%5Cevil.example")).toBe("");
    expect(safeNextPath("?next=/\\\\evil.example")).toBe("");
    expect(safeNextPath("?next=/%09//evil.example")).toBe("");
    expect(safeNextPath("?next=/%0A//evil.example")).toBe("");
    expect(safeNextPath("?next=/%0D//evil.example")).toBe("");
    expect(safeNextPath("?next=/financeiro/gestao")).toBe("/financeiro/gestao");
  });

  it("keeps the compatibility endpoint available until callers are proven absent", async () => {
    const server = await readProjectFile("src/server.ts");

    expect(server).toContain('url.pathname === "/auth/portal-session"');
  });
});
