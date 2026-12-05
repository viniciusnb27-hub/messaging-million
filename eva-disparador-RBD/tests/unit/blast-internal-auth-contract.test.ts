import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";

const read = (name: string) => readFileSync(`supabase/functions/${name}/index.ts`, "utf8");

describe("autenticação interna do blast-cron e blast-start", () => {
  it("não usa env EVA_INTERNAL_REQUEST_SECRET nem header vazio", () => {
    for (const fn of ["blast-cron", "blast-start"]) {
      const source = read(fn);
      expect(source).not.toContain("EVA_INTERNAL_REQUEST_SECRET");
      expect(source).not.toContain('?? ""');
    }
  });

  it("blast-cron repassa o segredo validado e usa service role", () => {
    const source = read("blast-cron");
    expect(source).toContain('req.headers.get("x-eva-internal-secret")');
    expect(source).toContain("Bearer ${serviceRoleKey}");
    expect(source).not.toContain("SUPABASE_ANON_KEY");
  });

  it("blast-start usa só service role e falha fechado sem a chave", () => {
    const source = read("blast-start");
    expect(source).not.toContain("x-eva-internal-secret");
    expect(source).toContain("internal_authentication_unavailable");
  });
});
