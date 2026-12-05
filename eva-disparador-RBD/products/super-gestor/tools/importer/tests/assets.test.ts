import { describe, expect, it } from "vitest";
import {
  assetReceivableRowSchema,
  counterpartyRowSchema,
  propertyLeaseRowSchema,
  propertyRowSchema,
  vehicleRentalRowSchema,
  vehicleRowSchema,
  vehicleSaleRowSchema,
} from "../src/schemas.js";

describe("asset import schemas", () => {
  it("validates a counterparty prepared for second-copy delivery", () => {
    expect(
      counterpartyRowSchema.parse({
        external_id: "CLI-001",
        party_type: "PERSON",
        display_name: "Cliente Teste",
        legal_name: "",
        trade_name: "",
        identifier_type: "CPF",
        identifier: "00000000000",
        billing_phone: "41999999999",
        billing_email: "",
        status: "ACTIVE",
      }).party_type,
    ).toBe("PERSON");
  });

  it("validates vehicle, property and agreements", () => {
    expect(
      vehicleRowSchema.parse({
        asset_code: "VEI-001",
        name: "Veículo",
        status: "AVAILABLE",
        plate: "ABC1D23",
        renavam: "",
        chassis: "",
        make: "Chevrolet",
        model: "Onix",
        trim: "",
        manufacture_year: "2021",
        model_year: "2022",
        color: "Prata",
        fuel: "FLEX",
        usage_type: "STOCK",
        mileage: "1000",
        acquisition_date: "",
        acquisition_cost_cents: "",
        current_value_cents: "7000000",
      }).asset_code,
    ).toBe("VEI-001");

    expect(
      propertyRowSchema.parse({
        asset_code: "IMO-001",
        name: "Apartamento",
        status: "AVAILABLE",
        property_type: "APARTMENT",
        street: "Rua A",
        number: "10",
        complement: "",
        neighborhood: "Centro",
        city: "Curitiba",
        state: "PR",
        postal_code: "",
        registry: "",
        area_square_meters: "60",
        bedrooms: "2",
        bathrooms: "1",
        parking_spaces: "1",
        furnished: "false",
        acquisition_date: "",
        acquisition_cost_cents: "",
        current_value_cents: "",
      }).property_type,
    ).toBe("APARTMENT");

    expect(
      vehicleSaleRowSchema.parse({
        agreement_number: "VDA-1",
        asset_code: "VEI-001",
        counterparty_external_id: "CLI-001",
        seller_external_id: "",
        sale_mode: "INSTALLMENT",
        sale_price_cents: "7000000",
        down_payment_cents: "1000000",
        financed_principal_cents: "6000000",
        installment_count: "24",
        first_due_date: "2026-10-10",
        frequency: "MONTHLY",
        late_fee_basis_points: "200",
        daily_interest_basis_points: "33",
        grace_days: "0",
        status: "ACTIVE",
      }).installment_count,
    ).toBe(24);

    expect(
      propertyLeaseRowSchema.parse({
        agreement_number: "LOC-I-1",
        asset_code: "IMO-001",
        counterparty_external_id: "CLI-001",
        monthly_rent_cents: "180000",
        security_deposit_cents: "180000",
        guarantee_type: "DEPOSIT",
        starts_at: "2026-10-01",
        ends_at: "",
        due_day: "10",
        adjustment_mode: "INDEX",
        adjustment_reference: "IPCA",
        late_fee_basis_points: "200",
        daily_interest_basis_points: "33",
        status: "ACTIVE",
      }).due_day,
    ).toBe(10);

    expect(
      vehicleRentalRowSchema.parse({
        agreement_number: "LOC-V-1",
        asset_code: "VEI-001",
        counterparty_external_id: "CLI-001",
        driver_external_id: "CLI-001",
        rental_frequency: "WEEKLY",
        rental_amount_cents: "65000",
        security_deposit_cents: "130000",
        starts_at: "2026-10-01",
        ends_at: "",
        due_day: "5",
        start_mileage: "1000",
        mileage_limit_per_period: "",
        excess_mileage_amount_cents: "",
        maintenance_responsibility: "OWNER",
        insurance_responsibility: "OWNER",
        traffic_fine_responsibility: "DRIVER",
        ride_hailing_platform: "UBER",
        status: "ACTIVE",
      }).rental_frequency,
    ).toBe("WEEKLY");

    expect(
      assetReceivableRowSchema.parse({
        agreement_number: "VDA-1",
        sequence: "1",
        due_date: "2026-10-10",
        original_amount_cents: "250000",
        paid_amount_cents: "0",
        correction_cents: "0",
        status: "OPEN",
        source_invoice_number: "",
      }).sequence,
    ).toBe(1);
  });
});
