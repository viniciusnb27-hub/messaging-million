import { describe, expect, it } from "vitest";
import type { ChargeRoute } from "../../supabase/functions/_shared/payments/charge-routing.ts";
import type { PaymentProvider } from "../../supabase/functions/_shared/payments/payment-provider.ts";
import { paymentProviderChargeProvider } from "../../supabase/functions/_shared/payments/subscription-charge-provider.ts";
import {
  processProductSaleProvisioning,
  productSaleCreatedUser,
  type ProductSaleProvisionDependencies,
} from "../../supabase/functions/_shared/product-sale.ts";

const item = { saleKey: "venda-1", email: "dono@example.invalid", name: "Dono", adminUserId: null };

function deps(
  createUser: ProductSaleProvisionDependencies["createUser"],
  calls: string[],
): ProductSaleProvisionDependencies {
  return {
    due: () => Promise.resolve([item]),
    createUser,
    bindUser: (_sale, user) => Promise.resolve(user),
    apply: () => {
      calls.push("apply");
      return Promise.resolve();
    },
    fail: (_sale, code) => {
      calls.push(`fail:${code}`);
      return Promise.resolve();
    },
  };
}

describe("resposta do createUser na venda", () => {
  it("só email_exists quer dizer e-mail usado", async () => {
    const calls: string[] = [];
    const answer = { data: { user: null }, error: { code: "email_exists" } };
    await processProductSaleProvisioning(
      deps(() => Promise.resolve(productSaleCreatedUser(answer)), calls),
    );
    expect(calls).toEqual(["fail:email_in_use"]);
  });

  it("outro erro do Auth cai em provision_unavailable e a venda volta na próxima rodada", async () => {
    for (const error of [{ code: "over_request_rate_limit" }, { code: "unexpected_failure" }, {}]) {
      const calls: string[] = [];
      const answer = { data: { user: null }, error };
      await processProductSaleProvisioning(
        deps(() => Promise.resolve().then(() => productSaleCreatedUser(answer)), calls),
      );
      expect(calls).toEqual(["fail:provision_unavailable"]);
    }
  });

  it("resposta sem usuário e sem erro não vira e-mail usado", () => {
    expect(() => productSaleCreatedUser({ data: { user: null }, error: null })).toThrow(
      "product_sale_provision_unavailable",
    );
  });

  it("devolve o id do usuário criado", () => {
    expect(productSaleCreatedUser({ data: { user: { id: "user-1" } }, error: null })).toBe(
      "user-1",
    );
  });
});

describe("provedor sem troca de valor", () => {
  it("updateValue devolve UNKNOWN sem chamar o provedor", async () => {
    const provider = paymentProviderChargeProvider(
      {} as PaymentProvider,
      { accountRef: "conta" } as ChargeRoute,
    );
    await expect(
      provider.updateValue({
        subscriptionId: "assinatura",
        customerId: null,
        externalReference: "referencia",
        amountCents: 100,
      }),
    ).resolves.toBe("UNKNOWN");
  });
});
