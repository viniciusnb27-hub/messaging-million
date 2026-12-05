import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";

const read = (path: string) => readFileSync(path, "utf8");

describe("handler-verified Edge authentication", () => {
  it("does not rely on the incompatible gateway verifier for protected read surfaces", () => {
    const config = read("supabase/config.toml");
    const readiness = read("supabase/functions/integration-readiness/index.ts");

    expect(config).toContain("[functions.integration-readiness]\nverify_jwt = false");
    expect(config).toContain("verify_jwt = false");
    expect(readiness).toContain("async function requireUser(request: Request)");
    expect(readiness).toContain("client.auth.getUser()");
    expect(readiness).toContain("await requireUser(request)");
  });
});
