import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { createPatientAuthResponse } from "@/lib/patient-auth-server";
import { hashBrowserToken, openNativeSession } from "@/lib/patient-auth-crypto";

const mocks = vi.hoisted(() => ({
  createClient: vi.fn(),
  verifyOtp: vi.fn(),
  getUser: vi.fn(),
  signOut: vi.fn(),
}));

vi.mock("@supabase/supabase-js", () => ({ createClient: mocks.createClient }));

const ORIGIN = "https://app.mobimedical.com.br";
const SUPABASE_URL = "https://synthetic-patient-auth.supabase.co";
const PUBLIC_KEY = "sb_publishable_patient_registration_synthetic";
const SERVICE_KEY = "sb_secret_patient_registration_synthetic";
const ENCRYPTION_KEY = Buffer.alloc(32, 23).toString("base64");
const PEPPER = "synthetic-patient-registration-pepper-0123456789";
const USER_ID = "22222222-2222-4222-8222-222222222222";
const SESSION_ID = "33333333-3333-4333-8333-333333333333";
const VERIFY_LEASE = "44444444-4444-4444-8444-444444444444";
const OTP = "638204";
const ACCESS_TOKEN = syntheticAccessToken();
const REFRESH_TOKEN = "synthetic-native-refresh-token-only-server-side";
const REGISTRATION_COOKIE = "__Host-eva-patient-registration";
const BROWSER_COOKIE = "__Host-eva-patient-browser";
const TRUST_COOKIE = "__Host-eva-patient-trust";
const IDENTITY = {
  fullName: "Pessoa Sintetica",
  cpf: "52998224725",
  phone: "41999998888",
  consentVersion: "portal-patient-registration-v1",
};

function syntheticAccessToken(): string {
  return [
    Buffer.from(JSON.stringify({ alg: "HS256", typ: "JWT" })).toString("base64url"),
    Buffer.from(JSON.stringify({ session_id: SESSION_ID, sub: USER_ID })).toString("base64url"),
    "synthetic-native-access-signature",
  ].join(".");
}

function testEnv(): NodeJS.ProcessEnv {
  return {
    EVA_PATIENT_AUTH_ENABLED: "true",
    EVA_PATIENT_AUTH_ENCRYPTION_KEY: ENCRYPTION_KEY,
    EVA_PATIENT_AUTH_PEPPER: PEPPER,
    EVA_PATIENT_AUTH_PUBLISHABLE_KEY: PUBLIC_KEY,
    EVA_PATIENT_AUTH_SERVICE_KEY: SERVICE_KEY,
    SUPABASE_URL,
  };
}

function jsonResponse(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "content-type": "application/json" },
  });
}

type CapturedFetch = {
  url: URL;
  headers: Headers;
  body: string;
};

type FetchHarness = {
  fetchImpl: typeof fetch;
  calls: CapturedFetch[];
  actions: Array<{ action: string; payload: Record<string, unknown> }>;
  setExpectedRegistration(registration: string, browser: string): void;
};

function fetchHarness(
  options: {
    reserve?: Record<string, unknown>;
    completion?: unknown;
    completionStatus?: number;
    failVerifyRelease?: boolean;
  } = {},
): FetchHarness {
  const calls: CapturedFetch[] = [];
  const actions: FetchHarness["actions"] = [];
  let expectedRegistrationHash = "";
  let expectedBrowserHash = "";

  const fetchImpl: typeof fetch = async (input, init = {}) => {
    const url = new URL(
      typeof input === "string" ? input : input instanceof URL ? input.href : input.url,
    );
    const headers = new Headers(
      init.headers ?? (input instanceof Request ? input.headers : undefined),
    );
    const body = typeof init.body === "string" ? init.body : "";
    calls.push({ url, headers, body });

    if (url.pathname === "/rest/v1/rpc/eva_patient_auth_command") {
      const command = JSON.parse(body) as {
        p_action: string;
        p_payload: Record<string, unknown>;
      };
      actions.push({ action: command.p_action, payload: command.p_payload });
      if (command.p_action === "registration_verify_reserve") {
        if (options.reserve) return jsonResponse(options.reserve);
        if (
          command.p_payload.token_hash !== expectedRegistrationHash ||
          command.p_payload.browser_hash !== expectedBrowserHash
        )
          return jsonResponse({});
        return jsonResponse({
          phone: "+141999998888",
          user_id: USER_ID,
          lease: VERIFY_LEASE,
        });
      }
      if (command.p_action === "registration_verify_fail" && options.failVerifyRelease)
        throw new Error("Synthetic lease-release transport failure");
      return jsonResponse({});
    }

    if (url.pathname === "/functions/v1/eva-patient-self-registration-start")
      return jsonResponse({ challenge: "synthetic-signed-registration-challenge" });
    if (url.pathname === "/functions/v1/eva-patient-self-registration-complete")
      return jsonResponse(
        options.completion ?? { completed: true, unlocked_until: "2030-01-01T00:00:00.000Z" },
        options.completionStatus,
      );

    throw new Error(`Unexpected synthetic fetch destination: ${url.origin}${url.pathname}`);
  };

  return {
    fetchImpl,
    calls,
    actions,
    setExpectedRegistration(registration, browser) {
      expectedRegistrationHash = hashBrowserToken(registration);
      expectedBrowserHash = hashBrowserToken(browser);
    },
  };
}

