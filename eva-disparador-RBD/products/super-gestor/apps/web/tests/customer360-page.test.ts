import { describe, expect, it } from "vitest";
import { getMockCustomer360ById, mapCustomer360Row } from "../src/data/supergestor-data";
import { createFakeCustomerRecord } from "../src/data/fake-customer-store";
import { createCustomerCommand } from "../src/lib/customer-commands";

describe("Customer 360 data contract", () => {
  it("keeps the persisted origin and independent lifecycle states in mock data", () => {
    const customer = getMockCustomer360ById("c360-2");

    expect(customer).toMatchObject({
      customerOrigin: "NEW_ACQUISITION",
      responsibleSeller: "Vendedor Demo 02",
      registrationStatus: "ACTIVE",
      contractStatus: "IN_REVIEW",
      accessStatus: "AVAILABLE",
      benefitStatus: "PENDING",
    });
  });

  it("returns null for an unknown ID instead of selecting another customer", () => {
    expect(getMockCustomer360ById("created-customer-id")).toBeNull();
  });

  it("maps persisted aliases without deriving origin from the seller", () => {
    const customer = mapCustomer360Row({
      id: "created-customer-id",
      display_name: "Cliente sintético",
      account_kind: "HOUSEHOLD",
      primary_contact_masked: "(41) 9****-0000",
      financial_status: "CURRENT",
      risk_level: "LOW",
      customer_origin: "PREEXISTING",
      responsible_seller: "Vendedor Demo 99",
      registration_status: "ACTIVE",
      contract_status: "NONE",
      access_status: "NOT_STARTED",
      benefit_status: "NOT_ACTIVATED",
      contract_count: 0,
      subscription_count: 0,
      asset_agreement_count: 0,
      open_invoice_count: 0,
      outstanding_cents: 0,
      open_task_count: 0,
    });

    expect(customer.customerOrigin).toBe("PREEXISTING");
    expect(customer.responsibleSeller).toBe("Vendedor Demo 99");
    expect(customer.benefitStatus).toBe("NOT_ACTIVATED");
  });

  it("exposes a newly created fake customer by the returned identifier", () => {
    const created = createFakeCustomerRecord({
      fullName: "Cliente Pré-existente Demo",
      cpf: "52998224725",
      phone: "41999990000",
      sellerName: "Vendedor Demo 01",
      customerOrigin: "PREEXISTING",
      dependentCount: 1,
    });

    expect(getMockCustomer360ById(created.id)).toMatchObject({
      id: created.id,
      displayName: "Cliente Pré-existente Demo",
      customerOrigin: "PREEXISTING",
      contractStatus: "NONE",
      accessStatus: "NOT_STARTED",
      benefitStatus: "NOT_ACTIVATED",
      dependents: 1,
    });
  });

  it("keeps manual fake creation away from Supabase and returns the Customer 360 id", async () => {
    const result = await createCustomerCommand({
      holder: { fullName: "Cadastro Manual Demo", cpf: "52998224725", phone: "41999990000" },
      dependents: [],
      sellerId: "seller-demo-1",
      customerOrigin: "PREEXISTING",
    });

    expect(result.customerAccountId).toMatch(/^c360-demo-/);
    expect(getMockCustomer360ById(result.customerAccountId)?.displayName).toBe(
      "Cadastro Manual Demo",
    );
  });
});
