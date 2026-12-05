import { readFileSync } from "node:fs";
import Handlebars from "handlebars";
import { buildInstallmentSchedule } from "@yatta/domain";
import { describe, expect, it } from "vitest";
import {
  BLANK_FIELD,
  CONTRACT_DRAFT_NOTICE,
  buildVehicleRentalContractData,
  buildVehicleSaleContractData,
  calculateCet,
  createVehicleContractDocument,
  effectiveAnnualRate,
  formatPercent,
  listTemplatePlaceholders,
  renderTemplate,
  type VehicleRentalContractInput,
  type VehicleSaleContractInput,
} from "../src/index.js";

const saleTemplate = readFileSync(
  new URL("../../../templates/contracts/vehicle-sale-installment.html", import.meta.url),
  "utf8",
);
const rentalTemplate = readFileSync(
  new URL("../../../templates/contracts/vehicle-rental-ride-hailing.html", import.meta.url),
  "utf8",
);

const seller = {
  legalName: "Celomar Veículos Ltda.",
  tradeName: "Celomar",
  documentLabel: "CNPJ final 0190",
  address: "Av. Brasil, 1000, Centro, Cascavel/PR",
  representative: "Maria Souza",
};

const saleInput: VehicleSaleContractInput = {
  agreementId: "8a6f5c0e-0000-4000-8000-000000000001",
  contractNumber: "VDA-000151",
  contractDate: "2026-10-17",
  seller,
  buyer: {
    name: "Carlos Almeida",
    documentLabel: "CPF final 8900",
    address: "Rua das Flores, 20, Cascavel/PR",
    phone: "(45) 9****-1234",
    email: "c***@exemplo.com",
  },
  vehicle: {
    make: "Chevrolet",
    model: "Onix",
    trim: "LT 1.0",
    manufactureYear: 2022,
    modelYear: 2022,
    color: "Prata",
    fuel: "Flex",
    plate: "ABC1D23",
    renavam: "01234567890",
    chassis: "9BGKS48U0NB123456",
    mileage: 43280,
  },
  salePriceCents: 5_800_000n,
  downPaymentCents: 1_000_000n,
  financedPrincipalCents: 4_800_000n,
  tradeIn: null,
  installmentCount: 24,
  firstDueDate: "2026-11-17",
  frequency: "MONTHLY",
  terms: {
    financingMonthlyRateBasisPoints: 199,
    amortizationMethod: "PRICE",
    lateFeeBasisPoints: 200,
    lateInterestMonthlyBasisPoints: 100,
    graceDays: 3,
    earlyPaymentDiscountBasisPoints: 0,
  },
  deliveryDate: "2026-10-17",
  forumCity: "Cascavel/PR",
  generatedAt: "2026-10-17T15:00:00Z",
};

const rentalInput: VehicleRentalContractInput = {
  agreementId: "8a6f5c0e-0000-4000-8000-000000000002",
  contractNumber: "LOC-V-000030",
  contractDate: "2026-10-17",
  lessor: seller,
  lessee: {
    name: "João Ferreira",
    documentLabel: "CPF final 4455",
    driverLicense: null,
    driverLicenseExpiresAt: "2028-05-10",
  },
  vehicle: {
    make: "Renault",
    model: "Kwid",
    manufactureYear: 2023,
    modelYear: 2023,
    plate: "***4E56",
    renavam: null,
    chassis: "final 654321",
  },
  frequency: "WEEKLY",
  rentalAmountCents: 65_000n,
  securityDepositCents: 100_000n,
  startMileage: 43280,
  mileageLimitPerPeriod: 2000,
  excessMileageAmountCents: 50n,
  maintenanceResponsibility: "OWNER",
  insuranceResponsibility: "OWNER",
  trafficFineResponsibility: "DRIVER",
  rideHailingPlatform: "Uber e 99",
  startsAt: "2026-10-19",
  endsAt: null,
  firstDueDate: "2026-10-19",
  terms: { lateFeeBasisPoints: 200, lateInterestMonthlyBasisPoints: 100, graceDays: 1 },
  blockAfterDaysLate: 3,
  terminationNoticeDays: 7,
  forumCity: "Cascavel/PR",
  generatedAt: "2026-10-17T15:00:00Z",
};

/** Ignora diferenças de espaço em branco (Handlebars remove linhas de bloco). */
function normalize(html: string): string {
  return html.replace(/\s+/g, " ").replace(/>\s+</g, "><").trim();
}

/** Renderiza e normaliza espaços, para checar o texto sem depender da formatação. */
function flatRender(template: string, data: unknown): string {
  return normalize(renderTemplate(template, data));
}

function renderWithHandlebars(template: string, data: unknown): string {
  return Handlebars.compile(template, { strict: true })(data);
}

