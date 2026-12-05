import { describe, expect, it } from "vitest";
import { normalizeReleaseSha, releaseIdentityStatus } from "@/lib/release-identity";

describe("release identity contract", () => {
  const sha = "0123456789abcdef0123456789abcdef01234567";

  it("normalizes only full commit SHAs", () => {
    expect(normalizeReleaseSha(` ${sha.toUpperCase()} `)).toBe(sha);
    expect(normalizeReleaseSha("12c6fa7")).toBeNull();
    expect(normalizeReleaseSha("not-a-sha")).toBeNull();
  });

  it("does not claim a deployment is verified without matching build and runtime identities", () => {
    expect(releaseIdentityStatus({ buildSha: sha, runtimeSha: sha })).toBe("verified");
    expect(releaseIdentityStatus({ buildSha: sha, runtimeSha: null })).toBe("unverified");
    expect(releaseIdentityStatus({ buildSha: sha, runtimeSha: sha.replace("0", "f") })).toBe(
      "mismatch",
    );
  });
});
