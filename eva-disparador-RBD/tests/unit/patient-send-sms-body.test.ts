// @vitest-environment node
// Bounded, synthetic stream tests only; no network, Auth, database or provider.
import { createHmac, randomBytes } from "node:crypto";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { handlePatientSendSms } from "../../supabase/functions/eva-patient-auth-send-sms/index";

const mock = vi.hoisted(() => ({
  verify: vi.fn(),
  service: vi.fn(),
  rpc: vi.fn(),
  credentials: vi.fn(),
  send: vi.fn(),
}));
vi.mock("https://esm.sh/standardwebhooks@1.0.0", () => ({
  Webhook: class {
    verify = mock.verify;
  },
}));
vi.mock("../../supabase/functions/_shared/request-security.ts", () => ({
  createServiceClient: mock.service,
  getDeviceCredentials: mock.credentials,
}));
vi.mock("../../supabase/functions/_shared/whatsappProvider.ts", () => ({ sendText: mock.send }));
vi.mock("../../supabase/functions/_shared/patient-self-registration.ts", () => ({
  sha256: async () => "synthetic-hook-digest",
  validUuid: (value: unknown) => typeof value === "string" && /^[a-f0-9-]{36}$/.test(value),
}));

function streamRequest(chunks: Uint8Array[], headers: Record<string, string> = {}) {
  let pulled = 0;
  const cancel = vi.fn();
  const body = new ReadableStream<Uint8Array>(
    {
      pull(controller) {
        if (pulled === chunks.length) controller.close();
        else controller.enqueue(chunks[pulled++]);
      },
      cancel,
    },
    { highWaterMark: 0 },
  );
  const request = new Request("https://synthetic.invalid/hook", {
    method: "POST",
    headers: { "webhook-id": "synthetic-hook", ...headers },
    body,
    duplex: "half",
  } as RequestInit);
  return { request, cancel, pulled: () => pulled };
}

function signedAuthRequest() {
  mock.verify.mockReturnValue({
    user: { id: "33333333-3333-4333-8333-333333333333", phone: "5511999000001" },
    sms: { otp: "012345" },
  });
  return streamRequest([new TextEncoder().encode('{"synthetic":"signed-event"}')]);
}

beforeEach(() => {
  vi.clearAllMocks();
  vi.stubGlobal(
    "fetch",
    vi.fn(() => {
      throw new Error("network_forbidden");
    }),
  );
  vi.stubGlobal("Deno", {
    env: {
      get: (name: string) =>
        name === "EVA_PATIENT_AUTH_ENABLED" ? "true" : "synthetic-hook-secret",
    },
  });
  mock.service.mockReturnValue({ rpc: mock.rpc });
  mock.rpc.mockImplementation(async (_name, args) => ({
    data:
      args.p_action === "hook_claim"
        ? {
            device_id: "11111111-1111-4111-8111-111111111111",
            outbox_id: "22222222-2222-4222-8222-222222222222",
          }
        : { completed: true },
    error: null,
  }));
  mock.credentials.mockResolvedValue({ instance_token: "synthetic-instance" });
  mock.send.mockResolvedValue({ messageId: "synthetic-delivery" });
});
afterEach(() => vi.unstubAllGlobals());

