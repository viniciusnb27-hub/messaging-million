import { describe, expect, it } from "vitest";
import { createPatientAuthResponse } from "@/lib/patient-auth-server";
import {
  hashBrowserToken,
  openNativeSession,
  patientAuthDigest,
  sealNativeSession,
} from "@/lib/patient-auth-crypto";
import { isTrivialPatientPin } from "@/lib/patient-pin-policy";

const ORIGIN = "https://app.mobimedical.com.br";
const TRUST_COOKIE = "__Host-eva-patient-trust";
const BROWSER_COOKIE = "__Host-eva-patient-browser";
const USER_ID = "22222222-2222-4222-8222-222222222222";
const OLD_SESSION = "33333333-3333-4333-8333-333333333333";
const NEW_SESSION = "44444444-4444-4444-8444-444444444444";
const LOGIN_ID = "55555555-5555-4555-8555-555555555555";
const LEASE = "66666666-6666-4666-8666-666666666666";
const NOTICE_ID = "77777777-7777-4777-8777-777777777777";
const PEPPER = Buffer.alloc(32, 29).toString("base64url");
const ENCRYPTION_KEY = Buffer.alloc(32, 17).toString("base64");

function testEnv(overrides: Record<string, string | undefined> = {}) {
  return {
    EVA_PATIENT_AUTH_ENABLED: "true",
    EVA_PATIENT_AUTH_ENCRYPTION_KEY: ENCRYPTION_KEY,
    EVA_PATIENT_AUTH_PEPPER: PEPPER,
    SUPABASE_URL: "https://synthetic-project.supabase.co",
    SUPABASE_PUBLISHABLE_KEY: "synthetic-publishable-key",
    SUPABASE_SERVICE_ROLE_KEY: "synthetic-service-role-key",
    ...overrides,
  } as NodeJS.ProcessEnv;
}

const accessToken = (sessionId: string) =>
  `header.${Buffer.from(JSON.stringify({ session_id: sessionId })).toString("base64url")}.signature`;
const user = { id: USER_ID, user_metadata: { full_name: "Synthetic Patient" } };
const tokenResponse = (sessionId: string) => ({
  access_token: accessToken(sessionId),
  refresh_token: `refresh-${sessionId}`,
  expires_in: 3600,
  expires_at: 1_900_000_000,
  token_type: "bearer",
  user,
});
const sealed = (trust: string, sessionId: string) =>
  sealNativeSession(
    {
      access_token: accessToken(sessionId),
      refresh_token: `refresh-${sessionId}`,
      expires_at: 1_900_000_000,
    },
    ENCRYPTION_KEY,
    hashBrowserToken(trust),
  );

function request(path: string, body: unknown, cookie = "", headers: Record<string, string> = {}) {
  return new Request(`${ORIGIN}/api/patient-auth${path}`, {
    method: "POST",
    headers: {
      origin: ORIGIN,
      "sec-fetch-site": "same-origin",
      "content-type": "application/json",
      ...(cookie ? { cookie } : {}),
      ...headers,
    },
    body: JSON.stringify(body),
  });
}

type Call = { url: URL; method: string; body: Record<string, unknown> | null };
function makeFetch(
  command: (action: string, payload: Record<string, unknown>) => unknown,
  auth: (url: URL, body: Record<string, unknown> | null) => unknown = () => ({}),
) {
  const calls: Call[] = [];
  const fetchImpl: typeof fetch = async (input, init = {}) => {
    const url = new URL(input instanceof Request ? input.url : String(input));
    const body = typeof init.body === "string" ? JSON.parse(init.body) : null;
    calls.push({ url, method: init.method ?? "GET", body });
    const json = (value: unknown, status = 200) =>
      new Response(JSON.stringify(value), {
        status,
        headers: { "content-type": "application/json" },
      });
    if (url.pathname.endsWith("/rpc/eva_patient_auth_command"))
      return json(command(String(body?.p_action), body?.p_payload ?? {}) ?? {});
    if (url.pathname.endsWith("/rpc/eva_patient_auth_session_gate")) return json(true);
    if (url.pathname.startsWith("/auth/v1/")) {
      const result = auth(url, body);
      return result instanceof Response ? result : json(result ?? {});
    }
    return json({});
  };
  const actions = () =>
    calls
      .filter(({ url }) => url.pathname.endsWith("/rpc/eva_patient_auth_command"))
      .map(({ body }) => String(body?.p_action));
  const action = (name: string) =>
    calls.find(
      ({ url, body }) =>
        url.pathname.endsWith("/rpc/eva_patient_auth_command") && body?.p_action === name,
    )?.body?.p_payload as Record<string, unknown> | undefined;
  return { fetchImpl, calls, actions, action };
}

