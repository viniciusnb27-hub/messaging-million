import { beforeEach, describe, expect, it, vi } from "vitest";
import {
  formatAddress,
  formatDocument,
  loadVehicleContractRows,
  renderVehicleContractFromRows,
  vehicleRentalInputFromRows,
  vehicleSaleInputFromRows,
  type VehicleContractRows,
} from "../src/lib/vehicle-contracts";

const { invoke, from } = vi.hoisted(() => ({ invoke: vi.fn(), from: vi.fn() }));
vi.mock("../src/lib/supabase", () => ({ supabase: { functions: { invoke }, from } }));

const agreement = {
  id: "0b000000-0000-4000-8000-000000000001",
  number: "VDA-000151",
  agreement_type: "VEHICLE_SALE",
  organization_id: "org-1",
  asset_id: "asset-1",
  counterparty_id: "cp-1",
  starts_at: "2026-10-18",
};
const counterparty = {
  display_name: "Carlos Almeida",
  identifier_type: "CPF",
  identifier_last4: "4725",
  driver_license_last4: "5678",
  street: "Rua Paraná",
  number: "100",
  district: "Centro",
  city: "Cascavel",
  state: "PR",
  postal_code: "85801000",
};
const vehicle = {
  make: "Chevrolet",
  model: "Onix",
  manufacture_year: 2022,
  model_year: 2022,
  plate_masked: "***1D23",
  chassis_last6: "004251",
};
const detail = {
  sale_price_cents: 5_800_000,
  down_payment_cents: 5_800_000,
  financed_principal_cents: 0,
  installment_count: 1,
};
const sensitive = {
  vehicle: { plate: "ABC1D23", renavam: "12345678901", chassis: "9BWZZZ377VT004251" },
  counterparty: {
    identifier: "52998224725",
    identifierType: "CPF",
    driverLicenseNumber: "12345675678",
    address: {
      postalCode: "85801000",
      street: "Rua Paraná",
      number: "100",
      complement: null,
      district: "Centro",
      city: "Cascavel",
      state: "PR",
    },
  },
  organization: { taxId: "11222333000181" },
};

const fullRows: VehicleContractRows = {
  agreement,
  organization: { legal_name: "Celomar Veículos Ltda.", tax_id_last4: "0181" },
  counterparty,
  asset: { name: "Onix" },
  vehicle,
  detail,
  plan: null,
  sensitive,
};

/** Encadeamento mínimo do query builder do supabase-js usado pelo fallback. */
function tableQuery(rows: Record<string, unknown>) {
  return (table: string) => {
    const value = rows[table] ?? null;
    const builder = {
      select: () => builder,
      eq: () => builder,
      neq: () => builder,
      order: () => builder,
      limit: () => Promise.resolve({ data: value ? [value] : [], error: null }),
      maybeSingle: () => Promise.resolve({ data: value, error: null }),
    };
    return builder;
  };
}

describe("formatação dos dados completos", () => {
  it("formata CPF, CNPJ e endereço", () => {
    expect(formatDocument("CPF", "529.982.247-25")).toBe("CPF 529.982.247-25");
    expect(formatDocument("CNPJ", "11222333000181")).toBe("CNPJ 11.222.333/0001-81");
    expect(formatDocument("CPF", null)).toBeNull();
    expect(formatAddress(sensitive.counterparty.address)).toBe(
      "Rua Paraná, 100, Centro, Cascavel/PR, CEP 85801-000",
    );
    expect(formatAddress({ city: null, street: null })).toBeNull();
  });
});

