import { afterAll, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";
import {
  signChallenge,
  validSignedChallenge,
} from "../../supabase/functions/_shared/patient-self-registration.ts";

type Handler = (request: Request) => Promise<Response>;
const mocks = vi.hoisted(() => ({
  handler: null as Handler | null,
  rpc: vi.fn(),
  fetch: vi.fn(),
  waitUntil: vi.fn(),
  env: {} as Record<string, string>,
}));

vi.mock("../../supabase/functions/_shared/request-security.ts", () => ({
  createServiceClient: () => ({ rpc: mocks.rpc }),
}));

const identity = {
  fullName: "Pessoa Exemplo",
  cpf: "529.982.247-25",
  phone: "41 99999-8888",
  consentVersion: "portal-patient-registration-v1",
  consentAccepted: true,
};
const validOrigin = { Origin: "https://app.mobimedical.com.br" };

// A refused step also stores its reason (registration_attempt_log, best
// effort); every other call is a business RPC.
const businessRpcCalls = () =>
  mocks.rpc.mock.calls.filter(
    ([, args]) =>
      (args as { p_action?: unknown } | undefined)?.p_action !== "registration_attempt_log",
  );

beforeAll(async () => {
  vi.stubGlobal("Deno", {
    serve: (handler: Handler) => {
      mocks.handler = handler;
    },
    env: { get: (name: string) => mocks.env[name] },
  });
  vi.stubGlobal("fetch", mocks.fetch);
  vi.stubGlobal("EdgeRuntime", { waitUntil: mocks.waitUntil });
  await import("../../supabase/functions/eva-patient-self-registration-start/index.ts");
});
afterAll(() => vi.unstubAllGlobals());
beforeEach(() => {
  vi.clearAllMocks();
  mocks.env = {
    EVA_PATIENT_SELF_REGISTRATION_ENABLED: "true",
    EVA_PATIENT_SELF_REGISTRATION_CHALLENGE_SECRET: "c".repeat(48),
    EVA_PATIENT_SELF_REGISTRATION_IDENTITY_HMAC_SECRET: "i".repeat(48),
    // The decoy ledger also uses waitUntil; it has its own test (failure-log).
    EVA_FAILURE_LEDGER_ENABLED: "false",
  };
  mocks.fetch.mockReset().mockResolvedValue(new Response("{}"));
  mocks.waitUntil.mockReset();
  mocks.rpc.mockImplementation(async (_name: string, args: Record<string, unknown>) => ({
    data: { outcome: "ACCEPTED", challenge_id: args.p_challenge_id },
    error: null,
  }));
});

describe("patient self-registration start", () => {
  it("returns an opaque signed challenge and sends only protected identity keys to the database", async () => {
    const response = await mocks.handler!(
      new Request("https://unit.invalid", {
        method: "POST",
        headers: { ...validOrigin, "Content-Type": "application/json" },
        body: JSON.stringify(identity),
      }),
    );
    const body = await response.json();
    expect(response.status).toBe(202);
    expect(Object.keys(body)).toEqual(["challenge"]);
    expect(body.challenge).toMatch(/^[0-9a-f-]+\.[A-Za-z0-9_-]{43}$/i);
    expect(
      await validSignedChallenge(
        body.challenge,
        mocks.env.EVA_PATIENT_SELF_REGISTRATION_CHALLENGE_SECRET,
      ),
    ).toBe(argsChallengeId(mocks.rpc.mock.calls[0][1]));
    const payload = JSON.stringify(body);
    expect(payload).not.toContain("52998224725");
    expect(payload).not.toContain("41999998888");
    expect(businessRpcCalls()).toHaveLength(1);
    const [name, args] = mocks.rpc.mock.calls[0];
    expect(name).toBe("eva_patient_self_registration_request");
    expect(args).toMatchObject({
      p_full_name: "Pessoa Exemplo",
      p_cpf_digits: "52998224725",
      p_phone: "5541999998888",
      p_consent_version: "portal-patient-registration-v1",
      p_resend: false,
      p_cpf_key_hash: expect.stringMatching(/^[0-9a-f]{64}$/),
      p_phone_key_hash: expect.stringMatching(/^[0-9a-f]{64}$/),
      p_request_ip_hash: expect.stringMatching(/^[0-9a-f]{64}$/),
      p_challenge_sha256: expect.stringMatching(/^[0-9a-f]{64}$/),
    });
    expect(args.p_cpf_key_hash).not.toBe(args.p_cpf_digits);
    expect(args.p_phone_key_hash).not.toBe(args.p_phone);
  });

  it("uses the same response envelope for unaccepted or failed requests", async () => {
    mocks.rpc
      .mockImplementationOnce(async (_name: string, args: Record<string, unknown>) => ({
        data: { outcome: "ACCEPTED", challenge_id: args.p_challenge_id },
        error: null,
      }))
      .mockResolvedValueOnce({ data: { outcome: "UNAVAILABLE" }, error: null });
    const input = () =>
      mocks.handler!(
        new Request("https://unit.invalid", {
          method: "POST",
          headers: { ...validOrigin, "Content-Type": "application/json" },
          body: JSON.stringify(identity),
        }),
      );
    const acceptedShape = await (await input()).json();
    const unavailableShape = await (await input()).json();
    expect(Object.keys(acceptedShape)).toEqual(["challenge"]);
    expect(Object.keys(unavailableShape)).toEqual(["challenge"]);
    expect(typeof unavailableShape.challenge).toBe("string");
  });

  it("accepts an explicit resend only with a valid prior challenge and reuses the signed challenge", async () => {
    const priorId = "11111111-1111-4111-8111-111111111111";
    const priorChallenge = await signChallenge(
      priorId,
      mocks.env.EVA_PATIENT_SELF_REGISTRATION_CHALLENGE_SECRET,
    );
    mocks.rpc.mockResolvedValueOnce({
      data: { outcome: "ACCEPTED", challenge_id: priorId, resend: true },
      error: null,
    });
    const response = await mocks.handler!(
      new Request("https://unit.invalid", {
        method: "POST",
        headers: { ...validOrigin, "Content-Type": "application/json" },
        body: JSON.stringify({ ...identity, challenge: priorChallenge, resend: true }),
      }),
    );
    const body = await response.json();
    expect(body.challenge).toBe(priorChallenge);
    expect(mocks.rpc.mock.calls[0][1]).toMatchObject({
      p_challenge_id: priorId,
      p_resend: true,
    });
  });

  it("does not call the database for an invalid CPF or while the feature flag is off", async () => {
    const invalid = await mocks.handler!(
      new Request("https://unit.invalid", {
        method: "POST",
        headers: { ...validOrigin, "Content-Type": "application/json" },
        body: JSON.stringify({ ...identity, cpf: "11111111111" }),
      }),
    );
    expect(invalid.status).toBe(202);
    expect(businessRpcCalls()).toHaveLength(0);

    mocks.env.EVA_PATIENT_SELF_REGISTRATION_ENABLED = "false";
    await mocks.handler!(
      new Request("https://unit.invalid", {
        method: "POST",
        headers: { ...validOrigin, "Content-Type": "application/json" },
        body: JSON.stringify(identity),
      }),
    );
    expect(businessRpcCalls()).toHaveLength(0);
  });

  it.each([undefined, false])(
    "does not record consent or create a challenge when explicit consent is %s",
    async (consentAccepted) => {
      const input = { ...identity } as Record<string, unknown>;
      if (consentAccepted === undefined) delete input.consentAccepted;
      else input.consentAccepted = consentAccepted;
      const response = await mocks.handler!(
        new Request("https://unit.invalid", {
          method: "POST",
          headers: { ...validOrigin, "Content-Type": "application/json" },
          body: JSON.stringify(input),
        }),
      );

      expect(response.status).toBe(202);
      expect(businessRpcCalls()).toHaveLength(0);
    },
  );

  it("rejects unknown browser origins and invalid preflights", async () => {
    const denied = await mocks.handler!(
      new Request("https://unit.invalid", {
        method: "POST",
        headers: { Origin: "https://attacker.invalid", "Content-Type": "application/json" },
        body: JSON.stringify(identity),
      }),
    );
    expect(denied.status).toBe(403);
    expect(businessRpcCalls()).toHaveLength(0);
    const preflight = await mocks.handler!(
      new Request("https://unit.invalid", {
        method: "OPTIONS",
        headers: { Origin: "https://attacker.invalid" },
      }),
    );
    expect(preflight.status).toBe(403);
  });

  it("returns the same neutral 202 without awaiting the bounded internal wakeup", async () => {
    enableWakeup();
    let finish: ((response: Response) => void) | undefined;
    mocks.fetch.mockImplementationOnce(
      () =>
        new Promise<Response>((resolve) => {
          finish = resolve;
        }),
    );
    const response = await startRequest();
    const body = await response.json();
    expect(response.status).toBe(202);
    expect(Object.keys(body)).toEqual(["challenge"]);
    expect(mocks.waitUntil).toHaveBeenCalledOnce();
    expect(mocks.fetch).toHaveBeenCalledOnce();
    const [url, options] = mocks.fetch.mock.calls[0];
    expect(url).toBe("https://synthetic.invalid/functions/v1/eva-patient-first-access-otp-worker");
    expect(options.headers).toEqual({
      Authorization: "Bearer synthetic-service-only",
      apikey: "synthetic-service-only",
      "Content-Type": "application/json",
    });
    expect(JSON.parse(options.body)).toEqual({
      purpose: "PATIENT_SELF_REGISTRATION",
      challenge_id: mocks.rpc.mock.calls[0][1].p_challenge_id,
    });
    expect(options.signal).toBeInstanceOf(AbortSignal);
    expect(options.signal.aborted).toBe(false);
    expect(JSON.stringify(body)).not.toMatch(
      /synthetic-service-only|Pessoa|52998224725|5541999998888/i,
    );
    expect(JSON.stringify(JSON.parse(options.body))).not.toMatch(
      /phone|fullName|otp|secret|token/i,
    );
    finish!(new Response("{}"));
    await mocks.waitUntil.mock.calls[0][0];
  });

  it.each(["UNAVAILABLE", "REJECTED", "error", "invalid-id"])(
    "never schedules a wakeup for %s",
    async (outcome) => {
      enableWakeup();
      mocks.rpc.mockResolvedValueOnce({
        data: { outcome: outcome === "invalid-id" ? "ACCEPTED" : outcome, challenge_id: "invalid" },
        error: outcome === "error" ? { message: "synthetic" } : null,
      });
      expect((await startRequest()).status).toBe(202);
      expect(mocks.waitUntil).not.toHaveBeenCalled();
      expect(mocks.fetch).not.toHaveBeenCalled();
    },
  );

  it("does not wake the worker when an initial request reuses an existing active challenge", async () => {
    enableWakeup();
    mocks.rpc.mockResolvedValueOnce({
      data: { outcome: "ACCEPTED", challenge_id: "11111111-1111-4111-8111-111111111111" },
      error: null,
    });
    expect((await startRequest()).status).toBe(202);
    expect(mocks.waitUntil).not.toHaveBeenCalled();
    expect(mocks.fetch).not.toHaveBeenCalled();
  });

  it("wakes once for an explicitly accepted resend and not for its rejected duplicate", async () => {
    enableWakeup();
    const challengeId = "11111111-1111-4111-8111-111111111111";
    const challenge = await signChallenge(
      challengeId,
      mocks.env.EVA_PATIENT_SELF_REGISTRATION_CHALLENGE_SECRET,
    );
    mocks.rpc
      .mockResolvedValueOnce({
        data: { outcome: "ACCEPTED", challenge_id: challengeId, resend: true },
        error: null,
      })
      .mockResolvedValueOnce({ data: { outcome: "UNAVAILABLE" }, error: null });
    const accepted = await startRequest({ ...identity, challenge, resend: true });
    const duplicate = await startRequest({ ...identity, challenge, resend: true });
    expect(accepted.status).toBe(202);
    expect(duplicate.status).toBe(202);
    expect(mocks.waitUntil).toHaveBeenCalledOnce();
    expect(mocks.fetch).toHaveBeenCalledOnce();
    await mocks.waitUntil.mock.calls[0][0];
  });

  it.each(["delivery-off", "runtime-unavailable", "runtime-throws", "network-failed"])(
    "keeps the persisted challenge and neutral envelope when wakeup is %s",
    async (condition) => {
      enableWakeup();
      if (condition === "delivery-off")
        mocks.env.EVA_PATIENT_SELF_REGISTRATION_OTP_DELIVERY_ENABLED = "false";
      if (condition === "runtime-unavailable") vi.stubGlobal("EdgeRuntime", undefined);
      if (condition === "runtime-throws")
        mocks.waitUntil.mockImplementationOnce(() => {
          throw new Error("synthetic runtime failure");
        });
      if (condition === "network-failed")
        mocks.fetch.mockRejectedValueOnce(new Error("synthetic network failure"));
      try {
        const response = await startRequest();
        const body = await response.json();
        expect(response.status).toBe(202);
        expect(Object.keys(body)).toEqual(["challenge"]);
        expect(
          await validSignedChallenge(
            body.challenge,
            mocks.env.EVA_PATIENT_SELF_REGISTRATION_CHALLENGE_SECRET,
          ),
        ).toBe(mocks.rpc.mock.calls[0][1].p_challenge_id);
        expect(businessRpcCalls()).toHaveLength(1);
        if (condition === "network-failed") await mocks.waitUntil.mock.calls[0][0];
        else expect(mocks.fetch).not.toHaveBeenCalled();
      } finally {
        vi.stubGlobal("EdgeRuntime", { waitUntil: mocks.waitUntil });
      }
    },
  );
});

function enableWakeup() {
  mocks.env.EVA_PATIENT_SELF_REGISTRATION_OTP_DELIVERY_ENABLED = "true";
  mocks.env.SUPABASE_URL = "https://synthetic.invalid";
  mocks.env.SUPABASE_SERVICE_ROLE_KEY = "synthetic-service-only";
}

function startRequest(body: Record<string, unknown> = identity) {
  return mocks.handler!(
    new Request("https://unit.invalid", {
      method: "POST",
      headers: { ...validOrigin, "Content-Type": "application/json" },
      body: JSON.stringify(body),
    }),
  );
}

function argsChallengeId(args: Record<string, unknown>) {
  return args.p_challenge_id;
}
