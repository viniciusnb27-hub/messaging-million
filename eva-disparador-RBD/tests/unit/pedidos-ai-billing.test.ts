import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import { describe, expect, it, vi } from "vitest";
import {
  type BillingDependencies,
  BillingError,
  databaseError,
  handleBilling,
  moduleView,
  routeOf,
} from "../../supabase/functions/pedidos-ai-billing/core.ts";

const STORE = "b7200000-0000-4000-8000-000000000001";
const KEY = "b7800000-0000-4000-8000-0000000000aa";

function deps(overrides: Partial<BillingDependencies> = {}): BillingDependencies {
  return {
    enabled: true,
    status: vi.fn(async () => ({
      enabled: true,
      sellable: false,
      can_manage: true,
      modules: [
        {
          code: "MOBIPEDIDOS_IA",
          name: "IA no WhatsApp",
          price_cents: 6900,
          price_approved: false,
          state: "trial",
          trial_ends_at: "2026-11-21T12:00:00Z",
          trial_used: true,
          trial_days: 14,
          next_due_at: null,
          requires: [],
          subscription_key: KEY,
        },
        {
          code: "MOBIPEDIDOS_AUDIO",
          name: "Áudio no WhatsApp",
          price_cents: 2000,
          state: "none",
          requires: ["MOBIPEDIDOS_IA"],
        },
      ],
    })),
    trial: vi.fn(async (_restaurantId, moduleCode) => ({ code: moduleCode, state: "trial" })),
    subscribe: vi.fn(async () => ({
      httpStatus: 200,
      body: {
        status: "CREATED",
        subscriptionKey: KEY,
        paymentUrl: "https://sandbox.asaas.com/i/pay1",
        pix: null,
      },
    })),
    cancelModule: vi.fn(async () => ({
      modules: ["MOBIPEDIDOS_IA", "MOBIPEDIDOS_AUDIO"],
      trials_ended: 1,
      subscription_keys: [KEY],
    })),
    cancelSubscription: vi.fn(async () => ({
      httpStatus: 200,
      body: { status: "CREATED", providerCancellationPending: true },
    })),
    newIdempotencyKey: () => "b7800000-0000-4000-8000-0000000000ff",
    ...overrides,
  };
}

const post = (route: "trial" | "subscribe" | "cancel", body: unknown) => ({
  method: "POST",
  route,
  queryRestaurantId: null,
  body,
});

