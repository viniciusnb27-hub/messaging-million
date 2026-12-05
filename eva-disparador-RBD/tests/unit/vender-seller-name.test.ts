import { describe, expect, it } from "vitest";
import { sellerFirstName } from "@/lib/eva/vender/seller-name";

describe("sellerFirstName", () => {
  it("usa o primeiro nome do perfil", () => {
    expect(sellerFirstName("juliana Lima", "olive.julianajw@x.com")).toBe("Juliana");
  });
  it("sem nome, usa o começo do e-mail capitalizado", () => {
    expect(sellerFirstName("  ", "olive.julianajw@x.com")).toBe("Olive");
    expect(sellerFirstName(null, null)).toBe("");
  });
});
