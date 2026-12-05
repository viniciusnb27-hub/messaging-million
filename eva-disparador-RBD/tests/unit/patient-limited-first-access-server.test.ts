import { afterEach, describe, expect, it, vi } from "vitest";
import { createPatientAuthResponse } from "@/lib/patient-auth-server";
import { openNativeSession, patientAuthDigest, sealNativeSession } from "@/lib/patient-auth-crypto";

const ORIGIN = "https://app.mobimedical.com.br";
const SUPABASE_URL = "https://synthetic-limited-access.supabase.co";
const ENCRYPTION_KEY = Buffer.alloc(32, 41).toString("base64");
const PEPPER = "synthetic-limited-first-access-pepper-0123456789";
const BROWSER_COOKIE = "__Host-eva-patient-browser";
const INITIAL_ACCESS_COOKIE = "__Host-eva-patient-initial-access";
const BROWSER = "b".repeat(43);
const OTHER_BROWSER = "c".repeat(43);
const HANDOFF = `12345678-1234-4234-8234-1234567890ab.${"A".repeat(43)}`;
const LINK_CHALLENGE = `22345678-1234-4234-8234-1234567890ab.${"B".repeat(43)}`;

function env(): NodeJS.ProcessEnv {
  return {
    EVA_PATIENT_AUTH_ENABLED: "true",
    EVA_PATIENT_AUTH_ENCRYPTION_KEY: ENCRYPTION_KEY,
    EVA_PATIENT_AUTH_PEPPER: PEPPER,
    SUPABASE_URL,
    SUPABASE_PUBLISHABLE_KEY: "synthetic-limited-access-publishable-key",
    SUPABASE_SERVICE_ROLE_KEY: "synthetic-limited-access-service-role-key",
  };
}

function jsonResponse(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "content-type": "application/json" },
  });
}

function request(
  action: string,
  options: {
    method?: string;
    body?: Record<string, unknown>;
    browser?: string;
    accessCookie?: string;
    origin?: string | null;
    secFetchSite?: string | null;
  } = {},
): Request {
  const headers = new Headers();
  if (options.method !== "GET") {
    headers.set("content-type", "application/json");
    if (options.origin !== null) headers.set("origin", options.origin ?? ORIGIN);
    if (options.secFetchSite !== null)
      headers.set("sec-fetch-site", options.secFetchSite ?? "same-origin");
  }
  const cookies = [
    options.browser ? `${BROWSER_COOKIE}=${options.browser}` : "",
    options.accessCookie ? `${INITIAL_ACCESS_COOKIE}=${options.accessCookie}` : "",
  ].filter(Boolean);
  if (cookies.length) headers.set("cookie", cookies.join("; "));
  return new Request(`${ORIGIN}/api/patient-auth/first-access/${action}`, {
    method: options.method ?? "POST",
    headers,
    ...(options.body === undefined ? {} : { body: JSON.stringify(options.body) }),
  });
}

function limitedCookie(browser: string, token = HANDOFF, expiresAt = Date.now() / 1000 + 3600) {
  const binding = patientAuthDigest(PEPPER, "limited-first-access-cookie", browser);
  return sealNativeSession(
    {
      access_token: token,
      refresh_token: "limited-first-access-only",
      expires_at: expiresAt,
    },
    ENCRYPTION_KEY,
    binding,
  );
}

function tamperedLimitedCookie(browser: string): string {
  const sealed = limitedCookie(browser);
  const parts = sealed.split(".");
  const ciphertext = parts[3];
  const index = Math.floor(ciphertext.length / 2);
  parts[3] = `${ciphertext.slice(0, index)}${ciphertext[index] === "A" ? "B" : "A"}${ciphertext.slice(index + 1)}`;
  return parts.join(".");
}

function onboarding(overrides: Record<string, unknown> = {}) {
  return {
    state: "onboarding",
    limited: true,
    pinConfigured: false,
    unlocked: false,
    expiresAt: new Date(Date.now() + 60 * 60 * 1000).toISOString(),
    ...overrides,
  };
}

type EdgeCall = { body: Record<string, unknown>; headers: Headers; url: URL };

