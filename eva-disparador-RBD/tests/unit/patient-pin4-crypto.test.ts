import { describe, expect, it } from "vitest";
import {
  hashBrowserToken,
  isPatientPin,
  newBrowserToken,
  openNativeSession,
  patientAuthDigest,
  sealNativeSession,
} from "@/lib/patient-auth-crypto";

describe("patient PIN4 crypto primitives", () => {
  it("accepts exactly four decimal digits including leading zeroes", () => {
    expect(isPatientPin("0001")).toBe(true);
    expect(isPatientPin("1234")).toBe(true);
  });

  it.each(["123", "12345", "12a4", " 123", "１２３４", "", 1234, null, undefined])(
    "rejects invalid PIN input %s",
    (value) => {
      expect(isPatientPin(value)).toBe(false);
    },
  );

  it("creates opaque browser tokens and purpose-separated keyed digests", () => {
    const token = newBrowserToken();
    expect(token).toMatch(/^[A-Za-z0-9_-]{43}$/);
    expect(hashBrowserToken(token)).toMatch(/^[a-f0-9]{64}$/);
    const pepper = Buffer.alloc(32, 19).toString("base64url");
    expect(patientAuthDigest(pepper, "challenge", token)).not.toBe(
      patientAuthDigest(pepper, "trusted-device", token),
    );
  });

  it("seals native sessions with randomized ciphertext bound to its cookie context", () => {
    const encryptionKey = Buffer.alloc(32, 27).toString("base64");
    const session = {
      access_token: "synthetic-access-token",
      refresh_token: "synthetic-refresh-token",
      expires_at: 1_900_000_000,
    };
    const first = sealNativeSession(session, encryptionKey, "synthetic-binding");
    const second = sealNativeSession(session, encryptionKey, "synthetic-binding");
    expect(first).not.toBe(second);
    expect(first).not.toContain(session.access_token);
    expect(first).not.toContain(session.refresh_token);
    expect(openNativeSession(first, encryptionKey, "synthetic-binding")).toEqual(session);
    expect(() => openNativeSession(first, encryptionKey, "different-binding")).toThrow();
  });
});
