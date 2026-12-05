import { afterEach, describe, expect, it, vi } from "vitest";
import { createPatientAuthResponse } from "@/lib/patient-auth-server";
import { hashBrowserToken, patientAuthDigest, sealNativeSession } from "@/lib/patient-auth-crypto";

// Old account without phone: code by e-mail, then a confirmed WhatsApp
// number before anything else. Synthetic data only; no network.
const ORIGIN = "https://app.mobimedical.com.br";
const TRUST_COOKIE = "__Host-eva-patient-trust";
const BROWSER_COOKIE = "__Host-eva-patient-browser";
const CHALLENGE_COOKIE = "__Host-eva-patient-challenge";
const PHONE_ENROLL_COOKIE = "__Host-eva-patient-phone-enroll";
const CPF = "52998224725";
const EMAIL = "paciente.sintetico@example.invalid";
const USER_ID = "22222222-2222-4222-8222-222222222222";
const SESSION_ID = "33333333-3333-4333-8333-333333333333";
const LEASE = "44444444-4444-4444-8444-444444444444";
const PEPPER = Buffer.alloc(32, 29).toString("base64url");
const KEY = Buffer.alloc(32, 17).toString("base64");

const env = () =>
  ({
    EVA_PATIENT_AUTH_ENABLED: "true",
    EVA_PATIENT_AUTH_ENCRYPTION_KEY: KEY,
    EVA_PATIENT_AUTH_PEPPER: PEPPER,
    SUPABASE_URL: "https://synthetic-project.supabase.co",
    SUPABASE_PUBLISHABLE_KEY: "synthetic-publishable-key",
    SUPABASE_SERVICE_ROLE_KEY: "synthetic-service-role-key",
  }) as NodeJS.ProcessEnv;
const sameOrigin = { origin: ORIGIN, "sec-fetch-site": "same-origin" };
const accessToken = () =>
  `header.${Buffer.from(JSON.stringify({ session_id: SESSION_ID })).toString("base64url")}.signature`;

function request(path: string, body?: unknown, headers: Record<string, string> = {}) {
  const all = new Headers({ ...sameOrigin, ...headers });
  if (body !== undefined) all.set("content-type", "application/json");
  return new Request(`${ORIGIN}/api/patient-auth${path}`, {
    method: body === undefined ? "GET" : "POST",
    headers: all,
    ...(body === undefined ? {} : { body: JSON.stringify(body) }),
  });
}
const json = (value: unknown, status = 200) =>
  new Response(JSON.stringify(value), { status, headers: { "content-type": "application/json" } });

type Call = { url: URL; init: RequestInit; body: Record<string, unknown> | null };
function harness(
  options: {
    command?: (action: string, payload: Record<string, unknown>) => unknown;
    auth?: (url: URL, init: RequestInit, body: Record<string, unknown> | null) => unknown;
  } = {},
) {
  const calls: Call[] = [];
  const deferred: Promise<void>[] = [];
  const fetchImpl: typeof fetch = async (input, init = {}) => {
    const url = new URL(String(input));
    let body: Record<string, unknown> | null = null;
    try {
      body = typeof init.body === "string" ? JSON.parse(init.body) : null;
    } catch {
      body = null;
    }
    calls.push({ url, init, body });
    if (url.pathname.endsWith("/rest/v1/rpc/eva_patient_auth_command"))
      return json(
        options.command?.(
          String(body?.p_action),
          (body?.p_payload ?? {}) as Record<string, unknown>,
        ) ?? {},
      );
    if (url.pathname.endsWith("/rest/v1/rpc/eva_patient_auth_session_gate")) return json(true);
    if (url.pathname.startsWith("/auth/v1/")) {
      const result = options.auth?.(url, init, body);
      return result instanceof Response ? result : json(result ?? {});
    }
    return json({ sent: true });
  };
  const run = async (req: Request) => {
    const response = await createPatientAuthResponse(req, {
      env: env(),
      fetchImpl,
      defer: (task) => void deferred.push(task),
    });
    await Promise.all(deferred);
    return response;
  };
  const rpc = (action: string) =>
    calls.filter((call) => call.body?.p_action === action).map((call) => call.body?.p_payload);
  const edge = () =>
    calls.filter((call) => call.url.pathname.endsWith("eva-patient-auth-send-code"));
  return { calls, run, rpc, edge };
}
const digest = (purpose: string, value: string) => patientAuthDigest(PEPPER, purpose, value);
const cookieValue = (response: Response, name: string) =>
  (response.headers.get("set-cookie") ?? "")
    .split(/,(?=\s*__Host-)/)
    .map((part) => part.trim())
    .find((part) => part.startsWith(`${name}=`))
    ?.slice(name.length + 1)
    .split(";")[0];

