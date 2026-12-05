import { describe, expect, it } from "vitest";
import {
  isLogicalPublicRoute,
  requiresNoVerifyJwt,
} from "../../scripts/lib/edge-function-inventory.mjs";

describe("patient self-registration Edge auth inventory", () => {
  it.each(["strict_origin_signed_challenge", "signed_challenge_purpose_bound_otp"])(
    "recognizes %s as an explicit public auth mode",
    (auth_mode) => {
      const entry = { auth_mode, verify_jwt: false };
      expect(isLogicalPublicRoute(entry)).toBe(true);
      expect(requiresNoVerifyJwt(entry)).toBe(true);
    },
  );

  it("approves the MobiPedidos public storefront only as the rate-limited mode", () => {
    const entry = { auth_mode: "public_storefront_rate_limited", verify_jwt: false };
    expect(isLogicalPublicRoute(entry)).toBe(true);
    expect(requiresNoVerifyJwt(entry)).toBe(true);
  });

  it("does not promote an unrecognized JWT-disabled mode to an approved public route", () => {
    expect(isLogicalPublicRoute({ auth_mode: "unknown_public_mode", verify_jwt: false })).toBe(
      false,
    );
  });
});
