import { describe, expect, it, vi } from "vitest";
import {
  billingSendErrorCode,
  readBillingDunningConfig,
  runBillingDunning,
} from "../../supabase/functions/_shared/billing-dunning.ts";
import { createAsaasInboxWorkerHandler } from "../../supabase/functions/_shared/asaas-payment-inbox-worker-handler.ts";

const EMPRESA = "8669ed16-61bf-41e1-a95a-35d27ea2972e";
const env = (values: Record<string, string>) => (name: string) => values[name];

const item = (id: string) => ({
  id,
  claimToken: `token-${id}`,
  step: "D0",
  deviceId: "device-1",
  conversationId: "conversation-1",
  destination: "5541988886001",
  body: "Oi, Ana! Sua mensalidade MobiMedical de R$ 99,90 vence hoje.",
  idempotencyKey: `billing-dunning:${id}`,
});

function service(responses: Record<string, unknown>) {
  const calls: { name: string; parameters: Record<string, unknown> }[] = [];
  return {
    calls,
    rpc: async (name: string, parameters: Record<string, unknown>) => {
      calls.push({ name, parameters });
      return { data: responses[name] ?? { completed: true }, error: null };
    },
  };
}

describe("billing dunning config", () => {
  it("is off by default and refuses unknown values", () => {
    expect(readBillingDunningConfig(env({}))).toEqual({ mode: "off", batch: 20 });
    expect(readBillingDunningConfig(env({ EVA_BILLING_DUNNING_MODE: "SEND" })).mode).toBe("send");
    expect(readBillingDunningConfig(env({ EVA_BILLING_DUNNING_MODE: "always" })).error).toBe(
      "billing_dunning_mode_invalid",
    );
    expect(
      readBillingDunningConfig(
        env({ EVA_BILLING_DUNNING_MODE: "send", EVA_BILLING_DUNNING_BATCH: "0" }),
      ).error,
    ).toBe("billing_dunning_batch_invalid");
  });

  it("maps only contract-safe error codes", () => {
    expect(billingSendErrorCode({ code: "device_unavailable" })).toBe("device_unavailable");
    expect(billingSendErrorCode(new Error("Boom with PII 5541988886001"))).toBe("send_failed");
  });
});

describe("runBillingDunning", () => {
  it("does nothing when off", async () => {
    const db = service({});
    const send = vi.fn();
    const receipt = await runBillingDunning({
      service: db,
      env: env({}),
      empresaId: EMPRESA,
      send,
    });
    expect(receipt).toEqual({ enabled: false, mode: "off", externalEffects: false });
    expect(db.calls).toHaveLength(0);
    expect(send).not.toHaveBeenCalled();
  });

  it("plan mode only plans", async () => {
    const db = service({ eva_billing_dunning_plan: { planned: 3, cancelled: 1 } });
    const send = vi.fn();
    const receipt = await runBillingDunning({
      service: db,
      env: env({ EVA_BILLING_DUNNING_MODE: "plan" }),
      empresaId: EMPRESA,
      send,
    });
    expect(receipt).toMatchObject({
      enabled: true,
      planned: 3,
      cancelled: 1,
      externalEffects: false,
    });
    expect(db.calls.map((call) => call.name)).toEqual(["eva_billing_dunning_plan"]);
    expect(send).not.toHaveBeenCalled();
  });

  it("stops when the company flag is off in the database", async () => {
    const db = service({
      eva_billing_dunning_plan: { planned: 0, cancelled: 0, reason: "flag_off" },
    });
    const send = vi.fn();
    const receipt = await runBillingDunning({
      service: db,
      env: env({ EVA_BILLING_DUNNING_MODE: "send" }),
      empresaId: EMPRESA,
      send,
    });
    expect(receipt.reason).toBe("flag_off");
    expect(send).not.toHaveBeenCalled();
  });

  it("sends each claimed message once and records the outcome", async () => {
    const db = service({
      eva_billing_dunning_plan: { planned: 2, cancelled: 0 },
      eva_billing_dunning_claim: {
        items: [item("m1"), item("m2"), { ...item("m3"), idempotencyKey: "other:m3" }],
        skipped: 1,
        deferred: 2,
      },
    });
    const send = vi.fn(async (claimed: { id: string }) => {
      if (claimed.id === "m2") throw Object.assign(new Error("x"), { code: "device_unavailable" });
    });
    const receipt = await runBillingDunning({
      service: db,
      env: env({ EVA_BILLING_DUNNING_MODE: "send", EVA_BILLING_DUNNING_BATCH: "5" }),
      empresaId: EMPRESA,
      send,
      now: () => new Date("2026-10-25T15:00:00.000Z"),
    });
    expect(send).toHaveBeenCalledTimes(2);
    expect(receipt).toMatchObject({
      claimed: 3,
      sent: 1,
      failed: 2,
      skipped: 1,
      deferred: 2,
      externalEffects: true,
    });
    expect(db.calls.find((call) => call.name === "eva_billing_dunning_claim")?.parameters).toEqual({
      p_empresa_id: EMPRESA,
      p_limit: 5,
      p_at: "2026-10-25T15:00:00.000Z",
    });
    expect(
      db.calls
        .filter((call) => call.name === "eva_billing_dunning_complete")
        .map((call) => [
          call.parameters.p_message_id,
          call.parameters.p_outcome,
          call.parameters.p_error_code,
        ]),
    ).toEqual([
      ["m1", "SENT", null],
      ["m2", "FAILED", "device_unavailable"],
    ]);
  });
});

describe("asaas inbox worker handler with dunning", () => {
  const request = () => new Request("https://worker.invalid", { method: "POST" });
  const financial = { claimed: 0, processed: 0, held: 0, externalEffects: false } as never;

  it("reports the dunning receipt next to the posting", async () => {
    const handler = createAsaasInboxWorkerHandler({
      authorize: () => true,
      process: async () => financial,
      dunning: async () => ({ enabled: true, mode: "send", sent: 1, externalEffects: true }),
    });
    const body = await (await handler(request())).json();
    expect(body.billingDunning).toMatchObject({ sent: 1 });
    expect(body.externalEffects).toBe(true);
  });

  it("a failed dunning tick never fails the payment posting", async () => {
    const handler = createAsaasInboxWorkerHandler({
      authorize: () => true,
      process: async () => financial,
      dunning: async () => {
        throw new Error("db down");
      },
    });
    const response = await handler(request());
    expect(response.status).toBe(200);
    expect((await response.json()).billingDunning).toEqual({
      error: "billing_dunning_unavailable",
      externalEffects: false,
    });
  });
});
