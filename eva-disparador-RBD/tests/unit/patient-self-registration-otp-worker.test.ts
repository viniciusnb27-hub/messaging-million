import { afterAll, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";
import { keyedDigest } from "../../supabase/functions/_shared/patient-self-registration.ts";

type Handler = (request: Request) => Promise<Response>;
const mocks = vi.hoisted(() => ({
  handler: null as Handler | null,
  rpc: vi.fn(),
  sendText: vi.fn(),
  credentials: vi.fn(),
  authorize: vi.fn(),
  from: vi.fn(),
  env: {} as Record<string, string>,
  order: [] as string[],
}));

vi.mock("../../supabase/functions/_shared/request-security.ts", () => ({
  createServiceClient: () => ({ rpc: mocks.rpc, from: mocks.from }),
  getDeviceCredentials: mocks.credentials,
  requireInternalOrServiceRoleRequest: mocks.authorize,
  HttpError: class HttpError extends Error {
    constructor(
      public status: number,
      public code: string,
      message: string,
    ) {
      super(message);
    }
  },
}));
vi.mock("../../supabase/functions/_shared/whatsappProvider.ts", () => ({
  sendText: mocks.sendText,
}));

beforeAll(async () => {
  vi.stubGlobal("Deno", {
    serve: (handler: Handler) => {
      mocks.handler = handler;
    },
    env: { get: (name: string) => mocks.env[name] },
  });
  await import("../../supabase/functions/eva-patient-first-access-otp-worker/index.ts");
});
afterAll(() => vi.unstubAllGlobals());
beforeEach(() => {
  vi.clearAllMocks();
  mocks.env = {};
  mocks.order = [];
  mocks.authorize.mockResolvedValue(undefined);
  mocks.rpc.mockResolvedValue({ data: [], error: null });
  mocks.sendText.mockResolvedValue({ messageId: "mock-message" });
  mocks.credentials.mockResolvedValue({
    api_url: "https://mock.invalid",
    instance_token: "mock-only",
  });
  mocks.from.mockImplementation(() => {
    const query = {
      insert: vi.fn(() => query),
      select: vi.fn(() => query),
      single: vi
        .fn()
        .mockResolvedValue({ data: { id: "00000000-0000-4000-8000-000000000001" }, error: null }),
      update: vi.fn(() => query),
      eq: vi.fn(() => query),
    };
    return query;
  });
});

describe("patient self-registration OTP worker gates", () => {
  it("rejects an unauthorized caller before candidate lookup or provider access", async () => {
    mocks.env.EVA_PATIENT_SELF_REGISTRATION_ENABLED = "true";
    mocks.env.EVA_PATIENT_SELF_REGISTRATION_OTP_DELIVERY_ENABLED = "true";
    mocks.env.EVA_PATIENT_SELF_REGISTRATION_IDENTITY_HMAC_SECRET = "x".repeat(32);
    const { HttpError } = await import("../../supabase/functions/_shared/request-security.ts");
    mocks.authorize.mockRejectedValueOnce(new HttpError(401, "unauthorized", "Denied."));

    const request = new Request("https://unit.invalid", { method: "POST", body: "{}" });
    const response = await mocks.handler!(request);

    expect(response.status).toBe(401);
    expect(await response.json()).toEqual({ ok: false });
    expect(mocks.authorize).toHaveBeenCalledWith(request);
    expect(mocks.rpc).not.toHaveBeenCalled();
    expect(mocks.credentials).not.toHaveBeenCalled();
    expect(mocks.from).not.toHaveBeenCalled();
    expect(mocks.sendText).not.toHaveBeenCalled();
  });

  it("does not query candidates or contact a provider while all delivery flags are off", async () => {
    const response = await mocks.handler!(
      new Request("https://unit.invalid", { method: "POST", body: "{}" }),
    );
    expect(response.status).toBe(202);
    expect(await response.json()).toEqual({ ok: true });
    expect(mocks.rpc).not.toHaveBeenCalled();
    expect(mocks.credentials).not.toHaveBeenCalled();
    expect(mocks.sendText).not.toHaveBeenCalled();
  });

  it("does not query self-registration candidates unless both dedicated switches are true", async () => {
    mocks.env.EVA_PATIENT_SELF_REGISTRATION_ENABLED = "true";
    mocks.env.EVA_PATIENT_SELF_REGISTRATION_OTP_DELIVERY_ENABLED = "false";
    const response = await mocks.handler!(
      new Request("https://unit.invalid", { method: "POST", body: "{}" }),
    );
    expect(response.status).toBe(202);
    expect(mocks.rpc).not.toHaveBeenCalled();
    expect(mocks.sendText).not.toHaveBeenCalled();
  });

  it("fails closed before looking up candidates when the OTP HMAC secret is missing", async () => {
    mocks.env.EVA_PATIENT_SELF_REGISTRATION_ENABLED = "true";
    mocks.env.EVA_PATIENT_SELF_REGISTRATION_OTP_DELIVERY_ENABLED = "true";
    const response = await mocks.handler!(
      new Request("https://unit.invalid", { method: "POST", body: "{}" }),
    );
    expect(response.status).toBe(503);
    expect(mocks.rpc).not.toHaveBeenCalled();
    expect(mocks.credentials).not.toHaveBeenCalled();
    expect(mocks.sendText).not.toHaveBeenCalled();
  });

  it("claims one pending outbox before sending and records the provider receipt before delivery", async () => {
    mocks.env.EVA_PATIENT_SELF_REGISTRATION_ENABLED = "true";
    mocks.env.EVA_PATIENT_SELF_REGISTRATION_OTP_DELIVERY_ENABLED = "true";
    mocks.env.EVA_PATIENT_SELF_REGISTRATION_IDENTITY_HMAC_SECRET = "i".repeat(48);
    const challengeId = "11111111-1111-4111-8111-111111111111";
    const deviceId = "22222222-2222-4222-8222-222222222222";
    const outboxId = "33333333-3333-4333-8333-333333333333";
    let issuedOtpHash = "";
    let sentOtp = "";
    mocks.from.mockImplementation(() => {
      const query = {
        insert: vi.fn((payload) => {
          mocks.order.push(`insert:${payload.status}`);
          return query;
        }),
        select: vi.fn(() => query),
        single: vi
          .fn()
          .mockResolvedValue({ data: { id: outboxId, status: "pending" }, error: null }),
        update: vi.fn((payload) => {
          mocks.order.push(`update:${payload.status}`);
          return query;
        }),
        eq: vi.fn(() => query),
        maybeSingle: vi
          .fn()
          .mockImplementation(async () => ({ data: { id: outboxId }, error: null })),
      };
      return query;
    });
    mocks.rpc.mockImplementation(async (name: string, args: Record<string, unknown>) => {
      mocks.order.push(`rpc:${name}`);
      if (name === "eva_patient_self_registration_otp_candidates")
        return {
          data: [
            {
              challenge_id: challengeId,
              delivery_generation: 0,
              device_id: deviceId,
              phone: "5541999998888",
              provider: "uazapi",
              instance_name: "mock-instance",
              api_url: "https://mock.invalid",
            },
          ],
          error: null,
        };
      if (name === "eva_patient_self_registration_otp_issue") {
        issuedOtpHash = String(args.p_otp_sha256);
        return {
          data: {
            outcome: "READY",
            delivery_generation: 1,
            idempotency_key: `patient-self-registration:${challengeId}:1`,
          },
          error: null,
        };
      }
      return { data: { outcome: "READY" }, error: null };
    });
    mocks.sendText.mockImplementation(async (_device: unknown, _phone: unknown, text: string) => {
      mocks.order.push("provider:send");
      sentOtp = text.match(/é (\d{6})\./)?.[1] ?? "";
      return { messageId: "provider-message", outcome: "confirmed" };
    });

    const response = await mocks.handler!(
      new Request("https://unit.invalid", { method: "POST", body: "{}" }),
    );
    expect(response.status).toBe(200);
    expect(await response.json()).toEqual({ ok: true, delivered: 1 });
    expect(mocks.sendText).toHaveBeenCalledOnce();
    expect(mocks.order.indexOf("rpc:eva_patient_self_registration_otp_claim_outbox")).toBeLessThan(
      mocks.order.indexOf("provider:send"),
    );
    expect(mocks.order.indexOf("provider:send")).toBeLessThan(
      mocks.order.indexOf("rpc:eva_patient_self_registration_otp_delivered"),
    );
    expect(mocks.rpc).toHaveBeenCalledWith("eva_patient_self_registration_otp_delivered", {
      p_challenge_id: challengeId,
      p_outbox_id: outboxId,
    });
    expect(issuedOtpHash).toBe(
      await keyedDigest(
        mocks.env.EVA_PATIENT_SELF_REGISTRATION_IDENTITY_HMAC_SECRET,
        "otp",
        `${challengeId}:${sentOtp}`,
      ),
    );
  });

  it("rotates a stale claim with a new pending outbox before any provider attempt", async () => {
    mocks.env.EVA_PATIENT_SELF_REGISTRATION_ENABLED = "true";
    mocks.env.EVA_PATIENT_SELF_REGISTRATION_OTP_DELIVERY_ENABLED = "true";
    mocks.env.EVA_PATIENT_SELF_REGISTRATION_IDENTITY_HMAC_SECRET = "i".repeat(48);
    const challengeId = "11111111-1111-4111-8111-111111111111";
    const deviceId = "22222222-2222-4222-8222-222222222222";
    const oldOutboxId = "33333333-3333-4333-8333-333333333333";
    const newOutboxId = "44444444-4444-4444-8444-444444444444";
    const insertedOutboxes: Record<string, unknown>[] = [];
    const updatedOutboxes: Record<string, unknown>[] = [];
    mocks.from.mockImplementation(() => {
      const query = {
        insert: vi.fn((payload: Record<string, unknown>) => {
          insertedOutboxes.push(payload);
          return query;
        }),
        select: vi.fn(() => query),
        single: vi.fn().mockResolvedValue({ data: { id: newOutboxId }, error: null }),
        update: vi.fn((payload: Record<string, unknown>) => {
          updatedOutboxes.push(payload);
          mocks.order.push(`outbox:update:${String(payload.status)}`);
          return query;
        }),
        eq: vi.fn(() => query),
        maybeSingle: vi.fn().mockResolvedValue({ data: { id: newOutboxId }, error: null }),
      };
      return query;
    });
    mocks.rpc.mockImplementation(async (name: string, args: Record<string, unknown>) => {
      mocks.order.push(`rpc:${name}`);
      if (name === "eva_patient_self_registration_otp_candidates")
        return {
          data: [
            {
              challenge_id: challengeId,
              delivery_generation: 0,
              recovery: true,
              recover_pending: true,
              outbox_id: oldOutboxId,
              device_id: deviceId,
              phone: "5541999998888",
              provider: "uazapi",
              instance_name: "mock-instance",
              api_url: "https://mock.invalid",
            },
          ],
          error: null,
        };
      if (name === "eva_patient_self_registration_otp_recover_pending") {
        return {
          data: {
            outcome: "READY",
            delivery_generation: 2,
            outbox_id: newOutboxId,
            idempotency_key: `patient-self-registration:${challengeId}:2`,
          },
          error: null,
        };
      }
      if (name === "eva_patient_self_registration_otp_issue")
        throw new Error("regular OTP issue must not run for a stale claimed outbox");
      return { data: { outcome: "READY", replayed: true }, error: null };
    });
    mocks.sendText.mockImplementation(async (_device: unknown, _phone: unknown, text: string) => {
      mocks.order.push("provider:send");
      expect(text).toMatch(/é \d{6}\./);
      return { messageId: "provider-message", outcome: "confirmed" };
    });

    const response = await mocks.handler!(
      new Request("https://unit.invalid", { method: "POST", body: "{}" }),
    );
    expect(response.status).toBe(200);
    expect(await response.json()).toEqual({ ok: true, delivered: 1 });
    expect(mocks.rpc).toHaveBeenCalledWith("eva_patient_self_registration_otp_claim_outbox", {
      p_challenge_id: challengeId,
      p_outbox_id: newOutboxId,
    });
    expect(insertedOutboxes).toHaveLength(0);
    expect(updatedOutboxes[0]).toMatchObject({ status: "sending", attempt_count: 1 });
    expect(mocks.sendText).toHaveBeenCalledOnce();
    expect(
      mocks.order.indexOf("rpc:eva_patient_self_registration_otp_recover_pending"),
    ).toBeLessThan(mocks.order.indexOf("provider:send"));
    expect(mocks.order.indexOf("rpc:eva_patient_self_registration_otp_claim_outbox")).toBeLessThan(
      mocks.order.indexOf("provider:send"),
    );
  });

  it("reconciles a confirmed delivery without generating an OTP or contacting the provider", async () => {
    mocks.env.EVA_PATIENT_SELF_REGISTRATION_ENABLED = "true";
    mocks.env.EVA_PATIENT_SELF_REGISTRATION_OTP_DELIVERY_ENABLED = "true";
    mocks.env.EVA_PATIENT_SELF_REGISTRATION_IDENTITY_HMAC_SECRET = "i".repeat(48);
    const challengeId = "11111111-1111-4111-8111-111111111111";
    const outboxId = "33333333-3333-4333-8333-333333333333";
    mocks.rpc.mockImplementation(async (name: string, args: Record<string, unknown>) => {
      mocks.order.push(`rpc:${name}`);
      if (name === "eva_patient_self_registration_otp_candidates")
        return {
          data: [{ challenge_id: challengeId, outbox_id: outboxId, reconcile_delivered: true }],
          error: null,
        };
      return { data: { outcome: "READY" }, error: null };
    });

    const response = await mocks.handler!(
      new Request("https://unit.invalid", { method: "POST", body: "{}" }),
    );
    expect(response.status).toBe(200);
    expect(await response.json()).toEqual({ ok: true, delivered: 1 });
    expect(mocks.rpc.mock.calls.map(([name]) => name)).toEqual([
      "eva_patient_self_registration_otp_candidates",
      "eva_patient_self_registration_otp_delivered",
    ]);
    expect(mocks.rpc).toHaveBeenCalledWith("eva_patient_self_registration_otp_delivered", {
      p_challenge_id: challengeId,
      p_outbox_id: outboxId,
    });
    expect(mocks.credentials).not.toHaveBeenCalled();
    expect(mocks.from).not.toHaveBeenCalled();
    expect(mocks.sendText).not.toHaveBeenCalled();
  });

  it("does not release or retry a challenge when provider outcome is unknown", async () => {
    mocks.env.EVA_PATIENT_SELF_REGISTRATION_ENABLED = "true";
    mocks.env.EVA_PATIENT_SELF_REGISTRATION_OTP_DELIVERY_ENABLED = "true";
    mocks.env.EVA_PATIENT_SELF_REGISTRATION_IDENTITY_HMAC_SECRET = "i".repeat(48);
    const challengeId = "11111111-1111-4111-8111-111111111111";
    const deviceId = "22222222-2222-4222-8222-222222222222";
    const outboxId = "33333333-3333-4333-8333-333333333333";
    mocks.rpc.mockImplementation(async (name: string) => {
      if (name === "eva_patient_self_registration_otp_candidates")
        return {
          data: [
            {
              challenge_id: challengeId,
              delivery_generation: 0,
              device_id: deviceId,
              phone: "5541999998888",
              provider: "uazapi",
              instance_name: "mock-instance",
              api_url: "https://mock.invalid",
            },
          ],
          error: null,
        };
      if (name === "eva_patient_self_registration_otp_issue")
        return {
          data: {
            outcome: "READY",
            delivery_generation: 1,
            idempotency_key: `patient-self-registration:${challengeId}:1`,
          },
          error: null,
        };
      return { data: { outcome: "READY" }, error: null };
    });
    mocks.from.mockImplementation(() => {
      const query = {
        insert: vi.fn(() => query),
        select: vi.fn(() => query),
        single: vi
          .fn()
          .mockResolvedValue({ data: { id: outboxId, status: "pending" }, error: null }),
        update: vi.fn(() => query),
        eq: vi.fn(() => query),
        maybeSingle: vi.fn().mockResolvedValue({ data: { id: outboxId }, error: null }),
      };
      return query;
    });
    mocks.sendText.mockRejectedValue(Object.assign(new Error("timeout"), { outcome: "unknown" }));

    await mocks.handler!(new Request("https://unit.invalid", { method: "POST", body: "{}" }));
    expect(mocks.sendText).toHaveBeenCalledOnce();
    expect(mocks.rpc).not.toHaveBeenCalledWith(
      "eva_patient_self_registration_otp_delivery_failed",
      expect.anything(),
    );
    expect(mocks.rpc).not.toHaveBeenCalledWith(
      "eva_patient_self_registration_otp_delivered",
      expect.anything(),
    );
  });
});

describe("targeted patient registration OTP wakeup", () => {
  const challengeId = "11111111-1111-4111-8111-111111111111";
  const otherId = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa";
  const deviceId = "22222222-2222-4222-8222-222222222222";
  const outboxId = "33333333-3333-4333-8333-333333333333";
  const targetBody = { purpose: "PATIENT_SELF_REGISTRATION", challenge_id: challengeId };
  const candidate = {
    challenge_id: challengeId,
    delivery_generation: 0,
    device_id: deviceId,
    phone: "5541999998888",
    provider: "uazapi",
    instance_name: "synthetic-instance",
    api_url: "https://synthetic.invalid",
  };
  const request = (body: unknown = targetBody) =>
    new Request("https://unit.invalid", { method: "POST", body: JSON.stringify(body) });

  function setup(candidates: unknown[], issueOnce = true) {
    mocks.env.EVA_PATIENT_FIRST_ACCESS_OTP_DELIVERY_ENABLED = "true";
    mocks.env.EVA_PATIENT_SELF_REGISTRATION_ENABLED = "true";
    mocks.env.EVA_PATIENT_SELF_REGISTRATION_OTP_DELIVERY_ENABLED = "true";
    mocks.env.EVA_PATIENT_SELF_REGISTRATION_IDENTITY_HMAC_SECRET = "i".repeat(48);
    let issued = false;
    let sendingClaimed = false;
    mocks.rpc.mockImplementation(async (name: string, args: Record<string, unknown>) => {
      if (name === "eva_patient_self_registration_otp_candidates")
        return { data: candidates, error: null };
      if (name === "eva_patient_self_registration_otp_issue") {
        expect(args.p_challenge_id).toBe(challengeId);
        if (issueOnce && issued) return { data: { outcome: "UNAVAILABLE" }, error: null };
        issued = true;
        return {
          data: {
            outcome: "READY",
            delivery_generation: 1,
            idempotency_key: `patient-self-registration:${challengeId}:1`,
          },
          error: null,
        };
      }
      if (
        name === "eva_patient_self_registration_otp_claim_outbox" ||
        name === "eva_patient_self_registration_otp_delivered"
      )
        return { data: { outcome: "READY" }, error: null };
      throw new Error(`Unexpected synthetic RPC: ${name}`);
    });
    mocks.from.mockImplementation(() => {
      let updatingStatus: string | undefined;
      const query = {
        insert: vi.fn(() => query),
        select: vi.fn(() => query),
        single: vi
          .fn()
          .mockResolvedValue({ data: { id: outboxId, status: "pending" }, error: null }),
        update: vi.fn((payload) => {
          updatingStatus = payload.status;
          return query;
        }),
        eq: vi.fn(() => query),
        maybeSingle: vi.fn(async () => {
          if (updatingStatus === "sending") {
            if (sendingClaimed) return { data: null, error: null };
            sendingClaimed = true;
          }
          return { data: { id: outboxId }, error: null };
        }),
      };
      return query;
    });
    mocks.sendText.mockResolvedValue({
      messageId: "synthetic-provider-receipt",
      outcome: "confirmed",
    });
  }

  it("selects only the exact target from the bounded 50-candidate batch, never legacy or neighbors", async () => {
    setup([{ ...candidate, challenge_id: otherId }, candidate]);
    const response = await mocks.handler!(request());
    expect(response.status).toBe(200);
    expect(await response.json()).toEqual({ ok: true, delivered: 1 });
    expect(mocks.rpc).toHaveBeenCalledWith("eva_patient_self_registration_otp_candidates", {
      p_limit: 50,
    });
    expect(mocks.rpc).not.toHaveBeenCalledWith(
      "eva_patient_first_access_otp_candidates",
      expect.anything(),
    );
    expect(mocks.rpc).not.toHaveBeenCalledWith(
      "eva_patient_password_recovery_candidates",
      expect.anything(),
    );
    expect(mocks.sendText).toHaveBeenCalledOnce();
    expect(mocks.sendText.mock.calls[0][1]).toBe(candidate.phone);
    expect(
      mocks.rpc.mock.calls.filter(([name]) => name === "eva_patient_self_registration_otp_issue"),
    ).toHaveLength(1);
  });

  it("leaves a target outside the first 50 queued instead of delivering another challenge", async () => {
    setup(
      Array.from({ length: 50 }, (_, index) => ({
        ...candidate,
        challenge_id: `aaaaaaaa-aaaa-4aaa-8aaa-${String(index).padStart(12, "0")}`,
      })),
    );
    const response = await mocks.handler!(request());
    expect(await response.json()).toEqual({ ok: true, delivered: 0 });
    expect(mocks.rpc).toHaveBeenCalledOnce();
    expect(mocks.credentials).not.toHaveBeenCalled();
    expect(mocks.from).not.toHaveBeenCalled();
    expect(mocks.sendText).not.toHaveBeenCalled();
  });

  it.each(["issue-lock", "outbox-cas"])(
    "keeps duplicate wakeups at most once under the persisted %s contract",
    async (barrier) => {
      setup([candidate], barrier === "issue-lock");
      const responses = await Promise.all([mocks.handler!(request()), mocks.handler!(request())]);
      expect(responses.every((response) => response.status === 200)).toBe(true);
      const bodies = await Promise.all(responses.map((response) => response.json()));
      expect(bodies.reduce((sum, body) => sum + body.delivered, 0)).toBe(1);
      expect(mocks.sendText).toHaveBeenCalledOnce();
    },
  );

  it.each([
    null,
    [],
    { challenge_id: challengeId },
    { purpose: "LEGACY", challenge_id: challengeId },
    { purpose: "PATIENT_SELF_REGISTRATION", challenge_id: "invalid" },
    { ...targetBody, phone: "5541999998888" },
    { ...targetBody, otp: "123456" },
  ])(
    "rejects malformed or expanded target payloads before all candidate/provider access: %j",
    async (body) => {
      setup([candidate]);
      const response = await mocks.handler!(request(body));
      expect(response.status).toBe(400);
      expect(mocks.rpc).not.toHaveBeenCalled();
      expect(mocks.credentials).not.toHaveBeenCalled();
      expect(mocks.sendText).not.toHaveBeenCalled();
    },
  );

  it("does not fall through to legacy delivery when the self-registration delivery flag is off", async () => {
    setup([candidate]);
    mocks.env.EVA_PATIENT_SELF_REGISTRATION_OTP_DELIVERY_ENABLED = "false";
    expect((await mocks.handler!(request())).status).toBe(202);
    expect(mocks.rpc).not.toHaveBeenCalled();
    expect(mocks.sendText).not.toHaveBeenCalled();
  });

  it("requires the existing internal authorization for targeted wakeups", async () => {
    setup([candidate]);
    const { HttpError } = await import("../../supabase/functions/_shared/request-security.ts");
    mocks.authorize.mockRejectedValueOnce(new HttpError(401, "unauthorized", "Denied."));
    expect((await mocks.handler!(request())).status).toBe(401);
    expect(mocks.rpc).not.toHaveBeenCalled();
    expect(mocks.sendText).not.toHaveBeenCalled();
  });
});
