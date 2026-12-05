import { describe, expect, it } from "vitest";
import { createPatientAuthResponse } from "@/lib/patient-auth-server";
import { hashBrowserToken, patientAuthDigest, sealNativeSession } from "@/lib/patient-auth-crypto";
import { PATIENT_TERMS_OF_USE } from "@/lib/patient-terms-of-use";

// Synthetic only: every Supabase, Auth and Edge answer comes from makeFetch.
const ORIGIN = "https://app.mobimedical.com.br";
const TRUST_COOKIE = "__Host-eva-patient-trust";
const BROWSER_COOKIE = "__Host-eva-patient-browser";
const REGISTRATION_COOKIE = "__Host-eva-patient-registration";
const USER_ID = "22222222-2222-4222-8222-222222222222";
const SESSION = "33333333-3333-4333-8333-333333333333";
const NEW_SESSION = "44444444-4444-4444-8444-444444444444";
const LEASE = "66666666-6666-4666-8666-666666666666";
const CONTRACT = "88888888-8888-4888-8888-888888888888";
const PEPPER = Buffer.alloc(32, 29).toString("base64url");
const ENCRYPTION_KEY = Buffer.alloc(32, 17).toString("base64");
const trust = "t".repeat(43);

const env = {
  EVA_PATIENT_AUTH_ENABLED: "true",
  EVA_PATIENT_AUTH_ENCRYPTION_KEY: ENCRYPTION_KEY,
  EVA_PATIENT_AUTH_PEPPER: PEPPER,
  SUPABASE_URL: "https://synthetic-project.supabase.co",
  SUPABASE_PUBLISHABLE_KEY: "synthetic-publishable-key",
  SUPABASE_SERVICE_ROLE_KEY: "synthetic-service-role-key",
} as NodeJS.ProcessEnv;

const accessToken = (sessionId: string) =>
  `header.${Buffer.from(JSON.stringify({ session_id: sessionId })).toString("base64url")}.signature`;
const user = { id: USER_ID, user_metadata: { full_name: "Paciente Sintético" } };
const sealedAt = (sessionId: string, expiresAt: number) =>
  sealNativeSession(
    {
      access_token: accessToken(sessionId),
      refresh_token: `refresh-${sessionId}`,
      expires_at: expiresAt,
    },
    ENCRYPTION_KEY,
    hashBrowserToken(trust),
  );
const storedSession = (ciphertext: string, sessionId = SESSION) => ({
  state: "authenticated",
  user_id: USER_ID,
  native_session_id: sessionId,
  pin_configured: true,
  unlocked_until: "2099-01-01T00:00:00Z",
  ciphertext,
});
const fresh = () => sealedAt(SESSION, Math.floor(Date.now() / 1000) + 3600);

function request(path: string, body?: unknown, cookie = `${TRUST_COOKIE}=${trust}`) {
  return new Request(`${ORIGIN}/api/patient-auth${path}`, {
    method: body === undefined ? "GET" : "POST",
    headers: {
      origin: ORIGIN,
      "sec-fetch-site": "same-origin",
      ...(body === undefined ? {} : { "content-type": "application/json" }),
      ...(cookie ? { cookie } : {}),
    },
    ...(body === undefined ? {} : { body: JSON.stringify(body) }),
  });
}

