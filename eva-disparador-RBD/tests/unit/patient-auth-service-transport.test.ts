import { afterEach, describe, expect, it, vi } from "vitest";
import { createPatientAuthResponse } from "@/lib/patient-auth-server";
import { hashBrowserToken, sealNativeSession } from "@/lib/patient-auth-crypto";

const ORIGIN = "https://app.mobimedical.com.br";
const TRUST_COOKIE = "__Host-eva-patient-trust";
const SUPABASE_URL = "https://synthetic-project.supabase.co";
const PUBLIC_KEY = "sb_publishable_patient_only_synthetic";
const GLOBAL_PUBLIC_KEY = "global-publishable-synthetic";
// Generate deliberately unsigned fixture tokens, never literal credentials.
function syntheticServiceJwt(label: string) {
  return [
    Buffer.from(JSON.stringify({ alg: "HS256", typ: "JWT" })).toString("base64url"),
    Buffer.from(JSON.stringify({ role: "service_role" })).toString("base64url"),
    `synthetic-${label}-signature`,
  ].join(".");
}
const GLOBAL_SERVICE_KEY = syntheticServiceJwt("global");
const LEGACY_SERVICE_KEY = syntheticServiceJwt("legacy");
const MODERN_SERVICE_KEY = "sb_secret_patient_only_synthetic";
const PATIENT_ACCESS_TOKEN = `header.${Buffer.from(JSON.stringify({ session_id: "33333333-3333-4333-8333-333333333333" })).toString("base64url")}.synthetic-signature`;
const PATIENT_ID = "22222222-2222-4222-8222-222222222222";
const TRUST_TOKEN = "t".repeat(43);
const ENCRYPTION_KEY = Buffer.alloc(32, 17).toString("base64");
const PEPPER = "synthetic-auth-pepper-0123456789012345";
const REGISTRATION_IDENTITY = {
  fullName: "Synthetic Patient",
  cpf: "52998224725",
  phone: "41999998888",
  consentVersion: "portal-patient-registration-v1",
  consentAccepted: true,
};

type KeyPair = { publicKey: string; serviceKey: string; useOverrides: boolean };
type Captured = { url: URL; headers: Headers; body: string | null };

const serviceKeys: KeyPair[] = [
  { publicKey: PUBLIC_KEY, serviceKey: LEGACY_SERVICE_KEY, useOverrides: true },
  { publicKey: PUBLIC_KEY, serviceKey: MODERN_SERVICE_KEY, useOverrides: true },
  { publicKey: GLOBAL_PUBLIC_KEY, serviceKey: GLOBAL_SERVICE_KEY, useOverrides: false },
];

function env(pair: KeyPair): NodeJS.ProcessEnv {
  return {
    EVA_PATIENT_AUTH_ENABLED: "true",
    EVA_PATIENT_AUTH_ENCRYPTION_KEY: ENCRYPTION_KEY,
    EVA_PATIENT_AUTH_PEPPER: PEPPER,
    SUPABASE_URL,
    SUPABASE_PUBLISHABLE_KEY: GLOBAL_PUBLIC_KEY,
    SUPABASE_SERVICE_ROLE_KEY: GLOBAL_SERVICE_KEY,
    ...(pair.useOverrides
      ? {
          EVA_PATIENT_AUTH_PUBLISHABLE_KEY: pair.publicKey,
          EVA_PATIENT_AUTH_SERVICE_KEY: pair.serviceKey,
        }
      : {}),
  };
}

function cookieHeader(): string {
  return `${TRUST_COOKIE}=${TRUST_TOKEN}`;
}

function storedSession() {
  const tokenHash = hashBrowserToken(TRUST_TOKEN);
  return {
    state: "authenticated",
    user_id: PATIENT_ID,
    native_session_id: "33333333-3333-4333-8333-333333333333",
    pin_configured: false,
    unlocked_until: "2030-01-01T00:00:00.000Z",
    ciphertext: sealNativeSession(
      {
        access_token: PATIENT_ACCESS_TOKEN,
        refresh_token: "synthetic-patient-refresh-token",
        expires_at: 1_900_000_000,
      },
      ENCRYPTION_KEY,
      tokenHash,
    ),
  };
}

function jsonResponse(value: unknown): Response {
  return new Response(JSON.stringify(value), {
    status: 200,
    headers: { "content-type": "application/json" },
  });
}

