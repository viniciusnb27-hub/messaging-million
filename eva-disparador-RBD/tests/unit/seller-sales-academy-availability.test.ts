import { describe, expect, it } from "vitest";
import { getAcademyLoadError } from "@/pages/v11/AcademyNativeV11Page";
import { isSellerCommissionSetupError } from "@/pages/v11/SellerSalesV11Page";

describe("seller sales and Academy availability", () => {
  it("keeps the commercial portal usable when the commission setup is pending", () => {
    expect(isSellerCommissionSetupError("Plano de compensacao ativo inexistente")).toBe(true);
    expect(isSellerCommissionSetupError("perfil de vendedor inexistente")).toBe(true);
    expect(isSellerCommissionSetupError("network timeout")).toBe(false);
  });

  it("explains that Academy access depends on the active company membership", () => {
    expect(getAcademyLoadError(new Error("Academy access denied"))).toMatchObject({
      title: "Academy indisponível para a operação selecionada",
    });
  });
});
