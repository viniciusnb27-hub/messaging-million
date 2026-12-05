import { describe, expect, it, vi } from "vitest";
import { runAsaasSubscriptionAnchors } from "../../supabase/functions/_shared/asaas-subscription-anchor";
import { moveAsaasSubscriptionNextDueDate } from "../../supabase/functions/_shared/finance-patient-subscription";

const input = {
  token: "token_synthetic",
  subscriptionId: "sub_synthetic_1",
  customerId: "cus_synthetic_1",
  externalReference: "eva_sale:synthetic",
  nextDueDate: "2026-12-28",
};
const subscription = {
  id: "sub_synthetic_1",
  customer: "cus_synthetic_1",
  status: "ACTIVE",
  externalReference: "eva_sale:synthetic",
  nextDueDate: "2026-12-28",
};
const response = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), {
    status,
    headers: { "content-type": "application/json" },
  });

function provider(post: Response, charges: unknown[] = []) {
  const calls: { path: string; method: string; body: unknown }[] = [];
  const fetcher = async (url: string | URL | Request, init?: RequestInit) => {
    const path = String(url);
    const method = init?.method ?? "GET";
    calls.push({ path, method, body: init?.body ? JSON.parse(String(init.body)) : null });
    return method === "POST" ? post : response({ data: charges, hasMore: false });
  };
  return { calls, fetcher: fetcher as typeof fetch };
}

describe("moveAsaasSubscriptionNextDueDate", () => {
  it("moves the next charge and never touches pending charges", async () => {
    const { calls, fetcher } = provider(response(subscription));
    await expect(moveAsaasSubscriptionNextDueDate(input, fetcher)).resolves.toEqual({
      outcome: "APPLIED",
      code: "next_due_date_applied",
      attempted: true,
    });
    const post = calls.find((call) => call.method === "POST");
    expect(post?.path).toContain("/subscriptions/sub_synthetic_1");
    expect(post?.body).toEqual({ nextDueDate: "2026-12-28", updatePendingPayments: false });
    expect(calls.filter((call) => call.method === "DELETE")).toEqual([]);
  });

  it("sends an open charge of the old cycle to a person", async () => {
    const { calls, fetcher } = provider(response(subscription), [
      { id: "pay_old", status: "PENDING", dueDate: "2026-12-02" },
    ]);
    await expect(moveAsaasSubscriptionNextDueDate(input, fetcher)).resolves.toMatchObject({
      outcome: "MANUAL",
      code: "old_cycle_charge_open",
    });
    expect(calls.filter((call) => call.method === "DELETE")).toEqual([]);
  });

  it("ignores a paid old charge and a charge already in the new cycle", async () => {
    const { fetcher } = provider(response(subscription), [
      { id: "pay_first", status: "RECEIVED", dueDate: "2026-11-02" },
      { id: "pay_new", status: "PENDING", dueDate: "2026-12-28" },
    ]);
    await expect(moveAsaasSubscriptionNextDueDate(input, fetcher)).resolves.toMatchObject({
      outcome: "APPLIED",
    });
  });

  it("retries when Asaas did not apply the date", async () => {
    const { fetcher } = provider(response({ ...subscription, nextDueDate: "2026-12-02" }));
    await expect(moveAsaasSubscriptionNextDueDate(input, fetcher)).resolves.toMatchObject({
      outcome: "RETRY",
      code: "next_due_date_not_applied",
    });
  });

  it("refuses an answer about another subscription", async () => {
    const { fetcher } = provider(response({ ...subscription, id: "sub_other" }));
    await expect(moveAsaasSubscriptionNextDueDate(input, fetcher)).resolves.toMatchObject({
      outcome: "MANUAL",
      code: "receipt_mismatch",
    });
  });

  it("never posts an invalid date", async () => {
    const { calls, fetcher } = provider(response(subscription));
    await expect(
      moveAsaasSubscriptionNextDueDate({ ...input, nextDueDate: "28/12/2026" }, fetcher),
    ).resolves.toEqual({ outcome: "MANUAL", code: "invalid_input", attempted: false });
    expect(calls).toEqual([]);
  });

  it("a provider failure is retried, marked as attempted", async () => {
    const { fetcher } = provider(response({ errors: [] }, 500));
    await expect(moveAsaasSubscriptionNextDueDate(input, fetcher)).resolves.toMatchObject({
      outcome: "RETRY",
      attempted: true,
    });
  });
});