function registrationToken(setCookie: string, name: string): string {
  const match = setCookie.match(new RegExp(`${name}=([A-Za-z0-9_-]{43})`));
  if (!match) throw new Error(`Missing synthetic cookie ${name}`);
  return match[1];
}

function registrationCookieHeader(registration: string, browser: string): string {
  return `${REGISTRATION_COOKIE}=${registration}; ${BROWSER_COOKIE}=${browser}`;
}

function request(path: string, body: Record<string, unknown>, cookie?: string): Request {
  return new Request(`${ORIGIN}/api/patient-auth/registration/${path}`, {
    method: "POST",
    headers: {
      origin: ORIGIN,
      "sec-fetch-site": "same-origin",
      "content-type": "application/json",
      ...(cookie ? { cookie } : {}),
    },
    body: JSON.stringify(body),
  });
}

async function startRegistration(fetchImpl: typeof fetch) {
  const response = await createPatientAuthResponse(
    request("start", { ...IDENTITY, consentAccepted: true }),
    { env: testEnv(), fetchImpl },
  );
  const setCookie = response.headers.get("set-cookie") ?? "";
  return {
    response,
    body: await response.json(),
    setCookie,
    registration: registrationToken(setCookie, REGISTRATION_COOKIE),
    browser: registrationToken(setCookie, BROWSER_COOKIE),
  };
}

function nativeUser(id = USER_ID) {
  return {
    id,
    app_metadata: {},
    user_metadata: { full_name: IDENTITY.fullName },
    aud: "authenticated",
    role: "authenticated",
  };
}

function validAuthMocks() {
  mocks.verifyOtp.mockResolvedValue({
    data: {
      session: {
        access_token: ACCESS_TOKEN,
        refresh_token: REFRESH_TOKEN,
        expires_at: 1_900_000_000,
      },
      user: nativeUser(),
    },
    error: null,
  });
  mocks.getUser.mockResolvedValue({ data: { user: nativeUser() }, error: null });
}

beforeEach(() => {
  mocks.signOut.mockResolvedValue({ error: null });
  vi.clearAllMocks();
  mocks.createClient.mockReturnValue({
    auth: {
      verifyOtp: mocks.verifyOtp,
      getUser: mocks.getUser,
      signOut: mocks.signOut,
    },
  });
});

afterEach(() => vi.restoreAllMocks());