type Reply = unknown | Response;
type Call = { url: URL; method: string; body: Record<string, unknown> | null };
function makeFetch(handlers: {
  command?: (action: string, payload: Record<string, unknown>) => Reply;
  auth?: (url: URL, body: Record<string, unknown> | null, method: string) => Reply;
  upstream?: (url: URL, body: Record<string, unknown> | null) => Reply;
}) {
  const calls: Call[] = [];
  const json = (value: unknown, status = 200) =>
    new Response(JSON.stringify(value), {
      status,
      headers: { "content-type": "application/json" },
    });
  const wrap = (value: Reply) => (value instanceof Response ? value : json(value ?? {}));
  const fetchImpl: typeof fetch = async (input, init = {}) => {
    const url = new URL(input instanceof Request ? input.url : String(input));
    const body = typeof init.body === "string" ? JSON.parse(init.body) : null;
    calls.push({ url, method: init.method ?? "GET", body });
    if (url.pathname.endsWith("/rpc/eva_patient_auth_command"))
      return wrap(handlers.command?.(String(body?.p_action), body?.p_payload ?? {}) ?? {});
    if (url.pathname.endsWith("/rpc/eva_patient_auth_session_gate")) return json(true);
    if (url.pathname.startsWith("/auth/v1/")) {
      const answer = handlers.auth?.(url, body, init.method ?? "GET");
      if (answer !== undefined) return wrap(answer);
      return url.pathname === "/auth/v1/user" ? json(user) : json({});
    }
    return wrap(handlers.upstream?.(url, body) ?? {});
  };
  const actions = () =>
    calls
      .filter(({ url }) => url.pathname.endsWith("/rpc/eva_patient_auth_command"))
      .map(({ body }) => String(body?.p_action));
  return { fetchImpl, calls, actions };
}
const postgrestError = (status: number, message: string) =>
  new Response(JSON.stringify({ code: status === 403 ? "42501" : "22023", message }), {
    status,
    headers: { "content-type": "application/json" },
  });

describe("business refusals reach the portal with their own code", () => {
  const session = (action: string) => (action === "session" ? storedSession(fresh()) : {});

  it.each([
    ["patient_postpaid_lives_full", 403, 403],
    ["sales_proposal_lead_mismatch", 403, 403],
    ["patient_terms_acceptance_required", 403, 403],
    ["patient_plan_slot_identity_conflict", 400, 400],
  ])("%s (upstream %i) crosses /proxy as itself", async (code, upstreamStatus, status) => {
    const fetcher = makeFetch({
      command: session,
      upstream: () => postgrestError(upstreamStatus, code),
    });
    const response = await createPatientAuthResponse(
      request("/proxy", { kind: "rpc", name: "eva_patient_postpaid_life_add", args: {} }),
      { env, fetchImpl: fetcher.fetchImpl },
    );
    expect(response.status).toBe(status);
    expect(await response.json()).toEqual({ error: code });
  });

  it("keeps an unexplained 403 as operation_denied and hides foreign codes", async () => {
    for (const message of ["permission denied for function x", "42501"]) {
      const fetcher = makeFetch({ command: session, upstream: () => postgrestError(403, message) });
      const response = await createPatientAuthResponse(
        request("/proxy", { kind: "rpc", name: "eva_patient_sales_proposals", args: {} }),
        { env, fetchImpl: fetcher.fetchImpl },
      );
      expect(response.status).toBe(403);
      expect(await response.json()).toEqual({ error: "operation_denied" });
    }
  });

  it("asks for the new quote only when the quote really changed", async () => {
    const cancel = (message: string) =>
      createPatientAuthResponse(
        request("/plan/cancel", {
          contractId: CONTRACT,
          quoteSha256: "a".repeat(64),
          confirmed: true,
        }),
        {
          env,
          fetchImpl: makeFetch({ command: session, upstream: () => postgrestError(400, message) })
            .fetchImpl,
        },
      );
    const changed = await cancel("patient_plan_cancel_quote_changed");
    expect(changed.status).toBe(409);
    expect(await changed.json()).toEqual({ error: "quote_changed" });
    // A persistent refusal used to be shown as "os valores mudaram" forever.
    const invalid = await cancel("patient_plan_cancel_invalid_request");
    expect(invalid.status).toBe(400);
    expect(await invalid.json()).toEqual({ error: "patient_plan_cancel_invalid_request" });
  });

  it("tells billing acceptance why it was refused", async () => {
    const accept = (status: number, message: string) =>
      createPatientAuthResponse(
        request("/billing/accept", {
          contractId: CONTRACT,
          accepted: true,
          termsVersionId: PATIENT_TERMS_OF_USE.versionId,
        }),
        {
          env,
          fetchImpl: makeFetch({
            command: session,
            upstream: () => postgrestError(status, message),
          }).fetchImpl,
        },
      );
    const terms = await accept(403, "patient_terms_acceptance_required");
    expect(terms.status).toBe(403);
    expect(await terms.json()).toEqual({ error: "patient_terms_acceptance_required" });
    const version = await accept(400, "patient_terms_version_mismatch");
    expect(version.status).toBe(409);
    expect(await version.json()).toEqual({ error: "terms_version_changed" });
  });
});

