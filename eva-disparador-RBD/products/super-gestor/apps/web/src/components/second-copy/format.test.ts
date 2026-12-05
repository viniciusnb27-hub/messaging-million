import { describe, expect, it } from "vitest";
import { agreementLabel, isVehicleAgreement } from "./format";

describe("agreementLabel", () => {
  it("names standalone charges from the portal directory", () => {
    expect(agreementLabel("STANDALONE_CHARGE")).toBe("Cobrança avulsa");
    expect(isVehicleAgreement("STANDALONE_CHARGE")).toBe(false);
  });

  it("keeps the contract labels and the generic fallback", () => {
    expect(agreementLabel("VEHICLE_SALE")).toBe("Compra parcelada");
    expect(agreementLabel("UNKNOWN")).toBe("Contrato");
  });
});
