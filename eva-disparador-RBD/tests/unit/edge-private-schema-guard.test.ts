import fs from "node:fs";
import path from "node:path";
import { describe, expect, it } from "vitest";

// Production PostgREST exposes only public and graphql_public: a supabase-js
// `.schema("private")` call answers 406 PGRST106 and the Edge Function never
// reaches its table. Edge Functions use service-role-only public RPCs instead.
const root = path.resolve(__dirname, "../..");
const functionsDir = path.join(root, "supabase/functions");
const privateSchemaCall = /\.schema\(\s*["'`]private["'`]\s*\)/;

function sourceFiles(dir: string): string[] {
  return fs.readdirSync(dir, { withFileTypes: true }).flatMap((entry) => {
    const full = path.join(dir, entry.name);
    if (entry.isDirectory()) return sourceFiles(full);
    return /\.(ts|tsx|js|mjs)$/.test(entry.name) ? [full] : [];
  });
}

describe("Edge Functions never read the private schema through PostgREST", () => {
  it("no Edge Function calls .schema('private')", () => {
    const offenders = sourceFiles(functionsDir)
      .filter((file) => privateSchemaCall.test(fs.readFileSync(file, "utf8")))
      .map((file) => path.relative(functionsDir, file).split(path.sep).join("/"))
      .sort();
    expect(offenders).toEqual([]);
  });

  it("the pattern catches every quoting style", () => {
    for (const call of ['.schema("private")', ".schema('private')", ".schema( `private` )"])
      expect(privateSchemaCall.test(`service${call}.from("t")`)).toBe(true);
    expect(privateSchemaCall.test('service.schema("public")')).toBe(false);
  });
});