describe("runAsaasSubscriptionAnchors", () => {
  const task = {
    subscriptionId: "11111111-1111-4111-8111-111111111111",
    providerSubscriptionId: "sub_synthetic_1",
    providerCustomerId: "cus_synthetic_1",
    externalReference: "eva_sale:synthetic",
    nextDueDate: "2026-12-28",
  };
  const base = (rows: unknown[]) => {
    const rpc = vi.fn(async (name: string) =>
      name === "eva_patient_plan_subscription_anchor_claim"
        ? { data: rows, error: null }
        : { data: { status: "APPLIED" }, error: null },
    );
    const move = vi.fn(async () => ({
      outcome: "APPLIED" as const,
      code: "next_due_date_applied",
      attempted: true,
    }));
    return {
      rpc,
      move,
      args: {
        service: { rpc },
        effectsEnabled: true,
        empresaId: "empresa",
        accountRef: "account",
        token: async () => "token_synthetic" as string | null,
        move,
      },
    };
  };

  it("without the checkout permit it reads nothing and calls no provider", async () => {
    const { rpc, move, args } = base([task]);
    await expect(
      runAsaasSubscriptionAnchors({ ...args, effectsEnabled: false }),
    ).resolves.toBeNull();
    expect(rpc).not.toHaveBeenCalled();
    expect(move).not.toHaveBeenCalled();
  });

  it("an empty queue leaves the run receipt unchanged and asks for no token", async () => {
    const { move, args } = base([]);
    const token = vi.fn(async () => "token_synthetic");
    await expect(runAsaasSubscriptionAnchors({ ...args, token })).resolves.toBeNull();
    expect(token).not.toHaveBeenCalled();
    expect(move).not.toHaveBeenCalled();
  });

  it("moves the date and records the outcome", async () => {
    const { rpc, move, args } = base([task]);
    await expect(runAsaasSubscriptionAnchors(args)).resolves.toEqual({
      claimed: 1,
      applied: 1,
      retry: 0,
      manual: 0,
      externalEffects: true,
    });
    expect(move).toHaveBeenCalledWith({
      token: "token_synthetic",
      subscriptionId: "sub_synthetic_1",
      customerId: "cus_synthetic_1",
      externalReference: "eva_sale:synthetic",
      nextDueDate: "2026-12-28",
    });
    expect(rpc).toHaveBeenLastCalledWith("eva_patient_plan_subscription_anchor_finish", {
      p_subscription_id: task.subscriptionId,
      p_outcome: "APPLIED",
      p_code: "next_due_date_applied",
    });
  });

  it("without a token nothing reaches Asaas and the row is retried", async () => {
    const { rpc, move, args } = base([task]);
    await expect(
      runAsaasSubscriptionAnchors({ ...args, token: async () => null }),
    ).resolves.toMatchObject({ retry: 1, externalEffects: false });
    expect(move).not.toHaveBeenCalled();
    expect(rpc).toHaveBeenLastCalledWith(
      "eva_patient_plan_subscription_anchor_finish",
      expect.objectContaining({ p_outcome: "RETRY", p_code: "token_unavailable" }),
    );
  });

  it("a malformed row calls no provider", async () => {
    const { move, args } = base([{ subscriptionId: 1 }]);
    await expect(runAsaasSubscriptionAnchors(args)).resolves.toMatchObject({ retry: 1 });
    expect(move).not.toHaveBeenCalled();
  });
});