describe("contrato com dados decifrados (contract-data)", () => {
  it("usa placa, Renavam, chassi, CPF, CNPJ, CNH e endereço completos", () => {
    const sale = vehicleSaleInputFromRows(fullRows);
    expect(sale.vehicle).toMatchObject({
      plate: "ABC1D23",
      renavam: "12345678901",
      chassis: "9BWZZZ377VT004251",
    });
    expect(sale.buyer).toMatchObject({
      documentLabel: "CPF 529.982.247-25",
      address: "Rua Paraná, 100, Centro, Cascavel/PR, CEP 85801-000",
    });
    expect(sale.seller.documentLabel).toBe("CNPJ 11.222.333/0001-81");

    const rental = vehicleRentalInputFromRows({
      ...fullRows,
      agreement: { ...agreement, agreement_type: "VEHICLE_RENTAL" },
      detail: { rental_frequency: "WEEKLY", rental_amount_cents: 65_000 },
    });
    expect(rental.lessee.driverLicense).toBe("12345675678");
  });

  it("sem os dados decifrados, mantém o mascaramento e usa o endereço do cadastro", () => {
    const sale = vehicleSaleInputFromRows({ ...fullRows, sensitive: null });
    expect(sale.vehicle).toMatchObject({
      plate: "***1D23",
      renavam: null,
      chassis: "final 004251",
    });
    expect(sale.buyer.documentLabel).toBe("CPF final 4725");
    expect(sale.buyer.address).toBe("Rua Paraná, 100, Centro, Cascavel/PR, CEP 85801-000");
    const rental = vehicleRentalInputFromRows({
      ...fullRows,
      sensitive: null,
      detail: { rental_frequency: "WEEKLY" },
    });
    expect(rental.lessee.driverLicense).toBe("final 5678");
  });

  it("a minuta sai com placa e Renavam completos", async () => {
    const document = await renderVehicleContractFromRows(fullRows, "VEHICLE_SALE");
    expect(document.html).toContain("ABC1D23");
    expect(document.html).toContain("12345678901");
    expect(document.html).toContain("529.982.247-25");
  });
});

describe("loadVehicleContractRows", () => {
  beforeEach(() => {
    invoke.mockReset();
    from.mockReset();
  });

  it("chama contract-data com o agreementId e devolve o bloco sensitive", async () => {
    invoke.mockResolvedValue({
      data: {
        ok: true,
        contract: {
          agreement,
          organization: null,
          counterparty,
          asset: null,
          vehicle,
          detail,
          plan: null,
          sensitive,
        },
      },
      error: null,
    });
    const rows = await loadVehicleContractRows(agreement.id, "VEHICLE_SALE");
    expect(invoke).toHaveBeenCalledWith("gestor-contract-data", {
      body: { agreementId: agreement.id },
    });
    expect(rows.sensitive?.vehicle?.renavam).toBe("12345678901");
    expect(from).not.toHaveBeenCalled();
  });

  it("se a função falhar, lê as tabelas e gera o contrato mascarado", async () => {
    vi.spyOn(console, "warn").mockImplementation(() => undefined);
    invoke.mockResolvedValue({ data: null, error: new Error("403") });
    from.mockImplementation(
      tableQuery({
        asset_agreements: agreement,
        vehicle_sales: detail,
        organizations: { legal_name: "Celomar" },
        business_assets: { name: "Onix" },
        vehicles: vehicle,
        receivable_plans: { late_fee_basis_points: 200 },
        counterparties: counterparty,
      }),
    );
    const rows = await loadVehicleContractRows(agreement.id, "VEHICLE_SALE");
    expect(rows.sensitive).toBeUndefined();
    expect(rows.vehicle?.plate_masked).toBe("***1D23");
    expect(rows.plan).toEqual({ late_fee_basis_points: 200 });
    expect(vehicleSaleInputFromRows(rows).vehicle.renavam).toBeNull();
  });

  it("recusa resposta de outro tipo de acordo e cai no fallback", async () => {
    vi.spyOn(console, "warn").mockImplementation(() => undefined);
    invoke.mockResolvedValue({
      data: {
        ok: true,
        contract: {
          agreement: { ...agreement, agreement_type: "VEHICLE_RENTAL" },
          detail,
          sensitive,
        },
      },
      error: null,
    });
    from.mockImplementation(tableQuery({ asset_agreements: agreement, vehicle_sales: detail }));
    const rows = await loadVehicleContractRows(agreement.id, "VEHICLE_SALE");
    expect(rows.sensitive).toBeUndefined();
  });
});