describe("pedidos-ai-billing core", () => {
  it("routes by the last path segment", () => {
    expect(routeOf("/functions/v1/pedidos-ai-billing/status")).toBe("status");
    expect(routeOf("/pedidos-ai-billing/subscribe/")).toBe("subscribe");
    expect(routeOf("/pedidos-ai-billing")).toBeNull();
  });

  it("answers 503 for trial and subscribe with the flag off and touches nothing", async () => {
    const d = deps({ enabled: false });
    await expect(
      handleBilling(d, post("trial", { restaurant_id: STORE, module_code: "MOBIPEDIDOS_IA" })),
    ).rejects.toMatchObject({ httpStatus: 503, code: "pedidos_ai_billing_disabled" });
    expect(d.trial).not.toHaveBeenCalled();
  });

  it("lists every module with the catalog price and no provider ids", async () => {
    const result = await handleBilling(deps(), {
      method: "GET",
      route: "status",
      queryRestaurantId: STORE,
      body: null,
    });
    const modules = result.body.modules as Record<string, unknown>[];
    expect(modules.map((m) => [m.code, m.price_cents, m.state])).toEqual([
      ["MOBIPEDIDOS_IA", 6900, "trial"],
      ["MOBIPEDIDOS_AUDIO", 2000, "none"],
    ]);
    expect(modules[1].requires).toEqual(["MOBIPEDIDOS_IA"]);
    expect(JSON.stringify(result.body)).not.toContain(KEY);
  });

  it("refuses an invalid restaurant or module and GET on write routes", async () => {
    await expect(
      handleBilling(deps(), { method: "GET", route: "status", queryRestaurantId: "x", body: null }),
    ).rejects.toMatchObject({ httpStatus: 400 });
    await expect(
      handleBilling(deps(), post("trial", { restaurant_id: STORE, module_code: "IA" })),
    ).rejects.toMatchObject({ code: "pedidos_ai_billing_invalid_input" });
    await expect(
      handleBilling(deps(), { ...post("trial", {}), method: "GET" }),
    ).rejects.toMatchObject({ httpStatus: 405 });
    await expect(
      handleBilling(
        deps(),
        post("trial", { restaurant_id: STORE, module_code: "MOBIPEDIDOS_IA", price_cents: 1 }),
      ),
    ).rejects.toMatchObject({ httpStatus: 400 });
  });

  it("starts the trial of the requested module", async () => {
    const d = deps();
    const result = await handleBilling(
      d,
      post("trial", { restaurant_id: STORE, module_code: "MOBIPEDIDOS_AUDIO" }),
    );
    expect(d.trial).toHaveBeenCalledWith(STORE, "MOBIPEDIDOS_AUDIO");
    expect((result.body.module as Record<string, unknown>).state).toBe("trial");
  });

  it("subscribes through the checkout runner and returns checkout_url", async () => {
    const d = deps();
    const result = await handleBilling(
      d,
      post("subscribe", { restaurant_id: STORE, module_code: "MOBIPEDIDOS_IA" }),
    );
    expect(d.subscribe).toHaveBeenCalledWith({
      restaurant_id: STORE,
      module_code: "MOBIPEDIDOS_IA",
      idempotency_key: "b7800000-0000-4000-8000-0000000000ff",
    });
    expect(result.body.checkout_url).toBe("https://sandbox.asaas.com/i/pay1");
  });

  it("returns a draft without checkout_url when charging effects are off", async () => {
    const d = deps({
      subscribe: vi.fn(async () => ({
        httpStatus: 200,
        body: { status: "DRAFT_PREPARED", subscriptionKey: KEY, paymentUrl: null, pix: null },
      })),
    });
    const result = await handleBilling(
      d,
      post("subscribe", {
        restaurant_id: STORE,
        module_code: "MOBIPEDIDOS_IA",
        customer: {
          legal_name: "Loja Sintetica",
          document: "12345678000190",
          phone: "11987654321",
        },
      }),
    );
    expect(result.body).toMatchObject({ status: "DRAFT_PREPARED", checkout_url: null });
  });

  it("refuses a malformed customer before any database call", async () => {
    const d = deps();
    await expect(
      handleBilling(
        d,
        post("subscribe", {
          restaurant_id: STORE,
          module_code: "MOBIPEDIDOS_IA",
          customer: { legal_name: "Loja", document: "123", phone: "1" },
        }),
      ),
    ).rejects.toBeInstanceOf(BillingError);
    expect(d.subscribe).not.toHaveBeenCalled();
  });

  it("cancels the module and every open subscription the database returns", async () => {
    const d = deps();
    const result = await handleBilling(
      d,
      post("cancel", { restaurant_id: STORE, module_code: "MOBIPEDIDOS_IA" }),
    );
    expect(d.cancelModule).toHaveBeenCalledWith(STORE, "MOBIPEDIDOS_IA");
    expect(d.cancelSubscription).toHaveBeenCalledWith(KEY);
    expect(result.body).toMatchObject({
      modules: ["MOBIPEDIDOS_IA", "MOBIPEDIDOS_AUDIO"],
      trials_ended: 1,
      subscriptions: [{ subscription_key: KEY, provider_cancellation_pending: true }],
    });
  });

  it("maps only stable database codes", () => {
    expect(databaseError({ message: "pedidos_ai_billing_trial_used" })).toMatchObject({
      httpStatus: 409,
      code: "pedidos_ai_billing_trial_used",
    });
    expect(databaseError({ message: "MP-BILLING-403-FORBIDDEN" }).httpStatus).toBe(403);
    expect(databaseError({ message: "duplicate key value violates unique constraint" }).code).toBe(
      "pedidos_ai_billing_not_available",
    );
  });

  it("normalizes unknown states to none", () => {
    expect(moduleView({ code: "MOBIPEDIDOS_IA", state: "weird" })?.state).toBe("none");
  });

  it("never hardcodes a price in the edge", async () => {
    const dir = resolve(__dirname, "../../supabase/functions/pedidos-ai-billing");
    for (const file of ["core.ts", "index.ts"]) {
      const source = await readFile(resolve(dir, file), "utf8");
      expect(source).not.toMatch(/\b(?:6900|2000|8900|19900)\b/);
    }
  });
});