const expectedCredential = (version: number) =>
  `Eva#1${patientAuthDigest(PEPPER, "native-credential", `${USER_ID}:${version}`)}`;

describe("account PIN policy", () => {
  it.each(["0000", "1111", "1234", "4321", "6789", "1212", "1122", "1221", "1990", "2025", "2580"])(
    "treats %s as easy to guess",
    (pin) => expect(isTrivialPatientPin(pin)).toBe(true),
  );
  it.each(["0583", "5307", "8146", "3092"])("accepts %s", (pin) =>
    expect(isTrivialPatientPin(pin)).toBe(false),
  );
});

describe("CPF + PIN login from any browser", () => {
  it("answers a wrong PIN and an unknown CPF identically, without the PIN leaving the BFF", async () => {
    const answers = [];
    for (const cpf of ["52998224725", "39053344705"]) {
      const fetcher = makeFetch(() => ({}));
      const response = await createPatientAuthResponse(
        request("/pin/login", { cpf, pin: "0583" }),
        {
          env: testEnv(),
          fetchImpl: fetcher.fetchImpl,
        },
      );
      answers.push({ status: response.status, body: await response.json() });
      const payload = fetcher.action("pin_login")!;
      expect(payload).toMatchObject({
        identifier: cpf,
        identifier_hash: patientAuthDigest(PEPPER, "identifier", cpf),
        pin_secret: patientAuthDigest(PEPPER, "account-pin", "0583"),
        ip_hash: patientAuthDigest(PEPPER, "ip", "unknown"),
        ip_known: false,
        upgrade_allowed: true,
      });
      expect(payload).not.toHaveProperty("token_hash");
      expect(JSON.stringify(fetcher.calls.map(({ body }) => body))).not.toContain('"0583"');
      expect(fetcher.calls.some(({ url }) => url.pathname.startsWith("/auth/v1/"))).toBe(false);
      expect(response.headers.get("set-cookie")).toContain(BROWSER_COOKIE);
      expect(response.headers.get("set-cookie")).not.toContain(TRUST_COOKIE);
    }
    expect(answers[0]).toEqual({ status: 401, body: { error: "pin_invalid" } });
    expect(answers[1]).toEqual(answers[0]);
  });

  it.each([
    [{ state: "locked" }, "pin_locked"],
    [{ state: "rate_limited" }, "pin_rate_limited"],
  ])("maps a paused PIN %j to 429 %s", async (reply, error) => {
    const fetcher = makeFetch(() => reply);
    const response = await createPatientAuthResponse(
      request("/pin/login", { cpf: "52998224725", pin: "0583" }),
      { env: testEnv(), fetchImpl: fetcher.fetchImpl },
    );
    expect(response.status).toBe(429);
    expect(await response.json()).toEqual({ error });
  });

  it("budgets by the trusted ingress IP when configured", async () => {
    const fetcher = makeFetch(() => ({}));
    await createPatientAuthResponse(
      request("/pin/login", { cpf: "52998224725", pin: "0583" }, "", {
        "x-real-ip": "203.0.113.9",
      }),
      {
        env: testEnv({ EVA_PATIENT_AUTH_TRUSTED_IP_HEADER: "x-real-ip" }),
        fetchImpl: fetcher.fetchImpl,
      },
    );
    expect(fetcher.action("pin_login")).toMatchObject({
      ip_hash: patientAuthDigest(PEPPER, "ip", "203.0.113.9"),
      ip_known: true,
    });
  });

  it.each(["203.0.113.9, 198.51.100.7", "not-an-ip", "", "203.0.113.9:443"])(
    "keeps the shared unknown budget for a malformed ingress IP %j",
    async (value) => {
      const fetcher = makeFetch(() => ({}));
      await createPatientAuthResponse(
        request("/pin/login", { cpf: "52998224725", pin: "0583" }, "", { "x-real-ip": value }),
        {
          env: testEnv({ EVA_PATIENT_AUTH_TRUSTED_IP_HEADER: "x-real-ip" }),
          fetchImpl: fetcher.fetchImpl,
        },
      );
      expect(fetcher.action("pin_login")).toMatchObject({
        ip_hash: patientAuthDigest(PEPPER, "ip", "unknown"),
        ip_known: false,
      });
    },
  );

  it.each([
    { cpf: "52998224725", pin: "583" },
    { cpf: "52998224725", pin: 583 },
    { cpf: "11111111111", pin: "0583" },
    { cpf: "529.982.247-25", pin: "0583" },
    { pin: "0583" },
  ])("rejects malformed input %j before any command", async (body) => {
    const fetcher = makeFetch(() => ({}));
    const response = await createPatientAuthResponse(request("/pin/login", body), {
      env: testEnv(),
      fetchImpl: fetcher.fetchImpl,
    });
    expect(response.status).toBe(400);
    expect(fetcher.calls).toHaveLength(0);
  });

  it("opens a new native session and device on a new browser and queues the notice", async () => {
    const fetcher = makeFetch(
      (action) => {
        if (action === "pin_login")
          return {
            mode: "session",
            login_id: LOGIN_ID,
            lease: LEASE,
            user_id: USER_ID,
            phone: "+5541999998888",
            credential_version: 2,
          };
        if (action === "pin_login_complete")
          return {
            completed: true,
            unlocked_until: "2026-10-16T12:15:00Z",
            new_device: true,
            notice_id: NOTICE_ID,
          };
        return {};
      },
      (url) => (url.pathname === "/auth/v1/token" ? tokenResponse(NEW_SESSION) : {}),
    );
    const response = await createPatientAuthResponse(
      request("/pin/login", { cpf: "52998224725", pin: "0583" }),
      { env: testEnv(), fetchImpl: fetcher.fetchImpl },
    );
    expect(response.status).toBe(200);
    const body = await response.json();
    expect(body).toMatchObject({
      enabled: true,
      state: "authenticated",
      pinConfigured: true,
      unlockedUntil: "2026-10-16T12:15:00Z",
      user: { id: USER_ID },
    });
    expect(JSON.stringify(body)).not.toMatch(/access_token|refresh_token|ciphertext|Eva#1/);
    // No credential rotation for an account that already has one.
    expect(fetcher.calls.some(({ url }) => url.pathname.startsWith("/auth/v1/admin/"))).toBe(false);
    const signIn = fetcher.calls.find(({ url }) => url.pathname === "/auth/v1/token")!;
    expect(signIn.url.searchParams.get("grant_type")).toBe("password");
    expect(signIn.body).toMatchObject({ phone: "+5541999998888", password: expectedCredential(2) });
    expect(fetcher.actions()).toEqual(["pin_login", "pin_login_complete"]);
    const complete = fetcher.action("pin_login_complete")!;
    expect(complete).toMatchObject({
      login_id: LOGIN_ID,
      lease: LEASE,
      credential_version: 2,
      native_session_id: NEW_SESSION,
      device_hash: expect.stringMatching(/^[0-9a-f]{64}$/),
      proof_hash: expect.stringMatching(/^[0-9a-f]{64}$/),
    });
    const cookies = response.headers.get("set-cookie")!;
    const trust = /__Host-eva-patient-trust=([A-Za-z0-9_-]{43})/.exec(cookies)![1];
    expect(complete.device_hash).toBe(hashBrowserToken(trust));
    expect(
      openNativeSession(String(complete.ciphertext), ENCRYPTION_KEY, hashBrowserToken(trust))
        .access_token,
    ).toBe(accessToken(NEW_SESSION));
    await new Promise((resolve) => setTimeout(resolve, 0));
    const notice = fetcher.calls.find(({ url }) =>
      url.pathname.endsWith("/functions/v1/eva-patient-auth-notify"),
    );
    expect(notice?.body).toEqual({ noticeId: NOTICE_ID });
  });

  it("gives an account upgraded from a device PIN its first credential before signing in", async () => {
    const fetcher = makeFetch(
      (action) => {
        if (action === "pin_login")
          return {
            mode: "session",
            login_id: LOGIN_ID,
            lease: LEASE,
            user_id: USER_ID,
            phone: "+5541999998888",
            credential_version: 0,
          };
        if (action === "pin_login_complete") return { completed: true, unlocked_until: "x" };
        return {};
      },
      (url) => (url.pathname === "/auth/v1/token" ? tokenResponse(NEW_SESSION) : {}),
    );
    const response = await createPatientAuthResponse(
      request("/pin/login", { cpf: "52998224725", pin: "0583" }),
      { env: testEnv(), fetchImpl: fetcher.fetchImpl },
    );
    expect(response.status).toBe(200);
    const admin = fetcher.calls.find(({ url }) => url.pathname.startsWith("/auth/v1/admin/"))!;
    expect(admin.url.pathname).toBe(`/auth/v1/admin/users/${USER_ID}`);
    expect(admin.method).toBe("PUT");
    expect(admin.body).toEqual({ password: expectedCredential(1) });
    const order = fetcher.calls.map(({ url }) => url.pathname);
    expect(order.indexOf(`/auth/v1/admin/users/${USER_ID}`)).toBeLessThan(
      order.indexOf("/auth/v1/token"),
    );
    expect(fetcher.action("pin_login_complete")).toMatchObject({ credential_version: 1 });
  });

  it("aborts the reservation and reports unavailability when Auth refuses the sign-in", async () => {
    const fetcher = makeFetch(
      (action) =>
        action === "pin_login"
          ? {
              mode: "session",
              login_id: LOGIN_ID,
              lease: LEASE,
              user_id: USER_ID,
              phone: "+5541999998888",
              credential_version: 3,
            }
          : {},
      (url) =>
        url.pathname === "/auth/v1/token"
          ? new Response(JSON.stringify({ error: "invalid_grant" }), { status: 400 })
          : {},
    );
    const response = await createPatientAuthResponse(
      request("/pin/login", { cpf: "52998224725", pin: "0583" }),
      { env: testEnv(), fetchImpl: fetcher.fetchImpl },
    );
    expect(response.status).toBe(503);
    expect(fetcher.actions()).toEqual(["pin_login", "pin_login_abort"]);
    expect(response.headers.get("set-cookie")).not.toContain(TRUST_COOKIE);
  });

  it("signs the new native session out when the device cannot be recorded", async () => {
    const fetcher = makeFetch(
      (action) =>
        action === "pin_login"
          ? {
              mode: "session",
              login_id: LOGIN_ID,
              lease: LEASE,
              user_id: USER_ID,
              phone: "+5541999998888",
              credential_version: 3,
            }
          : {},
      (url) => (url.pathname === "/auth/v1/token" ? tokenResponse(NEW_SESSION) : {}),
    );
    const response = await createPatientAuthResponse(
      request("/pin/login", { cpf: "52998224725", pin: "0583" }),
      { env: testEnv(), fetchImpl: fetcher.fetchImpl },
    );
    expect(response.status).toBe(503);
    expect(fetcher.calls.some(({ url }) => url.pathname === "/auth/v1/logout")).toBe(true);
    expect(response.headers.get("set-cookie")).not.toContain(TRUST_COOKIE);
  });

  it.each(["/pin/login", "/unlock"])(
    "%s unlocks the same trusted browser in place without a new native session",
    async (path) => {
      const trust = "t".repeat(43);
      const fetcher = makeFetch(
        (action) => {
          if (action === "pin_login") return { completed: true, mode: "unlocked" };
          if (action === "session")
            return {
              state: "authenticated",
              user_id: USER_ID,
              native_session_id: OLD_SESSION,
              pin_configured: true,
              unlocked_until: "2026-10-16T12:15:00Z",
              ciphertext: sealed(trust, OLD_SESSION),
            };
          return {};
        },
        (url) => (url.pathname === "/auth/v1/user" ? user : {}),
      );
      const response = await createPatientAuthResponse(
        request(path, { cpf: "52998224725", pin: "1234" }, `${TRUST_COOKIE}=${trust}`),
        { env: testEnv(), fetchImpl: fetcher.fetchImpl },
      );
      expect(response.status).toBe(200);
      expect(await response.json()).toMatchObject({ state: "authenticated", pinConfigured: true });
      expect(fetcher.action("pin_login")).toMatchObject({
        token_hash: hashBrowserToken(trust),
        legacy_pin_hash: patientAuthDigest(PEPPER, "pin", `${hashBrowserToken(trust)}:1234`),
        // A trivial device PIN is accepted once but never becomes the account PIN.
        upgrade_allowed: false,
      });
      expect(fetcher.calls.some(({ url }) => url.pathname === "/auth/v1/token")).toBe(false);
      expect(response.headers.get("set-cookie")).not.toContain(TRUST_COOKIE);
    },
  );
});

describe("creating or resetting the account PIN", () => {
  const trust = "p".repeat(43);
  const storedSession = (sessionId: string) => ({
    state: "authenticated",
    user_id: USER_ID,
    native_session_id: sessionId,
    pin_configured: true,
    unlocked_until: "2026-10-16T12:15:00Z",
    ciphertext: sealed(trust, sessionId),
  });

  it.each(["1234", "0000", "2000"])("refuses the easy PIN %s with no command", async (pin) => {
    const fetcher = makeFetch(() => ({}));
    const response = await createPatientAuthResponse(
      request("/pin", { pin, confirmation: pin }, `${TRUST_COOKIE}=${trust}`),
      { env: testEnv(), fetchImpl: fetcher.fetchImpl },
    );
    expect(response.status).toBe(400);
    expect(await response.json()).toEqual({ error: "pin_too_simple" });
    expect(fetcher.calls).toHaveLength(0);
  });

  it("refuses a confirmation that differs", async () => {
    const fetcher = makeFetch(() => ({}));
    const response = await createPatientAuthResponse(
      request("/pin", { pin: "0583", confirmation: "0584" }, `${TRUST_COOKIE}=${trust}`),
      { env: testEnv(), fetchImpl: fetcher.fetchImpl },
    );
    expect(response.status).toBe(400);
    expect(fetcher.calls).toHaveLength(0);
  });

  it("rotates the credential, moves this browser to the new session and retires the old one", async () => {
    let current = OLD_SESSION;
    const fetcher = makeFetch(
      (action, payload) => {
        if (action === "session") return storedSession(current);
        if (action === "account_pin_prepare")
          return {
            lease: LEASE,
            user_id: USER_ID,
            phone: "+5541999998888",
            had_pin: true,
            credential_version: 4,
          };
        if (action === "account_pin_set") {
          current = String(payload.native_session_id);
          return { completed: true, reset: true, notice_id: NOTICE_ID };
        }
        return {};
      },
      (url) => {
        if (url.pathname === "/auth/v1/token") return tokenResponse(NEW_SESSION);
        if (url.pathname === "/auth/v1/user") return user;
        return {};
      },
    );
    const response = await createPatientAuthResponse(
      request("/pin", { pin: "0583", confirmation: "0583" }, `${TRUST_COOKIE}=${trust}`),
      { env: testEnv(), fetchImpl: fetcher.fetchImpl },
    );
    expect(response.status).toBe(200);
    expect(await response.json()).toMatchObject({ state: "authenticated", pinConfigured: true });
    expect(fetcher.actions()).toEqual([
      "session",
      "account_pin_prepare",
      "account_pin_set",
      "session",
    ]);
    const admin = fetcher.calls.find(({ url }) => url.pathname.startsWith("/auth/v1/admin/"))!;
    expect(admin.body).toEqual({ password: expectedCredential(4) });
    const set = fetcher.action("account_pin_set")!;
    expect(set).toMatchObject({
      token_hash: hashBrowserToken(trust),
      lease: LEASE,
      credential_version: 4,
      native_session_id: NEW_SESSION,
      pin_secret: patientAuthDigest(PEPPER, "account-pin", "0583"),
    });
    expect(
      openNativeSession(String(set.ciphertext), ENCRYPTION_KEY, hashBrowserToken(trust))
        .access_token,
    ).toBe(accessToken(NEW_SESSION));
    const logout = fetcher.calls.find(({ url }) => url.pathname === "/auth/v1/logout");
    expect(logout).toBeDefined();
    expect(JSON.stringify(fetcher.calls.map(({ body }) => body))).not.toContain('"0583"');
    await new Promise((resolve) => setTimeout(resolve, 0));
    expect(
      fetcher.calls.some(({ url }) =>
        url.pathname.endsWith("/functions/v1/eva-patient-auth-notify"),
      ),
    ).toBe(true);
  });

  it("requires a fresh WhatsApp code on this browser before touching Auth", async () => {
    const fetcher = makeFetch(
      (action) => (action === "session" ? storedSession(OLD_SESSION) : {}),
      (url) => (url.pathname === "/auth/v1/user" ? user : {}),
    );
    const response = await createPatientAuthResponse(
      request("/pin", { pin: "0583", confirmation: "0583" }, `${TRUST_COOKIE}=${trust}`),
      { env: testEnv(), fetchImpl: fetcher.fetchImpl },
    );
    expect(response.status).toBe(401);
    expect(await response.json()).toEqual({ error: "authentication_required" });
    expect(fetcher.calls.some(({ url }) => url.pathname.startsWith("/auth/v1/admin/"))).toBe(false);
    expect(fetcher.calls.some(({ url }) => url.pathname === "/auth/v1/token")).toBe(false);
  });
});

describe("WhatsApp code login and the PIN pause", () => {
  it("lifts the pause for the verified CPF and reports the account PIN", async () => {
    const fetcher = makeFetch(
      (action) => {
        if (action === "verify_reserve")
          return { phone: "+5541999998888", lease: LEASE, user_id: USER_ID };
        if (action === "verify_complete")
          return { completed: true, unlocked_until: "x", pin_configured: true };
        return {};
      },
      (url) => (url.pathname === "/auth/v1/verify" ? tokenResponse(NEW_SESSION) : {}),
    );
    const response = await createPatientAuthResponse(
      request(
        "/otp/verify",
        { code: "012345", cpf: "52998224725" },
        `${BROWSER_COOKIE}=${"d".repeat(43)}; __Host-eva-patient-challenge=${"e".repeat(43)}`,
      ),
      { env: testEnv(), fetchImpl: fetcher.fetchImpl },
    );
    expect(response.status).toBe(200);
    expect(await response.json()).toMatchObject({ state: "authenticated", pinConfigured: true });
    expect(fetcher.action("verify_complete")).toMatchObject({
      pin_identifier_hash: patientAuthDigest(PEPPER, "identifier", "52998224725"),
    });
  });
});
