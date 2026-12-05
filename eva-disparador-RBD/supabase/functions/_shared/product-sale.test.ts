import { assertEquals, assertRejects } from "jsr:@std/assert@1";
import {
  processProductSaleProvisioning,
  type ProductSaleDependencies,
  type ProductSaleProvisionDependencies,
  type ProductSaleProvisionItem,
  runProductSaleAccept,
} from "./product-sale.ts";
import { ProductCheckoutError } from "./product-subscription-checkout.ts";

const sale = "11111111-1111-4111-8111-111111111111";
const subscription = "22222222-2222-4222-8222-222222222222";
const empresa = "33333333-3333-4333-8333-333333333333";

const input = {
  token_hash: null,
  status_token_hash: "a".repeat(64),
  plan_code: "COMPLETO" as const,
  idempotency_key: "44444444-4444-4444-8444-444444444444",
  store_name: "Pizzaria",
  accepted_terms_version: "2026-11",
  ip_hash: "b".repeat(64),
  user_agent_hash: "c".repeat(64),
  customer: {
    legal_name: "Pizzaria Ltda",
    document: "11222333000181",
    phone: "11999990000",
    email: "dono@example.invalid",
  },
};

function saleDeps(overrides: Partial<ProductSaleDependencies> = {}): ProductSaleDependencies {
  return {
    accept: () =>
      Promise.resolve({
        subscriptionKey: subscription,
        empresaId: empresa,
        productCode: "MOBIPEDIDOS",
        saleKey: sale,
        actorKey: sale,
      }),
    requestCancel: () => Promise.reject(new Error("unused")),
    command: () => Promise.reject(new Error("no provider call expected")),
    effectsEnabled: () => false,
    resolveRoute: () => Promise.reject(new Error("no route expected")),
    route: () => Promise.reject(new Error("no route expected")),
    openProvider: () => Promise.resolve(null),
    log: () => {},
    ...overrides,
  };
}

Deno.test(
  "sem permissão de checkout o aceite vira rascunho e não fala com o provedor",
  async () => {
    const result = await runProductSaleAccept(saleDeps(), input, "d".repeat(64));
    assertEquals(result.httpStatus, 200);
    assertEquals(result.body, {
      status: "DRAFT_PREPARED",
      statusToken: "d".repeat(64),
      paymentUrl: null,
      pix: null,
    });
  },
);

Deno.test("aceite recusado pelo banco não segue para a cobrança", async () => {
  await assertRejects(
    () =>
      runProductSaleAccept(
        saleDeps({ accept: () => Promise.reject(new Error("product_sale_link_invalid")) }),
        input,
        "d".repeat(64),
      ),
    Error,
    "product_sale_link_invalid",
  );
});

Deno.test("resposta do banco sem ator é recusada", async () => {
  await assertRejects(
    () =>
      runProductSaleAccept(
        saleDeps({ accept: () => Promise.resolve({ subscriptionKey: subscription }) }),
        input,
        "d".repeat(64),
      ),
    ProductCheckoutError,
    "product_checkout_context_unavailable",
  );
});

const item: ProductSaleProvisionItem = {
  saleKey: sale,
  email: "dono@example.invalid",
  name: "Pizzaria Ltda",
  adminUserId: null,
};

function provisionDeps(calls: string[], overrides: Partial<ProductSaleProvisionDependencies> = {}) {
  const deps: ProductSaleProvisionDependencies = {
    due: () => Promise.resolve([item]),
    createUser: () => {
      calls.push("createUser");
      return Promise.resolve("user-1");
    },
    bindUser: (_sale, user) => {
      calls.push(`bind:${user}`);
      return Promise.resolve(user);
    },
    apply: () => {
      calls.push("apply");
      return Promise.resolve();
    },
    fail: (_sale, code) => {
      calls.push(`fail:${code}`);
      return Promise.resolve();
    },
    ...overrides,
  };
  return deps;
}

Deno.test("venda paga cria usuário, prende à venda e cria a loja", async () => {
  const calls: string[] = [];
  const receipt = await processProductSaleProvisioning(provisionDeps(calls));
  assertEquals(calls, ["createUser", "bind:user-1", "apply"]);
  assertEquals(receipt, { attempted: 1, provisioned: 1, failed: 0 });
});

Deno.test("e-mail de conta que já existe nunca vira dono", async () => {
  const calls: string[] = [];
  const receipt = await processProductSaleProvisioning(
    provisionDeps(calls, {
      createUser: () => Promise.resolve(null),
      bindUser: () => Promise.resolve(null),
    }),
  );
  assertEquals(calls, ["fail:email_in_use"]);
  assertEquals(receipt, { attempted: 1, provisioned: 0, failed: 1 });
});

Deno.test("usuário preso numa tentativa anterior não é criado de novo", async () => {
  const calls: string[] = [];
  await processProductSaleProvisioning(
    provisionDeps(calls, { due: () => Promise.resolve([{ ...item, adminUserId: "user-1" }]) }),
  );
  assertEquals(calls, ["apply"]);
});

Deno.test("uma venda com falha não para as outras", async () => {
  const calls: string[] = [];
  let first = true;
  const receipt = await processProductSaleProvisioning(
    provisionDeps(calls, {
      due: () => Promise.resolve([item, { ...item, saleKey: "outra" }]),
      apply: () => {
        if (first) {
          first = false;
          return Promise.reject(new Error("boom"));
        }
        calls.push("apply");
        return Promise.resolve();
      },
    }),
  );
  assertEquals(receipt, { attempted: 2, provisioned: 1, failed: 1 });
  assertEquals(calls.includes("fail:provision_unavailable"), true);
});
