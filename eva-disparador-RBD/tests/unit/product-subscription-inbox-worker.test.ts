import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import { describe, expect, it, vi } from "vitest";
import {
  processProductSubscriptionInbox,
  processProductSubscriptionInboxFromEnvironment,
  resolveProductInboxScope,
  retryProductSubscriptionCancels,
  retryProductSubscriptionCancelsFromEnvironment,
} from "../../supabase/functions/_shared/product-subscription-inbox-worker.ts";
import type { SubscriptionChargeProvider } from "../../supabase/functions/_shared/payments/subscription-charge-provider.ts";
import { createAsaasInboxWorkerHandler } from "../../supabase/functions/_shared/asaas-payment-inbox-worker-handler.ts";

const EMPRESA = "8669ed16-61bf-41e1-a95a-35d27ea2972e";
const PRODUCT = "11111111-2222-4333-8444-555555555555";
const connection = (empresaId: string) => ({ empresaId, accountRef: "acc-eva" });
const authorization = JSON.stringify({
  empresaId: EMPRESA,
  productId: PRODUCT,
  accountRef: "acc-eva",
  enabled: true,
});
const receipt = { claimed: 2, recorded: 1, held: 1, applied: 1, externalEffects: false };

describe("MobiPedidos subscription inbox worker", () => {
  it("is off without the server authorization", async () => {
    const rpc = vi.fn();
    expect(resolveProductInboxScope(undefined, connection)).toBeNull();
    await expect(
      processProductSubscriptionInboxFromEnvironment({ rpc }, undefined, connection),
    ).resolves.toBeNull();
    expect(rpc).not.toHaveBeenCalled();
  });

  it.each([
    ["malformed", "{"],
    [
      "disabled",
      JSON.stringify({
        empresaId: EMPRESA,
        productId: PRODUCT,
        accountRef: "acc-eva",
        enabled: false,
      }),
    ],
    [
      "extra key",
      JSON.stringify({
        empresaId: EMPRESA,
        productId: PRODUCT,
        accountRef: "acc-eva",
        enabled: true,
        x: 1,
      }),
    ],
    [
      "other account",
      JSON.stringify({
        empresaId: EMPRESA,
        productId: PRODUCT,
        accountRef: "acc-x",
        enabled: true,
      }),
    ],
    [
      "bad product id",
      JSON.stringify({
        empresaId: EMPRESA,
        productId: "MOBIPEDIDOS",
        accountRef: "acc-eva",
        enabled: true,
      }),
    ],
  ])("never falls back on a %s authorization", (_case, raw) => {
    expect(() => resolveProductInboxScope(raw, connection)).toThrow("product_inbox_scope_denied");
  });

  it("denies when the singleton production connection does not resolve", () => {
    expect(() => resolveProductInboxScope(authorization, () => null)).toThrow(
      "product_inbox_scope_denied",
    );
  });

  it("calls only the service RPC with the server-resolved scope", async () => {
    const rpc = vi.fn().mockResolvedValue({ data: receipt, error: null });
    await expect(
      processProductSubscriptionInboxFromEnvironment({ rpc }, authorization, connection),
    ).resolves.toEqual(receipt);
    expect(rpc).toHaveBeenCalledWith("eva_product_subscription_inbox_process", {
      p_empresa_id: EMPRESA,
      p_product_id: PRODUCT,
      p_account_ref: "acc-eva",
      p_limit: 25,
    });
  });

  it("fails closed on a malformed database receipt", async () => {
    const rpc = vi
      .fn()
      .mockResolvedValue({ data: { ...receipt, externalEffects: true }, error: null });
    await expect(
      processProductSubscriptionInbox(
        { rpc },
        { empresaId: EMPRESA, productId: PRODUCT, accountRef: "acc-eva" },
      ),
    ).rejects.toThrow("product_inbox_worker_unavailable");
  });

  it("runs isolated in the worker handler: a failure never turns the run into a 503", async () => {
    const handler = createAsaasInboxWorkerHandler({
      authorize: () => true,
      process: async () => ({ claimed: 0, processed: 0, held: 0, externalEffects: false }),
      productSteps: async () => {
        throw new Error("boom");
      },
    });
    const response = await handler(new Request("https://x/", { method: "POST" }));
    expect(response.status).toBe(200);
    expect(await response.json()).toMatchObject({
      productSubscriptions: {
        error: "product_subscription_steps_unavailable",
        externalEffects: false,
      },
    });
  });

  it("reports the product receipt next to the canonical one", async () => {
    const handler = createAsaasInboxWorkerHandler({
      authorize: () => true,
      process: async () => ({ claimed: 0, processed: 0, held: 0, externalEffects: false }),
      productSteps: async () => receipt,
    });
    const body = await (await handler(new Request("https://x/", { method: "POST" }))).json();
    expect(body).toMatchObject({ productSubscriptions: receipt, externalEffects: false });
  });

  describe("retry of unconfirmed cancellations", () => {
    const scope = { empresaId: EMPRESA, productId: PRODUCT, accountRef: "acc-eva" };
    const route = {
      kind: "default_account",
      reason: "flag_off",
      receiverEmpresaId: EMPRESA,
      gateway: "asaas",
      environment: "production",
      billingAccountId: null,
      accountRef: "acc-eva",
      ruleId: null,
    };
    const item = {
      subscriptionKey: "b6800000-0000-4000-8000-0000000000aa",
      empresaId: EMPRESA,
      cancelStatus: "REQUESTED",
      subscriptionId: "sub_1",
      customerId: "cus_1",
      accountRef: "acc-eva",
      externalReference: "EVA-MP-" + "a".repeat(32),
      frozen: true,
      route,
    };
    const provider = (overrides: Record<string, unknown> = {}) =>
      ({
        cancel: vi.fn(async () => "CANCELLED"),
        readCancellation: vi.fn(async () => "ACTIVE"),
        reconcile: vi.fn(async () => null),
        ...overrides,
      }) as unknown as SubscriptionChargeProvider;
    const service = (items: unknown[]) => ({
      rpc: vi.fn(async (name: string) => ({
        data: name === "eva_product_subscription_cancel_due" ? { items } : { status: "CANCELLED" },
        error: null,
      })),
    });

    it("does nothing without the checkout permit: no RPC, no provider", async () => {
      const rpc = service([item]);
      const openProvider = vi.fn();
      await expect(
        retryProductSubscriptionCancels(
          { service: rpc, effectsEnabled: () => false, openProvider },
          scope,
        ),
      ).resolves.toBeNull();
      expect(rpc.rpc).not.toHaveBeenCalled();
      expect(openProvider).not.toHaveBeenCalled();
    });

    it("deletes in the recorded account and records the outcome", async () => {
      const rpc = service([item]);
      const opened = provider();
      const openProvider = vi.fn(async () => opened);
      const receipt = await retryProductSubscriptionCancels(
        { service: rpc, effectsEnabled: () => true, openProvider },
        scope,
      );
      expect(rpc.rpc).toHaveBeenCalledWith("eva_product_subscription_cancel_due", {
        p_empresa_id: EMPRESA,
        p_product_id: PRODUCT,
        p_account_ref: "acc-eva",
        p_limit: 10,
      });
      expect(openProvider).toHaveBeenCalledWith(route, item.subscriptionKey);
      expect(opened.cancel).toHaveBeenCalledWith("sub_1");
      expect(rpc.rpc).toHaveBeenCalledWith("eva_product_subscription_cancel_record", {
        p_subscription_id: item.subscriptionKey,
        p_input: { outcome: "CANCELLED" },
      });
      expect(receipt).toEqual({
        attempted: 1,
        cancelled: 1,
        pending: 0,
        skipped: 0,
        failed: 0,
        externalEffects: true,
      });
    });

    it("skips an item whose seller lost the permit or whose account differs", async () => {
      const rpc = service([
        { ...item, empresaId: "b6000000-0000-4000-8000-000000000009" },
        { ...item, accountRef: "acc-x" },
      ]);
      const openProvider = vi.fn();
      const receipt = await retryProductSubscriptionCancels(
        { service: rpc, effectsEnabled: (id) => id === EMPRESA, openProvider },
        scope,
      );
      expect(openProvider).not.toHaveBeenCalled();
      expect(receipt).toMatchObject({ attempted: 0, skipped: 2, externalEffects: false });
    });

    it("one failure does not stop the next item", async () => {
      const rpc = service([item, item]);
      const bad = provider({
        cancel: vi.fn(async () => {
          throw new Error("down");
        }),
      });
      const openProvider = vi
        .fn()
        .mockRejectedValueOnce(new Error("no key"))
        .mockResolvedValueOnce(bad);
      const receipt = await retryProductSubscriptionCancels(
        { service: rpc, effectsEnabled: () => true, openProvider },
        scope,
      );
      expect(receipt).toMatchObject({ failed: 1, pending: 1, attempted: 1 });
    });

    it("a broken database answer never fails the inbox step", async () => {
      await expect(
        retryProductSubscriptionCancelsFromEnvironment(
          {
            service: { rpc: async () => ({ data: null, error: new Error("down") }) },
            effectsEnabled: () => true,
            openProvider: vi.fn(),
          },
          authorization,
          () => ({ empresaId: EMPRESA, accountRef: "acc-eva" }),
        ),
      ).resolves.toEqual({ error: "product_cancel_retry_unavailable", externalEffects: false });
    });

    it("is off without the server authorization", async () => {
      const rpc = service([item]);
      await expect(
        retryProductSubscriptionCancelsFromEnvironment(
          { service: rpc, effectsEnabled: () => true, openProvider: vi.fn() },
          undefined,
          () => null,
        ),
      ).resolves.toBeNull();
      expect(rpc.rpc).not.toHaveBeenCalled();
    });

    it("the worker Edge retries under the checkout permit", async () => {
      const source = await readFile(
        resolve(process.cwd(), "supabase/functions/asaas-payment-inbox-worker/index.ts"),
        "utf8",
      );
      expect(source).toContain("retryProductSubscriptionCancelsFromEnvironment(");
      expect(source).toContain(
        'isCheckoutEffectsEnabled(Deno.env.toObject(), empresaId, "MOBIPEDIDOS")',
      );
    });
  });

  it("reads the scope only from the server environment in the worker Edge", async () => {
    const source = await readFile(
      resolve(process.cwd(), "supabase/functions/asaas-payment-inbox-worker/index.ts"),
      "utf8",
    );
    expect(source).toContain('Deno.env.get("EVA_MOBIPEDIDOS_ASAAS_INBOX_AUTHORIZATION")');
    expect(source).toContain("processProductSubscriptionInboxFromEnvironment(");
    expect(source).not.toMatch(/request\.json\(|new URL\(request\.url/);
  });
});
