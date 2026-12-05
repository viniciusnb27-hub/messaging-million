import { afterAll, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";
import {
  keyedDigest,
  signChallenge,
  validSignedChallenge,
} from "../../supabase/functions/_shared/patient-self-registration.ts";

type Handler = (request: Request) => Promise<Response>;
const mocks = vi.hoisted(() => ({
  handlers: [] as Handler[],
  rpc: vi.fn(),
  createUser: vi.fn(),
  updateUserById: vi.fn(),
  getUserById: vi.fn(),
  signInWithOtp: vi.fn(),
  requireInternal: vi.fn(),
  env: {} as Record<string, string>,
}));

vi.mock("../../supabase/functions/_shared/request-security.ts", () => ({
  createServiceClient: () => ({
    rpc: mocks.rpc,
    auth: {
      admin: {
        createUser: mocks.createUser,
        updateUserById: mocks.updateUserById,
        getUserById: mocks.getUserById,
      },
      signInWithOtp: mocks.signInWithOtp,
    },
  }),
  requireInternalOrServiceRoleRequest: mocks.requireInternal,
}));

const challengeId = "11111111-1111-4111-8111-111111111111";
const acceptedChallengeId = "33333333-3333-4333-8333-333333333333";
const userId = "22222222-2222-4222-8222-222222222222";
const nativeSessionId = "44444444-4444-4444-8444-444444444444";
const identity = {
  fullName: "Pessoa Exemplo",
  cpf: "52998224725",
  phone: "41999998888",
  consentVersion: "portal-patient-registration-v1",
  consentAccepted: true,
};
const hashes = {
  registrationTokenHash: "a".repeat(64),
  browserHash: "b".repeat(64),
  ipHash: "c".repeat(64),
};
const origin = "https://app.mobimedical.com.br";
const authHeaders = {
  Origin: origin,
  "Content-Type": "application/json",
  "x-eva-patient-native-registration": "true",
  Authorization: "Bearer synthetic-service-only",
  apikey: "synthetic-service-only",
};
const identitySecret = "i".repeat(48);
const challengeSecret = "c".repeat(48);

// A refused step also stores its reason (registration_attempt_log, best
// effort); every other call is a business RPC.
const businessRpcCalls = () =>
  mocks.rpc.mock.calls.filter(
    ([, args]) =>
      (args as { p_action?: unknown } | undefined)?.p_action !== "registration_attempt_log",
  );

beforeAll(async () => {
  vi.stubGlobal("Deno", {
    serve: (handler: Handler) => mocks.handlers.push(handler),
    env: { get: (name: string) => mocks.env[name] },
  });
  await import("../../supabase/functions/eva-patient-self-registration-start/index.ts");
  await import("../../supabase/functions/eva-patient-self-registration-complete/index.ts");
});

afterAll(() => vi.unstubAllGlobals());

beforeEach(() => {
  vi.clearAllMocks();
  mocks.rpc.mockReset();
  mocks.createUser.mockReset();
  mocks.updateUserById.mockReset();
  mocks.signInWithOtp.mockReset();
  mocks.requireInternal.mockReset();
  mocks.env = {
    EVA_PATIENT_SELF_REGISTRATION_ENABLED: "true",
    EVA_PATIENT_AUTH_ENABLED: "true",
    EVA_PATIENT_SELF_REGISTRATION_CHALLENGE_SECRET: challengeSecret,
    EVA_PATIENT_SELF_REGISTRATION_IDENTITY_HMAC_SECRET: identitySecret,
  };
  mocks.rpc.mockImplementation(async (_name: string, args: Record<string, unknown>) => {
    const payload = args.p_payload as Record<string, unknown>;
    if (args.p_action === "registration_reserve")
      return {
        data: {
          accepted: true,
          challenge_id: acceptedChallengeId,
          user_id: null,
          rebind: false,
          send: true,
        },
        error: null,
      };
    if (args.p_action === "registration_bind_pending")
      return { data: { completed: true, send: true }, error: null };
    if (args.p_action === "registration_complete")
      return {
        data: { completed: true, unlocked_until: new Date(Date.now() + 60_000).toISOString() },
        error: null,
      };
    throw new Error(`unexpected action: ${String(payload)}`);
  });
  mocks.createUser.mockImplementation(async () => {
    return { data: { user: { id: userId } }, error: null };
  });
  mocks.updateUserById.mockImplementation(async (id: string) => ({
    data: { user: { id } },
    error: null,
  }));
  mocks.signInWithOtp.mockResolvedValue({ error: null });
  mocks.getUserById.mockImplementation(async (id: string) => ({
    data: { user: { id, phone: "5541999998888", phone_confirmed_at: new Date().toISOString() } },
    error: null,
  }));
  mocks.requireInternal.mockResolvedValue(undefined);
});

function submit(handlerIndex: number, body: Record<string, unknown>, headers = authHeaders) {
  return mocks.handlers[handlerIndex](
    new Request("https://unit.invalid", {
      method: "POST",
      headers,
      body: JSON.stringify(body),
    }),
  );
}

async function nativeChallenge(id = challengeId) {
  return await signChallenge(id, challengeSecret);
}

describe("patient native registration Edge handlers", () => {
  it("reserves and binds a provisional phone-unconfirmed user before a budgeted SMS, signing SQL's accepted challenge", async () => {
    const order: string[] = [];
    mocks.rpc.mockImplementation(async (_name: string, args: Record<string, unknown>) => {
      order.push(String(args.p_action));
      if (args.p_action === "registration_reserve")
        return {
          data: {
            accepted: true,
            challenge_id: acceptedChallengeId,
            user_id: null,
            rebind: false,
            send: true,
          },
          error: null,
        };
      return { data: { completed: true, send: true }, error: null };
    });
    mocks.createUser.mockImplementation(async (input: Record<string, unknown>) => {
      order.push("create_user");
      expect(input).toEqual({
        phone: "+5541999998888",
        phone_confirm: false,
        user_metadata: { full_name: identity.fullName },
        app_metadata: {
          eva_patient_self_registration_challenge_id: acceptedChallengeId,
          eva_patient_native_registration: true,
        },
      });
      return { data: { user: { id: userId } }, error: null };
    });
    mocks.signInWithOtp.mockImplementation(async (input: Record<string, unknown>) => {
      order.push("send_otp");
      expect(input).toEqual({
        phone: "+5541999998888",
        options: { shouldCreateUser: false, channel: "sms" },
      });
      return { error: null };
    });

    const response = await submit(0, { ...identity, ...hashes });
    const result = await response.json();
    expect(response.status).toBe(202);
    expect(Object.keys(result)).toEqual(["challenge"]);
    expect(
      await (
        await import("../../supabase/functions/_shared/patient-self-registration.ts")
      ).validSignedChallenge(result.challenge, challengeSecret),
    ).toBe(acceptedChallengeId);
    expect(order).toEqual([
      "registration_reserve",
      "create_user",
      "registration_bind_pending",
      "send_otp",
    ]);
    expect(mocks.rpc.mock.calls[0][0]).toBe("eva_patient_auth_command");
    expect(mocks.rpc.mock.calls[0][1]).toMatchObject({
      p_action: "registration_reserve",
      p_payload: {
        challenge_id: expect.any(String),
        challenge_sha256: expect.stringMatching(/^[0-9a-f]{64}$/),
        full_name: identity.fullName,
        cpf_digits: "52998224725",
        phone: "5541999998888",
        consent_version: identity.consentVersion,
        cpf_key_hash: await keyedDigest(identitySecret, "cpf", "52998224725"),
        phone_key_hash: await keyedDigest(identitySecret, "phone", "5541999998888"),
        ip_hash: hashes.ipHash,
        token_hash: hashes.registrationTokenHash,
        browser_hash: hashes.browserHash,
        resend: false,
      },
    });
    expect(mocks.rpc.mock.calls[1][1]).toMatchObject({
      p_action: "registration_bind_pending",
      p_payload: {
        challenge_id: acceptedChallengeId,
        token_hash: hashes.registrationTokenHash,
        browser_hash: hashes.browserHash,
        user_id: userId,
      },
    });
    expect(mocks.requireInternal).toHaveBeenCalledOnce();
    expect(JSON.stringify(result)).not.toMatch(
      /52998224725|5541999998888|access_token|refresh_token/i,
    );
    expect(mocks.rpc.mock.calls.map(([_, args]) => args.p_payload as object)).toHaveLength(2);
  });

  it("rebinds only the pending user returned by reserve and never creates another user", async () => {
    mocks.rpc
      .mockResolvedValueOnce({
        data: {
          accepted: true,
          challenge_id: acceptedChallengeId,
          user_id: userId,
          rebind: true,
          send: false,
        },
        error: null,
      })
      .mockResolvedValueOnce({ data: { completed: true, send: false }, error: null });
    const response = await submit(0, { ...identity, ...hashes });
    expect(response.status).toBe(202);
    expect(mocks.createUser).not.toHaveBeenCalled();
    expect(mocks.updateUserById).toHaveBeenCalledWith(userId, {
      app_metadata: {
        eva_patient_self_registration_challenge_id: acceptedChallengeId,
        eva_patient_native_registration: true,
      },
    });
    expect(mocks.signInWithOtp).not.toHaveBeenCalled();
    expect(mocks.rpc.mock.calls[1][1]).toMatchObject({
      p_action: "registration_bind_pending",
      p_payload: { user_id: userId },
    });
  });

  it.each(["rejected_reservation", "create_failed", "bind_failed", "send_false"])(
    "fails closed and never sends outside the accepted bound budget: %s",
    async (scenario) => {
      if (scenario === "rejected_reservation")
        mocks.rpc.mockResolvedValueOnce({ data: { accepted: false }, error: null });
      if (scenario === "create_failed")
        mocks.createUser.mockResolvedValueOnce({
          data: { user: null },
          error: { message: "failed" },
        });
      if (scenario === "bind_failed")
        mocks.rpc
          .mockResolvedValueOnce({
            data: { accepted: true, challenge_id: acceptedChallengeId, send: true },
            error: null,
          })
          .mockResolvedValueOnce({ data: {}, error: { message: "failed" } });
      if (scenario === "send_false")
        mocks.rpc
          .mockResolvedValueOnce({
            data: { accepted: true, challenge_id: acceptedChallengeId, send: false },
            error: null,
          })
          .mockResolvedValueOnce({ data: { completed: true, send: false }, error: null });
      const response = await submit(0, { ...identity, ...hashes });
      expect(response.status).toBe(202);
      expect(mocks.signInWithOtp).not.toHaveBeenCalled();
      if (scenario === "rejected_reservation") expect(mocks.createUser).not.toHaveBeenCalled();
      if (scenario === "create_failed") expect(businessRpcCalls()).toHaveLength(1);
    },
  );

  it("does not enter native mode without internal authorization and both explicit flags", async () => {
    const noMarker = await submit(0, identity, {
      Origin: origin,
      "Content-Type": "application/json",
    });
    expect(noMarker.status).toBe(202);
    expect(businessRpcCalls()).toHaveLength(1);
    expect(mocks.requireInternal).not.toHaveBeenCalled();

    vi.clearAllMocks();
    mocks.env.EVA_PATIENT_AUTH_ENABLED = "false";
    const disabled = await submit(0, { ...identity, ...hashes });
    expect(disabled.status).toBe(202);
    expect(mocks.requireInternal).not.toHaveBeenCalled();
    expect(businessRpcCalls()).toHaveLength(0);

    vi.clearAllMocks();
    mocks.env.EVA_PATIENT_AUTH_ENABLED = "true";
    mocks.requireInternal.mockRejectedValueOnce(new Error("synthetic authorization failure"));
    const unauthorized = await submit(0, { ...identity, ...hashes });
    expect(unauthorized.status).toBe(202);
    expect(mocks.requireInternal).toHaveBeenCalledOnce();
    expect(businessRpcCalls()).toHaveLength(0);
    expect(mocks.createUser).not.toHaveBeenCalled();
  });

  it("completes only via the atomic session/device RPC and returns its bounded unlock receipt", async () => {
    const challenge = await nativeChallenge();
    const until = new Date(Date.now() + 60_000).toISOString();
    const ciphertext = `v1.${"x".repeat(6_000)}`;
    mocks.rpc.mockResolvedValueOnce({
      data: { completed: true, unlocked_until: until },
      error: null,
    });
    const response = await submit(1, {
      fullName: identity.fullName,
      cpf: identity.cpf,
      phone: identity.phone,
      consentVersion: identity.consentVersion,
      challenge,
      registrationTokenHash: hashes.registrationTokenHash,
      browserHash: hashes.browserHash,
      lease: "55555555-5555-4555-8555-555555555555",
      userId,
      nativeSessionId,
      deviceHash: "d".repeat(64),
      previousDeviceHash: "",
      proofHash: "e".repeat(64),
      ciphertext,
    });
    expect(businessRpcCalls()).toHaveLength(1);
    expect(response.status).toBe(200);
    expect(await response.json()).toEqual({ completed: true, unlocked_until: until });
    expect(businessRpcCalls()).toHaveLength(1);
    expect(mocks.rpc.mock.calls[0][1]).toMatchObject({
      p_action: "registration_complete",
      p_payload: {
        challenge_id: challengeId,
        challenge_sha256: expect.stringMatching(/^[0-9a-f]{64}$/),
        token_hash: hashes.registrationTokenHash,
        browser_hash: hashes.browserHash,
        lease: "55555555-5555-4555-8555-555555555555",
        user_id: userId,
        native_session_id: nativeSessionId,
        device_hash: "d".repeat(64),
        previous_device_hash: "",
        proof_hash: "e".repeat(64),
        ciphertext,
        cpf_digits: "52998224725",
        cpf_key_hash: await keyedDigest(identitySecret, "cpf", "52998224725"),
        phone_key_hash: await keyedDigest(identitySecret, "phone", "5541999998888"),
      },
    });
  });

  it.each([
    { completed: false, unlocked_until: new Date(Date.now() + 60_000).toISOString() },
    { completed: true, unlocked_until: new Date(Date.now() - 1_000).toISOString() },
    { completed: true, unlocked_until: new Date(Date.now() + 21 * 60_000).toISOString() },
  ])("does not report success for an uncompleted or invalid unlock receipt", async (result) => {
    mocks.rpc.mockResolvedValueOnce({ data: result, error: null });
    const response = await submit(1, completeBody(await nativeChallenge()));
    expect(response.status).toBe(202);
    expect(await response.json()).toEqual({ accepted: true });
  });

  it.each([
    { phone: "5541999998888", phone_confirmed_at: null },
    { phone: "", phone_confirmed_at: new Date().toISOString() },
    { phone: "5541988887777", phone_confirmed_at: new Date().toISOString() },
  ])("never completes an account whose Auth phone is not this confirmed number", async (user) => {
    mocks.getUserById.mockResolvedValueOnce({
      data: { user: { id: userId, ...user } },
      error: null,
    });
    const response = await submit(1, completeBody(await nativeChallenge()));
    expect(response.status).toBe(202);
    expect(await response.json()).toEqual({ accepted: true });
    expect(businessRpcCalls()).toHaveLength(0);
  });

  it("rejects plaintext OTP, bearer material and malformed session/device hashes before RPC", async () => {
    const challenge = await nativeChallenge();
    const response = await submit(1, {
      ...completeBody(challenge),
      otp: "123456",
      accessToken: "must-not-enter-edge",
    });
    expect(response.status).toBe(202);
    expect(businessRpcCalls()).toHaveLength(0);

    const malformed = await submit(1, {
      ...completeBody(challenge),
      previousDeviceHash: "not-a-hash",
    });
    expect(malformed.status).toBe(202);
    expect(businessRpcCalls()).toHaveLength(0);
  });
});

function completeBody(challenge: string | null) {
  return {
    fullName: identity.fullName,
    cpf: identity.cpf,
    phone: identity.phone,
    consentVersion: identity.consentVersion,
    challenge,
    registrationTokenHash: hashes.registrationTokenHash,
    browserHash: hashes.browserHash,
    lease: "55555555-5555-4555-8555-555555555555",
    userId,
    nativeSessionId,
    deviceHash: "d".repeat(64),
    previousDeviceHash: "",
    proofHash: "e".repeat(64),
    ciphertext: "v1.synthetic-sealed-payload",
  };
}

describe("patient registration decoy reasons", () => {
  const decoyReasons = (spy: { mock: { calls: unknown[][] } }) =>
    spy.mock.calls
      .map(([line]) => (typeof line === "string" ? JSON.parse(line) : null))
      .filter((entry) => entry?.event === "patient_registration_decoy");

  it.each([
    ["the flag is off", { EVA_PATIENT_SELF_REGISTRATION_ENABLED: "false" }, {}, "disabled"],
    ["the phone has no 9", {}, { phone: "4199998888" }, "identity_phone_len_10"],
    ["the CPF is invalid", {}, { cpf: "52998224700" }, "identity_cpf"],
    ["the BFF hashes are missing", {}, { ipHash: "x" }, "ip_hash"],
  ])(
    "logs why start answered the decoy when %s, without any patient data",
    async (_label, env, override, reason) => {
      mocks.env = { ...mocks.env, ...env };
      const log = vi.spyOn(console, "log").mockImplementation(() => undefined);
      const response = await submit(0, { ...identity, ...hashes, ...override });
      expect(response.status).toBe(202);
      expect(businessRpcCalls()).toHaveLength(0);
      expect(decoyReasons(log)).toEqual([
        { event: "patient_registration_decoy", step: "start", reason },
      ]);
      const logged = JSON.stringify(log.mock.calls);
      for (const secret of ["52998224", "99998888", "Pessoa", "a".repeat(64)])
        expect(logged).not.toContain(secret);
      log.mockRestore();
    },
  );

  it("logs a rejected service credential instead of failing silently", async () => {
    mocks.requireInternal.mockRejectedValueOnce(
      Object.assign(new Error("Credencial interna inválida."), {
        code: "unauthorized_internal_request",
      }),
    );
    const log = vi.spyOn(console, "log").mockImplementation(() => undefined);
    expect((await submit(0, { ...identity, ...hashes })).status).toBe(202);
    expect(decoyReasons(log)).toEqual([
      {
        event: "patient_registration_decoy",
        step: "start",
        reason: "exception_unauthorized_internal_request",
      },
    ]);
    log.mockRestore();
  });

  it("logs the database refusal of the reservation", async () => {
    mocks.rpc.mockResolvedValueOnce({
      data: { accepted: false, reason: "rate_limited" },
      error: null,
    });
    const log = vi.spyOn(console, "log").mockImplementation(() => undefined);
    expect((await submit(0, { ...identity, ...hashes })).status).toBe(202);
    expect(decoyReasons(log).map((entry) => entry.reason)).toEqual([
      "reserve_refused_rate_limited",
    ]);
    log.mockRestore();
  });

  it.each(["phone_has_account", "cpf_has_account"])(
    "tells only the BFF that the data already has an account (%s) and stores the reason",
    async (reason) => {
      mocks.rpc.mockImplementation(async (_name: string, args: Record<string, unknown>) =>
        // registration_reserve keeps its plain {} refusal; the read-only
        // registration_refusal_reason says why.
        args.p_action === "registration_refusal_reason"
          ? { data: { reason }, error: null }
          : { data: {}, error: null },
      );
      vi.spyOn(console, "log").mockImplementation(() => undefined);
      const response = await submit(0, { ...identity, ...hashes });
      expect(response.status).toBe(202);
      const body = await response.json();
      expect(body).toEqual({ challenge: expect.any(String), existingAccount: true });
      expect(await validSignedChallenge(body.challenge, challengeSecret)).not.toBeNull();
      expect(mocks.createUser).not.toHaveBeenCalled();
      expect(mocks.signInWithOtp).not.toHaveBeenCalled();
      await vi.waitFor(() =>
        expect(mocks.rpc).toHaveBeenCalledWith("eva_patient_auth_command", {
          p_action: "registration_attempt_log",
          p_payload: { step: "start", reason: `reserve_refused_${reason}` },
        }),
      );
    },
  );

  it("echoes the patient's challenge on a resend for data that already has an account", async () => {
    mocks.rpc.mockImplementation(async (_name: string, args: Record<string, unknown>) =>
      args.p_action === "registration_refusal_reason"
        ? { data: { reason: "phone_has_account" }, error: null }
        : { data: {}, error: null },
    );
    vi.spyOn(console, "log").mockImplementation(() => undefined);
    const challenge = await nativeChallenge();
    const response = await submit(0, { ...identity, ...hashes, challenge, resend: true });
    expect(await response.json()).toEqual({ challenge, existingAccount: true });
  });

  it("keeps every other refusal neutral, for the BFF too", async () => {
    mocks.rpc.mockImplementation(async (_name: string, args: Record<string, unknown>) =>
      args.p_action === "registration_refusal_reason"
        ? { data: { reason: "rate_limited" }, error: null }
        : { data: {}, error: null },
    );
    vi.spyOn(console, "log").mockImplementation(() => undefined);
    const body = await (await submit(0, { ...identity, ...hashes })).json();
    expect(Object.keys(body)).toEqual(["challenge"]);
  });

  it("stores the reason of a refused completion", async () => {
    mocks.rpc.mockResolvedValue({ data: { completed: false }, error: null });
    vi.spyOn(console, "log").mockImplementation(() => undefined);
    await submit(1, { ...identity, challenge: await nativeChallenge(), ...hashes });
    await vi.waitFor(() =>
      expect(mocks.rpc).toHaveBeenCalledWith("eva_patient_auth_command", {
        p_action: "registration_attempt_log",
        p_payload: { step: "complete", reason: expect.stringMatching(/^[a-z0-9_]+$/) },
      }),
    );
  });
});
