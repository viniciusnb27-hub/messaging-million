import { afterAll, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";
import {
  keyedDigest,
  signChallenge,
} from "../../supabase/functions/_shared/patient-self-registration.ts";

type Handler = (request: Request) => Promise<Response>;
const mocks = vi.hoisted(() => ({
  handler: null as Handler | null,
  rpc: vi.fn(),
  createUser: vi.fn(),
  env: {} as Record<string, string>,
}));

vi.mock("../../supabase/functions/_shared/request-security.ts", () => ({
  createServiceClient: () => ({
    rpc: mocks.rpc,
    auth: { admin: { createUser: mocks.createUser } },
  }),
}));

// The refusal log (registration_attempt_log) is a best-effort RPC fired in the
// background on a neutral answer; the assertions below count the flow's own calls.
const flowCalls = () =>
  mocks.rpc.mock.calls.filter(
    ([, args]) =>
      (args as { p_action?: string } | undefined)?.p_action !== "registration_attempt_log",
  );

const challengeId = "11111111-1111-4111-8111-111111111111";
const userId = "22222222-2222-4222-8222-222222222222";
const identity = {
  fullName: "Pessoa Exemplo",
  cpf: "52998224725",
  phone: "41999998888",
  consentVersion: "portal-patient-registration-v1",
};
const origin = "https://app.mobimedical.com.br";
const TEST_PASSWORD = ["senha", "de", "teste", "123"].join("-");

async function requestBody(overrides: Record<string, unknown> = {}) {
  const challenge = await signChallenge(
    challengeId,
    mocks.env.EVA_PATIENT_SELF_REGISTRATION_CHALLENGE_SECRET,
  );
  return {
    ...identity,
    challenge,
    otp: "123456",
    password: TEST_PASSWORD,
    ...overrides,
  };
}

beforeAll(async () => {
  vi.stubGlobal("Deno", {
    serve: (handler: Handler) => {
      mocks.handler = handler;
    },
    env: { get: (name: string) => mocks.env[name] },
  });
  await import("../../supabase/functions/eva-patient-self-registration-complete/index.ts");
});
afterAll(() => vi.unstubAllGlobals());
beforeEach(() => {
  vi.clearAllMocks();
  mocks.env = {
    EVA_PATIENT_SELF_REGISTRATION_ENABLED: "true",
    EVA_PATIENT_SELF_REGISTRATION_CHALLENGE_SECRET: "c".repeat(48),
    EVA_PATIENT_SELF_REGISTRATION_IDENTITY_HMAC_SECRET: "i".repeat(48),
  };
  mocks.rpc.mockImplementation(async (name: string) => {
    if (name === "eva_patient_self_registration_verify")
      return { data: { outcome: "READY" }, error: null };
    if (name === "eva_patient_self_registration_find_auth_user")
      return {
        data: { outcome: "ACCEPTED", full_name: identity.fullName, phone: "5541999998888" },
        error: null,
      };
    if (name === "eva_patient_self_registration_bind_account")
      return { data: { outcome: "COMPLETED" }, error: null };
    return { data: null, error: { message: "unexpected_rpc" } };
  });
  mocks.createUser.mockResolvedValue({ data: { user: { id: userId } }, error: null });
});

async function submit(overrides: Record<string, unknown> = {}) {
  return mocks.handler!(
    new Request("https://unit.invalid", {
      method: "POST",
      headers: { Origin: origin, "Content-Type": "application/json" },
      body: JSON.stringify(await requestBody(overrides)),
    }),
  );
}

describe("patient self-registration completion", () => {
  it("creates only a phone-confirmed Auth account after OTP verification and binds it once", async () => {
    const response = await submit();
    expect(response.status).toBe(200);
    expect(await response.json()).toEqual({ completed: true });
    expect(mocks.rpc.mock.calls.map(([name]) => name)).toEqual([
      "eva_patient_self_registration_verify",
      "eva_patient_self_registration_find_auth_user",
      "eva_patient_self_registration_bind_account",
    ]);
    expect(mocks.createUser).toHaveBeenCalledOnce();
    expect(mocks.createUser).toHaveBeenCalledWith({
      phone: "+5541999998888",
      phone_confirm: true,
      password: TEST_PASSWORD,
      user_metadata: { full_name: identity.fullName },
      app_metadata: { eva_patient_self_registration_challenge_id: challengeId },
    });
    expect(mocks.rpc.mock.calls[0][1]).toMatchObject({
      p_challenge_id: challengeId,
      p_challenge_sha256: expect.stringMatching(/^[0-9a-f]{64}$/),
      p_otp_sha256: await keyedDigest(
        mocks.env.EVA_PATIENT_SELF_REGISTRATION_IDENTITY_HMAC_SECRET,
        "otp",
        `${challengeId}:123456`,
      ),
      p_cpf_key_hash: expect.stringMatching(/^[0-9a-f]{64}$/),
      p_phone_key_hash: expect.stringMatching(/^[0-9a-f]{64}$/),
    });
    expect(mocks.rpc.mock.calls[1][1]).toEqual({
      p_challenge_id: challengeId,
      p_phone_key_hash: expect.stringMatching(/^[0-9a-f]{64}$/),
      p_cpf_digits: "52998224725",
      p_cpf_key_hash: expect.stringMatching(/^[0-9a-f]{64}$/),
    });
    expect(mocks.rpc.mock.calls[2][1]).toMatchObject({
      p_challenge_id: challengeId,
      p_user_id: userId,
      p_cpf_digits: "52998224725",
      p_cpf_key_hash: expect.stringMatching(/^[0-9a-f]{64}$/),
      p_phone_key_hash: expect.stringMatching(/^[0-9a-f]{64}$/),
    });
  });

  it("never mutates or claims an existing Auth account whose marker does not match", async () => {
    mocks.rpc.mockImplementation(async (name: string) => {
      if (name === "eva_patient_self_registration_verify")
        return { data: { outcome: "READY" }, error: null };
      if (name === "eva_patient_self_registration_find_auth_user")
        return { data: { outcome: "UNAVAILABLE" }, error: null };
      return { data: { outcome: "COMPLETED" }, error: null };
    });
    const response = await submit();
    expect(response.status).toBe(202);
    expect(await response.json()).toEqual({ accepted: true });
    expect(mocks.createUser).not.toHaveBeenCalled();
    expect(flowCalls()).toHaveLength(2);
  });

  it("resumes only a partial user carrying the exact challenge marker and phone", async () => {
    mocks.rpc.mockImplementation(async (name: string) => {
      if (name === "eva_patient_self_registration_verify")
        return { data: { outcome: "READY" }, error: null };
      if (name === "eva_patient_self_registration_find_auth_user")
        return {
          data: {
            outcome: "COMPLETED",
            user_id: userId,
            full_name: identity.fullName,
            phone: "5541999998888",
          },
          error: null,
        };
      return { data: { outcome: "COMPLETED" }, error: null };
    });
    const response = await submit();
    expect(response.status).toBe(200);
    expect(mocks.createUser).not.toHaveBeenCalled();
    expect(mocks.rpc).toHaveBeenCalledWith(
      "eva_patient_self_registration_bind_account",
      expect.objectContaining({ p_user_id: userId }),
    );
  });

  it("verifies the same-challenge Auth marker again before acknowledging a completed retry", async () => {
    mocks.rpc.mockImplementation(async (name: string) => {
      if (name === "eva_patient_self_registration_verify")
        return { data: { outcome: "COMPLETED", user_id: userId }, error: null };
      if (name === "eva_patient_self_registration_find_auth_user")
        return { data: { outcome: "COMPLETED", user_id: userId }, error: null };
      return { data: { outcome: "COMPLETED" }, error: null };
    });
    const response = await submit();
    expect(response.status).toBe(200);
    expect(await response.json()).toEqual({ completed: true });
    expect(mocks.rpc.mock.calls.map(([name]) => name)).toEqual([
      "eva_patient_self_registration_verify",
      "eva_patient_self_registration_find_auth_user",
    ]);
    expect(mocks.createUser).not.toHaveBeenCalled();
  });

  it("does not report completion if Auth create fails and no same-challenge user can be reconciled", async () => {
    let finds = 0;
    mocks.rpc.mockImplementation(async (name: string) => {
      if (name === "eva_patient_self_registration_verify")
        return { data: { outcome: "READY" }, error: null };
      if (name === "eva_patient_self_registration_find_auth_user") {
        finds += 1;
        return {
          data:
            finds === 1
              ? { outcome: "ACCEPTED", full_name: identity.fullName, phone: "5541999998888" }
              : { outcome: "UNAVAILABLE" },
          error: null,
        };
      }
      return { data: { outcome: "COMPLETED" }, error: null };
    });
    mocks.createUser.mockResolvedValue({
      data: { user: null },
      error: { message: "duplicate phone" },
    });
    const response = await submit();
    expect(response.status).toBe(202);
    expect(await response.json()).toEqual({ accepted: true });
    expect(mocks.createUser).toHaveBeenCalledOnce();
    expect(flowCalls()).toHaveLength(3);
  });

  it("keeps invalid OTP, disabled feature and invalid challenge neutral without creating an account", async () => {
    mocks.rpc.mockResolvedValueOnce({ data: { outcome: "UNAVAILABLE" }, error: null });
    const badOtp = await submit();
    expect(badOtp.status).toBe(202);
    expect(mocks.createUser).not.toHaveBeenCalled();

    vi.clearAllMocks();
    mocks.env.EVA_PATIENT_SELF_REGISTRATION_ENABLED = "false";
    const disabled = await submit();
    expect(disabled.status).toBe(202);
    expect(flowCalls()).toEqual([]);
    expect(mocks.createUser).not.toHaveBeenCalled();

    mocks.env.EVA_PATIENT_SELF_REGISTRATION_ENABLED = "true";
    const forged = await submit({ challenge: `${challengeId}.forged` });
    expect(forged.status).toBe(202);
    expect(flowCalls()).toEqual([]);
  });

  it("does not expose identity fields in responses", async () => {
    const response = await submit();
    const text = await response.text();
    expect(text).not.toContain("52998224725");
    expect(text).not.toContain("5541999998888");
    expect(text).not.toContain("Pessoa Exemplo");
  });
});
