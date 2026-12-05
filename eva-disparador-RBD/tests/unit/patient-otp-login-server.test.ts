import { afterEach, describe, expect, it, vi } from "vitest";
import { createPatientAuthResponse } from "@/lib/patient-auth-server";
import { hashBrowserToken, patientAuthDigest, sealNativeSession } from "@/lib/patient-auth-crypto";

const ORIGIN = "https://app.mobimedical.com.br";
const TRUST_COOKIE = "__Host-eva-patient-trust";
const BROWSER_COOKIE = "__Host-eva-patient-browser";
const CHALLENGE_COOKIE = "__Host-eva-patient-challenge";

function testEnv(overrides: Record<string, string | undefined> = {}) {
  return {
    EVA_PATIENT_AUTH_ENABLED: "true",
    EVA_PATIENT_AUTH_ENCRYPTION_KEY: Buffer.alloc(32, 17).toString("base64"),
    EVA_PATIENT_AUTH_PEPPER: Buffer.alloc(32, 29).toString("base64url"),
    SUPABASE_URL: "https://synthetic-project.supabase.co",
    SUPABASE_PUBLISHABLE_KEY: "synthetic-publishable-key",
    SUPABASE_SERVICE_ROLE_KEY: "synthetic-service-role-key",
    ...overrides,
  } as NodeJS.ProcessEnv;
}

function accessToken(sessionId = "33333333-3333-4333-8333-333333333333") {
  return `header.${Buffer.from(JSON.stringify({ session_id: sessionId })).toString("base64url")}.signature`;
}

function storedSession(trustToken: string, expiresAt = 1_900_000_000) {
  const tokenHash = hashBrowserToken(trustToken);
  return {
    state: "authenticated",
    user_id: "22222222-2222-4222-8222-222222222222",
    native_session_id: "33333333-3333-4333-8333-333333333333",
    pin_configured: true,
    ciphertext: sealNativeSession(
      {
        access_token: accessToken(),
        refresh_token: "synthetic-refresh-token",
        expires_at: expiresAt,
      },
      testEnv().EVA_PATIENT_AUTH_ENCRYPTION_KEY!,
      tokenHash,
    ),
  };
}

function makeRequest(
  path: string,
  options: { method?: string; body?: unknown; headers?: Record<string, string> } = {},
) {
  const headers = new Headers(options.headers);
  if (options.body !== undefined && !headers.has("content-type"))
    headers.set("content-type", "application/json");
  return new Request(`${ORIGIN}/api/patient-auth${path}`, {
    method: options.method ?? "POST",
    headers,
    ...(options.body === undefined ? {} : { body: JSON.stringify(options.body) }),
  });
}

function upstream(value: unknown, status = 200) {
  return new Response(JSON.stringify(value), {
    status,
    headers: { "content-type": "application/json" },
  });
}

function makeFetch(
  overrides: {
    command?: (action: string, payload: Record<string, unknown>) => unknown;
    auth?: (url: URL, init: RequestInit) => unknown;
  } = {},
) {
  const calls: Array<{ url: URL; init: RequestInit; body: Record<string, unknown> | null }> = [];
  const fetchImpl: typeof fetch = async (input, init = {}) => {
    const url = new URL(input instanceof Request ? input.url : String(input));
    const actualInit = input instanceof Request && !init.method ? input : init;
    const method = actualInit.method ?? "GET";
    const rawBody = typeof actualInit.body === "string" ? actualInit.body : null;
    let body: Record<string, unknown> | null = null;
    try {
      body = rawBody ? JSON.parse(rawBody) : null;
    } catch {
      body = null;
    }
    calls.push({ url, init: actualInit, body });

    if (url.pathname.endsWith("/rest/v1/rpc/eva_patient_auth_command")) {
      return upstream(
        overrides.command?.(
          String(body?.p_action),
          (body?.p_payload ?? {}) as Record<string, unknown>,
        ) ?? {},
      );
    }
    if (url.pathname.endsWith("/rest/v1/rpc/eva_patient_auth_session_gate")) return upstream(true);
    if (url.pathname.startsWith("/auth/v1/")) {
      const result = overrides.auth?.(url, actualInit);
      if (result instanceof Response) return result;
      if (result !== undefined) return upstream(result);
      return upstream({});
    }
    return upstream({});
  };
  return { fetchImpl, calls };
}

const sameOriginHeaders = { origin: ORIGIN, "sec-fetch-site": "same-origin" };

afterEach(() => vi.restoreAllMocks());

