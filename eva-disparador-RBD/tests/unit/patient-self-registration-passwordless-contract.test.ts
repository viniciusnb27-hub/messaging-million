import { afterAll, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";
import { createPatientAuthResponse } from "@/lib/patient-auth-server";
import { signChallenge } from "../../supabase/functions/_shared/patient-self-registration.ts";

type Handler = (request: Request) => Promise<Response>;
const mocks = vi.hoisted(() => ({
  handler: null as Handler | null,
  env: {} as Record<string, string | undefined>,
  rpc: vi.fn(),
  createUser: vi.fn(),
}));

vi.mock("../../supabase/functions/_shared/request-security.ts", () => ({
  createServiceClient: () => ({
    rpc: mocks.rpc,
    auth: { admin: { createUser: mocks.createUser } },
  }),
  requireInternalOrServiceRoleRequest: async (request: Request) => {
    const runtime = (
      globalThis as typeof globalThis & {
        Deno?: { env: { get: (name: string) => string | undefined } };
      }
    ).Deno;
    const expected = runtime?.env.get("SUPABASE_SERVICE_ROLE_KEY");
    const bearer = request.headers
      .get("authorization")
      ?.match(/^Bearer\s+(.+)$/i)?.[1]
      ?.trim();
    const apiKey = request.headers.get("apikey")?.trim();
    if (!expected || (bearer !== expected && apiKey !== expected))
      throw new Error("synthetic_internal_auth_denied");
  },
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

const ORIGIN = "https://app.mobimedical.com.br";
const SUPABASE_URL = "https://synthetic-project.supabase.co";
const SERVICE_KEY = "synthetic-service-role-key";
const PUBLIC_KEY = "synthetic-publishable-key";
const CHALLENGE_SECRET = "c".repeat(48);
const IDENTITY_SECRET = "i".repeat(48);
const challengeId = "11111111-1111-4111-8111-111111111111";
const userId = "22222222-2222-4222-8222-222222222222";
const identity = {
  fullName: "Pessoa Sintética",
  cpf: "52998224725",
  phone: "41999998888",
  consentVersion: "portal-patient-registration-v1",
};

function functionEnv(overrides: Record<string, string | undefined> = {}) {
  return {
    EVA_PATIENT_AUTH_ENABLED: "true",
    EVA_PATIENT_SELF_REGISTRATION_ENABLED: "true",
    EVA_PATIENT_SELF_REGISTRATION_CHALLENGE_SECRET: CHALLENGE_SECRET,
    EVA_PATIENT_SELF_REGISTRATION_IDENTITY_HMAC_SECRET: IDENTITY_SECRET,
    SUPABASE_SERVICE_ROLE_KEY: SERVICE_KEY,
    ...overrides,
  };
}

function bffEnv(overrides: Record<string, string | undefined> = {}) {
  return {
    EVA_PATIENT_AUTH_ENABLED: "true",
    EVA_PATIENT_AUTH_ENCRYPTION_KEY: Buffer.alloc(32, 17).toString("base64"),
    EVA_PATIENT_AUTH_PEPPER: "synthetic-auth-pepper-0123456789012345",
    SUPABASE_URL,
    SUPABASE_PUBLISHABLE_KEY: PUBLIC_KEY,
    SUPABASE_SERVICE_ROLE_KEY: SERVICE_KEY,
    ...overrides,
  } as NodeJS.ProcessEnv;
}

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
  await import("../../supabase/functions/eva-patient-self-registration-complete/index.ts");
});

afterAll(() => vi.unstubAllGlobals());

beforeEach(() => {
  vi.clearAllMocks();
  mocks.env = functionEnv();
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
    return { data: null, error: { message: "unexpected_synthetic_rpc" } };
  });
  mocks.createUser.mockResolvedValue({ data: { user: { id: userId } }, error: null });
});

async function payload(challengeOverride?: string) {
  return {
    ...identity,
    challenge:
      challengeOverride ?? (await signChallenge(challengeId, CHALLENGE_SECRET)) ?? "invalid",
    otp: "123456",
  };
}

function bffRequest(body: Record<string, unknown>) {
  return new Request(`${ORIGIN}/api/patient-auth/registration/complete`, {
    method: "POST",
    headers: {
      origin: ORIGIN,
      "sec-fetch-site": "same-origin",
      "content-type": "application/json",
    },
    body: JSON.stringify(body),
  });
}

