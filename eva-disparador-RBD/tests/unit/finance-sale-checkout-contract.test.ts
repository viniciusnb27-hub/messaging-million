import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import { describe, expect, it } from "vitest";

const root = process.cwd();
const migration = await readFile(
  resolve(root, "supabase/migrations/20260908143719_eva_finance_accepted_sale_checkout.sql"),
  "utf8",
);
const preDispatchMigration = await readFile(
  resolve(root, "supabase/migrations/20260908155100_eva_finance_checkout_pre_dispatch_retry.sql"),
  "utf8",
);
const edge = await readFile(
  resolve(root, "supabase/functions/eva-finance-sale-checkout/index.ts"),
  "utf8",
);
const adapter = await readFile(
  resolve(root, "supabase/functions/_shared/finance-sale-checkout.ts"),
  "utf8",
);

describe("accepted sale checkout contract", () => {
  it("makes an immutable reservation before any provider adapter call", () => {
    expect(migration).toContain("eva_finance_accepted_sale_checkout_intents");
    expect(migration).toContain("unique (empresa_id, idempotency_key)");
    expect(migration).toContain("unique (installment_id)");
    expect(migration).toContain("provider_outcome_unknown");
    expect(edge).toContain("eva_finance_accepted_sale_checkout_claim");
    expect(edge).toContain('result.outcome !== "claimed"');
  });
  it("keeps provider identity, price and reference server-derived", () => {
    expect(edge).not.toContain("amount_cents: z.");
    expect(edge).not.toContain("customer: z.");
    expect(adapter).toContain("externalReference");
    expect(adapter).toContain("validateCustomer");
    expect(adapter).toContain("validatePayment");
    expect(adapter).toContain("/payments?externalReference=");
  });
  it("does not blind-retry an unknown provider outcome", () => {
    expect(adapter).toContain("reconcileAsaasSaleCheckout");
    expect(adapter).toContain("if (!existing) return null");
    expect(edge).toContain('status: "UNKNOWN"');
    expect(edge).toContain('action: z.literal("reconcile")');
    expect(edge).toContain("isAsaasCheckoutExternalEffectPossible(error)");
    expect(edge).toContain("eva_finance_accepted_sale_checkout_failed_before_dispatch");
    expect(preDispatchMigration).toContain(
      "v_existing.status='FAILED' and v_existing.error_code='pre_dispatch_failed'",
    );
  });
  it("requires billing, owner acknowledgement and receipt-backed correlation", () => {
    expect(migration).toContain("billing_enabled");
    expect(migration).toContain("p_acknowledge_external_effect is not true");
    expect(migration).toContain("eva_finance_sale_actor_allowed(p_empresa_id,v_actor,true)");
    expect(migration).toContain("eva_finance_register_asaas_payment_correlation");
    expect(migration).toContain("external_charge_id");
  });
  it("does not turn a denied status lookup into an absent checkout", () => {
    expect(edge).toContain("if (findError)");
    expect(edge).toContain('"sale_checkout_lookup_denied"');
    expect(edge).toContain("if (intentId === null)");
  });
});