describe("patient OTP login server boundary", () => {
  it("keeps feature-off session probing anonymous and hides other routes", async () => {
    const fetcher = makeFetch();
    const env = testEnv({ EVA_PATIENT_AUTH_ENABLED: "false" });
    const session = await createPatientAuthResponse(makeRequest("/session", { method: "GET" }), {
      env,
      fetchImpl: fetcher.fetchImpl,
    });
    expect(session.status).toBe(200);
    expect(await session.json()).toEqual({ enabled: false, state: "anonymous" });

    const otp = await createPatientAuthResponse(
      makeRequest("/otp/request", {
        body: { identifier: "5541999998888" },
        headers: sameOriginHeaders,
      }),
      { env, fetchImpl: fetcher.fetchImpl },
    );
    expect(otp.status).toBe(404);
    expect(fetcher.calls).toHaveLength(0);
  });

  it.each([
    [
      "foreign host",
      new Request("https://other.example/api/patient-auth/session", { method: "GET" }),
      404,
      "not_found",
    ],
    [
      "missing origin",
      makeRequest("/otp/request", { body: { identifier: "5541999998888" } }),
      403,
      "origin_denied",
    ],
    [
      "foreign origin",
      makeRequest("/otp/request", {
        body: { identifier: "5541999998888" },
        headers: { origin: "https://evil.example" },
      }),
      403,
      "origin_denied",
    ],
    [
      "cross-site fetch",
      makeRequest("/otp/request", {
        body: { identifier: "5541999998888" },
        headers: { ...sameOriginHeaders, "sec-fetch-site": "cross-site" },
      }),
      403,
      "origin_denied",
    ],
    [
      "wrong method",
      makeRequest("/otp/request", { method: "GET", headers: sameOriginHeaders }),
      405,
      "method_not_allowed",
    ],
    [
      "invalid JSON",
      new Request(`${ORIGIN}/api/patient-auth/otp/request`, {
        method: "POST",
        headers: { ...sameOriginHeaders, "content-type": "application/json" },
        body: "{",
      }),
      400,
      "invalid_request",
    ],
    [
      "wrong content type",
      makeRequest("/otp/request", {
        body: { identifier: "5541999998888" },
        headers: { ...sameOriginHeaders, "content-type": "text/plain" },
      }),
      400,
      "invalid_request",
    ],
  ])("rejects %s before making an upstream request", async (_name, request, status, code) => {
    const fetcher = makeFetch();
    const response = await createPatientAuthResponse(request as Request, {
      env: testEnv(),
      fetchImpl: fetcher.fetchImpl,
    });
    expect(response.status).toBe(status);
    expect(await response.json()).toMatchObject({ error: code });
    expect(fetcher.calls).toHaveLength(0);
  });

  it("requests the native Auth SMS OTP without user creation and returns only a neutral receipt", async () => {
    const fetcher = makeFetch({
      command: (action) => (action === "request" ? { phone: "+5541999998888" } : {}),
    });
    const response = await createPatientAuthResponse(
      makeRequest("/otp/request", {
        body: { identifier: "(41) 99999-8888" },
        headers: sameOriginHeaders,
      }),
      { env: testEnv(), fetchImpl: fetcher.fetchImpl },
    );

    expect(response.status).toBe(202);
    const receipt = await response.json();
    expect(receipt).toEqual({
      ok: true,
      message:
        "Se houver uma conta com esse CPF, enviamos o código para o contato cadastrado: o WhatsApp (e também o e-mail cadastrado, se houver).",
    });
    const otpCall = fetcher.calls.find(({ url }) => url.pathname.endsWith("/auth/v1/otp"));
    expect(otpCall).toBeDefined();
    expect(otpCall?.body).toMatchObject({ phone: "+5541999998888", create_user: false });
    expect(JSON.stringify(otpCall?.body)).not.toContain("password");
    expect(JSON.stringify(receipt)).not.toMatch(/access_token|refresh_token|session/i);
    const cookieHeader = response.headers.get("set-cookie") ?? "";
    for (const name of [BROWSER_COOKIE, CHALLENGE_COOKIE]) {
      const cookie = cookieHeader
        .split(/,(?=\s*__Host-)/)
        .find((part) => part.trim().startsWith(`${name}=`));
      expect(cookie).toBeDefined();
      expect(cookie).toMatch(/; Path=\//);
      expect(cookie).toMatch(/; Secure/);
      expect(cookie).toMatch(/; HttpOnly/);
      expect(cookie).toMatch(/; SameSite=Strict/);
    }
    expect(cookieHeader).not.toContain("access_token");
    expect(cookieHeader).not.toContain("refresh_token");
    const rpc = fetcher.calls.find(({ url }) => url.pathname.endsWith("/eva_patient_auth_command"));
    expect(rpc?.body).toMatchObject({
      p_action: "request",
      p_payload: {
        identifier: "41999998888",
        identifier_hash: expect.stringMatching(/^[a-f0-9]{64}$/),
        token_hash: expect.stringMatching(/^[a-f0-9]{64}$/),
        browser_hash: expect.stringMatching(/^[a-f0-9]{64}$/),
      },
    });
    expect(response.headers.get("cache-control")).toContain("no-store");
  });

  it("uses the verified Auth OTP session without a redundant user lookup and stores trust in a secure HttpOnly cookie", async () => {
    const userId = "22222222-2222-4222-8222-222222222222";
    const nativeSessionId = "33333333-3333-4333-8333-333333333333";
    const sessionAccessToken = accessToken(nativeSessionId);
    const user = { id: userId, user_metadata: { full_name: "Synthetic Patient" } };
    const fetcher = makeFetch({
      command: (action) => {
        if (action === "verify_reserve")
          return { phone: "+5541999998888", lease: "synthetic-lease", user_id: userId };
        if (action === "verify_complete") return { completed: true };
        return {};
      },
      auth: (url) => {
        if (url.pathname.endsWith("/auth/v1/verify"))
          return {
            access_token: sessionAccessToken,
            refresh_token: "synthetic-refresh-token",
            expires_in: 3600,
            expires_at: 1_900_000_000,
            token_type: "bearer",
            user,
          };
        if (url.pathname.endsWith("/auth/v1/user"))
          return upstream({ message: "temporary user lookup outage" }, 503);
        return {};
      },
    });
    const response = await createPatientAuthResponse(
      makeRequest("/otp/verify", {
        body: { code: "012345", cpf: "52998224725" },
        headers: {
          ...sameOriginHeaders,
          cookie: `${BROWSER_COOKIE}=${"b".repeat(43)}; ${CHALLENGE_COOKIE}=${"c".repeat(43)}`,
        },
      }),
      { env: testEnv(), fetchImpl: fetcher.fetchImpl },
    );

    expect(response.status).toBe(200);
    const receipt = await response.json();
    expect(receipt).toMatchObject({
      enabled: true,
      state: "authenticated",
      user: { id: userId },
      pinConfigured: false,
    });
    expect(JSON.stringify(receipt)).not.toMatch(
      /access_token|refresh_token|synthetic-refresh-token/,
    );
    const cookieHeader = response.headers.get("set-cookie") ?? "";
    const trustCookie = cookieHeader
      .split(/,(?=\s*__Host-)/)
      .find((part) => part.trim().startsWith(`${TRUST_COOKIE}=`));
    expect(trustCookie).toBeDefined();
    expect(trustCookie).toMatch(/; Path=\//);
    expect(trustCookie).toMatch(/; Secure/);
    expect(trustCookie).toMatch(/; HttpOnly/);
    expect(trustCookie).toMatch(/; SameSite=Strict/);
    expect(trustCookie).not.toContain(sessionAccessToken);
    const verifyCall = fetcher.calls.find(({ url }) => url.pathname.endsWith("/auth/v1/verify"));
    expect(verifyCall?.body).toMatchObject({
      phone: "+5541999998888",
      token: "012345",
      type: "sms",
    });
    expect(fetcher.calls.some(({ url }) => url.pathname.endsWith("/auth/v1/token"))).toBe(false);
    expect(fetcher.calls.some(({ url }) => url.pathname.endsWith("/auth/v1/user"))).toBe(false);
    const completeRpc = fetcher.calls.find(({ body }) => body?.p_action === "verify_complete");
    expect(completeRpc?.body?.p_payload).toMatchObject({ cpf_digits: "52998224725" });
  });

  it.each([
    ["missing", undefined],
    ["invalid", "11111111111"],
  ])("rejects %s CPF on OTP verification before upstream", async (_label, cpf) => {
    const fetcher = makeFetch();
    const response = await createPatientAuthResponse(
      makeRequest("/otp/verify", {
        body: { code: "012345", ...(cpf === undefined ? {} : { cpf }) },
        headers: {
          ...sameOriginHeaders,
          cookie: `${BROWSER_COOKIE}=${"d".repeat(43)}; ${CHALLENGE_COOKIE}=${"e".repeat(43)}`,
        },
      }),
      { env: testEnv(), fetchImpl: fetcher.fetchImpl },
    );
    expect(response.status).toBe(400);
    expect(await response.json()).toEqual({ error: "invalid_request" });
    expect(fetcher.calls).toHaveLength(0);
  });

  it.each(["wrong user id", "wrong native session id"])(
    "rejects a stored session with %s",
    async (mismatch) => {
      const trustToken = "m".repeat(43);
      const stored = storedSession(trustToken);
      if (mismatch === "wrong user id") stored.user_id = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa";
      else stored.native_session_id = "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb";
      const fetcher = makeFetch({
        command: (action) => (action === "session" ? stored : {}),
        auth: (url) =>
          url.pathname.endsWith("/auth/v1/user")
            ? { id: "22222222-2222-4222-8222-222222222222", user_metadata: {} }
            : {},
      });
      const response = await createPatientAuthResponse(
        makeRequest("/session", {
          method: "GET",
          headers: { cookie: `${TRUST_COOKIE}=${trustToken}` },
        }),
        { env: testEnv(), fetchImpl: fetcher.fetchImpl },
      );
      expect(response.status).toBe(401);
      expect(await response.json()).toEqual({ error: "authentication_required" });
    },
  );

  it("rejects missing refresh lease and a stale refresh completion version", async () => {
    const trustToken = "r".repeat(43);
    const expired = storedSession(trustToken, 1);
    const missingLeaseCalls: string[] = [];
    const missingLease = makeFetch({
      command: (action) => {
        missingLeaseCalls.push(action);
        if (action === "session") return expired;
        if (action === "refresh_reserve") return { lease: null };
        return {};
      },
    });
    const request = () =>
      makeRequest("/session", {
        method: "GET",
        headers: { cookie: `${TRUST_COOKIE}=${trustToken}` },
      });
    const noLeaseResponse = await createPatientAuthResponse(request(), {
      env: testEnv(),
      fetchImpl: missingLease.fetchImpl,
    });
    // Another tab holds the lease: wait for its refresh, then report "try again", not sign-out.
    expect(noLeaseResponse.status).toBe(503);
    expect(missingLeaseCalls.filter((action) => action === "session").length).toBeGreaterThan(1);
    expect(missingLeaseCalls).toContain("refresh_reserve");
    expect(missingLeaseCalls).not.toContain("refresh_complete");

    const staleCalls: Array<{ action: string; payload: Record<string, unknown> }> = [];
    const staleVersion = makeFetch({
      command: (action, payload) => {
        staleCalls.push({ action, payload });
        if (action === "session") return expired;
        if (action === "refresh_reserve")
          return { lease: "synthetic-refresh-lease", version: 4, ciphertext: expired.ciphertext };
        if (action === "refresh_complete") return { completed: false };
        return {};
      },
      auth: (url) =>
        url.pathname.includes("/auth/v1/token")
          ? {
              access_token: accessToken(),
              refresh_token: "synthetic-next-refresh-token",
              expires_in: 3600,
              expires_at: 1_900_000_000,
              token_type: "bearer",
            }
          : {},
    });
    const staleResponse = await createPatientAuthResponse(request(), {
      env: testEnv(),
      fetchImpl: staleVersion.fetchImpl,
    });
    expect(staleResponse.status).toBe(401);
    expect(
      staleCalls.some(
        ({ action, payload }) => action === "refresh_complete" && payload.version === 4,
      ),
    ).toBe(true);
    expect(staleResponse.headers.get("set-cookie")).toBeNull();
  });

  it("drops an in-flight proxy response when the device is locked before the final recheck", async () => {
    const trustToken = "p".repeat(43);
    const stored = storedSession(trustToken);
    let sessionChecks = 0;
    let upstreamCalls = 0;
    const fetcher = makeFetch({
      command: (action) => {
        if (action === "session") {
          sessionChecks += 1;
          return sessionChecks === 1 ? stored : { state: "locked" };
        }
        return {};
      },
      auth: (url) =>
        url.pathname.endsWith("/auth/v1/user")
          ? { id: stored.user_id, user_metadata: { full_name: "Synthetic Patient" } }
          : {},
    });
    const originalFetch = fetcher.fetchImpl;
    const fetchImpl: typeof fetch = async (input, init = {}) => {
      const url = new URL(input instanceof Request ? input.url : String(input));
      if (url.pathname.endsWith("/eva_client_health_snapshot")) {
        upstreamCalls += 1;
        return upstream({ snapshot: "synthetic-sensitive-result" });
      }
      return originalFetch(input, init);
    };
    const response = await createPatientAuthResponse(
      makeRequest("/proxy", {
        body: { kind: "rpc", name: "eva_client_health_snapshot", args: {} },
        headers: { ...sameOriginHeaders, cookie: `${TRUST_COOKIE}=${trustToken}` },
      }),
      { env: testEnv(), fetchImpl },
    );
    expect(upstreamCalls).toBe(1);
    expect(response.status).toBe(401);
    expect(await response.json()).toEqual({ error: "authentication_required" });
    expect(sessionChecks).toBe(2);
  });

  it.each([
    [401, 401, "patient_operation_failed"],
    [403, 403, "operation_denied"],
    [500, 400, "patient_operation_failed"],
  ])(
    "maps an upstream %i to %i so only a real 401 expires the session",
    async (upstreamStatus, status, error) => {
      const trustToken = "q".repeat(43);
      const stored = storedSession(trustToken);
      const fetcher = makeFetch({
        command: (action) => (action === "session" ? stored : {}),
        auth: (url) =>
          url.pathname.endsWith("/auth/v1/user")
            ? { id: stored.user_id, user_metadata: { full_name: "Synthetic Patient" } }
            : {},
      });
      const originalFetch = fetcher.fetchImpl;
      const fetchImpl: typeof fetch = async (input, init = {}) => {
        const url = new URL(input instanceof Request ? input.url : String(input));
        if (url.pathname.endsWith("/eva_patient_plan_claim_dependent"))
          return upstream({ code: "42501" }, upstreamStatus);
        return originalFetch(input, init);
      };
      const response = await createPatientAuthResponse(
        makeRequest("/proxy", {
          body: { kind: "rpc", name: "eva_patient_plan_claim_dependent", args: {} },
          headers: { ...sameOriginHeaders, cookie: `${TRUST_COOKIE}=${trustToken}` },
        }),
        { env: testEnv(), fetchImpl },
      );
      expect(response.status).toBe(status);
      expect(await response.json()).toEqual({ error });
    },
  );

  it.each(["wrong", "expired"])(
    "records verify failure for a %s native OTP without creating trust",
    async (variant) => {
      const actions: string[] = [];
      const fetcher = makeFetch({
        command: (action) => {
          actions.push(action);
          if (action === "verify_reserve")
            return {
              phone: "+5541999998888",
              lease: "synthetic-verify-lease",
              user_id: "22222222-2222-4222-8222-222222222222",
            };
          return {};
        },
        auth: (url) =>
          url.pathname.endsWith("/auth/v1/verify")
            ? new Response(
                JSON.stringify({
                  message: variant === "expired" ? "Token has expired" : "Invalid token",
                }),
                { status: 400 },
              )
            : {},
      });
      const response = await createPatientAuthResponse(
        makeRequest("/otp/verify", {
          body: { code: "123456", cpf: "52998224725" },
          headers: {
            ...sameOriginHeaders,
            cookie: `${BROWSER_COOKIE}=${"d".repeat(43)}; ${CHALLENGE_COOKIE}=${"e".repeat(43)}`,
          },
        }),
        { env: testEnv(), fetchImpl: fetcher.fetchImpl },
      );
      expect(response.status).toBe(401);
      expect(actions).toContain("verify_fail");
      expect(response.headers.get("set-cookie")).toBeNull();
    },
  );

  it("denies profile access while trusted device state is locked", async () => {
    const trustToken = "q".repeat(43);
    const fetcher = makeFetch({
      command: (action) => (action === "session" ? { state: "locked" } : {}),
    });
    const response = await createPatientAuthResponse(
      makeRequest("/profile", {
        body: { action: "read" },
        headers: { ...sameOriginHeaders, cookie: `${TRUST_COOKIE}=${trustToken}` },
      }),
      { env: testEnv(), fetchImpl: fetcher.fetchImpl },
    );
    expect(response.status).toBe(401);
    expect(await response.json()).toEqual({ error: "authentication_required" });
    expect(fetcher.calls.some(({ url }) => url.pathname === "/auth/v1/user")).toBe(false);
  });

  it("accepts a leading-zero four-digit PIN shape but never forwards the PIN", async () => {
    const trustToken = "t".repeat(43);
    const fetcher = makeFetch({
      command: (action, payload) => {
        if (action === "pin_login") return {};
        return {};
      },
    });
    const response = await createPatientAuthResponse(
      makeRequest("/unlock", {
        body: { pin: "0001", cpf: "52998224725" },
        headers: { ...sameOriginHeaders, cookie: `${TRUST_COOKIE}=${trustToken}` },
      }),
      { env: testEnv(), fetchImpl: fetcher.fetchImpl },
    );
    expect(response.status).toBe(401);
    expect(await response.json()).toEqual({ error: "pin_invalid" });
    const command = fetcher.calls.find(({ url }) =>
      url.pathname.endsWith("/eva_patient_auth_command"),
    );
    expect(command?.body?.p_action).toBe("pin_login");
    expect(command?.body?.p_payload).toMatchObject({
      pin_secret: expect.stringMatching(/^[a-f0-9]{64}$/),
      legacy_pin_hash: expect.stringMatching(/^[a-f0-9]{64}$/),
      identifier: "52998224725",
    });
    // Os hashes hex de 64 caracteres (pin_secret, browser_hash, ip_hash...) podem
    // conter "0001" por acaso; fora deles, nenhum valor pode carregar o PIN.
    const leaks: string[] = [];
    const walk = (value: unknown, path: string) => {
      if (typeof value === "string") {
        if (value === "0001" || (!/^[a-f0-9]{64}$/.test(value) && value.includes("0001"))) {
          leaks.push(path);
        }
      } else if (value !== null && typeof value === "object") {
        for (const [key, child] of Object.entries(value)) {
          if (key.includes("0001")) leaks.push(`${path}.${key}`);
          walk(child, `${path}.${key}`);
        }
      }
    };
    expect(command?.body).toBeDefined();
    walk(command?.body, "body");
    expect(leaks).toEqual([]);
  });

  it.each(["123", "12345", "12a4", " 123", 1234])(
    "rejects malformed PIN input %s before the command",
    async (pin) => {
      const fetcher = makeFetch();
      const response = await createPatientAuthResponse(
        makeRequest("/unlock", {
          body: { pin, cpf: "52998224725" },
          headers: { ...sameOriginHeaders, cookie: `${TRUST_COOKIE}=${"u".repeat(43)}` },
        }),
        { env: testEnv(), fetchImpl: fetcher.fetchImpl },
      );
      expect(response.status).toBe(400);
      expect(await response.json()).toEqual({ error: "invalid_request" });
      expect(fetcher.calls).toHaveLength(0);
    },
  );

  it.each([
    ["missing", undefined],
    ["invalid", "11111111111"],
  ])("rejects %s CPF on unlock before upstream", async (_label, cpf) => {
    const fetcher = makeFetch();
    const response = await createPatientAuthResponse(
      makeRequest("/unlock", {
        body: { pin: "0001", ...(cpf === undefined ? {} : { cpf }) },
        headers: { ...sameOriginHeaders, cookie: `${TRUST_COOKIE}=${"u".repeat(43)}` },
      }),
      { env: testEnv(), fetchImpl: fetcher.fetchImpl },
    );
    expect(response.status).toBe(400);
    expect(await response.json()).toEqual({ error: "invalid_request" });
    expect(fetcher.calls).toHaveLength(0);
  });

  it.each(["false", "throw"])(
    "signs out locally and emits no authenticated receipt when verify completion is %s",
    async (completion) => {
      const userId = "22222222-2222-4222-8222-222222222222";
      const nativeSessionId = "33333333-3333-4333-8333-333333333333";
      const user = { id: userId, user_metadata: { full_name: "Synthetic Patient" } };
      const fetcher = makeFetch({
        command: (action) => {
          if (action === "verify_reserve")
            return { phone: "+5541999998888", lease: "synthetic-lease", user_id: userId };
          if (action === "verify_complete") {
            if (completion === "throw") throw new Error("synthetic completion failure");
            return { completed: false };
          }
          return {};
        },
        auth: (url) => {
          if (url.pathname.endsWith("/auth/v1/verify"))
            return {
              access_token: accessToken(nativeSessionId),
              refresh_token: "synthetic-refresh-token",
              expires_in: 3600,
              expires_at: 1_900_000_000,
              token_type: "bearer",
              user,
            };
          if (url.pathname.endsWith("/auth/v1/user")) return user;
          return {};
        },
      });
      const response = await createPatientAuthResponse(
        makeRequest("/otp/verify", {
          body: { code: "012345", cpf: "52998224725" },
          headers: {
            ...sameOriginHeaders,
            cookie: `${BROWSER_COOKIE}=${"d".repeat(43)}; ${CHALLENGE_COOKIE}=${"e".repeat(43)}`,
          },
        }),
        { env: testEnv(), fetchImpl: fetcher.fetchImpl },
      );
      expect(response.status).toBe(401);
      const receipt = await response.json();
      expect(receipt).toEqual({ error: "authentication_required" });
      expect(response.headers.get("set-cookie")).toBeNull();
      expect(fetcher.calls.some(({ url }) => url.pathname.endsWith("/auth/v1/logout"))).toBe(true);
      expect(JSON.stringify(receipt)).not.toContain("Synthetic Patient");
      expect(fetcher.calls.some(({ body }) => body?.p_action === "verify_fail")).toBe(true);
    },
  );

  it("rejects proxy calls for a locked browser before accessing Auth", async () => {
    const trustToken = "l".repeat(43);
    const fetcher = makeFetch({
      command: (action) => (action === "session" ? { state: "locked" } : {}),
    });
    const response = await createPatientAuthResponse(
      makeRequest("/proxy", {
        body: { kind: "rpc", name: "eva_client_health_snapshot", args: {} },
        headers: { ...sameOriginHeaders, cookie: `${TRUST_COOKIE}=${trustToken}` },
      }),
      { env: testEnv(), fetchImpl: fetcher.fetchImpl },
    );
    expect(response.status).toBe(401);
    expect(await response.json()).toEqual({ error: "authentication_required" });
    expect(fetcher.calls.some(({ url }) => url.pathname === "/auth/v1/user")).toBe(false);
    expect(
      fetcher.calls.some(({ url }) => url.pathname.endsWith("/eva_client_health_snapshot")),
    ).toBe(false);
  });

  it("denies operations outside the proxy allowlist before requiring a session", async () => {
    const fetcher = makeFetch();
    const response = await createPatientAuthResponse(
      makeRequest("/proxy", {
        body: { kind: "function", name: "eva-admin-delete-everything", args: {} },
        headers: sameOriginHeaders,
      }),
      { env: testEnv(), fetchImpl: fetcher.fetchImpl },
    );
    expect(response.status).toBe(403);
    expect(await response.json()).toEqual({ error: "operation_denied" });
    expect(fetcher.calls).toHaveLength(0);
  });

  it.each(["recheck", "commit"])(
    "forwards only the native identity/proof for appointment %s and rechecks the session",
    async (action) => {
      const trustToken = "a".repeat(43);
      const stored = storedSession(trustToken);
      const fetcher = makeFetch({
        command: (name) => (name === "session" ? stored : {}),
        auth: () => ({ id: stored.user_id, user_metadata: {} }),
      });
      const args = { request_id: "11111111-1111-4111-8111-111111111111", action };
      const response = await createPatientAuthResponse(
        makeRequest("/proxy", {
          body: { kind: "function", name: "eva-clinic-appointment", args },
          headers: { ...sameOriginHeaders, cookie: `${TRUST_COOKIE}=${trustToken}` },
        }),
        { env: testEnv(), fetchImpl: fetcher.fetchImpl },
      );
      expect(response.status).toBe(200);
      const appointment = fetcher.calls.find(({ url }) =>
        url.pathname.endsWith("/functions/v1/eva-clinic-appointment"),
      );
      expect(appointment?.body).toEqual(args);
      const headers = new Headers(appointment?.init.headers);
      expect(headers.get("authorization")).toBe(`Bearer ${accessToken()}`);
      expect(headers.get("x-eva-patient-proof")).toBe(
        patientAuthDigest(testEnv().EVA_PATIENT_AUTH_PEPPER!, "proof", trustToken),
      );
      expect(JSON.stringify(appointment)).not.toContain(testEnv().SUPABASE_SERVICE_ROLE_KEY);
      expect(fetcher.calls.filter(({ body }) => body?.p_action === "session")).toHaveLength(2);
    },
  );

  it.each([
    undefined,
    [],
    { request_id: "invalid", action: "recheck" },
    { request_id: "11111111-1111-4111-8111-111111111111", action: "delete" },
    {
      request_id: "11111111-1111-4111-8111-111111111111",
      action: "commit",
      patient_cpf: "00000000000",
    },
    { request_id: "11111111-1111-4111-8111-111111111111", action: "recheck", user_id: "other" },
  ])("denies appointment payload expansion before any upstream request (%j)", async (args) => {
    const fetcher = makeFetch();
    const response = await createPatientAuthResponse(
      makeRequest("/proxy", {
        body: { kind: "function", name: "eva-clinic-appointment", args },
        headers: sameOriginHeaders,
      }),
      { env: testEnv(), fetchImpl: fetcher.fetchImpl },
    );
    expect(response.status).toBe(403);
    expect(fetcher.calls).toHaveLength(0);
  });

  it.each(["locked", "locked_during_request", "ownership_denied", "proof_denied"])(
    "withholds appointment data on %s",
    async (failure) => {
      const trustToken = "n".repeat(43);
      const stored = storedSession(trustToken);
      let checks = 0;
      let appointments = 0;
      const mock = makeFetch({
        command: (action) => {
          if (action !== "session") return {};
          checks += 1;
          return failure === "locked" || (failure === "locked_during_request" && checks > 1)
            ? { state: "locked" }
            : stored;
        },
        auth: () => ({ id: stored.user_id, user_metadata: {} }),
      });
      const fetchImpl: typeof fetch = async (input, init) => {
        const url = String(input);
        if (url.endsWith("/eva_patient_auth_session_gate") && failure === "proof_denied")
          return upstream(false);
        if (url.endsWith("/functions/v1/eva-clinic-appointment")) {
          appointments += 1;
          return failure === "ownership_denied"
            ? upstream({ error: "clinic_request_forbidden" }, 403)
            : upstream({ privateAppointment: true });
        }
        return mock.fetchImpl(input, init);
      };
      const response = await createPatientAuthResponse(
        makeRequest("/proxy", {
          body: {
            kind: "function",
            name: "eva-clinic-appointment",
            args: { request_id: "11111111-1111-4111-8111-111111111111", action: "recheck" },
          },
          headers: { ...sameOriginHeaders, cookie: `${TRUST_COOKIE}=${trustToken}` },
        }),
        { env: testEnv(), fetchImpl },
      );
      // A refused operation is 403 and keeps the session; a dead session is 401.
      expect(response.status).toBe(failure === "ownership_denied" ? 403 : 401);
      expect(await response.text()).not.toContain("privateAppointment");
      expect(appointments).toBe(["locked", "proof_denied"].includes(failure) ? 0 : 1);
    },
  );

  it.each([
    [
      "rpc",
      "eva_patient_postpaid_life_add",
      { message: "patient_postpaid_lives_full", code: "P0001" },
      "patient_postpaid_lives_full",
    ],
    [
      "function",
      "eva-clinic-emergency-session",
      { error: { code: "clinic_benefit_unavailable", message: "x" } },
      "clinic_benefit_unavailable",
    ],
    [
      "rpc",
      "eva_patient_postpaid_life_add",
      { message: "Could not find the function public.eva_patient_postpaid_life_add" },
      "patient_operation_failed",
    ],
    [
      "rpc",
      "eva_patient_postpaid_life_add",
      { message: "internal_detail" },
      "patient_operation_failed",
    ],
  ])(
    "forwards only a stable business refusal code from %s %s",
    async (kind, name, upstreamBody, expected) => {
      const trustToken = "n".repeat(43);
      const stored = storedSession(trustToken);
      const mock = makeFetch({
        command: (action) => (action === "session" ? stored : {}),
        auth: () => ({ id: stored.user_id, user_metadata: {} }),
      });
      const fetchImpl: typeof fetch = async (input, init) => {
        const url = String(input);
        if (url.endsWith(`/${name}`)) return upstream(upstreamBody, 409);
        return mock.fetchImpl(input, init);
      };
      const response = await createPatientAuthResponse(
        makeRequest("/proxy", {
          body: { kind, name, args: {} },
          headers: { ...sameOriginHeaders, cookie: `${TRUST_COOKIE}=${trustToken}` },
        }),
        { env: testEnv(), fetchImpl },
      );
      expect(response.status).toBe(400);
      expect(await response.json()).toEqual({ error: expected });
    },
  );

  it("keeps earlier challenge tokens when a resend is requested", async () => {
    const previous = ["p", "q", "r", "s", "t"].map((letter) => letter.repeat(43));
    const fetcher = makeFetch();
    const response = await createPatientAuthResponse(
      makeRequest("/otp/request", {
        body: { identifier: "52998224725" },
        headers: {
          ...sameOriginHeaders,
          cookie: `${BROWSER_COOKIE}=${"b".repeat(43)}; ${CHALLENGE_COOKIE}=${previous.join(".")}`,
        },
      }),
      { env: testEnv(), fetchImpl: fetcher.fetchImpl },
    );
    expect(response.status).toBe(202);
    const challengeCookie = (response.headers.get("set-cookie") ?? "")
      .split(/,(?=\s*__Host-)/)
      .find((part) => part.trim().startsWith(`${CHALLENGE_COOKIE}=`))!;
    const tokens = challengeCookie
      .trim()
      .slice(CHALLENGE_COOKIE.length + 1)
      .split(";")[0]
      .split(".");
    expect(tokens).toHaveLength(5);
    expect(tokens[0]).toMatch(/^[A-Za-z0-9_-]{43}$/);
    expect(previous).not.toContain(tokens[0]);
    expect(tokens.slice(1)).toEqual(previous.slice(0, 4));
    const rpc = fetcher.calls.find(({ body }) => body?.p_action === "request");
    expect(rpc?.body?.p_payload).toMatchObject({ token_hash: hashBrowserToken(tokens[0]) });
  });

  it("verifies the delivered code after a denied resend left a newer unreserved token", async () => {
    const userId = "22222222-2222-4222-8222-222222222222";
    const denied = "n".repeat(43),
      delivered = "o".repeat(43);
    const reserveHashes: unknown[] = [];
    const fetcher = makeFetch({
      command: (action, payload) => {
        if (action === "verify_reserve") {
          reserveHashes.push(payload.token_hash);
          return payload.token_hash === hashBrowserToken(delivered)
            ? { phone: "+5541999998888", lease: "synthetic-lease", user_id: userId }
            : {};
        }
        if (action === "verify_complete") return { completed: true };
        return {};
      },
      auth: (url) =>
        url.pathname.endsWith("/auth/v1/verify")
          ? {
              access_token: accessToken(),
              refresh_token: "synthetic-refresh-token",
              expires_in: 3600,
              expires_at: 1_900_000_000,
              token_type: "bearer",
              user: { id: userId, user_metadata: {} },
            }
          : {},
    });
    const response = await createPatientAuthResponse(
      makeRequest("/otp/verify", {
        body: { code: "012345", cpf: "52998224725" },
        headers: {
          ...sameOriginHeaders,
          cookie: `${BROWSER_COOKIE}=${"b".repeat(43)}; ${CHALLENGE_COOKIE}=${denied}.${delivered}`,
        },
      }),
      { env: testEnv(), fetchImpl: fetcher.fetchImpl },
    );
    expect(response.status).toBe(200);
    expect(reserveHashes).toEqual([hashBrowserToken(denied), hashBrowserToken(delivered)]);
    const completeRpc = fetcher.calls.find(({ body }) => body?.p_action === "verify_complete");
    expect(completeRpc?.body?.p_payload).toMatchObject({
      token_hash: hashBrowserToken(delivered),
      lease: "synthetic-lease",
    });
  });

  it.each([
    ["too many tokens", Array.from({ length: 6 }, () => "c".repeat(43)).join(".")],
    ["a malformed token", `${"c".repeat(43)}.short`],
  ])("rejects a challenge cookie with %s before upstream", async (_label, value) => {
    const fetcher = makeFetch();
    const response = await createPatientAuthResponse(
      makeRequest("/otp/verify", {
        body: { code: "012345", cpf: "52998224725" },
        headers: {
          ...sameOriginHeaders,
          cookie: `${BROWSER_COOKIE}=${"b".repeat(43)}; ${CHALLENGE_COOKIE}=${value}`,
        },
      }),
      { env: testEnv(), fetchImpl: fetcher.fetchImpl },
    );
    expect(response.status).toBe(401);
    expect(fetcher.calls).toHaveLength(0);
  });

  it("signs out a native OTP session that belongs to a different user than reserved", async () => {
    const fetcher = makeFetch({
      command: (action) =>
        action === "verify_reserve"
          ? {
              phone: "+5541999998888",
              lease: "synthetic-lease",
              user_id: "22222222-2222-4222-8222-222222222222",
            }
          : {},
      auth: (url) =>
        url.pathname.endsWith("/auth/v1/verify")
          ? {
              access_token: accessToken(),
              refresh_token: "synthetic-refresh-token",
              expires_in: 3600,
              expires_at: 1_900_000_000,
              token_type: "bearer",
              user: { id: "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa", user_metadata: {} },
            }
          : {},
    });
    const response = await createPatientAuthResponse(
      makeRequest("/otp/verify", {
        body: { code: "012345", cpf: "52998224725" },
        headers: {
          ...sameOriginHeaders,
          cookie: `${BROWSER_COOKIE}=${"b".repeat(43)}; ${CHALLENGE_COOKIE}=${"c".repeat(43)}`,
        },
      }),
      { env: testEnv(), fetchImpl: fetcher.fetchImpl },
    );
    expect(response.status).toBe(401);
    expect(fetcher.calls.some(({ url }) => url.pathname.endsWith("/auth/v1/logout"))).toBe(true);
    expect(fetcher.calls.some(({ body }) => body?.p_action === "verify_fail")).toBe(true);
    expect(fetcher.calls.some(({ body }) => body?.p_action === "verify_complete")).toBe(false);
  });

  it("rejects password based patient registration through the BFF", async () => {
    const fetcher = makeFetch();
    const response = await createPatientAuthResponse(
      makeRequest("/registration/start", {
        body: { fullName: "Synthetic Patient", password: "synthetic password" },
        headers: sameOriginHeaders,
      }),
      { env: testEnv(), fetchImpl: fetcher.fetchImpl },
    );
    expect(response.status).toBe(400);
    expect(await response.json()).toEqual({ error: "invalid_request" });
    expect(fetcher.calls).toHaveLength(0);
  });
});
