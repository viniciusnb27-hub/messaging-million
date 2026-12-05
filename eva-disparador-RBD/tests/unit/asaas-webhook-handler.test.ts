import { describe, expect, it, vi } from "vitest";
import { createAsaasWebhookHandler } from "../../supabase/functions/_shared/asaas-webhook-handler";

const context = { empresaId: "00000000-0000-4000-8000-000000000001", accountRef: "trusted" };
const payload = {
  id: "evt_fixture",
  event: "PAYMENT_RECEIVED",
  empresaId: "untrusted",
  payment: { id: "pay_fixture", status: "RECEIVED", value: "10.01", customer: "private" },
};
const receipt = {
  id: "00000000-0000-4000-8000-000000000002",
  status: "PENDING_PROCESSING",
  duplicate: false,
  externalEffects: false,
};
const request = (body = JSON.stringify(payload)) =>
  new Request("https://fixture.invalid", { method: "POST", body });
function setup() {
  const authenticate = vi.fn(async () => context as typeof context | null);
  const rpc = vi.fn(async () => ({ data: receipt, error: null as unknown }));
  const applySaasEvent = vi.fn(async () => ({
    data: { status: "APPLIED", outcome: "PAID" } as unknown,
    error: null as unknown,
  }));
  return {
    authenticate,
    rpc,
    applySaasEvent,
    handle: createAsaasWebhookHandler({
      authenticate,
      service: { rpc },
      applySaasEvent,
      retryDelayMs: 0,
    }),
  };
}

