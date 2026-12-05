import { describe, expect, it } from "vitest";
import { calculateQuote, type PricingComponent } from "../src/pricing.js";

const components: PricingComponent[] = [
  {
    id: "00000000-0000-4000-8000-000000000001",
    code: "FUNERAL_ADHESION",
    productCode: "FUNERAL",
    label: "Adesão por vida",
    type: "INSTALLMENT_PER_PERSON",
    amountCents: 50_000n,
    installments: 10,
    selectedByDefault: true,
    required: true,
  },
  {
    id: "00000000-0000-4000-8000-000000000002",
    code: "FUNERAL_MAINTENANCE",
    productCode: "FUNERAL",
    label: "Manutenção",
    type: "RECURRING_PERCENTAGE_OF_BASE",
    basisPoints: 100,
    baseComponentCode: "FUNERAL_ADHESION",
    selectedByDefault: true,
    required: true,
  },
  {
    id: "00000000-0000-4000-8000-000000000003",
    code: "TELEMEDICINE_MONTHLY",
    productCode: "TELEMEDICINE",
    label: "Telemedicina por vida",
    type: "RECURRING_PER_PERSON",
    amountCents: 3_990n,
    selectedByDefault: true,
    required: false,
    appliesToRoles: ["TELEMEDICINE_BENEFICIARY"],
  },
];

describe("pricing engine", () => {
  it("representa adesão parcelada e manutenção percentual", () => {
    const quote = calculateQuote(components, {
      beneficiaries: [
        {
          personId: "p1",
          roles: ["PRIMARY_HOLDER", "TELEMEDICINE_BENEFICIARY"],
          billable: true,
          funeralCovered: true,
          telemedicineCovered: true,
        },
        {
          personId: "p2",
          roles: ["DEPENDENT", "TELEMEDICINE_BENEFICIARY"],
          billable: true,
          funeralCovered: true,
          telemedicineCovered: true,
        },
      ],
      selectedComponentCodes: ["TELEMEDICINE_MONTHLY"],
    });

    expect(quote.installmentTotalCents).toBe(100_000n);
    expect(quote.recurringTotalCents).toBe(8_980n);
    expect(quote.grandFirstCycleCents).toBe(18_980n);
  });
});