function edgeRequest(body: Record<string, unknown>, extraHeaders: Record<string, string> = {}) {
  return new Request(`${SUPABASE_URL}/functions/v1/eva-patient-self-registration-complete`, {
    method: "POST",
    headers: {
      origin: ORIGIN,
      "content-type": "application/json",
      ...extraHeaders,
    },
    body: JSON.stringify(body),
  });
}

function bffEdgeFetch(observedHeaders: Headers[]) {
  const fetchImpl: typeof fetch = async (input, init = {}) => {
    const url = new URL(input instanceof Request ? input.url : String(input));
    if (!url.pathname.endsWith("/functions/v1/eva-patient-self-registration-complete"))
      throw new Error("unexpected_synthetic_fetch");
    const headers = new Headers(init.headers);
    observedHeaders.push(headers);
    const request = new Request(url, {
      method: init.method ?? "POST",
      headers,
      body: init.body as BodyInit,
    });
    return mocks.handler!(request);
  };
  return fetchImpl;
}

describe("patient passwordless registration BFF-to-Edge contract", () => {
  it("rejects legacy completed-only receipts at the native BFF without its opaque registration binding", async () => {
    const headers: Headers[] = [];
    const response = await createPatientAuthResponse(bffRequest(await payload()), {
      env: bffEnv(),
      fetchImpl: bffEdgeFetch(headers),
    });

    expect(response.status).toBe(401);
    expect(await response.json()).toEqual({ error: "authentication_required" });
    expect(headers).toHaveLength(0);
    expect(businessRpcCalls()).toHaveLength(0);
    expect(mocks.createUser).not.toHaveBeenCalled();
  });

  it("does not treat the public API key plus passwordless header as internal authorization", async () => {
    const response = await mocks.handler!(
      edgeRequest(await payload(), {
        authorization: `Bearer ${PUBLIC_KEY}`,
        apikey: PUBLIC_KEY,
        "x-eva-patient-passwordless": "true",
      }),
    );

    expect(response.status).toBe(202);
    expect(await response.json()).toEqual({ accepted: true });
    expect(businessRpcCalls()).toHaveLength(0);
    expect(mocks.createUser).not.toHaveBeenCalled();
  });

  it.each(["EVA_PATIENT_AUTH_ENABLED", "EVA_PATIENT_SELF_REGISTRATION_ENABLED"])(
    "returns the neutral contract when the %s feature flag is absent",
    async (flag) => {
      mocks.env = functionEnv({ [flag]: undefined });
      const response = await mocks.handler!(
        edgeRequest(await payload(), {
          authorization: `Bearer ${SERVICE_KEY}`,
          apikey: SERVICE_KEY,
          "x-eva-patient-passwordless": "true",
        }),
      );

      expect(response.status).toBe(202);
      expect(await response.json()).toEqual({ accepted: true });
      expect(businessRpcCalls()).toHaveLength(0);
      expect(mocks.createUser).not.toHaveBeenCalled();
    },
  );

  it("returns neutral without reaching verification for a malformed signed challenge", async () => {
    const valid = (await payload()).challenge as string;
    const final = valid.at(-1);
    const invalid = `${valid.slice(0, -1)}${final === "A" ? "B" : "A"}`;
    const response = await mocks.handler!(
      edgeRequest(await payload(invalid), {
        authorization: `Bearer ${SERVICE_KEY}`,
        apikey: SERVICE_KEY,
        "x-eva-patient-passwordless": "true",
      }),
    );

    expect(response.status).toBe(202);
    expect(await response.json()).toEqual({ accepted: true });
    expect(businessRpcCalls()).toHaveLength(0);
    expect(mocks.createUser).not.toHaveBeenCalled();
  });

  it("requires the explicit passwordless header even for a service-role caller", async () => {
    const response = await mocks.handler!(
      edgeRequest(await payload(), {
        authorization: `Bearer ${SERVICE_KEY}`,
        apikey: SERVICE_KEY,
      }),
    );

    expect(response.status).toBe(202);
    expect(await response.json()).toEqual({ accepted: true });
    expect(businessRpcCalls()).toHaveLength(0);
    expect(mocks.createUser).not.toHaveBeenCalled();
  });
});
