import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import { describe, expect, it } from "vitest";

const readProjectFile = (path: string) => readFile(resolve(process.cwd(), path), "utf8");

describe("eva-auth-login patient-host CORS contract", () => {
  it("allows only the exact HTTPS patient origin in addition to existing explicit origins", async () => {
    const source = await readProjectFile("supabase/functions/eva-auth-login/index.ts");
    const patientOrigin = await readProjectFile("supabase/functions/_shared/patient-origin.ts");

    expect(source).toContain('from "../_shared/patient-browser-origins.ts"');
    expect(source).toContain("...configuredPatientBrowserOrigins(),");
    expect(patientOrigin).toContain('"https://app.mobimedical.com.br"');
    expect(source).not.toMatch(/Access-Control-Allow-Origin[\s\S]{0,80}["']\*["']/);
    expect(source).not.toContain("https://*.yattatecnologia.com");
    expect(source).not.toContain("http://app.mobimedical.com.br");
  });

  it("varies responses by origin rather than reflecting an arbitrary browser origin", async () => {
    const source = await readProjectFile("supabase/functions/eva-auth-login/index.ts");

    expect(source).toContain("allowedOrigins.has(origin)");
    expect(source).toContain('Vary: "Origin"');
  });
});
