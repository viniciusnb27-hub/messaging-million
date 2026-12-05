import { describe, expect, it } from "vitest";
import { buildFinanceSalePreparationRpc } from "../../supabase/functions/_shared/finance-sale-preparation-command";

describe("native sale preparation command", () => {
  it("uses the authenticated actor rather than a browser-supplied identity", () => {
    const input = {
      action: "prepare" as const,
      empresa_id: "empresa",
      input: { leadId: "lead" },
      actor_user_id: "spoofed",
    };
    expect(buildFinanceSalePreparationRpc("authenticated-actor", input)).toEqual({
      name: "eva_finance_prepare_accepted_sale",
      args: {
        p_empresa_id: "empresa",
        p_actor_user_id: "authenticated-actor",
        p_input: { leadId: "lead" },
      },
    });
  });
  it("routes reviewed binding to the existing offer authority", () => {
    expect(
      buildFinanceSalePreparationRpc("actor", {
        action: "bind",
        empresa_id: "empresa",
        offer_id: "offer",
        product_id: "product",
        source: "approved-source",
        version: "v1",
        valid_from: "from",
        valid_until: "until",
        idempotency_key: "key",
        reason: "reviewed",
      }),
    ).toEqual({
      name: "eva_finance_approve_offer_sale_binding",
      args: {
        p_empresa_id: "empresa",
        p_actor_user_id: "actor",
        p_offer_id: "offer",
        p_product_id: "product",
        p_source: "approved-source",
        p_version: "v1",
        p_valid_from: "from",
        p_valid_until: "until",
        p_idempotency_key: "key",
        p_reason: "reviewed",
      },
    });
  });
  it("requires an authenticated actor", () => {
    expect(() =>
      buildFinanceSalePreparationRpc("", { action: "prepare", empresa_id: "empresa", input: {} }),
    ).toThrow("sale_actor_required");
  });
});
