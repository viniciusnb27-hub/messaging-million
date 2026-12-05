// @vitest-environment jsdom
import { act } from "react";
import { createRoot, type Root } from "react-dom/client";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { GenerateContractButton } from "../src/components/contracts";
import {
  chargeTermsFromPlan,
  renderVehicleContractFromRows,
  vehicleRentalInputFromRows,
  vehicleSaleInputFromRows,
  type VehicleContractRows,
} from "../src/lib/vehicle-contracts";

(globalThis as { IS_REACT_ACT_ENVIRONMENT?: boolean }).IS_REACT_ACT_ENVIRONMENT = true;

const saleRows: VehicleContractRows = {
  agreement: {
    id: "agr-sale",
    number: "VDA-000151",
    agreement_type: "VEHICLE_SALE",
    signed_at: "2026-10-17T14:00:00Z",
    starts_at: "2026-10-18",
    terms_snapshot: { forumCity: "Cascavel/PR" },
  },
  organization: {
    legal_name: "Celomar Veículos Ltda.",
    trade_name: "Celomar",
    tax_id_last4: "0190",
  },
  counterparty: {
    display_name: "Carlos Almeida",
    identifier_type: "CPF",
    identifier_last4: "8900",
    billing_contact_masked: "(45) 9****-1234",
  },
  asset: { name: "Chevrolet Onix 2022" },
  vehicle: {
    make: "Chevrolet",
    model: "Onix",
    manufacture_year: 2022,
    model_year: 2022,
    plate_masked: "***1D23",
    chassis_last6: "123456",
    mileage: 43280,
  },
  detail: {
    sale_price_cents: "5800000",
    down_payment_cents: "1000000",
    financed_principal_cents: "4800000",
    installment_count: 24,
    installment_frequency: "MONTHLY",
    first_due_date: "2026-11-17",
  },
  plan: {
    financing_monthly_rate_basis_points: 199,
    amortization_method: "PRICE",
    late_fee_basis_points: 200,
    late_interest_monthly_basis_points: 100,
    daily_interest_basis_points: 0,
    grace_days: 3,
    early_payment_discount_basis_points: 0,
  },
};

const rentalRows: VehicleContractRows = {
  agreement: {
    id: "agr-rent",
    number: "LOC-V-000030",
    agreement_type: "VEHICLE_RENTAL",
    starts_at: "2026-10-19",
    terms_snapshot: { blockAfterDaysLate: 3 },
  },
  organization: { legal_name: "Celomar Veículos Ltda." },
  counterparty: { display_name: "João Ferreira", identifier_type: "CPF", identifier_last4: "4455" },
  asset: { name: "Renault Kwid 2023" },
  vehicle: { make: "Renault", model: "Kwid", manufacture_year: 2023, model_year: 2023 },
  detail: {
    rental_frequency: "WEEKLY",
    rental_amount_cents: 65000,
    security_deposit_cents: 100000,
    start_mileage: 43280,
    mileage_limit_per_period: 2000,
    excess_mileage_amount_cents: 50,
    maintenance_responsibility: "OWNER",
    insurance_responsibility: "DRIVER",
    traffic_fine_responsibility: "DRIVER",
  },
  plan: {
    first_due_date: "2026-10-19",
    late_fee_basis_points: 200,
    late_interest_monthly_basis_points: 100,
    grace_days: 1,
  },
};