describe("a slow or failing Auth is not a sign-out", () => {
  it("answers 503 (try again) when Auth cannot confirm the user, and 401 when Auth refuses", async () => {
    const outage = makeFetch({
      command: (action) => (action === "session" ? storedSession(fresh()) : {}),
      auth: (url) =>
        url.pathname === "/auth/v1/user"
          ? new Response(JSON.stringify({ message: "upstream timeout" }), { status: 503 })
          : undefined,
    });
    const down = await createPatientAuthResponse(request("/session"), {
      env,
      fetchImpl: outage.fetchImpl,
    });
    expect(down.status).toBe(503);
    expect(await down.json()).toEqual({ error: "patient_auth_unavailable" });

    const revoked = makeFetch({
      command: (action) => (action === "session" ? storedSession(fresh()) : {}),
      auth: (url) =>
        url.pathname === "/auth/v1/user"
          ? new Response(JSON.stringify({ message: "invalid JWT", code: "bad_jwt" }), {
              status: 401,
            })
          : undefined,
    });
    const gone = await createPatientAuthResponse(request("/session"), {
      env,
      fetchImpl: revoked.fetchImpl,
    });
    expect(gone.status).toBe(401);
  });

  it("answers 503 when the token refresh fails on an Auth outage", async () => {
    const fetcher = makeFetch({
      command: (action) => {
        if (action === "session")
          return storedSession(sealedAt(SESSION, Math.floor(Date.now() / 1000) + 10));
        if (action === "refresh_reserve")
          return {
            lease: LEASE,
            version: 3,
            ciphertext: sealedAt(SESSION, Math.floor(Date.now() / 1000) + 10),
          };
        return {};
      },
      auth: (url) =>
        url.pathname === "/auth/v1/token"
          ? // 500 is not retried by supabase-js (502–504 are, with backoff).
            new Response(JSON.stringify({ message: "auth database unavailable" }), { status: 500 })
          : undefined,
    });
    const response = await createPatientAuthResponse(request("/session"), {
      env,
      fetchImpl: fetcher.fetchImpl,
    });
    expect(response.status).toBe(503);
  });

  it("waits for the refresh another tab is doing instead of signing this tab out", async () => {
    let refreshedByOtherTab = false;
    const fetcher = makeFetch({
      command: (action) => {
        if (action === "session") {
          const ciphertext = refreshedByOtherTab
            ? sealedAt(SESSION, Math.floor(Date.now() / 1000) + 3600)
            : sealedAt(SESSION, Math.floor(Date.now() / 1000) + 10);
          return storedSession(ciphertext);
        }
        if (action === "refresh_reserve") {
          // The other tab holds the lease and stores its result meanwhile.
          refreshedByOtherTab = true;
          return {};
        }
        return {};
      },
    });
    const response = await createPatientAuthResponse(request("/session"), {
      env,
      fetchImpl: fetcher.fetchImpl,
    });
    expect(response.status).toBe(200);
    expect(await response.json()).toMatchObject({ state: "authenticated" });
    expect(fetcher.calls.some(({ url }) => url.pathname === "/auth/v1/token")).toBe(false);
  });
});