function bffFetch(
  pair: KeyPair,
  options: { authenticatedSession?: boolean } = {},
): { fetchImpl: typeof fetch; calls: Captured[] } {
  const calls: Captured[] = [];
  const fetchImpl: typeof fetch = async (input, init = {}) => {
    const request = input instanceof Request ? new Request(input, init) : new Request(input, init);
    const url = new URL(request.url);
    const body = await request
      .clone()
      .text()
      .catch(() => "");
    calls.push({ url, headers: new Headers(request.headers), body: body || null });

    if (url.pathname === "/rest/v1/rpc/eva_patient_auth_command") {
      const command = JSON.parse(body) as { p_action: string };
      return jsonResponse(
        options.authenticatedSession && command.p_action === "session" ? storedSession() : {},
      );
    }
    if (url.pathname === "/auth/v1/user")
      return jsonResponse({
        id: PATIENT_ID,
        app_metadata: {},
        user_metadata: { full_name: "Synthetic Patient" },
        aud: "authenticated",
        role: "authenticated",
      });
    if (url.pathname === "/rest/v1/rpc/eva_patient_auth_session_gate") return jsonResponse(true);
    if (
      url.pathname === "/rest/v1/rpc/eva_clinic_patient_self_context" ||
      url.pathname.startsWith("/rest/v1/rpc/eva_patient_clinic_trial_")
    )
      return jsonResponse({ synthetic: true });
    if (url.pathname === "/functions/v1/eva-patient-self-registration-start")
      return new Response(JSON.stringify({ challenge: "synthetic-placeholder-challenge" }), {
        status: 202,
        headers: { "content-type": "application/json" },
      });
    throw new Error(`Unexpected synthetic fetch path: ${url.pathname}`);
  };
  return { fetchImpl, calls };
}

function rpcHeaders(pair: KeyPair): { apikey: string; authorization: string | null } {
  return {
    apikey: pair.serviceKey,
    authorization: pair.serviceKey.startsWith("eyJ") ? `Bearer ${pair.serviceKey}` : null,
  };
}

function expectNoServiceCredential(responseBody: string, response: Response, pair: KeyPair) {
  for (const secret of [pair.serviceKey, GLOBAL_SERVICE_KEY]) {
    expect(responseBody).not.toContain(secret);
    expect(response.headers.get("set-cookie") ?? "").not.toContain(secret);
  }
}

afterEach(() => vi.restoreAllMocks());