describe("native patient registration BFF session boundary", () => {
  it("preserves opaque recovery cookies when the start transport response is lost", async () => {
    const response = await createPatientAuthResponse(request("start", IDENTITY), {
      env: testEnv(),
      fetchImpl: async () => {
        throw new Error("Synthetic lost response");
      },
    });
    expect(response.status).toBe(503);
    const cookies = response.headers.getSetCookie().join(";");
    expect(cookies).toContain(`${REGISTRATION_COOKIE}=`);
    expect(cookies).toContain(`${BROWSER_COOKIE}=`);
    expect(cookies).not.toContain(`${TRUST_COOKIE}=`);
    expect(cookies).toContain("HttpOnly");
  });
  it("sets opaque HttpOnly registration cookies and sends only their hashes and the internal-native header upstream", async () => {
    const harness = fetchHarness();
    const started = await startRegistration(harness.fetchImpl);

    expect(started.response.status).toBe(200);
    expect(started.body).toEqual({
      accepted: true,
      challenge: "synthetic-signed-registration-challenge",
    });
    expect(started.setCookie).toContain(
      `${REGISTRATION_COOKIE}=${started.registration}; Max-Age=600`,
    );
    expect(started.setCookie).toContain(`${BROWSER_COOKIE}=${started.browser}; Max-Age=2592000`);
    expect(started.setCookie).toContain("HttpOnly");
    expect(started.setCookie).toContain("Secure");
    expect(started.setCookie).toContain("SameSite=Strict");

    const upstream = harness.calls.find(({ url }) =>
      url.pathname.endsWith("/eva-patient-self-registration-start"),
    );
    expect(upstream).toBeDefined();
    expect(upstream?.headers.get("x-eva-patient-passwordless")).toBe("true");
    expect(upstream?.headers.get("x-eva-patient-native-registration")).toBe("true");
    expect(upstream?.headers.get("apikey")).toBe(SERVICE_KEY);
    expect(upstream?.headers.get("authorization")).toBeNull();
    const sent = JSON.parse(upstream?.body ?? "{}") as Record<string, unknown>;
    expect(sent.registrationTokenHash).toBe(hashBrowserToken(started.registration));
    expect(sent.browserHash).toBe(hashBrowserToken(started.browser));
    expect(sent.ipHash).toMatch(/^[0-9a-f]{64}$/);
    expect(upstream?.body).not.toContain(started.registration);
    expect(upstream?.body).not.toContain(started.browser);
    expect(upstream?.headers.has("cookie")).toBe(false);
  });

  it.each([
    ["missing registration cookies", undefined],
    ["wrong opaque registration cookie", "wrong"],
  ])("rejects completion with %s before native Auth verification", async (_label, badCookie) => {
    const harness = fetchHarness();
    const started = await startRegistration(harness.fetchImpl);
    const cookie =
      badCookie === undefined
        ? undefined
        : registrationCookieHeader("w".repeat(43), started.browser);
    const response = await createPatientAuthResponse(
      request("complete", { ...IDENTITY, challenge: started.body.challenge, otp: OTP }, cookie),
      { env: testEnv(), fetchImpl: harness.fetchImpl },
    );

    expect(response.status).toBe(401);
    expect(await response.json()).toEqual({ error: "authentication_required" });
    expect(mocks.verifyOtp).not.toHaveBeenCalled();
    expect(mocks.getUser).not.toHaveBeenCalled();
    expect(harness.actions.map(({ action }) => action)).toEqual(
      cookie ? ["registration_verify_reserve"] : [],
    );
    expect(
      harness.calls.some(({ url }) =>
        url.pathname.endsWith("/eva-patient-self-registration-complete"),
      ),
    ).toBe(false);
    expect(response.headers.get("set-cookie")).toBeNull();
  });

  it("does not authenticate from a completed-only reservation without a native Auth session", async () => {
    const harness = fetchHarness({ reserve: { completed: true } });
    const started = await startRegistration(harness.fetchImpl);
    const response = await createPatientAuthResponse(
      request(
        "complete",
        { ...IDENTITY, challenge: started.body.challenge, otp: OTP },
        registrationCookieHeader(started.registration, started.browser),
      ),
      { env: testEnv(), fetchImpl: harness.fetchImpl },
    );

    expect(response.status).toBe(401);
    expect(mocks.verifyOtp).not.toHaveBeenCalled();
    expect(mocks.getUser).not.toHaveBeenCalled();
    expect(
      harness.calls.some(({ url }) =>
        url.pathname.endsWith("/eva-patient-self-registration-complete"),
      ),
    ).toBe(false);
    expect(response.headers.get("set-cookie")).toBeNull();
  });

  it.each([
    ["invalid OTP", { data: { session: null, user: null }, error: { message: "invalid_otp" } }],
    [
      "mismatched verified user",
      {
        data: {
          session: {
            access_token: ACCESS_TOKEN,
            refresh_token: REFRESH_TOKEN,
            expires_at: 1_900_000_000,
          },
          user: nativeUser("99999999-9999-4999-8999-999999999999"),
        },
        error: null,
      },
    ],
  ])(
    "rejects %s, releases the verification lease, and sets no success cookie",
    async (_label, verifyResult) => {
      const harness = fetchHarness();
      const started = await startRegistration(harness.fetchImpl);
      harness.setExpectedRegistration(started.registration, started.browser);
      mocks.verifyOtp.mockResolvedValue(verifyResult);
      const response = await createPatientAuthResponse(
        request(
          "complete",
          { ...IDENTITY, challenge: started.body.challenge, otp: OTP },
          registrationCookieHeader(started.registration, started.browser),
        ),
        { env: testEnv(), fetchImpl: harness.fetchImpl },
      );

      expect(response.status).toBe(401);
      expect(mocks.verifyOtp).toHaveBeenCalledWith({
        phone: "+141999998888",
        token: OTP,
        type: "sms",
      });
      expect(mocks.getUser).not.toHaveBeenCalled();
      expect(harness.actions.map(({ action }) => action)).toEqual([
        "registration_verify_reserve",
        "registration_verify_fail",
      ]);
      expect(response.headers.get("set-cookie")).toBeNull();
      expect(
        harness.calls.some(({ url }) =>
          url.pathname.endsWith("/eva-patient-self-registration-complete"),
        ),
      ).toBe(false);
    },
  );

  it("does not let a redundant user lookup outage block a valid OTP session", async () => {
    const harness = fetchHarness();
    const started = await startRegistration(harness.fetchImpl);
    harness.setExpectedRegistration(started.registration, started.browser);
    validAuthMocks();
    mocks.getUser.mockResolvedValue({
      data: { user: null },
      error: { message: "invalid_session" },
    });

    const response = await createPatientAuthResponse(
      request(
        "complete",
        { ...IDENTITY, challenge: started.body.challenge, otp: OTP },
        registrationCookieHeader(started.registration, started.browser),
      ),
      { env: testEnv(), fetchImpl: harness.fetchImpl },
    );

    expect(response.status).toBe(200);
    expect(harness.actions.map(({ action }) => action)).toEqual(["registration_verify_reserve"]);
    expect(mocks.getUser).not.toHaveBeenCalled();
    expect(mocks.signOut).not.toHaveBeenCalled();
    expect(response.headers.get("set-cookie")).toContain(TRUST_COOKIE);
  });

  it("releases the lease when the Edge function explicitly returns its neutral non-completion", async () => {
    const harness = fetchHarness({ completion: { accepted: true }, completionStatus: 202 });
    const started = await startRegistration(harness.fetchImpl);
    harness.setExpectedRegistration(started.registration, started.browser);
    validAuthMocks();

    const response = await createPatientAuthResponse(
      request(
        "complete",
        { ...IDENTITY, challenge: started.body.challenge, otp: OTP },
        registrationCookieHeader(started.registration, started.browser),
      ),
      { env: testEnv(), fetchImpl: harness.fetchImpl },
    );

    expect(response.status).toBe(401);
    expect(harness.actions.map(({ action }) => action)).toEqual([
      "registration_verify_reserve",
      "registration_verify_fail",
    ]);
    expect(mocks.signOut).toHaveBeenCalledExactlyOnceWith({ scope: "local" });
    expect(response.headers.get("set-cookie")).toBeNull();
  });

  it("keeps an ambiguous verification lease when the Edge response is lost", async () => {
    const harness = fetchHarness();
    const started = await startRegistration(harness.fetchImpl);
    harness.setExpectedRegistration(started.registration, started.browser);
    validAuthMocks();
    const fetchImpl: typeof fetch = async (input, init = {}) => {
      const url = new URL(
        typeof input === "string" ? input : input instanceof URL ? input.href : input.url,
      );
      if (url.pathname.endsWith("/eva-patient-self-registration-complete"))
        throw new Error("Synthetic lost completion response");
      return harness.fetchImpl(input, init);
    };

    const response = await createPatientAuthResponse(
      request(
        "complete",
        { ...IDENTITY, challenge: started.body.challenge, otp: OTP },
        registrationCookieHeader(started.registration, started.browser),
      ),
      { env: testEnv(), fetchImpl },
    );

    expect(response.status).toBe(503);
    expect(harness.actions.map(({ action }) => action)).toEqual(["registration_verify_reserve"]);
    expect(mocks.signOut).toHaveBeenCalledExactlyOnceWith({ scope: "local" });
    expect(response.headers.get("set-cookie")).toBeNull();
  });

  it("uses the server-verified OTP user without a redundant lookup and forwards encrypted completion proof", async () => {
    const harness = fetchHarness();
    const started = await startRegistration(harness.fetchImpl);
    harness.setExpectedRegistration(started.registration, started.browser);
    validAuthMocks();
    mocks.getUser.mockResolvedValue({
      data: { user: null },
      error: { message: "temporary user lookup outage" },
    });

    const response = await createPatientAuthResponse(
      request(
        "complete",
        { ...IDENTITY, challenge: started.body.challenge, otp: OTP },
        registrationCookieHeader(started.registration, started.browser),
      ),
      { env: testEnv(), fetchImpl: harness.fetchImpl },
    );

    expect(response.status).toBe(200);
    const responseText = await response.text();
    expect(JSON.parse(responseText)).toEqual({
      enabled: true,
      state: "authenticated",
      completed: true,
      user: {
        id: USER_ID,
        fullName: IDENTITY.fullName,
        user_metadata: { full_name: IDENTITY.fullName },
      },
      pinConfigured: false,
      unlockedUntil: "2030-01-01T00:00:00.000Z",
    });
    expect(mocks.verifyOtp).toHaveBeenCalledOnce();
    expect(mocks.getUser).not.toHaveBeenCalled();

    const edge = harness.calls.find(({ url }) =>
      url.pathname.endsWith("/eva-patient-self-registration-complete"),
    );
    expect(edge).toBeDefined();
    expect(edge?.headers.get("x-eva-patient-passwordless")).toBe("true");
    expect(edge?.headers.get("x-eva-patient-native-registration")).toBe("true");
    const forwarded = JSON.parse(edge?.body ?? "{}") as Record<string, unknown>;
    expect(forwarded).toMatchObject({
      lease: VERIFY_LEASE,
      userId: USER_ID,
      nativeSessionId: SESSION_ID,
      deviceHash: expect.stringMatching(/^[0-9a-f]{64}$/),
      previousDeviceHash: "",
      proofHash: expect.stringMatching(/^[0-9a-f]{64}$/),
      ciphertext: expect.stringMatching(/^v1\./),
    });
    expect(forwarded).not.toHaveProperty("otp");
    expect(forwarded).not.toHaveProperty("access_token");
    expect(forwarded).not.toHaveProperty("refresh_token");
    for (const secret of [
      OTP,
      ACCESS_TOKEN,
      REFRESH_TOKEN,
      started.registration,
      started.browser,
    ]) {
      expect(edge?.body).not.toContain(secret);
      expect(responseText).not.toContain(secret);
    }
    expect(
      openNativeSession(String(forwarded.ciphertext), ENCRYPTION_KEY, String(forwarded.deviceHash)),
    ).toEqual({
      access_token: ACCESS_TOKEN,
      refresh_token: REFRESH_TOKEN,
      expires_at: 1_900_000_000,
    });

    const cookies = response.headers.get("set-cookie") ?? "";
    expect(cookies).toMatch(new RegExp(`${TRUST_COOKIE}=[A-Za-z0-9_-]{43}; Max-Age=2592000`));
    expect(cookies).toContain(`${REGISTRATION_COOKIE}=; Max-Age=0`);
    expect(cookies).toContain("HttpOnly");
    expect(cookies).toContain("Secure");
    expect(cookies).toContain("SameSite=Strict");
    const newTrust = registrationToken(cookies, TRUST_COOKIE);
    expect(forwarded.deviceHash).toBe(hashBrowserToken(newTrust));
    expect(harness.actions.map(({ action }) => action)).toEqual(["registration_verify_reserve"]);
    expect(harness.calls.some(({ url }) => url.pathname.endsWith("/otp/request"))).toBe(false);
  });

  it("does not call native Auth when the reservation was already consumed or is empty", async () => {
    const harness = fetchHarness({ reserve: {} });
    const started = await startRegistration(harness.fetchImpl);
    const response = await createPatientAuthResponse(
      request(
        "complete",
        { ...IDENTITY, challenge: started.body.challenge, otp: OTP },
        registrationCookieHeader(started.registration, started.browser),
      ),
      { env: testEnv(), fetchImpl: harness.fetchImpl },
    );

    expect(response.status).toBe(401);
    expect(harness.actions.map(({ action }) => action)).toEqual(["registration_verify_reserve"]);
    expect(mocks.verifyOtp).not.toHaveBeenCalled();
    expect(mocks.getUser).not.toHaveBeenCalled();
    expect(response.headers.get("set-cookie")).toBeNull();
  });
});
