import { afterAll, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";

type Handler = (request: Request) => Promise<Response>;
const secret = "fixture-clinic-completion-webhook-secret-0001";
const payload = {
  event_id: "evt.clinic.completion.0001",
  event_type: "appointment.completed",
  handoff_id: "11111111-1111-4111-8111-111111111111",
  appointment_request_id: "22222222-2222-4222-8222-222222222222",
  provider_reference: "provider-appointment-0001",
  completed_at: "2026-09-19T14:00:00.000Z",
};
const m = vi.hoisted(() => ({ handler: null as Handler | null, rpc: vi.fn() }));

vi.mock("../../supabase/functions/_shared/request-security.ts", () => ({
  createServiceClient: () => ({ rpc: m.rpc }),
}));

const hmac = async (timestamp: string, raw: string) => {
  const key = await crypto.subtle.importKey(
    "raw",
    new TextEncoder().encode(secret),
    { name: "HMAC", hash: "SHA-256" },
    false,
    ["sign"],
  );
  const digest = await crypto.subtle.sign(
    "HMAC",
    key,
    new TextEncoder().encode(`${timestamp}.${raw}`),
  );
  return Array.from(new Uint8Array(digest), (byte) => byte.toString(16).padStart(2, "0")).join("");
};

const request = async (body = JSON.stringify(payload), headers: HeadersInit = {}) => {
  const timestamp = String(Math.floor(Date.now() / 1000));
  return new Request("https://unit.invalid", {
    method: "POST",
    headers: {
      "content-type": "application/json",
      "x-eva-clinic-timestamp": timestamp,
      "x-eva-clinic-signature": `v1=${await hmac(timestamp, body)}`,
      ...headers,
    },
    body,
  });
};

beforeAll(async () => {
  vi.stubGlobal("Deno", {
    env: {
      get: (name: string) => (name === "EVA_CLINIC_COMPLETION_WEBHOOK_SECRET" ? secret : undefined),
    },
    serve: (handler: Handler) => {
      m.handler = handler;
    },
  });
  await import("../../supabase/functions/eva-clinic-provider-completion-webhook/index.ts");
});
afterAll(() => vi.unstubAllGlobals());
beforeEach(() => {
  vi.clearAllMocks();
  m.rpc.mockResolvedValue({ data: { outcome: "COMPLETED", replayed: false }, error: null });
});

describe("clinic provider completion webhook", () => {
  it("accepts only a current raw-body HMAC and invokes the service-only receipt RPC", async () => {
    const response = await m.handler!(await request());
    expect(response.status).toBe(202);
    expect(await response.json()).toEqual({ ok: true });
    expect(m.rpc).toHaveBeenCalledWith(
      "eva_clinic_provider_completion_webhook_receive",
      expect.objectContaining({
        p_provider_event_id: payload.event_id,
        p_handoff_id: payload.handoff_id,
        p_appointment_request_id: payload.appointment_request_id,
        p_provider_reference: payload.provider_reference,
        p_completed_at: payload.completed_at,
        p_request_sha256: expect.stringMatching(/^[0-9a-f]{64}$/),
      }),
    );
  });

  it("fails closed before database access for a stale timestamp or changed raw body", async () => {
    const stale = String(Math.floor(Date.now() / 1000) - 301);
    const staleRequest = new Request("https://unit.invalid", {
      method: "POST",
      headers: {
        "content-type": "application/json",
        "x-eva-clinic-timestamp": stale,
        "x-eva-clinic-signature": `v1=${await hmac(stale, JSON.stringify(payload))}`,
      },
      body: JSON.stringify(payload),
    });
    expect((await m.handler!(staleRequest)).status).toBe(401);
    expect(
      (
        await m.handler!(
          await request(JSON.stringify({ ...payload, provider_reference: "tampered" }), {
            "x-eva-clinic-signature": "v1=" + "0".repeat(64),
          }),
        )
      ).status,
    ).toBe(401);
    expect(m.rpc).not.toHaveBeenCalled();
  });

  it("rejects payloads that include extra fields and never returns input data", async () => {
    const response = await m.handler!(
      await request(JSON.stringify({ ...payload, patient_name: "must-not-be-accepted" })),
    );
    expect(response.status).toBe(400);
    expect(await response.json()).toEqual({ ok: false });
    expect(m.rpc).not.toHaveBeenCalled();
  });
});