describe("a PIN reset that fails halfway keeps CPF + PIN login working", () => {
  const credential = (version: number) =>
    `Eva#1${patientAuthDigest(PEPPER, "native-credential", `${USER_ID}:${version}`)}`;
  const prepare = {
    lease: LEASE,
    user_id: USER_ID,
    phone: "+5541999998888",
    had_pin: true,
    credential_version: 4,
  };
  const passwords = (fetcher: ReturnType<typeof makeFetch>) =>
    fetcher.calls
      .filter(({ url }) => url.pathname.startsWith("/auth/v1/admin/users/"))
      .map(({ body }) => body?.password);
  const token = {
    access_token: accessToken(NEW_SESSION),
    refresh_token: "refresh-new",
    expires_in: 3600,
    expires_at: 1_900_000_000,
    token_type: "bearer",
    user,
  };

  it("puts the previous credential back when the new one cannot sign in", async () => {
    const fetcher = makeFetch({
      command: (action) =>
        action === "session"
          ? storedSession(fresh())
          : action === "account_pin_prepare"
            ? prepare
            : {},
      auth: (url) =>
        url.pathname === "/auth/v1/token"
          ? new Response(JSON.stringify({ message: "down" }), { status: 503 })
          : undefined,
    });
    const response = await createPatientAuthResponse(
      request("/pin", { pin: "0583", confirmation: "0583" }),
      { env, fetchImpl: fetcher.fetchImpl },
    );
    expect(response.status).toBe(503);
    expect(passwords(fetcher)).toEqual([credential(4), credential(3)]);
    expect(fetcher.actions()).not.toContain("account_pin_set");
  });

  it("puts it back when the database refuses the new PIN", async () => {
    const fetcher = makeFetch({
      command: (action) =>
        action === "session"
          ? storedSession(fresh())
          : action === "account_pin_prepare"
            ? prepare
            : action === "account_pin_set"
              ? { completed: false }
              : {},
      auth: (url) => (url.pathname === "/auth/v1/token" ? token : undefined),
    });
    const response = await createPatientAuthResponse(
      request("/pin", { pin: "0583", confirmation: "0583" }),
      { env, fetchImpl: fetcher.fetchImpl },
    );
    expect(response.status).toBe(401);
    expect(passwords(fetcher)).toEqual([credential(4), credential(3)]);
  });

  it("keeps the new credential when the answer was lost (the PIN may be saved)", async () => {
    const base = makeFetch({
      command: (action) =>
        action === "session"
          ? storedSession(fresh())
          : action === "account_pin_prepare"
            ? prepare
            : {},
      auth: (url) => (url.pathname === "/auth/v1/token" ? token : undefined),
    });
    const fetchImpl: typeof fetch = async (input, init = {}) => {
      const body = typeof init.body === "string" ? JSON.parse(init.body) : null;
      if (body?.p_action === "account_pin_set") throw new TypeError("network lost");
      return base.fetchImpl(input, init);
    };
    const response = await createPatientAuthResponse(
      request("/pin", { pin: "0583", confirmation: "0583" }),
      { env, fetchImpl },
    );
    expect(response.status).toBe(401);
    expect(passwords(base)).toEqual([credential(4)]);
  });
});

describe("registration code resend", () => {
  it("restarts the 10-minute registration cookie on every send", async () => {
    const registration = "r".repeat(43);
    const browser = "b".repeat(43);
    const fetcher = makeFetch({
      upstream: (url) =>
        url.pathname.endsWith("/eva-patient-self-registration-start")
          ? { accepted: true, challenge: "synthetic" }
          : {},
    });
    const response = await createPatientAuthResponse(
      request(
        "/registration/start",
        {
          fullName: "Paciente Sintético",
          cpf: "52998224725",
          phone: "41992345678",
          resend: true,
        },
        `${REGISTRATION_COOKIE}=${registration}; ${BROWSER_COOKIE}=${browser}`,
      ),
      { env, fetchImpl: fetcher.fetchImpl },
    );
    expect(response.status).toBe(200);
    const cookies = response.headers.get("set-cookie") ?? "";
    expect(cookies).toContain(`${REGISTRATION_COOKIE}=${registration}; Max-Age=600`);
    expect(cookies).not.toContain(BROWSER_COOKIE);
  });
});
