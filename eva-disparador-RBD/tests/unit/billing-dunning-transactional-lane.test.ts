// @vitest-environment node
// Trem 47 (F1): a régua de cobrança única pede a faixa transacional 1:1 da F7 (motivo
// "cobranca", origem "regua"), pelo mesmo outbox e com a mesma chave de idempotência.
import { beforeEach, describe, expect, it, vi } from "vitest";

const sent: Array<{ context: Record<string, unknown>; destination: string; body: string }> = [];

vi.mock("../../supabase/functions/_shared/messageDelivery.ts", () => ({
  deliverTextMessage: async (
    context: Record<string, unknown>,
    destination: string,
    body: string,
  ) => {
    sent.push({ context, destination, body });
    return { ok: true, raw: {} };
  },
}));
vi.mock("../../supabase/functions/_shared/request-security.ts", () => ({
  getDeviceCredentials: async () => ({ token: "synthetic" }),
}));

const { createBillingDunningSender } =
  await import("../../supabase/functions/_shared/billing-dunning-delivery.ts");

function serviceWith(device: Record<string, unknown> | null) {
  return {
    from: () => ({
      select: () => ({
        eq: () => ({ maybeSingle: async () => ({ data: device, error: null }) }),
      }),
    }),
  } as never;
}

const item = {
  id: "m1",
  claimToken: "t1",
  step: "D_PLUS_1",
  deviceId: "d1",
  conversationId: "c1",
  destination: "5511999990000",
  body: "Oi",
  idempotencyKey: "billing-dunning:m1",
};

describe("régua de cobrança: envio pela faixa transacional", () => {
  beforeEach(() => {
    sent.length = 0;
  });

  it("pede a faixa com motivo cobranca e origem regua, com a mesma chave", async () => {
    const send = createBillingDunningSender(
      serviceWith({ id: "d1", provider: "uazapi", instance_name: "x", status: "connected" }),
    );
    await send(item as never);
    expect(sent).toHaveLength(1);
    expect(sent[0].context.transactional).toEqual({ reason: "cobranca", origin: "regua" });
    expect(sent[0].context.source).toBe("followup");
    expect(sent[0].context.idempotencyKey).toBe("billing-dunning:m1");
    expect(sent[0].destination).toBe("5511999990000");
  });

  it("não envia com o chip desconectado", async () => {
    const send = createBillingDunningSender(
      serviceWith({ id: "d1", provider: "uazapi", instance_name: "x", status: "disconnected" }),
    );
    await expect(send(item as never)).rejects.toMatchObject({ code: "device_unavailable" });
    expect(sent).toHaveLength(0);
  });
});