describe("taxas do contrato", () => {
  it("converte a taxa mensal em anual efetiva por (1+i)^12 − 1", () => {
    expect(effectiveAnnualRate(199)).toBeCloseTo(Math.pow(1.0199, 12) - 1, 12);
    expect(formatPercent(effectiveAnnualRate(199))).toBe("26,68%");
    expect(formatPercent(effectiveAnnualRate(100))).toBe("12,68%");
    expect(effectiveAnnualRate(0)).toBe(0);
    expect(formatPercent(0.01 / 30, 4)).toBe("0,0333%");
    expect(formatPercent(12.345)).toBe("1.234,50%");
  });

  it("calcula o CET pelo fluxo de parcelas e fica acima da taxa quando há tarifa", () => {
    const schedule = buildInstallmentSchedule({
      principalCents: 4_800_000n,
      installmentCount: 24,
      firstDueDate: "2026-11-17",
      frequency: "MONTHLY",
      financingMonthlyRateBasisPoints: 199,
      amortizationMethod: "PRICE",
    });
    const withoutFees = calculateCet({
      contractDate: "2026-10-17",
      releasedCents: 4_800_000n,
      installments: schedule,
    });
    expect(withoutFees.monthly).toBeGreaterThan(0.0195);
    expect(withoutFees.monthly).toBeLessThan(0.0203);
    expect(withoutFees.annual).toBeCloseTo(Math.pow(1 + withoutFees.monthly, 12) - 1, 10);

    const withFees = calculateCet({
      contractDate: "2026-10-17",
      releasedCents: 4_800_000n - 50_000n,
      installments: schedule,
    });
    expect(withFees.annual).toBeGreaterThan(withoutFees.annual);
  });

  it("CET zero para parcelamento sem juros e sem tarifa", () => {
    const schedule = buildInstallmentSchedule({
      principalCents: 120_000n,
      installmentCount: 12,
      firstDueDate: "2026-11-17",
      frequency: "MONTHLY",
      financingMonthlyRateBasisPoints: 0,
      amortizationMethod: "LINEAR",
    });
    expect(
      calculateCet({ contractDate: "2026-10-17", releasedCents: 120_000n, installments: schedule }),
    ).toEqual({ annual: 0, monthly: 0 });
  });
});

describe("contrato de compra e venda parcelada", () => {
  const data = buildVehicleSaleContractData(saleInput);

  it("usa o cronograma de buildInstallmentSchedule", () => {
    const expected = buildInstallmentSchedule({
      principalCents: 4_800_000n,
      installmentCount: 24,
      firstDueDate: "2026-11-17",
      frequency: "MONTHLY",
      financingMonthlyRateBasisPoints: 199,
      amortizationMethod: "PRICE",
    });
    expect(data.schedule.installments).toHaveLength(24);
    expect(data.schedule.installments[0]).toMatchObject({ sequence: "1", dueDate: "17/11/2026" });
    expect(data.schedule.installments.at(-1)).toMatchObject({
      sequence: "24",
      dueDate: "17/10/2028",
      balanceAfter: "R$ 0,00",
    });
    const totalInterest = expected.reduce((sum, item) => sum + item.interestCents, 0n);
    expect(data.schedule.totalPrincipal).toBe("R$ 48.000,00");
    expect(data.sale.totalInterest).toBe(
      `R$ ${(totalInterest / 100n).toString().replace(/\B(?=(\d{3})+(?!\d))/g, ".")},${(totalInterest % 100n).toString().padStart(2, "0")}`,
    );
    expect(data.rates.monthly).toBe("1,99% ao mês");
    expect(data.rates.annualEffective).toBe("26,68% ao ano");
  });

  it("renderiza o modelo com partes, veículo, taxas, cronograma e cláusulas", () => {
    const html = flatRender(saleTemplate, data);
    expect(html).toContain(CONTRACT_DRAFT_NOTICE);
    expect(html.indexOf(CONTRACT_DRAFT_NOTICE)).toBeLessThan(html.indexOf("<h1>"));
    for (const expected of [
      "Celomar Veículos Ltda.",
      "Carlos Almeida",
      "ABC1D23",
      "01234567890",
      "9BGKS48U0NB123456",
      "R$ 58.000,00",
      "R$ 10.000,00",
      "R$ 48.000,00",
      "1,99% ao mês",
      "26,68% ao ano",
      "Custo efetivo total (CET)",
      "multa única de 2,00%",
      "juros de mora de 1,00% ao mês",
      "(0,0333% ao dia)",
      "a parcela de R$ 2.534,94 paga 10 dias após o",
      "total de R$ 2.594,09",
      "carência de 3 dias",
      "redução proporcional dos juros",
      "Reserva de domínio",
      "Transferência do veículo",
      "comarca de Cascavel/PR",
      "17/10/2028",
      "de R$ 2.534,94, ajustada a última para R$ 2.534,89",
    ]) {
      expect(html).toContain(expected);
    }
    expect(html.match(/<tr>\s*<td>\d+<\/td>/g)).toHaveLength(24);
    expect(html).not.toMatch(/\{\{|\}\}/);
  });

  it("gera o mesmo HTML que o Handlebars em modo estrito", () => {
    expect(normalize(renderTemplate(saleTemplate, data))).toBe(
      normalize(renderWithHandlebars(saleTemplate, data)),
    );
  });

  it("deixa linha em branco para dado ausente e escapa HTML do cadastro", () => {
    const html = flatRender(
      saleTemplate,
      buildVehicleSaleContractData({
        ...saleInput,
        buyer: { name: "<script>alert(1)</script>" },
        vehicle: { ...saleInput.vehicle, renavam: null },
        tradeIn: { description: "Fiat Uno 2012", valueCents: 800_000n },
        financedPrincipalCents: 4_000_000n,
        upfrontFeesCents: 30_000n,
      }),
    );
    expect(html).not.toContain("<script>alert(1)</script>");
    expect(html).toContain("&lt;script&gt;alert(1)&lt;/script&gt;");
    expect(html).toContain(`<dt>Renavam</dt><dd>${BLANK_FIELD}</dd>`);
    expect(html).toContain("Fiat Uno 2012 — R$ 8.000,00");
    expect(html).toContain("Tarifas na contratação");
  });

  it("parcelamento sem juros omite o bloco de juros remuneratórios", () => {
    const html = flatRender(
      saleTemplate,
      buildVehicleSaleContractData({
        ...saleInput,
        terms: {
          ...saleInput.terms,
          financingMonthlyRateBasisPoints: 0,
          amortizationMethod: "LINEAR",
        },
      }),
    );
    expect(html).toContain("0,00% ao mês");
    expect(html).toContain("parcelas sem juros");
  });
});