let logged: string[] = [];
const captureLogs = () => {
  logged = [];
  for (const method of ["log", "warn", "error", "info"] as const)
    vi.spyOn(console, method).mockImplementation((...args: unknown[]) => {
      logged.push(args.map(String).join(" "));
    });
};
afterEach(() => vi.restoreAllMocks());

describe("patient access by CPF for old accounts without phone", () => {
  it("sends the e-mail code through the service Edge, storing only its HMAC, with the neutral answer", async () => {
    captureLogs();
    const h = harness({
      command: (action) => (action === "request" ? { channel: "email" } : {}),
    });
    const response = await h.run(request("/otp/request", { identifier: CPF }));
    expect(response.status).toBe(202);
    expect(await response.json()).toEqual({
      ok: true,
      message:
        "Se houver uma conta com esse CPF, enviamos o código para o contato cadastrado: o WhatsApp (e também o e-mail cadastrado, se houver).",
    });
    const [payload] = h.rpc("request") as Array<Record<string, unknown>>;
    const [send] = h.edge();
    expect(send?.body).toMatchObject({ kind: "email", tokenHash: payload.token_hash });
    const code = String(send?.body?.code);
    expect(code).toMatch(/^\d{6}$/);
    expect(payload.otp_hmac).toBe(digest("email-otp", `${payload.token_hash}:${code}`));
    expect(JSON.stringify(payload)).not.toContain(code);
    // No WhatsApp (Auth SMS) request for this account.
    expect(h.calls.some(({ url }) => url.pathname.endsWith("/auth/v1/otp"))).toBe(false);
    expect(logged.join("\n")).not.toMatch(new RegExp(`${CPF}|${code}`));
  });

  it("keeps the WhatsApp path unchanged and never calls the e-mail Edge for it", async () => {
    const h = harness({
      command: (action) => (action === "request" ? { phone: "+5541999998888" } : {}),
    });
    const response = await h.run(request("/otp/request", { identifier: CPF }));
    expect(response.status).toBe(202);
    expect(h.edge()).toHaveLength(0);
    expect(h.calls.some(({ url }) => url.pathname.endsWith("/auth/v1/otp"))).toBe(true);
  });

  it("answers an unknown CPF exactly like a known one and sends nothing", async () => {
    const h = harness();
    const response = await h.run(request("/otp/request", { identifier: CPF }));
    expect(response.status).toBe(202);
    expect(h.edge()).toHaveLength(0);
    expect(h.calls.some(({ url }) => url.pathname.endsWith("/auth/v1/otp"))).toBe(false);
  });

  it("signs in with the verified e-mail code and only allows the phone step afterwards", async () => {
    captureLogs();
    const challenge = "c".repeat(43);
    const tokenHash = hashBrowserToken(challenge);
    const h = harness({
      command: (action, payload) => {
        if (action === "verify_reserve")
          return payload.otp_hmac === digest("email-otp", `${tokenHash}:012345`)
            ? { channel: "email", email: EMAIL, user_id: USER_ID, lease: LEASE }
            : {};
        if (action === "verify_complete") return { completed: true, phone_required: true };
        return {};
      },
      auth: (url, _init, body) => {
        if (url.pathname.endsWith("/auth/v1/admin/generate_link"))
          return body?.type === "magiclink" && body?.email === EMAIL
            ? { hashed_token: "synthetic_hashed_token_0123456789" }
            : json({}, 422);
        if (url.pathname.endsWith("/auth/v1/verify"))
          return {
            access_token: accessToken(),
            refresh_token: "synthetic-refresh-token",
            expires_in: 3600,
            expires_at: 1_900_000_000,
            token_type: "bearer",
            user: { id: USER_ID, user_metadata: {} },
          };
        return {};
      },
    });
    const response = await h.run(
      request(
        "/otp/verify",
        { code: "012345", cpf: CPF },
        { cookie: `${BROWSER_COOKIE}=${"b".repeat(43)}; ${CHALLENGE_COOKIE}=${challenge}` },
      ),
    );
    expect(response.status).toBe(200);
    expect(await response.json()).toEqual({
      enabled: true,
      state: "phone_required",
      pinConfigured: false,
    });
    expect(cookieValue(response, TRUST_COOKIE)).toMatch(/^[A-Za-z0-9_-]{43}$/);
    const verify = h.calls.find(({ url }) => url.pathname.endsWith("/auth/v1/verify"));
    expect(verify?.body).toMatchObject({
      token_hash: "synthetic_hashed_token_0123456789",
      type: "magiclink",
    });
    expect(h.rpc("verify_complete")[0]).toMatchObject({ cpf_digits: CPF, user_id: USER_ID });
    // No Auth e-mail was sent: the code went through our own Edge.
    expect(h.calls.some(({ url }) => url.pathname.endsWith("/auth/v1/otp"))).toBe(false);
    expect(logged.join("\n")).not.toMatch(new RegExp(`${CPF}|${EMAIL}`));
  });

  it("refuses a wrong e-mail code without asking Auth for a sign-in token", async () => {
    const h = harness({ command: () => ({}) });
    const response = await h.run(
      request(
        "/otp/verify",
        { code: "999999", cpf: CPF },
        { cookie: `${BROWSER_COOKIE}=${"b".repeat(43)}; ${CHALLENGE_COOKIE}=${"c".repeat(43)}` },
      ),
    );
    expect(response.status).toBe(401);
    expect(h.calls.some(({ url }) => url.pathname.includes("/auth/v1/"))).toBe(false);
  });

  it("reports the phone step on /session without opening the portal gate", async () => {
    const h = harness({
      command: (action) => (action === "session" ? { state: "phone_required" } : {}),
    });
    const response = await h.run(
      request("/session", undefined, { cookie: `${TRUST_COOKIE}=${"t".repeat(43)}` }),
    );
    expect(await response.json()).toEqual({
      enabled: true,
      state: "phone_required",
      pinConfigured: false,
    });
    expect(h.calls.some(({ url }) => url.pathname.endsWith("eva_patient_auth_session_gate"))).toBe(
      false,
    );
  });

  it.each([
    ["(41) 3333-4444", 400, "phone_landline"],
    ["123", 400, "phone_invalid"],
  ])("refuses %s as the new phone before the database", async (phone, status, error) => {
    const h = harness();
    const response = await h.run(
      request("/phone/request", { phone }, { cookie: `${TRUST_COOKIE}=${"t".repeat(43)}` }),
    );
    expect(response.status).toBe(status);
    expect(await response.json()).toEqual({ error });
    expect(h.calls).toHaveLength(0);
  });

  it.each([
    [{ state: "phone_in_use" }, 409, "phone_in_use"],
    [{ state: "rate_limited" }, 429, "phone_rate_limited"],
    [{}, 401, "authentication_required"],
  ])("maps the phone reservation %j without sending a code", async (reserved, status, error) => {
    const h = harness({ command: (action) => (action === "phone_enroll_request" ? reserved : {}) });
    const response = await h.run(
      request(
        "/phone/request",
        { phone: "(41) 99999-8888" },
        { cookie: `${TRUST_COOKIE}=${"t".repeat(43)}` },
      ),
    );
    expect(response.status).toBe(status);
    expect(await response.json()).toEqual({ error });
    expect(h.edge()).toHaveLength(0);
  });

  // Troca de número (20261031232930): número de outra conta e número inválido dão a mesma
  // resposta neutra, sem enviar código (o portal não serve para descobrir quem tem conta).
  it.each([
    [{ state: "phone_in_use" }, 400, "phone_unavailable"],
    [{ state: "phone_invalid" }, 400, "phone_unavailable"],
    [{ state: "same_phone" }, 409, "phone_same"],
    [{ state: "pin_recent" }, 403, "phone_change_pin_recent"],
  ])("maps the phone change request %j without sending a code", async (reserved, status, error) => {
    const h = harness({ command: (action) => (action === "phone_change_request" ? reserved : {}) });
    const response = await h.run(
      request(
        "/phone-change/request",
        { phone: "(41) 99999-8888" },
        { cookie: `${TRUST_COOKIE}=${"t".repeat(43)}` },
      ),
    );
    expect(response.status).toBe(status);
    expect(await response.json()).toEqual({ error });
    expect(h.edge()).toHaveLength(0);
  });

  it("sends the phone code by WhatsApp to the typed number and keeps only its HMAC", async () => {
    captureLogs();
    const trust = "t".repeat(43);
    const h = harness({
      command: (action) => (action === "phone_enroll_request" ? { state: "requested" } : {}),
    });
    const response = await h.run(
      request(
        "/phone/request",
        { phone: "(41) 9999-8888" },
        { cookie: `${TRUST_COOKIE}=${trust}` },
      ),
    );
    expect(response.status).toBe(202);
    const [payload] = h.rpc("phone_enroll_request") as Array<Record<string, unknown>>;
    expect(payload).toMatchObject({ device_hash: hashBrowserToken(trust), phone: "5541999998888" });
    const enroll = cookieValue(response, PHONE_ENROLL_COOKIE);
    expect(payload.token_hash).toBe(hashBrowserToken(String(enroll)));
    const [send] = h.edge();
    expect(send?.body).toMatchObject({ kind: "phone", tokenHash: payload.token_hash });
    expect(payload.otp_hmac).toBe(
      digest("phone-enroll-otp", `${payload.token_hash}:${String(send?.body?.code)}`),
    );
    expect(logged.join("\n")).not.toMatch(/5541999998888|99999-8888/);
  });

  it("saves the phone in Auth only after its code, then opens the regular session", async () => {
    const trust = "t".repeat(43);
    const enroll = "e".repeat(43);
    const enrollHash = hashBrowserToken(enroll);
    const deviceHash = hashBrowserToken(trust);
    const sealed = sealNativeSession(
      { access_token: accessToken(), refresh_token: "r", expires_at: 1_900_000_000 },
      KEY,
      deviceHash,
    );
    const h = harness({
      command: (action, payload) => {
        if (action === "phone_enroll_verify")
          return payload.otp_hmac === digest("phone-enroll-otp", `${enrollHash}:123456`)
            ? { user_id: USER_ID, phone: "+5541999998888", lease: LEASE }
            : {};
        if (action === "phone_enroll_complete") return { completed: true, pin_configured: false };
        if (action === "session")
          return {
            state: "authenticated",
            user_id: USER_ID,
            native_session_id: SESSION_ID,
            pin_configured: false,
            ciphertext: sealed,
            unlocked_until: "2099-01-01T00:00:00Z",
          };
        return {};
      },
      auth: (url) =>
        url.pathname.endsWith("/auth/v1/user") ? { id: USER_ID, user_metadata: {} } : {},
    });
    const response = await h.run(
      request(
        "/phone/verify",
        { code: "123456" },
        { cookie: `${TRUST_COOKIE}=${trust}; ${PHONE_ENROLL_COOKIE}=${enroll}` },
      ),
    );
    expect(response.status).toBe(200);
    expect(await response.json()).toMatchObject({ state: "authenticated", pinConfigured: false });
    const admin = h.calls.find(({ url }) => url.pathname === `/auth/v1/admin/users/${USER_ID}`);
    expect(admin?.init.method).toBe("PUT");
    expect(admin?.body).toEqual({ phone: "+5541999998888", phone_confirm: true });
    expect(h.rpc("phone_enroll_complete")[0]).toMatchObject({
      lease: LEASE,
      token_hash: enrollHash,
    });
    expect(cookieValue(response, PHONE_ENROLL_COOKIE)).toBe("");
  });

  it("never saves the phone for a wrong code, and reports a number taken in Auth", async () => {
    const trust = "t".repeat(43);
    const enroll = "e".repeat(43);
    const wrong = harness({ command: () => ({}) });
    const refused = await wrong.run(
      request(
        "/phone/verify",
        { code: "000000" },
        { cookie: `${TRUST_COOKIE}=${trust}; ${PHONE_ENROLL_COOKIE}=${enroll}` },
      ),
    );
    expect(refused.status).toBe(401);
    expect(wrong.calls.some(({ url }) => url.pathname.startsWith("/auth/v1/admin"))).toBe(false);

    const taken = harness({
      command: (action) =>
        action === "phone_enroll_verify"
          ? { user_id: USER_ID, phone: "+5541999998888", lease: LEASE }
          : {},
      auth: (url) =>
        url.pathname.startsWith("/auth/v1/admin") ? json({ code: "phone_exists" }, 422) : {},
    });
    const conflict = await taken.run(
      request(
        "/phone/verify",
        { code: "123456" },
        { cookie: `${TRUST_COOKIE}=${trust}; ${PHONE_ENROLL_COOKIE}=${enroll}` },
      ),
    );
    expect(conflict.status).toBe(409);
    expect(await conflict.json()).toEqual({ error: "phone_in_use" });
    expect(taken.rpc("phone_enroll_complete")).toHaveLength(0);
  });
});