describe("Asaas inbound handler", () => {
  const saasReference = "gf-saas:33333333-3333-4333-8333-333333333333";
  const saasBody = (payment: Record<string, unknown> = {}) =>
    JSON.stringify({
      id: "evt_saas",
      event: "PAYMENT_RECEIVED",
      payment: {
        id: "pay_saas",
        status: "RECEIVED",
        value: "199.00",
        paymentDate: "2026-11-05",
        externalReference: saasReference,
        ...payment,
      },
    });

  it("routes gf-saas invoices to the gestor, never to the finance inbox", async () => {
    const { handle, rpc, applySaasEvent } = setup();
    const result = await handle(request(saasBody()));
    expect(result.status).toBe(200);
    expect(await result.json()).toEqual({ status: "APPLIED", externalEffects: false });
    expect(rpc).not.toHaveBeenCalled();
    expect(applySaasEvent).toHaveBeenCalledWith({
      target_account_ref: "trusted",
      target_event: {
        eventId: "evt_saas",
        eventType: "PAYMENT_RECEIVED",
        paymentId: "pay_saas",
        paymentStatus: "RECEIVED",
        valueCents: 19900,
        paymentDate: "2026-11-05",
        externalReference: saasReference,
        category: "PAYMENT",
      },
    });
  });

  it("acknowledges an unusable gf-saas event without touching any ledger", async () => {
    const { handle, rpc, applySaasEvent } = setup();
    const result = await handle(request(saasBody({ externalReference: "gf-saas:not-a-uuid" })));
    expect(result.status).toBe(200);
    expect(await result.json()).toEqual({ status: "IGNORED_UNSUPPORTED", externalEffects: false });
    expect(rpc).not.toHaveBeenCalled();
    expect(applySaasEvent).not.toHaveBeenCalled();
  });

  it("acknowledges a gf-saas event the database refuses for good", async () => {
    const { handle, applySaasEvent } = setup();
    applySaasEvent.mockResolvedValueOnce({ data: null, error: { code: "22023" } });
    const result = await handle(request(saasBody()));
    expect(result.status).toBe(200);
    expect(await result.json()).toEqual({ status: "REJECTED_LOGGED", externalEffects: false });
  });

  it("keeps a gf-saas event for redelivery when the database is down", async () => {
    const { handle, rpc, applySaasEvent } = setup();
    applySaasEvent.mockResolvedValueOnce({ data: null, error: { code: "57P01" } });
    const result = await handle(request(saasBody()));
    expect(result.status).toBe(503);
    expect(rpc).not.toHaveBeenCalled();
  });

  it("leaves other references on the finance inbox", async () => {
    const { handle, rpc, applySaasEvent } = setup();
    await handle(request(saasBody({ externalReference: "eva:fixture" })));
    expect(rpc).toHaveBeenCalledOnce();
    expect(applySaasEvent).not.toHaveBeenCalled();
  });

  it("uses trusted context and real normalization, returning only pending receipt", async () => {
    const { handle, rpc } = setup();
    const result = await handle(request());
    expect(result.status).toBe(200);
    expect(await result.json()).toEqual(receipt);
    expect(rpc).toHaveBeenCalledWith("eva_finance_asaas_event_receive", {
      p_empresa_id: context.empresaId,
      p_account_ref: "trusted",
      p_event: {
        eventId: "evt_fixture",
        eventType: "PAYMENT_RECEIVED",
        paymentId: "pay_fixture",
        paymentStatus: "RECEIVED",
        grossAmountCents: 1001,
        netAmountCents: null,
        externalReference: null,
        paymentDate: null,
        category: "RECEIVED",
      },
    });
  });
  it("rejects credentials before consuming the body or storing", async () => {
    const { handle, authenticate, rpc } = setup();
    authenticate.mockResolvedValue(null);
    const input = request("invalid-json");
    expect((await handle(input)).status).toBe(401);
    expect(input.bodyUsed).toBe(false);
    expect(rpc).not.toHaveBeenCalled();
  });
  it("acknowledges with 200 a redelivery the worker already processed", async () => {
    const { handle, rpc } = setup();
    rpc.mockResolvedValue({
      data: { ...receipt, status: "PROCESSED", duplicate: true },
      error: null,
    });
    const result = await handle(request());
    expect(result.status).toBe(200);
    expect(await result.json()).toEqual({
      ...receipt,
      status: "ALREADY_RECEIVED",
      duplicate: true,
    });
  });
  it("keeps unavailable authentication retryable and private", async () => {
    const { handle, authenticate, rpc } = setup();
    authenticate.mockRejectedValue(new Error("secret-provider-detail"));
    const input = request();
    const result = await handle(input);
    expect(result.status).toBe(503);
    expect(await result.text()).not.toContain("secret-provider-detail");
    expect(input.bodyUsed).toBe(false);
    expect(rpc).not.toHaveBeenCalled();
  });
  it("rejects non-POST before authentication", async () => {
    const { handle, authenticate } = setup();
    expect((await handle(new Request("https://fixture.invalid"))).status).toBe(405);
    expect(authenticate).not.toHaveBeenCalled();
  });
  it("rejects a body that is not JSON", async () => {
    const { handle, rpc } = setup();
    const result = await handle(request("not-json"));
    expect(result.status).toBe(400);
    expect(await result.json()).toEqual({ error: "invalid_webhook_payload" });
    expect(rpc).not.toHaveBeenCalled();
  });
  it.each([
    { ...payload, event: "CUSTOMER_CREATED" },
    { ...payload, payment: { ...payload.payment, status: "RECEIVED_IN_CASH" } },
    { ...payload, payment: { ...payload.payment, value: "10.001" } },
  ])("acknowledges an authenticated event it cannot store, posting nothing", async (body) => {
    const { handle, rpc } = setup();
    const log = vi.spyOn(console, "error").mockImplementation(() => {});
    const result = await handle(request(JSON.stringify(body)));
    expect(result.status).toBe(200);
    expect(await result.json()).toEqual({ status: "IGNORED_UNSUPPORTED", externalEffects: false });
    expect(rpc).not.toHaveBeenCalled();
    const line = JSON.parse(String(log.mock.calls[0]?.[0]));
    expect(line).toMatchObject({ event: "asaas_webhook_event_ignored", eventId: "evt_fixture" });
    expect(JSON.stringify(line)).not.toMatch(/private|10.0/);
    log.mockRestore();
  });
  it("enforces the streaming byte limit without content-length", async () => {
    const { handle, rpc } = setup();
    const result = await handle(request("x".repeat(256001)));
    expect(result.status).toBe(413);
    expect(rpc).not.toHaveBeenCalled();
  });
  it("rejects declared oversized body before consumption", async () => {
    const { handle, rpc } = setup();
    const input = new Request("https://fixture.invalid", {
      method: "POST",
      body: "{}",
      headers: { "content-length": "256001" },
    });
    expect((await handle(input)).status).toBe(413);
    expect(input.bodyUsed).toBe(false);
    expect(rpc).not.toHaveBeenCalled();
  });
  it("keeps a database failure retryable without exposing its details", async () => {
    const { handle, rpc } = setup();
    rpc.mockResolvedValue({ data: receipt, error: { message: "private.table secret" } });
    const result = await handle(request());
    expect(result.status).toBe(503);
    expect(await result.json()).toEqual({ error: "webhook_receipt_unavailable" });
    // One quick second try before giving the event back to Asaas.
    expect(rpc).toHaveBeenCalledTimes(2);
  });
  it("stores the event on the second try after a connection blip", async () => {
    const { handle, rpc } = setup();
    rpc.mockResolvedValueOnce({ data: null, error: { code: "08006", message: "reset" } });
    const result = await handle(request());
    expect(result.status).toBe(200);
    expect(await result.json()).toEqual(receipt);
    expect(rpc).toHaveBeenCalledTimes(2);
  });
  it.each(["22023", "23505", "23514"])(
    "acknowledges with 200 an event the database refuses for good (%s), without retrying",
    async (code) => {
      const { handle, rpc } = setup();
      const log = vi.spyOn(console, "error").mockImplementation(() => {});
      rpc.mockResolvedValue({ data: null, error: { code, message: "private detail" } });
      const result = await handle(request());
      expect(result.status).toBe(200);
      expect(await result.json()).toEqual({ status: "REJECTED_LOGGED", externalEffects: false });
      expect(rpc).toHaveBeenCalledTimes(1);
      const line = JSON.parse(String(log.mock.calls[0]?.[0]));
      expect(line).toMatchObject({
        event: "asaas_webhook_event_rejected",
        reason_code: `rpc_${code}`,
        status: 200,
      });
      expect(JSON.stringify(line)).not.toMatch(/private|10.0/);
      log.mockRestore();
    },
  );
  it("stores PAYMENT_OVERDUE and PAYMENT_DELETED for the worker", async () => {
    const { handle, rpc } = setup();
    for (const [event, status] of [
      ["PAYMENT_OVERDUE", "OVERDUE"],
      ["PAYMENT_DELETED", "PENDING"],
    ]) {
      const body = { ...payload, event, payment: { ...payload.payment, status } };
      const result = await handle(request(JSON.stringify(body)));
      expect(result.status).toBe(200);
      expect(rpc).toHaveBeenLastCalledWith(
        "eva_finance_asaas_event_receive",
        expect.objectContaining({
          p_event: expect.objectContaining({ eventType: event, category: "OBSERVE" }),
        }),
      );
    }
  });
});