function edgeHarness(handler: (call: EdgeCall, index: number) => unknown) {
  const calls: EdgeCall[] = [];
  const fetchImpl: typeof fetch = async (input, init = {}) => {
    const url = new URL(
      typeof input === "string" ? input : input instanceof URL ? input.href : input.url,
    );
    const headers = new Headers(
      init.headers ?? (input instanceof Request ? input.headers : undefined),
    );
    const rawBody = typeof init.body === "string" ? init.body : "";
    if (url.pathname !== "/functions/v1/eva-patient-clinic-handoff")
      throw new Error(`Unexpected synthetic fetch: ${url.origin}${url.pathname}`);
    const call = { url, headers, body: JSON.parse(rawBody) as Record<string, unknown> };
    calls.push(call);
    const result = handler(call, calls.length - 1);
    return result instanceof Response ? result : jsonResponse(result);
  };
  return { calls, fetchImpl };
}

function cookieValue(response: Response, name: string): string {
  const cookies = response.headers.getSetCookie();
  const cookie = cookies.find((value) => value.startsWith(`${name}=`));
  if (!cookie) throw new Error(`Missing cookie ${name}`);
  return cookie.slice(name.length + 1).split(";")[0];
}

afterEach(() => vi.restoreAllMocks());

describe("limited WhatsApp first-access BFF boundary", () => {
  it("redeems identity into a browser-bound HttpOnly cookie and returns only the onboarding DTO", async () => {
    const fetcher = edgeHarness((call) => {
      if (call.body.action === "confirm_initial_identity") return { handoffToken: HANDOFF };
      if (call.body.action === "initial_session")
        return onboarding({ unlocked: true, firstName: "Maria" });
      throw new Error(`Unexpected limited action ${String(call.body.action)}`);
    });
    const response = await createPatientAuthResponse(
      request("redeem", {
        body: { challenge: LINK_CHALLENGE, cpf: "52998224725" },
        browser: BROWSER,
      }),
      { env: env(), fetchImpl: fetcher.fetchImpl },
    );

    expect(response.status).toBe(200);
    const dto = await response.json();
    expect(dto).toEqual({
      state: "onboarding",
      limited: true,
      pinConfigured: false,
      unlocked: true,
      expiresAt: expect.any(String),
      firstName: "Maria",
    });
    expect(JSON.stringify(dto)).not.toContain(HANDOFF);
    expect(JSON.stringify(dto)).not.toContain("user_id");
    expect(fetcher.calls.map(({ body }) => body)).toEqual([
      { action: "confirm_initial_identity", challenge: LINK_CHALLENGE, cpf: "52998224725" },
      { action: "initial_session", challenge: HANDOFF },
    ]);
    expect(
      fetcher.calls.every(
        ({ url }) => url.href === `${SUPABASE_URL}/functions/v1/eva-patient-clinic-handoff`,
      ),
    ).toBe(true);
    expect(fetcher.calls.every(({ headers }) => headers.get("origin") === ORIGIN)).toBe(true);

    const sealed = cookieValue(response, INITIAL_ACCESS_COOKIE);
    expect(sealed).not.toContain(HANDOFF);
    expect(sealed).toMatch(/^v1\./);
    expect(
      openNativeSession(
        sealed,
        ENCRYPTION_KEY,
        patientAuthDigest(PEPPER, "limited-first-access-cookie", BROWSER),
      ),
    ).toEqual({
      access_token: HANDOFF,
      refresh_token: "limited-first-access-only",
      expires_at: expect.any(Number),
    });
    const setCookies = response.headers.getSetCookie();
    expect(setCookies.find((value) => value.startsWith(`${INITIAL_ACCESS_COOKIE}=`))).toContain(
      "Max-Age=7200; Path=/; Secure; HttpOnly; SameSite=Strict",
    );
    expect(setCookies.find((value) => value.startsWith(`${BROWSER_COOKIE}=`))).toContain(
      "HttpOnly",
    );
  });

  it("retains the sealed capability when the initial-session RPC fails, then reload recovers it", async () => {
    let failInitialSession = true;
    const fetcher = edgeHarness((call) => {
      if (call.body.action === "confirm_initial_identity") return { handoffToken: HANDOFF };
      if (call.body.action === "initial_session" && failInitialSession)
        return jsonResponse({ message: "synthetic unavailable" }, 503);
      if (call.body.action === "initial_session") return onboarding({ pinConfigured: true });
      throw new Error(`Unexpected limited action ${String(call.body.action)}`);
    });
    const redeemed = await createPatientAuthResponse(
      request("redeem", {
        body: { challenge: LINK_CHALLENGE, cpf: "52998224725" },
        browser: BROWSER,
      }),
      { env: env(), fetchImpl: fetcher.fetchImpl },
    );

    expect(redeemed.status).toBe(503);
    const sealed = cookieValue(redeemed, INITIAL_ACCESS_COOKIE);
    expect(
      openNativeSession(
        sealed,
        ENCRYPTION_KEY,
        patientAuthDigest(PEPPER, "limited-first-access-cookie", BROWSER),
      ).access_token,
    ).toBe(HANDOFF);

    failInitialSession = false;
    const recovered = await createPatientAuthResponse(
      request("session", {
        method: "GET",
        browser: BROWSER,
        accessCookie: sealed,
      }),
      { env: env(), fetchImpl: fetcher.fetchImpl },
    );
    expect(recovered.status).toBe(200);
    expect(await recovered.json()).toMatchObject({
      state: "onboarding",
      limited: true,
      pinConfigured: true,
    });
    expect(fetcher.calls.map(({ body }) => body.action)).toEqual([
      "confirm_initial_identity",
      "initial_session",
      "initial_session",
    ]);
  });

  it.each([
    ["different browser", limitedCookie(OTHER_BROWSER), BROWSER],
    ["tampered ciphertext", tamperedLimitedCookie(BROWSER), BROWSER],
    ["expired capability", limitedCookie(BROWSER, HANDOFF, Date.now() / 1000 - 1), BROWSER],
  ])(
    "fails closed for a %s capability without calling the Edge Function",
    async (_name, sealed, browser) => {
      const fetcher = edgeHarness(() => {
        throw new Error("Invalid capability must not reach the Edge Function");
      });
      const response = await createPatientAuthResponse(
        request("session", { method: "GET", browser, accessCookie: sealed }),
        { env: env(), fetchImpl: fetcher.fetchImpl },
      );
      expect(response.status).toBe(200);
      expect(await response.json()).toEqual({ state: "unavailable", limited: true });
      expect(fetcher.calls).toHaveLength(0);
    },
  );

  it("accepts a no-Origin GET session probe but blocks a cross-origin POST before any upstream call", async () => {
    const fetcher = edgeHarness(() => onboarding());
    const session = await createPatientAuthResponse(
      request("session", {
        method: "GET",
        browser: BROWSER,
        accessCookie: limitedCookie(BROWSER),
      }),
      { env: env(), fetchImpl: fetcher.fetchImpl },
    );
    expect(session.status).toBe(200);
    expect((await session.json()).state).toBe("onboarding");

    const before = fetcher.calls.length;
    const denied = await createPatientAuthResponse(
      request("pin", {
        body: {
          fullName: "Pessoa Sintetica",
          pin: "1234",
          confirmation: "1234",
          consentAccepted: true,
        },
        browser: BROWSER,
        accessCookie: limitedCookie(BROWSER),
        origin: "https://evil.example",
      }),
      { env: env(), fetchImpl: fetcher.fetchImpl },
    );
    expect(denied.status).toBe(403);
    expect(await denied.json()).toEqual({ error: "origin_denied" });
    expect(fetcher.calls).toHaveLength(before);
  });

  it.each([
    [{ fullName: "Pessoa Sintetica", pin: "123", confirmation: "123", consentAccepted: true }],
    [{ fullName: "Pessoa Sintetica", pin: "1234", confirmation: "4321", consentAccepted: true }],
    [{ fullName: "Pessoa Sintetica", pin: "1234", confirmation: "1234", consentAccepted: false }],
    [{ fullName: "  AB  ", pin: "1234", confirmation: "1234", consentAccepted: true }],
  ])("rejects invalid initial PIN setup input before calling the Edge Function", async (body) => {
    const fetcher = edgeHarness(() => {
      throw new Error("Invalid PIN input must not reach the Edge Function");
    });
    const response = await createPatientAuthResponse(
      request("pin", { body, browser: BROWSER, accessCookie: limitedCookie(BROWSER) }),
      { env: env(), fetchImpl: fetcher.fetchImpl },
    );
    expect(response.status).toBe(400);
    expect(await response.json()).toEqual({ error: "invalid_request" });
    expect(fetcher.calls).toHaveLength(0);
  });

  it("sends only the scoped initial-PIN command and rejects non-onboarding Edge results", async () => {
    const fetcher = edgeHarness((call) => {
      expect(call.body).toEqual({
        action: "initial_pin",
        challenge: HANDOFF,
        fullName: "Pessoa Sintetica",
        pin: "1234",
        confirmation: "1234",
        consentAccepted: true,
      });
      return { state: "authenticated", limited: false, user_id: "must-not-leak" };
    });
    const response = await createPatientAuthResponse(
      request("pin", {
        body: {
          fullName: "  Pessoa Sintetica  ",
          pin: "1234",
          confirmation: "1234",
          consentAccepted: true,
        },
        browser: BROWSER,
        accessCookie: limitedCookie(BROWSER),
      }),
      { env: env(), fetchImpl: fetcher.fetchImpl },
    );
    expect(response.status).toBe(401);
    expect(await response.json()).toEqual({ error: "authentication_required" });
    expect(JSON.stringify(fetcher.calls[0].body)).not.toContain("user_id");
  });

  it("logs out only the limited capability and never signs out a native Auth session", async () => {
    const fetcher = edgeHarness((call) => {
      expect(call.body).toEqual({ action: "initial_logout", challenge: HANDOFF });
      return { accepted: true };
    });
    const response = await createPatientAuthResponse(
      request("logout", { body: {}, browser: BROWSER, accessCookie: limitedCookie(BROWSER) }),
      { env: env(), fetchImpl: fetcher.fetchImpl },
    );
    expect(response.status).toBe(200);
    expect(await response.json()).toEqual({ state: "unavailable", limited: true });
    expect(response.headers.getSetCookie()).toContain(
      `${INITIAL_ACCESS_COOKIE}=; Max-Age=0; Path=/; Secure; HttpOnly; SameSite=Strict`,
    );
    expect(fetcher.calls.map(({ body }) => body.action)).toEqual(["initial_logout"]);
  });

  it("clears the local capability but does not report logout success when the Edge action fails", async () => {
    const fetcher = edgeHarness(() => jsonResponse({ message: "synthetic unavailable" }, 503));
    const response = await createPatientAuthResponse(
      request("logout", { body: {}, browser: BROWSER, accessCookie: limitedCookie(BROWSER) }),
      { env: env(), fetchImpl: fetcher.fetchImpl },
    );

    expect(response.status).toBe(503);
    expect(await response.json()).toEqual({ error: "patient_auth_unavailable" });
    expect(response.headers.getSetCookie()).toContain(
      `${INITIAL_ACCESS_COOKIE}=; Max-Age=0; Path=/; Secure; HttpOnly; SameSite=Strict`,
    );
    expect(fetcher.calls.map(({ body }) => body)).toEqual([
      { action: "initial_logout", challenge: HANDOFF },
    ]);
  });

  it("does not expose an invalid/dead guest capability as an onboarding session", async () => {
    const fetcher = edgeHarness(() => ({
      state: "anonymous",
      limited: false,
      user_id: "must-not-leak",
    }));
    const response = await createPatientAuthResponse(
      request("session", { method: "GET", browser: BROWSER, accessCookie: limitedCookie(BROWSER) }),
      { env: env(), fetchImpl: fetcher.fetchImpl },
    );
    expect(response.status).toBe(200);
    expect(await response.json()).toEqual({ state: "unavailable", limited: true });
    expect(fetcher.calls.map(({ body }) => body)).toEqual([
      { action: "initial_session", challenge: HANDOFF },
    ]);
  });
});
