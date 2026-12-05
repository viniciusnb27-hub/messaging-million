import { describe, expect, it, vi } from "vitest";
import { createAsaasInboxWorkerHandler } from "../../supabase/functions/_shared/asaas-payment-inbox-worker-handler.ts";

describe("Asaas inbox worker scheduler entrypoint", () => {
  const process = vi
    .fn()
    .mockResolvedValue({ claimed: 1, processed: 1, held: 0, externalEffects: false });
  const handler = createAsaasInboxWorkerHandler({
    authorize: (request) => request.headers.get("x-test") === "ok",
    process,
  });

  it("requires the internal scheduler authorization before processing", async () => {
    expect((await handler(new Request("https://unit.invalid", { method: "POST" }))).status).toBe(
      401,
    );
    expect(process).not.toHaveBeenCalled();
  });

  it("has no GET or browser-compatible processing path", async () => {
    expect((await handler(new Request("https://unit.invalid"))).status).toBe(405);
  });

  it("invokes the injected service-only adapter once", async () => {
    const response = await handler(
      new Request("https://unit.invalid", { method: "POST", headers: { "x-test": "ok" } }),
    );
    expect(response.status).toBe(200);
    expect(await response.json()).toEqual({
      claimed: 1,
      processed: 1,
      held: 0,
      externalEffects: false,
    });
    expect(process).toHaveBeenCalledTimes(1);
  });

  it("a null anchor step leaves the run receipt exactly as it was", async () => {
    const response = await createAsaasInboxWorkerHandler({
      authorize: () => true,
      process,
      subscriptionAnchors: async () => null,
    })(new Request("https://unit.invalid", { method: "POST" }));
    expect(await response.json()).toEqual({
      claimed: 1,
      processed: 1,
      held: 0,
      externalEffects: false,
    });
  });

  it("the anchor step reports its receipt after the posting", async () => {
    const order: string[] = [];
    const response = await createAsaasInboxWorkerHandler({
      authorize: () => true,
      process: async () => {
        order.push("finance");
        return { claimed: 1, processed: 1, held: 0, externalEffects: false };
      },
      subscriptionAnchors: async () => {
        order.push("anchors");
        return { claimed: 1, applied: 1, retry: 0, manual: 0, externalEffects: true };
      },
    })(new Request("https://unit.invalid", { method: "POST" }));
    expect(order).toEqual(["finance", "anchors"]);
    expect(await response.json()).toMatchObject({
      asaasSubscriptionAnchors: { applied: 1, externalEffects: true },
    });
  });

  it("a failed anchor step never takes the posting down", async () => {
    const response = await createAsaasInboxWorkerHandler({
      authorize: () => true,
      process,
      subscriptionAnchors: async () => {
        throw new Error("asaas_subscription_anchor_unavailable");
      },
    })(new Request("https://unit.invalid", { method: "POST" }));
    expect(response.status).toBe(200);
    expect(await response.json()).toMatchObject({
      claimed: 1,
      asaasSubscriptionAnchors: { error: "subscription_anchors_unavailable" },
    });
  });

  it("projects clinical coverage only after canonical financial processing", async () => {
    const order: string[] = [];
    const response = await createAsaasInboxWorkerHandler({
      authorize: () => true,
      process: async () => {
        order.push("finance");
        return { claimed: 1, processed: 1, held: 0, externalEffects: false };
      },
      afterProcess: async () => {
        order.push("clinic");
        return { claimed: 1, verified: 1, unknown: 0, superseded: 0, externalEffects: true };
      },
    })(new Request("https://unit.invalid", { method: "POST" }));
    expect(order).toEqual(["finance", "clinic"]);
    expect(await response.json()).toEqual({
      claimed: 1,
      processed: 1,
      held: 0,
      externalEffects: true,
      clinicFinancialSync: {
        claimed: 1,
        verified: 1,
        unknown: 0,
        superseded: 0,
        externalEffects: true,
      },
    });
  });

  it("never invokes the clinical consumer before scheduler authentication", async () => {
    const afterProcess = vi.fn();
    const response = await createAsaasInboxWorkerHandler({
      authorize: () => false,
      process,
      afterProcess,
    })(new Request("https://unit.invalid", { method: "POST" }));
    expect(response.status).toBe(401);
    expect(afterProcess).not.toHaveBeenCalled();
  });

  it("does not project an uncommitted financial batch", async () => {
    const afterProcess = vi.fn();
    const response = await createAsaasInboxWorkerHandler({
      authorize: () => true,
      process: async () => {
        throw new Error("database_unavailable");
      },
      afterProcess,
    })(new Request("https://unit.invalid", { method: "POST" }));
    expect(response.status).toBe(503);
    expect(afterProcess).not.toHaveBeenCalled();
  });

  it("does not report malformed clinical receipts as successful", async () => {
    const response = await createAsaasInboxWorkerHandler({
      authorize: () => true,
      process,
      afterProcess: async () => ({
        claimed: -1,
        verified: 1,
        unknown: 0,
        superseded: 0,
        externalEffects: false,
      }),
    })(new Request("https://unit.invalid", { method: "POST" }));
    expect(response.status).toBe(503);
    expect(await response.json()).toEqual({ error: "asaas_inbox_worker_unavailable" });
  });

  const contractReceipt = {
    enabled: true,
    receivables: { claimed: 0, processed: 0, held: 0 },
    postpaidIssue: { ran: false, issued: 0 },
    cancels: { done: 1, unknown: 0, retry: 0, review: 0, failed: 0 },
    charges: { done: 0, unknown: 0, retry: 0, review: 0, failed: 0 },
    externalEffects: true,
  };

  it("runs the contract provider steps after canonical posting and reports their effects", async () => {
    const order: string[] = [];
    const response = await createAsaasInboxWorkerHandler({
      authorize: () => true,
      process: async () => {
        order.push("finance");
        return { claimed: 0, processed: 0, held: 0, externalEffects: false };
      },
      contractSteps: async () => {
        order.push("contract");
        return contractReceipt;
      },
    })(new Request("https://unit.invalid", { method: "POST" }));
    expect(order).toEqual(["finance", "contract"]);
    expect(await response.json()).toEqual({
      claimed: 0,
      processed: 0,
      held: 0,
      externalEffects: true,
      contractProviderSteps: contractReceipt,
    });
  });

  it("isolates a failed contract step from canonical posting and the clinical projection", async () => {
    const afterProcess = vi.fn().mockResolvedValue({
      claimed: 0,
      verified: 0,
      unknown: 0,
      superseded: 0,
      externalEffects: false,
    });
    const response = await createAsaasInboxWorkerHandler({
      authorize: () => true,
      process,
      contractSteps: async () => {
        throw new Error("contract_provider_claim_unavailable");
      },
      afterProcess,
    })(new Request("https://unit.invalid", { method: "POST" }));
    expect(response.status).toBe(200);
    expect(afterProcess).toHaveBeenCalledTimes(1);
    expect(await response.json()).toMatchObject({
      externalEffects: false,
      contractProviderSteps: {
        error: "contract_provider_steps_unavailable",
        externalEffects: false,
      },
    });
  });

  it("never runs contract steps before scheduler authentication", async () => {
    const contractSteps = vi.fn();
    const response = await createAsaasInboxWorkerHandler({
      authorize: () => false,
      process,
      contractSteps,
    })(new Request("https://unit.invalid", { method: "POST" }));
    expect(response.status).toBe(401);
    expect(contractSteps).not.toHaveBeenCalled();
  });
});
