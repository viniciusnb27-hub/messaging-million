// @vitest-environment node

import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import { describe, expect, it } from "vitest";

import { isMfaRequiredForLogin } from "../../scripts/central-auth-source/mfa-readiness.js";

describe("central MFA readiness without an SSO rollout", () => {
  it("[HIGH_RISK:mfa_readiness_without_live_activation] is default-off and only turns on through an explicit runtime operator flag", () => {
    expect(isMfaRequiredForLogin({})).toBe(false);
    expect(isMfaRequiredForLogin({ CENTRAL_REQUIRE_MFA: "false" })).toBe(false);
    expect(isMfaRequiredForLogin({ CENTRAL_REQUIRE_MFA: "enabled" })).toBe(true);
    expect(isMfaRequiredForLogin({ CENTRAL_REQUIRE_MFA: "true" })).toBe(true);
  });

  it("binds the tested default-off decision to both existing login paths without changing EVA Supabase SSO", async () => {
    const server = await readFile(
      resolve(process.cwd(), "scripts/central-auth-source/server.js"),
      "utf8",
    );

    expect(server).toContain('import { isMfaRequiredForLogin } from "./mfa-readiness.js"');
    expect(server.match(/isMfaRequiredForLogin\(\) && \["master", "admin"\]/g)).toHaveLength(2);
    expect(server).not.toContain("CENTRAL_REQUIRE_MFA =");
  });
});