describe("contrato de locação para motorista de aplicativo", () => {
  const data = buildVehicleRentalContractData(rentalInput);

  it("renderiza valor semanal, caução, km, manutenção, seguro, multas, bloqueio e vistoria", () => {
    const html = flatRender(rentalTemplate, data);
    expect(html.indexOf(CONTRACT_DRAFT_NOTICE)).toBeLessThan(html.indexOf("<h1>"));
    for (const expected of [
      "R$ 650,00 por semana (pagamento semanal)",
      "A caução de R$ 1.000,00",
      "2.000 km por semana",
      "R$ 0,50 por km excedente",
      "43.280 km",
      "Uber e 99",
      "ficam a cargo do LOCADOR",
      "seguro do veículo é contratado e pago pelo LOCADOR",
      "são de responsabilidade do LOCATÁRIO",
      "Com 3 dias de atraso",
      "Vistoria de entrega e devolução",
      "com 7 dias de antecedência",
      "prazo indeterminado",
      "comarca de Cascavel/PR",
      "***4E56",
      "final 654321",
    ]) {
      expect(html).toContain(expected);
    }
    expect(html).toContain(`CNH nº ${BLANK_FIELD}`);
    expect(html).not.toMatch(/\{\{|\}\}/);
  });

  it("gera o mesmo HTML que o Handlebars em modo estrito", () => {
    expect(normalize(renderTemplate(rentalTemplate, data))).toBe(
      normalize(renderWithHandlebars(rentalTemplate, data)),
    );
  });

  it("sem limite de km e sem caução usa as cláusulas alternativas", () => {
    const html = flatRender(
      rentalTemplate,
      buildVehicleRentalContractData({
        ...rentalInput,
        securityDepositCents: 0n,
        mileageLimitPerPeriod: null,
        blockAfterDaysLate: null,
        endsAt: "2027-04-19",
      }),
    );
    expect(html).toContain("Não há limite de quilometragem.");
    expect(html).toContain("<dd>não há</dd>");
    expect(html).toContain("de 19/10/2026 a 19/04/2027");
    expect(html).toContain("Persistindo o atraso após aviso");
  });
});

describe("motor de placeholders", () => {
  it("falha quando o modelo usa campo inexistente", () => {
    expect(() => renderTemplate("<p>{{buyer.cpf}}</p>", { buyer: {} })).toThrow(/buyer\.cpf/);
  });

  it("não aceita HTML sem escape nem blocos abertos", () => {
    expect(() => renderTemplate("{{{raw}}}", { raw: "x" })).toThrow(/sem escape/);
    expect(() => renderTemplate("{{#if a}}x", { a: true })).toThrow(/sem fechamento/);
  });

  it("lista os placeholders dos modelos", () => {
    const placeholders = listTemplatePlaceholders(saleTemplate);
    expect(placeholders).toContain("schedule.installments");
    expect(placeholders).toContain("schedule.installments[].balanceAfter");
    expect(placeholders).toContain("rates.cetAnnual");
  });

  it("monta o documento final com código de conferência SHA-256", async () => {
    const document = await createVehicleContractDocument({
      kind: "VEHICLE_RENTAL",
      template: rentalTemplate,
      data: buildVehicleRentalContractData(rentalInput),
    });
    expect(document.sha256).toMatch(/^[0-9a-f]{64}$/);
    expect(document.html).toContain(`Código de conferência (SHA-256): ${document.sha256}`);
    expect(document.fileName).toBe("contrato-locacao-LOC-V-000030");
  });
});
