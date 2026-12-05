import { describe, expect, it } from "vitest";
import { cruzeiroLifePaymentReceivables } from "../src/data/cruzeiro-life-payment-mock-data";
import { demoReceivablesFor } from "../src/pages/PublicSecondCopyPage";

const today = new Date(2026, 9, 17);

describe("parcelas fictícias da segunda via por tenant", () => {
  it("Cruzeiro Life continua com as parcelas de exemplo dela", () => {
    const receivables = demoReceivablesFor(
      { slug: "luto-cruzeiro", modules: ["dashboard", "public_payment_portal"] },
      today,
    );
    expect(receivables).toEqual(cruzeiroLifePaymentReceivables);
  });

  it("tenant de veículos recebe venda parcelada e locação semanal em aberto", () => {
    const receivables = demoReceivablesFor(
      {
        slug: "celomar-patrimonio",
        modules: ["vehicle_sales", "vehicle_rentals", "public_payment_portal"],
      },
      today,
    );
    const types = new Set(receivables.map((item) => item.agreementType));
    expect(types).toEqual(new Set(["VEHICLE_SALE", "VEHICLE_RENTAL"]));
    expect(receivables.some((item) => item.status === "OVERDUE")).toBe(true);
    const rentals = receivables.filter((item) => item.agreementType === "VEHICLE_RENTAL");
    expect(rentals.map((item) => item.dueDate)).toEqual(["2026-10-17", "2026-10-24"]);
  });

  it("só locação: não mostra parcelas de venda", () => {
    const receivables = demoReceivablesFor(
      { slug: "outra-locadora", modules: ["vehicle_rentals"] },
      today,
    );
    expect(receivables.length).toBeGreaterThan(0);
    expect(receivables.every((item) => item.agreementType === "VEHICLE_RENTAL")).toBe(true);
  });

  it("tenant sem veículos não recebe parcelas de carro", () => {
    expect(demoReceivablesFor({ slug: "eva-flow", modules: ["dashboard"] }, today)).toEqual([]);
  });
});