describe("patient BFF server credential transport", () => {
  it.each(serviceKeys)(
    "uses only the configured service key on the private command path ($serviceKey)",
    async (pair) => {
      const fetcher = bffFetch(pair);
      const response = await createPatientAuthResponse(
        new Request(`${ORIGIN}/api/patient-auth/session`, {
          method: "GET",
          headers: { cookie: cookieHeader() },
        }),
        { env: env(pair), fetchImpl: fetcher.fetchImpl },
      );

      expect(response.status).toBe(200);
      const responseBody = await response.text();
      expect(JSON.parse(responseBody)).toEqual({ enabled: true, state: "anonymous" });
      const command = fetcher.calls.find(({ url }) =>
        url.pathname.endsWith("/rest/v1/rpc/eva_patient_auth_command"),
      );
      expect(command).toBeDefined();
      expect(command?.headers.get("apikey")).toBe(rpcHeaders(pair).apikey);
      expect(command?.headers.get("authorization")).toBe(rpcHeaders(pair).authorization);
      expectNoServiceCredential(responseBody, response, pair);
    },
  );

  it.each(serviceKeys)(
    "uses patient service credentials for starting registration while preserving origin ($serviceKey)",
    async (pair) => {
      const fetcher = bffFetch(pair);
      const response = await createPatientAuthResponse(
        new Request(`${ORIGIN}/api/patient-auth/registration/start`, {
          method: "POST",
          headers: {
            origin: ORIGIN,
            "sec-fetch-site": "same-origin",
            "content-type": "application/json",
          },
          body: JSON.stringify(REGISTRATION_IDENTITY),
        }),
        { env: env(pair), fetchImpl: fetcher.fetchImpl },
      );

      expect(response.status).toBe(202);
      const responseBody = await response.text();
      expect(JSON.parse(responseBody)).toEqual({
        accepted: true,
        challenge: "synthetic-placeholder-challenge",
      });
      const edge = fetcher.calls.find(({ url }) =>
        url.pathname.endsWith("/functions/v1/eva-patient-self-registration-start"),
      );
      expect(edge).toBeDefined();
      expect(edge?.headers.get("apikey")).toBe(rpcHeaders(pair).apikey);
      expect(edge?.headers.get("authorization")).toBe(rpcHeaders(pair).authorization);
      expect(edge?.headers.get("origin")).toBe(ORIGIN);
      expect(edge?.headers.get("x-eva-patient-passwordless")).toBe("true");
      expect(edge?.headers.get("x-eva-patient-native-registration")).toBe("true");
      const edgeBody = JSON.parse(edge?.body ?? "{}") as Record<string, unknown>;
      expect(edgeBody).toMatchObject({
        ...REGISTRATION_IDENTITY,
        // The BFF forwards the canonical number (55 + DDD + 9 digits).
        phone: "5541999998888",
        registrationTokenHash: expect.stringMatching(/^[0-9a-f]{64}$/),
        browserHash: expect.stringMatching(/^[0-9a-f]{64}$/),
        ipHash: expect.stringMatching(/^[0-9a-f]{64}$/),
      });
      expect(Object.keys(edgeBody).sort()).toEqual(
        [
          ...Object.keys(REGISTRATION_IDENTITY),
          "registrationTokenHash",
          "browserHash",
          "ipHash",
        ].sort(),
      );
      expect(edgeBody).not.toHaveProperty("otp");
      expect(edgeBody).not.toHaveProperty("challenge");
      expectNoServiceCredential(responseBody, response, pair);
    },
  );

  it.each([
    "eva_clinic_patient_self_context",
    "eva_patient_clinic_trial_eligibility",
    "eva_patient_clinic_trial_prepare",
    "eva_patient_clinic_trial_status",
    "eva_patient_clinic_trial_signup_grant",
  ])("keeps %s on the public key and patient's proof-bound JWT", async (name) => {
    const pair = { publicKey: PUBLIC_KEY, serviceKey: MODERN_SERVICE_KEY, useOverrides: true };
    const fetcher = bffFetch(pair, { authenticatedSession: true });
    const response = await createPatientAuthResponse(
      new Request(`${ORIGIN}/api/patient-auth/proxy`, {
        method: "POST",
        headers: {
          origin: ORIGIN,
          "sec-fetch-site": "same-origin",
          "content-type": "application/json",
          cookie: cookieHeader(),
        },
        body: JSON.stringify({ kind: "rpc", name }),
      }),
      { env: env(pair), fetchImpl: fetcher.fetchImpl },
    );

    expect(response.status).toBe(200);
    const responseBody = await response.text();
    expect(JSON.parse(responseBody)).toEqual({ data: { synthetic: true } });
    const gate = fetcher.calls.find(({ url }) =>
      url.pathname.endsWith("/rest/v1/rpc/eva_patient_auth_session_gate"),
    );
    const patientRpc = fetcher.calls.find(({ url }) =>
      url.pathname.endsWith(`/rest/v1/rpc/${name}`),
    );
    expect(gate?.headers.get("apikey")).toBe(PUBLIC_KEY);
    expect(gate?.headers.get("authorization")).toBe(`Bearer ${PATIENT_ACCESS_TOKEN}`);
    expect(patientRpc?.headers.get("apikey")).toBe(PUBLIC_KEY);
    expect(patientRpc?.headers.get("authorization")).toBe(`Bearer ${PATIENT_ACCESS_TOKEN}`);
    expect(patientRpc?.headers.has("x-eva-patient-proof")).toBe(true);
    expectNoServiceCredential(responseBody, response, pair);
  });
  it("does not proxy privileged provisioning claims for a native patient", async () => {
    const pair = serviceKeys[1];
    const fetcher = bffFetch(pair, { authenticatedSession: true });
    const response = await createPatientAuthResponse(
      new Request(`${ORIGIN}/api/patient-auth/proxy`, {
        method: "POST",
        headers: { origin: ORIGIN, "sec-fetch-site": "same-origin", cookie: cookieHeader() },
        body: JSON.stringify({
          kind: "rpc",
          name: "eva_clinic_trial_provisioning_claim",
          args: {},
        }),
      }),
      { env: env(pair), fetchImpl: fetcher.fetchImpl },
    );
    expect(response.ok).toBe(false);
    expect(
      fetcher.calls.some(({ url }) => url.pathname.includes("eva_clinic_trial_provisioning_claim")),
    ).toBe(false);
  });
});

describe("patient registration failure log", () => {
  it("logs why the BFF could not start a registration, without the patient's data", async () => {
    const warn = vi.spyOn(console, "warn").mockImplementation(() => undefined);
    const response = await createPatientAuthResponse(
      new Request(`${ORIGIN}/api/patient-auth/registration/start`, {
        method: "POST",
        headers: {
          origin: ORIGIN,
          "sec-fetch-site": "same-origin",
          "content-type": "application/json",
        },
        body: JSON.stringify(REGISTRATION_IDENTITY),
      }),
      {
        env: env(serviceKeys[0]),
        fetchImpl: (async () => new Response("{}", { status: 500 })) as typeof fetch,
      },
    );
    expect(response.status).toBe(503);
    const lines = warn.mock.calls.map(([line]) => JSON.parse(String(line)));
    expect(lines).toContainEqual({
      event: "patient_registration_failure",
      path: "/registration/start",
      code: "edge_status_500",
    });
    const logged = JSON.stringify(warn.mock.calls);
    for (const value of ["52998224725", "41999998888", "Synthetic Patient"])
      expect(logged).not.toContain(value);
    warn.mockRestore();
  });
});
