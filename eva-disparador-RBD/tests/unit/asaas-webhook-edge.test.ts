import { afterAll, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";

type Handler = (request: Request) => Promise<Response>;
const connection = {
  token: "fixture-webhook-token",
  empresaId: "11111111-1111-4111-8111-111111111111",
  accountRef: "fixture-asaas-account",
  environment: "sandbox",
  enabled: true,
};
const m = vi.hoisted(() => ({ handler: null as Handler | null, rpc: vi.fn() }));

vi.mock("../../supabase/functions/_shared/request-security.ts", () => ({
  createServiceClient: () => ({ rpc: m.rpc }),
}));

const payload = {
  id: "evt_fixture",
  event: "PAYMENT_RECEIVED",
  empresaId: "payload-is-never-trusted",
  payment: { id: "pay_fixture", status: "RECEIVED", value: "10.01" },
};
const call = (token?: string, body = JSON.stringify(payload)) =>
  new Request("https://unit.invalid", {
    method: "POST",
    headers: token ? { "asaas-access-token": token } : {},
    body,
  });

beforeAll(async () => {
  vi.stubGlobal("Deno", {
    env: {
      get: (name: string) =>
        name === "EVA_ASAAS_ENVIRONMENT"
          ? "sandbox"
          : name === "EVA_ASAAS_WEBHOOK_CONNECTIONS"
            ? JSON.stringify([connection])
            : undefined,
    },
    serve: (handler: Handler) => {
      m.handler = handler;
    },
  });
  vi.stubGlobal(
    "fetch",
    vi.fn(() => Promise.reject(new Error("NETWORK_FORBIDDEN"))),
  );
  await import("../../supabase/functions/asaas-webhook/index.ts");
});
afterAll(() => vi.unstubAllGlobals());
beforeEach(() => {
  vi.clearAllMocks();
  m.rpc.mockResolvedValue({
    data: {
      id: "33333333-3333-4333-8333-333333333333",
      status: "PENDING_PROCESSING",
      duplicate: false,
      externalEffects: false,
    },
    error: null,
  });
});

describe("asaas-webhook HTTP edge", () => {
  it("persists only the normalized event with secret-derived context and returns pending", async () => {
    const response = await m.handler!(call(connection.token));
    expect(response.status).toBe(200);
    expect(await response.json()).toEqual({
      id: "33333333-3333-4333-8333-333333333333",
      status: "PENDING_PROCESSING",
      duplicate: false,
      externalEffects: false,
    });
    expect(m.rpc).toHaveBeenCalledWith("eva_finance_asaas_event_receive", {
      p_empresa_id: connection.empresaId,
      p_account_ref: connection.accountRef,
      p_event: expect.objectContaining({ eventId: "evt_fixture", category: "RECEIVED" }),
    });
  });

  it("rejects authentication before it reads or persists a body", async () => {
    const input = call(undefined, "not-json");
    expect((await m.handler!(input)).status).toBe(401);
    expect(input.bodyUsed).toBe(false);
    expect(m.rpc).not.toHaveBeenCalled();
  });

  it("does not turn CONFIRMED into a payment receipt", async () => {
    const response = await m.handler!(
      call(
        connection.token,
        JSON.stringify({
          ...payload,
          event: "PAYMENT_CONFIRMED",
          payment: { ...payload.payment, status: "CONFIRMED" },
        }),
      ),
    );
    expect(response.status).toBe(200);
    expect(m.rpc).toHaveBeenCalledWith(
      "eva_finance_asaas_event_receive",
      expect.objectContaining({ p_event: expect.objectContaining({ category: "CONFIRMED" }) }),
    );
    expect(await response.json()).toEqual(
      expect.objectContaining({ status: "PENDING_PROCESSING" }),
    );
  });
});
