import { describe, expect, it } from "vitest";
import { normalizePhone } from "@/lib/phoneMatch";

describe("normalizePhone", () => {
  it("normalizes Brazilian mobile numbers without the ninth digit", () => {
    expect(normalizePhone("+55 (11) 8123-4567")).toBe("5511981234567");
  });

  it("keeps numbers that already use the ninth digit", () => {
    expect(normalizePhone("5511981234567")).toBe("5511981234567");
  });

  it("returns an empty string for missing values", () => {
    expect(normalizePhone(null)).toBe("");
    expect(normalizePhone(undefined)).toBe("");
  });
});
