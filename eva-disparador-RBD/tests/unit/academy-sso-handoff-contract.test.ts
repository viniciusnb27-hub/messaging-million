import { createHmac, timingSafeEqual } from "node:crypto";
import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import { describe, expect, it } from "vitest";
import {
  ACADEMY_SSO_ACTION,
  buildAcademyClaims,
  evaRoleFor,
  isAcademySsoEnabled,
  signAcademyAssertion,
} from "../../supabase/functions/academy-sso-handoff/core";

const functionPath = "supabase/functions/academy-sso-handoff/index.ts";
const secret = "academy-test-secret-with-at-least-32-bytes";

// Same checks as the Academy's verifier (products/academy/src/lib/auth/eva-sso.ts).
function academyVerify(token: string, key: string) {
  const [header, payload, signature] = token.split(".");
  const expected = createHmac("sha256", key)
    .update(`${header}.${payload}`, "utf8")
    .digest("base64url");
  const ok =
    expected.length === signature.length &&
    timingSafeEqual(Buffer.from(expected), Buffer.from(signature));
  return {
    ok,
    header: JSON.parse(Buffer.from(header, "base64url").toString("utf8")),
    claims: JSON.parse(Buffer.from(payload, "base64url").toString("utf8")),
  };
}

describe("Academy SSO handoff contract", () => {
  it("derives the identity from the authenticated EVA user, ignoring the request body", async () => {
    const source = await readFile(resolve(process.cwd(), functionPath), "utf8");

    expect(source).toContain("requirePost(request)");
    expect(source).toContain("await requireUser(request)");
    expect(source).not.toContain("readValidatedJson");
    expect(source).not.toContain("requestSchema");
    expect(source).toContain('.from("crm_empresa_members")');
    expect(source).toContain('.eq("user_id", user.id)');
    expect(source).toContain('.eq("active", true)');
    expect(source).toContain("academy_user_inactive");
    expect(source).toContain("academy_no_active_membership");
    expect(source).toContain("academy_client_not_allowed");
    expect(source).toContain("userId: user.id");
    expect(source).not.toMatch(/body\.(?:userId|user_id|role)/);
  });

  it("stays off until the owner enables it and keeps the secret server-side", async () => {
    const source = await readFile(resolve(process.cwd(), functionPath), "utf8");

    expect(source).toContain('isAcademySsoEnabled(Deno.env.get("ACADEMY_SSO_ENABLED"))');
    expect(source).toContain('Deno.env.get("EVA_SSO_SIGNING_SECRET")');
    expect(source).not.toMatch(/console\.(?:log|error)/);
    expect(source).not.toMatch(/logEvent\([^)]*assertion/);
    expect(isAcademySsoEnabled(undefined)).toBe(false);
    expect(isAcademySsoEnabled("false")).toBe(false);
    expect(isAcademySsoEnabled("true")).toBe(true);
  });

  it("posts to the fixed Academy SSO endpoint", () => {
    expect(ACADEMY_SSO_ACTION).toBe("https://academy.yattatecnologia.com/auth/sso");
  });

  it("maps EVA roles without ever issuing root_admin; highest role wins; unknown is seller", () => {
    expect(evaRoleFor(["seller"])).toBe("seller");
    expect(evaRoleFor(["seller", "supervisor"])).toBe("supervisor");
    expect(evaRoleFor(["supervisor", "c_level"])).toBe("c_level");
    expect(evaRoleFor(["c_level", "admin", "seller"])).toBe("admin");
    expect(evaRoleFor([])).toBe("seller");
    expect(evaRoleFor(["operator", "root_admin"])).toBe("seller");
  });

  it("signs an assertion the Academy verifier accepts", async () => {
    const claims = buildAcademyClaims({
      userId: "6f1f0e43-0d4f-4b55-9b1d-3c3f1f6f2a10",
      role: "seller",
      email: "vendedor@example.test",
      name: "Vendedor",
      nowSeconds: 1_800_000_000,
      jti: "jti-1",
    });
    const token = await signAcademyAssertion(claims, secret);
    const verified = academyVerify(token, secret);

    expect(verified.ok).toBe(true);
    expect(verified.header.alg).toBe("HS256");
    expect(verified.claims).toMatchObject({
      iss: "eva",
      aud: "academy",
      sub: "6f1f0e43-0d4f-4b55-9b1d-3c3f1f6f2a10",
      role: "seller",
      exp: 1_800_000_060,
    });
    expect(verified.claims).not.toHaveProperty("empresa");
    expect(academyVerify(token, `${secret}-other`).ok).toBe(false);
  });

  it("refuses a short signing secret", async () => {
    const claims = buildAcademyClaims({
      userId: "u",
      role: "seller",
      email: null,
      name: null,
      nowSeconds: 0,
      jti: "j",
    });
    await expect(signAcademyAssertion(claims, "short")).rejects.toThrow(
      "academy_sso_secret_too_short",
    );
  });
});
