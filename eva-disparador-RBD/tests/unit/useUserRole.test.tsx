import { describe, expect, it } from "vitest";
import { resolveAuthorizationState } from "@/hooks/useUserRole";

describe("useUserRole", () => {
  it("fails closed when the profile lookup does not resolve active", () => {
    expect(resolveAuthorizationState({ data: [{ role: "admin" }], error: null }, null)).toEqual({
      role: "admin",
      active: false,
    });
  });

  it("fails closed when the role lookup errors", () => {
    expect(
      resolveAuthorizationState(
        { data: [{ role: "admin" }], error: new Error("role lookup failed") },
        { data: { active: true }, error: null },
      ),
    ).toEqual({
      role: null,
      active: false,
    });
  });
});