describe("dados do contrato a partir do cadastro", () => {
  it("lê os termos do plano de recebíveis e aceita as colunas anteriores à 202610170003", () => {
    expect(chargeTermsFromPlan(saleRows.plan)).toEqual({
      financingMonthlyRateBasisPoints: 199,
      amortizationMethod: "PRICE",
      lateFeeBasisPoints: 200,
      lateInterestMonthlyBasisPoints: 100,
      graceDays: 3,
      earlyPaymentDiscountBasisPoints: 0,
    });
    expect(
      chargeTermsFromPlan({
        late_fee_basis_points: 200,
        daily_interest_basis_points: 3,
        grace_days: 0,
        early_discount_basis_points: 150,
      }),
    ).toMatchObject({
      financingMonthlyRateBasisPoints: 0,
      amortizationMethod: "LINEAR",
      lateInterestMonthlyBasisPoints: 90,
      earlyPaymentDiscountBasisPoints: 150,
    });
  });

  it("monta a venda com data de assinatura, mascaramento e foro do snapshot", () => {
    const input = vehicleSaleInputFromRows(saleRows);
    expect(input).toMatchObject({
      contractDate: "2026-10-17",
      salePriceCents: 5_800_000n,
      financedPrincipalCents: 4_800_000n,
      installmentCount: 24,
      forumCity: "Cascavel/PR",
      buyer: { name: "Carlos Almeida", documentLabel: "CPF final 8900" },
      seller: { documentLabel: "CNPJ final 0190" },
      vehicle: { plate: "***1D23", chassis: "final 123456", renavam: null },
    });
  });

  it("monta a locação com termos de atraso e regra de bloqueio", () => {
    const input = vehicleRentalInputFromRows(rentalRows);
    expect(input).toMatchObject({
      frequency: "WEEKLY",
      rentalAmountCents: 65_000n,
      blockAfterDaysLate: 3,
      terms: { lateFeeBasisPoints: 200, lateInterestMonthlyBasisPoints: 100, graceDays: 1 },
    });
  });

  it("renderiza os dois modelos com a marca de minuta e o cronograma", async () => {
    const sale = await renderVehicleContractFromRows(saleRows, "VEHICLE_SALE");
    expect(sale.html).toContain("MINUTA — sujeita a revisão jurídica do cliente");
    expect(sale.html).toContain("26,68% ao ano");
    expect(sale.html).toContain("17/10/2028");
    expect(sale.html).toContain(sale.sha256);

    const rental = await renderVehicleContractFromRows(rentalRows, "VEHICLE_RENTAL");
    expect(rental.html).toContain("MINUTA — sujeita a revisão jurídica do cliente");
    expect(rental.html).toContain("R$ 650,00 por semana");
    expect(rental.html.replace(/\s+/g, " ")).toContain("Com 3 dias de atraso");
  });
});

describe("GenerateContractButton", () => {
  let container: HTMLDivElement;
  let root: Root;

  beforeEach(() => {
    container = document.createElement("div");
    document.body.appendChild(container);
    root = createRoot(container);
  });

  afterEach(() => {
    act(() => root.unmount());
    container.remove();
    vi.restoreAllMocks();
  });

  it("abre a janela no clique, escreve o contrato e chama a impressão", async () => {
    let written = "";
    const print = vi.fn();
    const fakeWindow = {
      closed: false,
      document: {
        readyState: "complete",
        open: vi.fn(() => {
          written = "";
        }),
        write: vi.fn((html: string) => {
          written += html;
        }),
        close: vi.fn(),
      },
      setTimeout: (callback: () => void) => {
        callback();
        return 0;
      },
      addEventListener: vi.fn(),
      focus: vi.fn(),
      print,
      close: vi.fn(),
    };
    const open = vi.spyOn(window, "open").mockReturnValue(fakeWindow as unknown as Window);

    act(() => {
      root.render(<GenerateContractButton agreementId="sale-vehicle-1" kind="VEHICLE_SALE" />);
    });
    const button = container.querySelector("button")!;
    expect(button.textContent).toContain("Contrato");

    await act(async () => {
      button.click();
      await new Promise((resolve) => setTimeout(resolve, 50));
    });

    expect(open).toHaveBeenCalledTimes(1);
    expect(written).toContain("MINUTA — sujeita a revisão jurídica do cliente");
    expect(written).toContain("Contrato de compra e venda de veículo com pagamento parcelado");
    expect(written).toContain("VDA-000151");
    expect(print).toHaveBeenCalledTimes(1);
    expect(button.disabled).toBe(false);
  });
});
