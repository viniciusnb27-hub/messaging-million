import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";

const read = (path: string) => readFileSync(path, "utf8");

describe("Eden brain contract", () => {
  // Decisão do dono de 26/10 (item 13): o Éden aparece como Manual, não como sistema.
  it("is read as a Manual chapter: no menu item, old routes open the chapter", () => {
    const nav = read("src/components/eva/nav.ts");
    const app = read("src/App.tsx");
    expect(nav).not.toContain('title: "Éden"');
    expect(nav).not.toContain('href: "/eden"');
    expect(app).toContain('path="/eden/*"');
    expect(app).toContain('<Navigate to="/sistema/manual/como-a-eva-e-construida" replace />');
    expect(read("docs/manual/16-como-a-eva-e-construida.md")).toContain(
      "# Como a Eva é construída e publicada (Éden)",
    );
  });

  it("keeps service credentials out of the browser", () => {
    for (const path of ["src/lib/eden/types.ts"]) {
      const content = read(path);
      expect(content).not.toMatch(/SUPABASE_SERVICE_ROLE_KEY/i);
      expect(content).not.toMatch(/service_role/i);
    }
  });

  it("keeps the three Eden Edge functions as 410 tombstones (runtime retired 2026-11-16)", () => {
    for (const name of ["eden-runtime", "eden-sync", "eden-embedding-worker"]) {
      const source = read(`supabase/functions/${name}/index.ts`);
      expect(source).toContain("status: 410");
      expect(source).not.toMatch(/Deno\.env|createClient|fetch\(|import /);
    }
  });

  it("tightens the shared knowledge tables specifically for Eden", () => {
    const migration = read("supabase/migrations/20260818190000_eden_runtime_brain.sql");
    expect(migration).toContain('create policy "Eden knowledge chunks require elevated access"');
    expect(migration).toContain("as restrictive");
    expect(migration).toContain("private.eva_eden_can_read(empresa_id)");
  });
});
