import { assertEquals, assertRejects } from "jsr:@std/assert@1";
import {
  ASSERTION_TTL_SECONDS,
  buildAcademyClaims,
  evaRoleFor,
  isAcademySsoEnabled,
  signAcademyAssertion,
} from "./core.ts";

// Mesmo vetor do app (products/academy/src/lib/auth/sso-test-vector.json).
const vector = JSON.parse(await Deno.readTextFile(new URL("./test-vector.json", import.meta.url)));

Deno.test("assinatura bate com o vetor compartilhado com o app", async () => {
  const claims = buildAcademyClaims({
    userId: vector.claims.sub,
    email: vector.claims.email,
    name: vector.claims.name,
    role: vector.claims.role,
    nowSeconds: vector.nowSeconds,
    jti: vector.claims.jti,
  });
  assertEquals(claims, vector.claims);
  assertEquals(claims.exp - claims.iat, ASSERTION_TTL_SECONDS);
  assertEquals(await signAcademyAssertion(claims, vector.secret), vector.assertionParts.join("."));
});

Deno.test("vetor e igual nas duas pontas", async () => {
  const appCopy = await Deno.readTextFile(
    new URL("../../../products/academy/src/lib/auth/sso-test-vector.json", import.meta.url),
  );
  const edgeCopy = await Deno.readTextFile(new URL("./test-vector.json", import.meta.url));
  assertEquals(appCopy, edgeCopy);
});

Deno.test("segredo curto e recusado", async () => {
  await assertRejects(
    () => signAcademyAssertion(vector.claims, "curto"),
    Error,
    "academy_sso_secret_too_short",
  );
});

Deno.test("papel EVA: o mais forte vence, sem papel vira seller", () => {
  assertEquals(evaRoleFor(["seller", "supervisor"]), "supervisor");
  assertEquals(evaRoleFor(["sales_manager", "c_level"]), "c_level");
  assertEquals(evaRoleFor(["c_level", "admin"]), "admin");
  assertEquals(evaRoleFor(["outro"]), "seller");
  assertEquals(evaRoleFor([]), "seller");
});

Deno.test("flag so liga com 'true'", () => {
  assertEquals(isAcademySsoEnabled(undefined), false);
  assertEquals(isAcademySsoEnabled("1"), false);
  assertEquals(isAcademySsoEnabled(" true "), true);
});