describe("Send SMS hook bounded raw-body reader", () => {
  it("preserves signed raw text and split UTF-8 for a valid chunked event", async () => {
    const raw =
      '{\n "user": {"id":"33333333-3333-4333-8333-333333333333","phone":"5511999000001","label":"ação 🩺"}, "sms":{"otp":"012345"}\n}';
    const bytes = new TextEncoder().encode(raw);
    const key = randomBytes(32);
    const signed = `synthetic-hook.123.${raw}`;
    const signature = createHmac("sha256", key).update(signed).digest("base64");
    // The verifier double checks HMAC over precisely the same text it receives.
    // The production Standard Webhooks library and timestamp policy are unchanged.
    mock.verify.mockImplementation((payload: string, headers: Record<string, string>) => {
      expect(payload).toBe(raw);
      expect(
        createHmac("sha256", key).update(`synthetic-hook.123.${payload}`).digest("base64"),
      ).toBe(headers["webhook-signature"]);
      return JSON.parse(payload);
    });
    const stream = streamRequest(
      Array.from(bytes, (byte) => Uint8Array.of(byte)),
      {
        "webhook-signature": signature,
      },
    );
    const response = await handlePatientSendSms(stream.request);
    expect(response.status).toBe(200);
    expect(mock.verify).toHaveBeenCalledTimes(1);
    expect(mock.send).toHaveBeenCalledWith(
      expect.any(Object),
      "5511999000001",
      expect.stringContaining("012345"),
      expect.any(Object),
    );
    expect(mock.send.mock.calls[0][0]).toMatchObject({
      provider: "uazapi",
      instance_token: "synthetic-instance",
    });
    expect(stream.cancel).not.toHaveBeenCalled();
    expect(fetch).not.toHaveBeenCalled();
  });

  it("does not send when the dedicated route claim is denied", async () => {
    mock.rpc.mockResolvedValue({ data: {}, error: null });

    const response = await handlePatientSendSms(signedAuthRequest().request);

    expect(response.status).toBe(403);
    expect(mock.rpc).toHaveBeenCalledTimes(1);
    expect(mock.rpc.mock.calls[0][1].p_action).toBe("hook_claim");
    expect(mock.credentials).not.toHaveBeenCalled();
    expect(mock.send).not.toHaveBeenCalled();
  });

  it("requires the dedicated Uazapi instance token before sending", async () => {
    mock.credentials.mockResolvedValue({ api_token: "synthetic-other-provider-token" });

    const response = await handlePatientSendSms(signedAuthRequest().request);

    expect(response.status).toBe(503);
    expect(mock.send).not.toHaveBeenCalled();
    expect(mock.rpc.mock.calls.map(([, args]) => args.p_action)).toEqual([
      "hook_claim",
      "hook_finish",
    ]);
    expect(mock.rpc.mock.calls[1][1].p_payload).toMatchObject({
      confirmed: false,
      message_id: null,
    });
    expect(fetch).not.toHaveBeenCalled();
  });

  it.each([
    ["provider rejection", () => mock.send.mockRejectedValue(new Error("synthetic_rejected"))],
    ["ambiguous provider result", () => mock.send.mockResolvedValue({})],
  ])("does not retry or fall back after %s", async (_label, arrange) => {
    arrange();

    const response = await handlePatientSendSms(signedAuthRequest().request);

    expect(response.status).toBe(503);
    expect(mock.send).toHaveBeenCalledTimes(1);
    expect(mock.send.mock.calls[0][0]).toMatchObject({ provider: "uazapi" });
    expect(mock.rpc.mock.calls.map(([, args]) => args.p_action)).toEqual([
      "hook_claim",
      "hook_finish",
    ]);
    expect(mock.rpc.mock.calls[1][1].p_payload).toMatchObject({
      confirmed: false,
      message_id: null,
    });
    expect(fetch).not.toHaveBeenCalled();
  });

  it("lets Auth keep the code after a provider timeout, recorded as unconfirmed", async () => {
    // A send that times out may have reached the patient (the first message to
    // a new number is the slow one). Auth stores the OTP only on a 200 answer.
    mock.send.mockRejectedValue(
      Object.assign(new Error("sendText failed (504)"), { outcome: "unknown" }),
    );

    const response = await handlePatientSendSms(signedAuthRequest().request);

    expect(response.status).toBe(200);
    expect(mock.send).toHaveBeenCalledTimes(1);
    expect(mock.rpc.mock.calls.map(([, args]) => args.p_action)).toEqual([
      "hook_claim",
      "hook_finish",
    ]);
    expect(mock.rpc.mock.calls[1][1].p_payload).toMatchObject({
      confirmed: false,
      message_id: null,
    });
    expect(fetch).not.toHaveBeenCalled();
  });

  it("still refuses a provider timeout whose receipt was not recorded", async () => {
    mock.send.mockRejectedValue(Object.assign(new Error("timeout"), { outcome: "unknown" }));
    mock.rpc.mockImplementation(async (_name, args) => ({
      data:
        args.p_action === "hook_claim"
          ? {
              device_id: "11111111-1111-4111-8111-111111111111",
              outbox_id: "22222222-2222-4222-8222-222222222222",
            }
          : {},
      error: null,
    }));

    expect((await handlePatientSendSms(signedAuthRequest().request)).status).toBe(503);
  });

  it("records the confirmed provider message id in the hook finish receipt", async () => {
    const response = await handlePatientSendSms(signedAuthRequest().request);

    expect(response.status).toBe(200);
    expect(mock.send).toHaveBeenCalledTimes(1);
    expect(mock.rpc.mock.calls.map(([, args]) => args.p_action)).toEqual([
      "hook_claim",
      "hook_finish",
    ]);
    expect(mock.rpc.mock.calls[1][1].p_payload).toMatchObject({
      confirmed: true,
      message_id: "synthetic-delivery",
    });
  });

  it.each([undefined, "1"])(
    "cancels a body crossing 16 KiB with content-length %s",
    async (declared) => {
      const chunks = [new Uint8Array(16_384), Uint8Array.of(1), Uint8Array.of(2)];
      const stream = streamRequest(chunks, declared ? { "content-length": declared } : {});
      expect((await handlePatientSendSms(stream.request)).status).toBe(400);
      expect(stream.pulled()).toBe(2);
      expect(stream.cancel).toHaveBeenCalledTimes(1);
      expect(mock.verify).not.toHaveBeenCalled();
      expect(mock.service).not.toHaveBeenCalled();
      expect(mock.send).not.toHaveBeenCalled();
      expect(fetch).not.toHaveBeenCalled();
    },
  );

  it("cancels a declared oversized body without pulling any chunk", async () => {
    const stream = streamRequest([Uint8Array.of(1)], { "content-length": "16385" });
    expect((await handlePatientSendSms(stream.request)).status).toBe(400);
    expect(stream.pulled()).toBe(0);
    expect(stream.cancel).toHaveBeenCalledTimes(1);
    expect(mock.verify).not.toHaveBeenCalled();
    expect(mock.service).not.toHaveBeenCalled();
  });

  it("accepts exactly 16 KiB for verification without reading an extra payload", async () => {
    const raw = " ".repeat(16_384);
    mock.verify.mockImplementation((value) => {
      expect(value).toBe(raw);
      throw new Error("synthetic_unsigned_body");
    });
    const stream = streamRequest([new TextEncoder().encode(raw)]);
    expect((await handlePatientSendSms(stream.request)).status).toBe(401);
    expect(mock.verify).toHaveBeenCalledTimes(1);
    expect(stream.cancel).not.toHaveBeenCalled();
    expect(mock.service).not.toHaveBeenCalled();
  });

  it("retains Request.text decoding and the decoded-byte limit for malformed UTF-8", async () => {
    const stream = streamRequest([new Uint8Array(6000).fill(0xff)]);
    expect((await handlePatientSendSms(stream.request)).status).toBe(400);
    expect(mock.verify).not.toHaveBeenCalled();
    expect(mock.service).not.toHaveBeenCalled();
  });
});
