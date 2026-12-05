import { afterEach, describe, expect, it, vi } from "vitest";
import { createHash } from "node:crypto";
import { readFileSync } from "node:fs";
import { createPatientMobileResponse } from "@/lib/patient-mobile-server";
import { PATIENT_PRIVACY_POLICY } from "@/lib/patient-privacy-policy";
import { PATIENT_TERMS_OF_USE } from "@/lib/patient-terms-of-use";
import { patientHostRequestDecision } from "@/lib/patient-host";

// Synthetic data only; no network. The fake below keeps the mobile session
// table in memory with the same semantics as eva_patient_mobile_session_command.
const HOST = "app.mobimedical.com.br";
const BASE = `https://${HOST}/api/patient-mobile`;
const DEVICE = "0f1e2d3c-4b5a-4987-8a6b-5c4d3e2f1a0b";
const OTHER_DEVICE = "1a2b3c4d-5e6f-4a1b-9c2d-3e4f5a6b7c8d";
const CPF = "52998224725";
const PIN = "4826";
const USER_ID = "22222222-2222-4222-8222-222222222222";
const SESSION_ID = "33333333-3333-4333-8333-333333333333";
const LEASE = "44444444-4444-4444-8444-444444444444";
const LOGIN_ID = "55555555-5555-4555-8555-555555555555";
const PEPPER = Buffer.alloc(32, 29).toString("base64url");
const KEY = Buffer.alloc(32, 17).toString("base64");

const env = (extra: Record<string, string> = {}) =>
  ({
    EVA_PATIENT_AUTH_ENABLED: "true",
    EVA_PATIENT_MOBILE_AUTH_ENABLED: "true",
    EVA_PATIENT_AUTH_ENCRYPTION_KEY: KEY,
    EVA_PATIENT_AUTH_PEPPER: PEPPER,
    EVA_PATIENT_AUTH_TRUSTED_IP_HEADER: "x-real-ip",
    SUPABASE_URL: "https://synthetic-project.supabase.co",
    SUPABASE_PUBLISHABLE_KEY: "synthetic-publishable-key",
    SUPABASE_SERVICE_ROLE_KEY: "synthetic-service-role-key",
    ...extra,
  }) as NodeJS.ProcessEnv;

const json = (value: unknown, status = 200) =>
  new Response(JSON.stringify(value), { status, headers: { "content-type": "application/json" } });
const jwt = () =>
  `header.${Buffer.from(JSON.stringify({ session_id: SESSION_ID, sub: USER_ID })).toString("base64url")}.signature`;
const sha = (value: string) => createHash("sha256").update(value).digest("hex");

type Row = {
  id: string;
  device_hash: string;
  state: string;
  user_id: string | null;
  jar: string;
  jar_version: number;
  access_hash: string;
  access_expires_at: number;
  refresh_hash: string;
  refresh_expires_at: number;
  revoked_at: number | null;
  revoked_reason: string | null;
};

function harness(
  options: {
    proxyStatus?: number;
    pinLoginState?: string;
    legacyPhoneAccount?: boolean;
    discarded?: boolean;
    discardFailed?: boolean;
    noRecentCode?: boolean;
    deleteResult?: Record<string, unknown>;
  } = {},
) {
  let clock = 1_800_000_000_000;
  const rows: Row[] = [];
  const used = new Map<string, string>();
  const rate = new Map<string, number>();
  const nativeSessions = new Map<string, string>(); // device_hash -> ciphertext
  const calls: Array<{ path: string; body: Record<string, unknown> | null; headers: Headers }> = [];
  let counter = 0;
  let currentUser = USER_ID;
  let webState: string | null = null;
  const discards: unknown[] = [];
  const released: unknown[] = [];
  const mobile = (action: string, p: Record<string, unknown>): unknown => {
    const now = clock / 1000;
    if (action === "create") {
      counter += 1;
      const row: Row = {
        id: `00000000-0000-4000-8000-${String(counter).padStart(12, "0")}`,
        device_hash: String(p.device_hash),
        state: String(p.state),
        user_id: (p.user_id as string) ?? null,
        jar: String(p.jar),
        jar_version: 1,
        access_hash: String(p.access_hash),
        access_expires_at: now + Number(p.access_ttl),
        refresh_hash: String(p.refresh_hash),
        refresh_expires_at: now + Number(p.refresh_ttl),
        revoked_at: null,
        revoked_reason: null,
      };
      rows.push(row);
      return { session_id: row.id };
    }
    if (action === "authenticate") {
      const row = rows.find((r) => r.access_hash === p.access_hash);
      if (!row || row.revoked_at || row.device_hash !== p.device_hash) return { state: "invalid" };
      if ((row.access_expires_at <= now || row.refresh_expires_at <= now) && !p.allow_expired)
        return { state: "expired" };
      return {
        state: "valid",
        session_id: row.id,
        session_state: row.state,
        user_id: row.user_id,
        jar: row.jar,
        jar_version: row.jar_version,
      };
    }
    if (action === "save") {
      const row = rows.find((r) => r.id === p.session_id);
      if (!row || row.revoked_at || row.jar_version !== p.jar_version) return { saved: false };
      row.jar = String(p.jar);
      row.jar_version += 1;
      if (p.state) row.state = String(p.state);
      if (p.user_id) row.user_id = String(p.user_id);
      if (p.refresh_ttl) row.refresh_expires_at = now + Number(p.refresh_ttl);
      return { saved: true, jar_version: row.jar_version };
    }
    if (action === "rotate") {
      const row = rows.find((r) => r.id === p.session_id);
      if (!row || row.revoked_at) return { rotated: false };
      used.set(row.refresh_hash, row.id);
      row.access_hash = String(p.access_hash);
      row.access_expires_at = now + Number(p.access_ttl);
      row.refresh_hash = String(p.refresh_hash);
      row.refresh_expires_at = now + Number(p.refresh_ttl);
      return { rotated: true };
    }
    if (action === "refresh") {
      const reused = used.get(String(p.refresh_hash));
      if (reused) {
        const row = rows.find((r) => r.id === reused)!;
        row.revoked_at ??= now;
        row.revoked_reason ??= "refresh_reuse";
        return { state: "reused", session_id: row.id, jar: row.jar, device_hash: row.device_hash };
      }
      const row = rows.find((r) => r.refresh_hash === p.refresh_hash);
      if (
        !row ||
        row.revoked_at ||
        row.refresh_expires_at <= now ||
        row.device_hash !== p.device_hash
      )
        return { state: "invalid" };
      used.set(row.refresh_hash, row.id);
      row.access_hash = String(p.access_hash);
      row.access_expires_at = now + Number(p.access_ttl);
      row.refresh_hash = String(p.new_refresh_hash);
      if (row.state === "active") row.refresh_expires_at = now + Number(p.refresh_ttl);
      return {
        state: "rotated",
        session_id: row.id,
        session_state: row.state,
        refresh_expires_at: new Date(row.refresh_expires_at * 1000).toISOString(),
      };
    }
    if (action === "revoke") {
      const row = rows.find((r) => r.id === p.session_id);
      if (row) {
        row.revoked_at ??= now;
        row.revoked_reason ??= String(p.reason);
        row.jar = "revoked";
      }
      return { revoked: Boolean(row) };
    }
    if (action === "revoke_user") {
      let count = 0;
      for (const row of rows)
        if (row.user_id === p.user_id && !row.revoked_at && row.id !== p.except_session_id) {
          row.revoked_at = now;
          row.revoked_reason = String(p.reason);
          count += 1;
        }
      return { revoked: count };
    }
    if (action === "rate") {
      const bucket = String(p.bucket_hash);
      const value = rate.get(bucket) ?? 0;
      if (p.mode === "record") {
        rate.set(bucket, value + 1);
        return { allowed: true };
      }
      if (value >= Number(p.limit)) return { allowed: false };
      if (p.mode !== "check") rate.set(bucket, value + 1);
      return { allowed: true };
    }
    if (action === "discard_registration") {
      discards.push(p.token_hash);
      if (options.discardFailed) return { discarded: false, failed: true };
      return { discarded: options.discarded ?? true };
    }
    if (action === "release_push") {
      released.push(p.device_hash);
      return { released: true };
    }
    throw new Error(`unexpected mobile action ${action}`);
  };
  const web = (action: string, p: Record<string, unknown>): unknown => {
    if (action === "pin_login") {
      if (options.pinLoginState) return { state: options.pinLoginState };
      if (p.pin_secret === undefined) return {};
      return {
        mode: "session",
        user_id: currentUser,
        login_id: LOGIN_ID,
        lease: LEASE,
        phone: "+5541999998888",
        credential_version: 1,
      };
    }
    if (action === "pin_login_complete") {
      nativeSessions.set(String(p.device_hash), String(p.ciphertext));
      return { completed: true, unlocked_until: "2026-11-03T12:00:00Z" };
    }
    if (action === "session") {
      if (webState) return { state: webState, pin_configured: true };
      const ciphertext = nativeSessions.get(String(p.token_hash));
      return ciphertext
        ? {
            state: "authenticated",
            ciphertext,
            user_id: currentUser,
            native_session_id: SESSION_ID,
            pin_configured: true,
            unlocked_until: "2026-11-03T12:00:00Z",
          }
        : {};
    }
    if (action === "logout") {
      const ciphertext = nativeSessions.get(String(p.token_hash));
      nativeSessions.delete(String(p.token_hash));
      return ciphertext ? { ciphertext } : {};
    }
    if (action === "request") return { phone: "+5541999998888" };
    if (action === "registration_verify_reserve" && options.legacyPhoneAccount) return {};
    if (action === "verify_reserve")
      return { phone: "+5541999998888", lease: LEASE, user_id: currentUser };
    if (action === "verify_complete") {
      nativeSessions.set(String(p.device_hash), String(p.ciphertext));
      return { completed: true, phone_required: true };
    }
    if (action === "registration_verify_reserve")
      return { phone: "+5541999998888", lease: LEASE, user_id: USER_ID };
    if (action === "account_pin_prepare" && options.noRecentCode) return {};
    if (action === "phone_enroll_verify") return {};
    if (action === "phone_enroll_request") return { state: "requested" };
    if (action === "account_pin_prepare")
      return { lease: LEASE, user_id: currentUser, phone: "+5541999998888", credential_version: 2 };
    if (action === "account_pin_set") {
      nativeSessions.set(String(p.token_hash), String(p.ciphertext));
      return { completed: true };
    }
    return {};
  };
  const fetchImpl: typeof fetch = async (input, init = {}) => {
    const url = new URL(String(input));
    let body: Record<string, unknown> | null = null;
    try {
      body = typeof init.body === "string" ? JSON.parse(init.body) : null;
    } catch {
      body = null;
    }
    calls.push({ path: url.pathname, body, headers: new Headers(init.headers) });
    const payload = (body?.p_payload ?? {}) as Record<string, unknown>;
    if (url.pathname.endsWith("/rpc/eva_patient_mobile_session_command"))
      return json(mobile(String(body?.p_action), payload));
    if (url.pathname.endsWith("/rpc/eva_patient_auth_command"))
      return json(web(String(body?.p_action), payload));
    if (url.pathname.endsWith("/rpc/eva_patient_auth_session_gate")) return json(true);
    if (url.pathname.endsWith("/eva-patient-self-registration-start"))
      return json({ accepted: true }, 202);
    if (url.pathname.endsWith("/eva-patient-self-registration-complete")) {
      if (options.pinLoginState === "conflict")
        return json({ completed: false, reason: "cpf_in_use" });
      nativeSessions.set(String(body?.deviceHash), String(body?.ciphertext));
      return json({ completed: true, unlocked_until: "2026-11-03T12:00:00Z" });
    }
    if (url.pathname.endsWith("_accept"))
      return json({ accepted: true, versionId: "v", contentSha256: "h", acceptedAt: "2026-11-03" });
    if (url.pathname === "/auth/v1/token" || url.pathname === "/auth/v1/verify")
      return json({
        access_token: jwt(),
        refresh_token: "synthetic-refresh",
        expires_in: 3600,
        expires_at: Math.floor(clock / 1000) + 3600,
        token_type: "bearer",
        user: { id: currentUser, user_metadata: { full_name: "Paciente Sintético" } },
      });
    if (url.pathname === "/auth/v1/user")
      return json({ id: currentUser, user_metadata: { full_name: "Paciente Sintético" } });
    if (url.pathname.startsWith("/auth/v1/")) return json({});
    if (url.pathname.endsWith("/rpc/eva_patient_account_delete_request") && options.deleteResult)
      return json(options.deleteResult);
    if (url.pathname.startsWith("/rest/v1/rpc/") || url.pathname.startsWith("/functions/v1/"))
      return options.proxyStatus
        ? json({ message: "patient_scope_denied" }, options.proxyStatus)
        : json({ ok: true, name: url.pathname.split("/").pop() });
    return json({});
  };
  const deferred: Promise<void>[] = [];
  const run = async (
    path: string,
    init: {
      body?: unknown;
      token?: string;
      device?: string;
      headers?: Record<string, string>;
      envExtra?: Record<string, string>;
      method?: string;
    } = {},
  ) => {
    const headers = new Headers({
      "x-app-version": "1.0.0",
      "x-app-variant": "mobimedical",
      "x-device-id": init.device ?? DEVICE,
      "x-real-ip": "203.0.113.7",
      ...init.headers,
    });
    if (init.token) headers.set("authorization", `Bearer ${init.token}`);
    if (init.body !== undefined) headers.set("content-type", "application/json");
    const response = await createPatientMobileResponse(
      new Request(`${BASE}${path}`, {
        method: init.method ?? (init.body === undefined ? "GET" : "POST"),
        headers,
        ...(init.body === undefined ? {} : { body: JSON.stringify(init.body) }),
      }),
      {
        env: env(init.envExtra),
        fetchImpl,
        now: () => clock,
        defer: (task) => void deferred.push(task),
      },
    );
    await Promise.all(deferred);
    return { status: response.status, body: (await response.json()) as Record<string, unknown> };
  };
  const login = async () => {
    const result = await run("/pin/login", { body: { cpf: CPF, pin: PIN } });
    expect(result.status).toBe(200);
    return result.body.tokens as { accessToken: string; refreshToken: string };
  };
  return {
    run,
    login,
    rows,
    calls,
    discards,
    released,
    endNativeSession: () => nativeSessions.clear(),
    setWebState: (state: string | null) => {
      webState = state;
    },
    setUser: (id: string) => {
      currentUser = id;
    },
    advance: (ms: number) => {
      clock += ms;
    },
  };
}

let logged: string[] = [];
const captureLogs = () => {
  logged = [];
  for (const method of ["log", "warn", "error", "info"] as const)
    vi.spyOn(console, method).mockImplementation((...args: unknown[]) => {
      logged.push(args.map(String).join(" "));
    });
};
afterEach(() => vi.restoreAllMocks());

describe("patient mobile BFF: flag, client and host", () => {
  it("is off by default: session says disabled and every other route is 404", async () => {
    const h = harness();
    const off = { EVA_PATIENT_MOBILE_AUTH_ENABLED: "" };
    expect(await h.run("/session", { envExtra: off })).toEqual({
      status: 200,
      body: { enabled: false, state: "anonymous" },
    });
    const login = await h.run("/pin/login", { body: { cpf: CPF, pin: PIN }, envExtra: off });
    expect(login.status).toBe(404);
    expect(h.calls).toHaveLength(0);
  });

  it("refuses browsers, bad client headers and old app versions", async () => {
    const h = harness();
    expect((await h.run("/session", { headers: { origin: "https://evil.example" } })).status).toBe(
      403,
    );
    expect((await h.run("/session", { headers: { "sec-fetch-site": "cross-site" } })).body).toEqual(
      { error: "client_denied" },
    );
    expect((await h.run("/session", { device: "not-a-uuid" })).body).toEqual({
      error: "invalid_client",
    });
    expect((await h.run("/session", { headers: { "x-app-variant": "outro" } })).status).toBe(400);
    const old = await h.run("/session", {
      headers: { "x-app-version": "0.9.9" },
      envExtra: { EVA_PATIENT_MOBILE_MIN_VERSION: "1.0.0" },
    });
    expect(old).toEqual({
      status: 426,
      body: { error: "app_update_required", minVersion: "1.0.0" },
    });
    expect((await h.run("/nope")).status).toBe(404);
    expect((await h.run("/pin/login", { method: "GET" })).status).toBe(405);
  });

  it("is reachable on the patient host only at the exact mobile routes", () => {
    expect(patientHostRequestDecision(HOST, "/api/patient-mobile/proxy", HOST)).toBe("allow");
    expect(patientHostRequestDecision(HOST, "/api/patient-mobile/site/funnel", HOST)).toBe("deny");
    expect(patientHostRequestDecision(HOST, "/api/patient-mobile/", HOST)).toBe("deny");
  });
});

describe("patient mobile BFF: opaque tokens", () => {
  it("signs in with CPF + PIN and keeps the Supabase JWT and trust token server-side", async () => {
    captureLogs();
    const h = harness();
    const result = await h.run("/pin/login", { body: { cpf: CPF, pin: PIN } });
    expect(result.status).toBe(200);
    expect(result.body).toMatchObject({ state: "authenticated", pinConfigured: true });
    const tokens = result.body.tokens as Record<string, unknown>;
    expect(tokens.accessToken).toMatch(/^mat_[A-Za-z0-9_-]{43}$/);
    expect(tokens.refreshToken).toMatch(/^mrt_[A-Za-z0-9_-]{43}$/);
    expect(tokens.accessExpiresIn).toBe(900);
    const text = JSON.stringify(result.body);
    expect(text).not.toContain(jwt());
    expect(text).not.toContain("synthetic-refresh");
    expect(text).not.toContain("__Host-");
    // The database stores only HMACs of the tokens and a sealed jar.
    const [row] = h.rows;
    expect(row.state).toBe("active");
    expect(row.user_id).toBe(USER_ID);
    expect(JSON.stringify(row)).not.toContain(String(tokens.accessToken));
    expect(row.jar).not.toContain("trust");
    expect(row.access_hash).not.toBe(sha(String(tokens.accessToken)));
    expect(logged.join("\n")).not.toMatch(new RegExp(`${CPF}|${PIN}`));
  });

  it("answers the proxy with the web allowlist, the native JWT and the patient proof", async () => {
    const h = harness();
    const { accessToken } = await h.login();
    const ok = await h.run("/proxy", {
      token: accessToken,
      body: { kind: "rpc", name: "eva_clinic_patient_self_context", args: {} },
    });
    expect(ok).toEqual({
      status: 200,
      body: { data: { ok: true, name: "eva_clinic_patient_self_context" } },
    });
    const upstream = h.calls.find((call) =>
      call.path.endsWith("/eva_clinic_patient_self_context"),
    )!;
    expect(upstream.headers.get("authorization")).toBe(`Bearer ${jwt()}`);
    expect(upstream.headers.get("x-eva-patient-proof")).toMatch(/^[0-9a-f]{64}$/);
    // Outside the allowlist, including the mobile-only RPCs of the dedicated routes.
    for (const name of ["eva_patient_auth_command", "eva_patient_account_delete_request"]) {
      const denied = await h.run("/proxy", { token: accessToken, body: { kind: "rpc", name } });
      expect(denied).toEqual({ status: 403, body: { error: "operation_denied" } });
    }
    const extra = await h.run("/proxy", {
      token: accessToken,
      body: { kind: "rpc", name: "eva_clinic_patient_self_context", headers: {} },
    });
    expect(extra.status).toBe(400);
  });

  it("binds the token to the device and expires the access token after 15 minutes", async () => {
    const h = harness();
    const { accessToken } = await h.login();
    expect((await h.run("/session", { token: accessToken, device: OTHER_DEVICE })).body).toEqual({
      error: "access_token_invalid",
    });
    expect((await h.run("/session", { token: "mat_forged" })).status).toBe(401);
    h.advance(15 * 60 * 1000 + 1000);
    expect((await h.run("/session", { token: accessToken })).body).toEqual({
      error: "access_token_expired",
    });
  });
});

describe("patient mobile BFF: refresh rotation and revocation", () => {
  it("rotates the refresh token and revokes the session when an old one comes back", async () => {
    const h = harness();
    const first = await h.login();
    h.advance(16 * 60 * 1000);
    const rotated = await h.run("/refresh", { body: { refreshToken: first.refreshToken } });
    expect(rotated.status).toBe(200);
    const second = rotated.body.tokens as { accessToken: string; refreshToken: string };
    expect(second.refreshToken).not.toBe(first.refreshToken);
    expect((await h.run("/session", { token: second.accessToken })).body).toMatchObject({
      state: "authenticated",
    });
    // Reuse: the session dies, the new pair too, and the native session is ended.
    const reuse = await h.run("/refresh", { body: { refreshToken: first.refreshToken } });
    expect(reuse).toEqual({ status: 401, body: { error: "session_revoked" } });
    expect(h.rows[0].revoked_reason).toBe("refresh_reuse");
    expect((await h.run("/session", { token: second.accessToken })).status).toBe(401);
    expect(h.calls.some((call) => call.path === "/auth/v1/logout")).toBe(true);
  });

  it("refuses a refresh token from another device", async () => {
    const h = harness();
    const { refreshToken } = await h.login();
    const result = await h.run("/refresh", { body: { refreshToken }, device: OTHER_DEVICE });
    expect(result).toEqual({ status: 401, body: { error: "session_revoked" } });
  });

  it("logout revokes the session and ends the native session", async () => {
    const h = harness();
    const { accessToken, refreshToken } = await h.login();
    expect(await h.run("/logout", { token: accessToken, body: {} })).toEqual({
      status: 200,
      body: { ok: true },
    });
    expect(h.rows[0].revoked_reason).toBe("logout");
    expect(h.calls.some((call) => call.path === "/auth/v1/logout")).toBe(true);
    expect(
      h.calls.some((call) => call.path.endsWith("/rpc/eva_patient_push_device_unregister")),
    ).toBe(true);
    expect((await h.run("/session", { token: accessToken })).status).toBe(401);
    expect((await h.run("/refresh", { body: { refreshToken } })).status).toBe(401);
  });

  it("revokes the other app sessions of the account when the PIN changes", async () => {
    const h = harness();
    const other = await h.login();
    const mine = await h.login();
    expect(h.rows).toHaveLength(2);
    const refused = await h.run("/pin", {
      token: mine.accessToken,
      body: { pin: "1111", confirmation: "1111" },
    });
    expect(refused).toEqual({ status: 400, body: { error: "pin_too_simple" } });
    expect(h.rows[0].revoked_at).toBeNull();
    const changed = await h.run("/pin", {
      token: mine.accessToken,
      body: { pin: "7391", confirmation: "7391" },
    });
    expect(changed.status).toBe(200);
    expect(h.rows[0].revoked_reason).toBe("pin_changed");
    expect(h.rows[1].revoked_at).toBeNull();
    // This session got a new pair; the old access token is worthless.
    const fresh = changed.body.tokens as { accessToken: string };
    expect(fresh.accessToken).not.toBe(mine.accessToken);
    expect((await h.run("/session", { token: mine.accessToken })).status).toBe(401);
    expect((await h.run("/session", { token: fresh.accessToken })).body).toMatchObject({
      state: "authenticated",
    });
    expect((await h.run("/session", { token: other.accessToken })).status).toBe(401);
  });
});

describe("patient mobile BFF: pending verification and rate limits", () => {
  const registration = {
    fullName: "Paciente Sintético",
    cpf: CPF,
    phone: "41999998888",
    pin: PIN,
    pinConfirmation: PIN,
    privacy: {
      versionId: PATIENT_PRIVACY_POLICY.versionId,
      contentSha256: PATIENT_PRIVACY_POLICY.contentSha256,
      accepted: true,
    },
    terms: {
      versionId: PATIENT_TERMS_OF_USE.versionId,
      contentSha256: PATIENT_TERMS_OF_USE.contentSha256,
      accepted: true,
    },
  };

  it("creates a pending account that opens only the verification routes", async () => {
    const h = harness();
    const created = await h.run("/registration/complete", { body: registration });
    expect(created.status).toBe(202);
    expect(created.body).toMatchObject({ state: "pending_verification", pinConfigured: false });
    const { accessToken } = created.body.tokens as { accessToken: string };
    expect(h.rows[0].state).toBe("pending_verification");
    // The PIN is sealed in the jar, never stored in clear.
    expect(h.rows[0].jar).not.toContain(PIN);
    expect((await h.run("/session", { token: accessToken })).body).toMatchObject({
      state: "pending_verification",
    });
    for (const [path, body] of [
      ["/proxy", { kind: "rpc", name: "eva_client_health_snapshot", args: {} }],
      ["/push/register", { platform: "android", pushToken: "ExponentPushToken[synthetic-000]" }],
      ["/pin/login", { cpf: CPF, pin: PIN }],
      ["/pin", { pin: "4826", confirmation: "4826" }],
    ] as const) {
      expect(await h.run(path, { token: accessToken, body })).toEqual({
        status: 403,
        body: { error: "verification_required" },
      });
    }
    expect(
      (await h.run("/terms/accept", { token: accessToken, body: registration.terms })).body,
    ).toMatchObject({ accepted: true, pending: true });
    expect((await h.run("/legal/current", { token: accessToken })).body).toMatchObject({
      privacy: { versionId: PATIENT_PRIVACY_POLICY.versionId },
      terms: { versionId: PATIENT_TERMS_OF_USE.versionId },
    });
    const deleted = await h.run("/account/delete-request", {
      token: accessToken,
      body: { confirmed: true },
    });
    expect(deleted.body).toEqual({ status: "deleted" });
    expect((await h.run("/session", { token: accessToken })).status).toBe(401);
  });

  it("promotes the pending account with the WhatsApp code: PIN and consents recorded", async () => {
    const h = harness();
    const created = await h.run("/registration/complete", { body: registration });
    const pending = created.body.tokens as { accessToken: string };
    expect((await h.run("/otp/request", { token: pending.accessToken, body: {} })).status).toBe(
      202,
    );
    const verified = await h.run("/otp/verify", {
      token: pending.accessToken,
      body: { code: "123456" },
    });
    expect(verified.status).toBe(200);
    expect(verified.body).toMatchObject({
      state: "authenticated",
      completed: true,
      setup: { pin: true, privacy: true, terms: true },
    });
    const active = verified.body.tokens as { accessToken: string };
    expect(active.accessToken).not.toBe(pending.accessToken);
    expect(h.rows[0].state).toBe("active");
    expect((await h.run("/session", { token: pending.accessToken })).status).toBe(401);
    const proxy = await h.run("/proxy", {
      token: active.accessToken,
      body: { kind: "rpc", name: "eva_client_health_snapshot", args: {} },
    });
    expect(proxy.status).toBe(200);
  });

  it("answers a CPF already confirmed elsewhere with a neutral conflict and drops the pending account", async () => {
    const h = harness({ pinLoginState: "conflict" });
    const created = await h.run("/registration/complete", { body: registration });
    const pending = created.body.tokens as { accessToken: string };
    const verified = await h.run("/otp/verify", {
      token: pending.accessToken,
      body: { code: "123456" },
    });
    expect(verified).toEqual({ status: 409, body: { error: "registration_conflict" } });
    expect((await h.run("/session", { token: pending.accessToken })).status).toBe(401);
  });

  it("refuses a pending account with an old policy or a trivial PIN", async () => {
    const h = harness();
    const old = await h.run("/registration/complete", {
      body: { ...registration, privacy: { ...registration.privacy, versionId: "v0" } },
    });
    expect(old).toEqual({ status: 409, body: { error: "policy_version_changed" } });
    const trivial = await h.run("/registration/complete", {
      body: { ...registration, pin: "1234", pinConfirmation: "1234" },
    });
    expect(trivial).toEqual({ status: 400, body: { error: "pin_too_simple" } });
    expect(h.rows).toHaveLength(0);
  });

  it("validates the wizard fields without any side effect", async () => {
    const h = harness();
    expect(
      (
        await h.run("/registration/start", {
          body: { fullName: "Ana Souza", cpf: "123", phone: "41999998888" },
        })
      ).body,
    ).toEqual({ error: "registration_cpf_invalid" });
    expect(
      (
        await h.run("/registration/start", {
          body: { fullName: "Ana Souza", cpf: CPF, phone: "4133334444" },
        })
      ).body,
    ).toEqual({ error: "registration_phone_landline" });
    expect(
      await h.run("/registration/start", {
        body: { fullName: "Ana Souza", cpf: CPF, phone: "41999998888" },
      }),
    ).toEqual({ status: 200, body: { ok: true } });
    expect(h.calls).toHaveLength(0);
  });

  it("limits wrong PINs per CPF and device, without blocking the owner's other device", async () => {
    const h = harness({ pinLoginState: "wrong" });
    for (let attempt = 0; attempt < 10; attempt += 1) {
      const result = await h.run("/pin/login", { body: { cpf: CPF, pin: PIN } });
      expect(result.body).toEqual({ error: "pin_invalid" });
    }
    expect(await h.run("/pin/login", { body: { cpf: CPF, pin: PIN } })).toEqual({
      status: 429,
      body: { error: "mobile_rate_limited" },
    });
    const owner = await h.run("/pin/login", {
      body: { cpf: CPF, pin: PIN },
      device: OTHER_DEVICE,
    });
    expect(owner.body).toEqual({ error: "pin_invalid" });
    // Another CPF on the same device still has device budget left.
    const other = await h.run("/pin/login", { body: { cpf: "11144477735", pin: PIN } });
    expect(other.body).toEqual({ error: "pin_invalid" });
  });

  it("spends no PIN budget on a good PIN or on code requests for the same CPF", async () => {
    const h = harness();
    for (let attempt = 0; attempt < 10; attempt += 1)
      await h.run("/otp/request", { body: { identifier: CPF }, device: OTHER_DEVICE });
    expect(
      await h.run("/otp/request", { body: { identifier: CPF }, device: OTHER_DEVICE }),
    ).toEqual({ status: 429, body: { error: "mobile_rate_limited" } });
    for (let attempt = 0; attempt < 12; attempt += 1)
      expect((await h.run("/pin/login", { body: { cpf: CPF, pin: PIN } })).status).toBe(200);
  });
});

describe("patient mobile BFF: security review regressions", () => {
  const registrationBody = {
    fullName: "Paciente Sintético",
    cpf: CPF,
    phone: "41999998888",
    pin: PIN,
    pinConfirmation: PIN,
    privacy: {
      versionId: PATIENT_PRIVACY_POLICY.versionId,
      contentSha256: PATIENT_PRIVACY_POLICY.contentSha256,
      accepted: true,
    },
    terms: {
      versionId: PATIENT_TERMS_OF_USE.versionId,
      contentSha256: PATIENT_TERMS_OF_USE.contentSha256,
      accepted: true,
    },
  };
  const rateCalls = (h: ReturnType<typeof harness>) =>
    h.calls.filter((call) => call.body?.p_action === "rate").length;

  it("ends the native session when the reused refresh token comes from another device", async () => {
    const h = harness();
    const first = await h.login();
    await h.run("/refresh", { body: { refreshToken: first.refreshToken } });
    const reuse = await h.run("/refresh", {
      body: { refreshToken: first.refreshToken },
      device: OTHER_DEVICE,
    });
    expect(reuse).toEqual({ status: 401, body: { error: "session_revoked" } });
    expect(h.rows[0].revoked_reason).toBe("refresh_reuse");
    expect(h.calls.some((call) => call.path === "/auth/v1/logout")).toBe(true);
  });

  it("answers a reused token of an already erased session without touching the web BFF", async () => {
    const h = harness();
    const first = await h.login();
    await h.run("/refresh", { body: { refreshToken: first.refreshToken } });
    h.rows[0].revoked_at = 1;
    h.rows[0].jar = "revoked";
    const reuse = await h.run("/refresh", { body: { refreshToken: first.refreshToken } });
    expect(reuse).toEqual({ status: 401, body: { error: "session_revoked" } });
    expect(h.calls.some((call) => call.path === "/auth/v1/logout")).toBe(false);
  });

  it("erases the sealed PIN and CPF when a pending account is deleted", async () => {
    const h = harness();
    const created = await h.run("/registration/complete", { body: registrationBody });
    const { accessToken } = created.body.tokens as { accessToken: string };
    const deleted = await h.run("/account/delete-request", {
      token: accessToken,
      body: { confirmed: true },
    });
    expect(deleted).toEqual({ status: 200, body: { status: "deleted" } });
    expect(h.rows[0].jar).toBe("revoked");
    expect(h.discards).toHaveLength(1);
    expect(h.discards[0]).toMatch(/^[0-9a-f]{64}$/);
  });

  it("ends the session and keeps the v1 fields when the deletion completes", async () => {
    const data = {
      requestId: "b1c7e0de-0000-4000-8000-000000000001",
      status: "RECEIVED",
      retentionNotice: "Sua conta foi excluída.",
      resolution: { state: "COMPLETED", debt: null, chargeDelivery: null },
    };
    const h = harness({ deleteResult: data });
    const { accessToken } = await h.login();
    const answer = await h.run("/account/delete-request", {
      token: accessToken,
      body: { confirmed: true, reason: "  não uso mais  " },
    });
    expect(answer).toEqual({ status: 200, body: { data } });
    const upstream = h.calls.find((call) =>
      call.path.endsWith("/rpc/eva_patient_account_delete_request"),
    )!;
    expect(upstream.body).toEqual({ p_reason: "não uso mais" });
    expect(upstream.headers.get("x-eva-patient-proof")).toMatch(/^[0-9a-f]{64}$/);
    expect(
      h.calls.find((call) => call.body?.p_action === "revoke_user")?.body?.p_payload,
    ).toMatchObject({ reason: "account_deleted" });
    expect(h.rows[0].revoked_reason).toBe("account_deleted");
  });

  it("keeps the session and shows the amount when there is a debt", async () => {
    const data = {
      requestId: "b1c7e0de-0000-4000-8000-000000000002",
      status: "RECEIVED",
      retentionNotice: "Há R$ 99,90 em aberto.",
      resolution: {
        state: "PENDING_DEBT",
        debt: { amountCents: 9990, projectedFineCents: 0 },
        chargeDelivery: "NOT_SENT",
      },
    };
    const h = harness({ deleteResult: data });
    const { accessToken } = await h.login();
    const answer = await h.run("/account/delete-request", {
      token: accessToken,
      body: { confirmed: true },
    });
    expect(answer).toEqual({ status: 200, body: { data } });
    expect(h.calls.some((call) => call.body?.p_action === "revoke_user")).toBe(false);
    expect(h.rows[0].revoked_at).toBeNull();
  });

  it("does not ask for the deletion without the confirmation", async () => {
    const h = harness();
    const { accessToken } = await h.login();
    expect(
      await h.run("/account/delete-request", { token: accessToken, body: { confirmed: false } }),
    ).toEqual({ status: 400, body: { error: "invalid_request" } });
    expect(
      h.calls.some((call) => call.path.endsWith("/rpc/eva_patient_account_delete_request")),
    ).toBe(false);
  });

  it("never says deleted when the registration could not be discarded", async () => {
    const h = harness({ discarded: false });
    const created = await h.run("/registration/complete", { body: registrationBody });
    const { accessToken } = created.body.tokens as { accessToken: string };
    expect(
      await h.run("/account/delete-request", { token: accessToken, body: { confirmed: true } }),
    ).toEqual({ status: 409, body: { error: "registration_conflict" } });
    expect(h.rows[0].jar).toBe("revoked");
  });

  it("keeps the tokens on the 15-minute lock and answers its own code", async () => {
    const h = harness();
    const { accessToken } = await h.login();
    h.setWebState("locked");
    const locked = await h.run("/proxy", {
      token: accessToken,
      body: { kind: "rpc", name: "eva_client_health_snapshot", args: {} },
    });
    expect(locked).toEqual({ status: 423, body: { error: "session_locked", pinConfigured: true } });
    expect(h.rows[0].revoked_at).toBeNull();
    expect((await h.run("/session", { token: accessToken })).body.state).toBe("locked");
  });

  it("still ends the session when the web 401 is not the lock", async () => {
    const h = harness();
    const { accessToken } = await h.login();
    h.setWebState("gone");
    const gone = await h.run("/proxy", {
      token: accessToken,
      body: { kind: "rpc", name: "eva_client_health_snapshot", args: {} },
    });
    expect(gone).toEqual({ status: 401, body: { error: "authentication_required" } });
  });

  it("logs out with an expired access token of the same device only", async () => {
    const h = harness();
    const { accessToken } = await h.login();
    h.advance(16 * 60 * 1000);
    expect((await h.run("/session", { token: accessToken })).status).toBe(401);
    expect(
      (await h.run("/logout", { token: accessToken, body: {}, device: OTHER_DEVICE })).status,
    ).toBe(401);
    expect(h.rows[0].revoked_at).toBeNull();
    expect(await h.run("/logout", { token: accessToken, body: {} })).toEqual({
      status: 200,
      body: { ok: true },
    });
    expect(h.rows[0].revoked_reason).toBe("logout");
    expect(h.calls.some((call) => call.path === "/auth/v1/logout")).toBe(true);
  });

  it("moves an old account without phone out of pending instead of a stuck 503", async () => {
    const h = harness({ legacyPhoneAccount: true });
    const created = await h.run("/registration/complete", { body: registrationBody });
    const { accessToken } = created.body.tokens as { accessToken: string };
    const verified = await h.run("/otp/verify", {
      token: accessToken,
      body: { code: "123456" },
    });
    expect(verified.status).toBe(200);
    expect(verified.body).toMatchObject({ state: "phone_required", existingAccount: true });
    expect(h.rows[0].state).toBe("active");
    const active = verified.body.tokens as { accessToken: string };
    expect(active.accessToken).not.toBe(accessToken);
    expect(h.released).toHaveLength(1);
  });

  it("keeps the tokens when /pin has no recent code", async () => {
    const h = harness({ noRecentCode: true });
    const { accessToken } = await h.login();
    expect(
      await h.run("/pin", { token: accessToken, body: { pin: PIN, confirmation: PIN } }),
    ).toEqual({ status: 400, body: { error: "pin_otp_required" } });
    expect(h.rows[0].revoked_at).toBeNull();
  });

  it("keeps the tokens on a wrong phone code", async () => {
    const h = harness();
    const { accessToken } = await h.login();
    await h.run("/phone/request", { token: accessToken, body: { phone: "41999998888" } });
    expect(await h.run("/phone/verify", { token: accessToken, body: { code: "123456" } })).toEqual({
      status: 400,
      body: { error: "otp_invalid" },
    });
    expect(h.rows[0].revoked_at).toBeNull();
  });

  it("revokes the app session when the web session is gone, on any route", async () => {
    const onSession = harness();
    const first = await onSession.login();
    onSession.endNativeSession();
    const session = await onSession.run("/session", { token: first.accessToken });
    expect(session).toEqual({ status: 200, body: { enabled: true, state: "anonymous" } });
    expect(onSession.rows[0].revoked_reason).toBe("web_session_ended");
    expect(onSession.rows[0].jar).toBe("revoked");

    const onProxy = harness();
    const second = await onProxy.login();
    onProxy.endNativeSession();
    const proxy = await onProxy.run("/proxy", {
      token: second.accessToken,
      body: { kind: "rpc", name: "eva_client_health_snapshot", args: {} },
    });
    expect(proxy).toEqual({ status: 401, body: { error: "authentication_required" } });
    expect(onProxy.rows[0].revoked_reason).toBe("web_session_ended");
  });

  it("answers 503 and keeps the session when the discard fails in the database", async () => {
    const h = harness({ discardFailed: true });
    const created = await h.run("/registration/complete", { body: registrationBody });
    const { accessToken } = created.body.tokens as { accessToken: string };
    expect(
      await h.run("/account/delete-request", { token: accessToken, body: { confirmed: true } }),
    ).toEqual({ status: 503, body: { error: "patient_auth_unavailable" } });
    expect(h.rows[0].revoked_at).toBeNull();
  });

  it("gives the unlock of a live session the NAT budget instead of the credential one", async () => {
    const h = harness();
    const { accessToken } = await h.login();
    const device = (index: number) =>
      `${index.toString(16).padStart(8, "0")}-4b5a-4987-8a6b-5c4d3e2f1a0b`;
    for (let attempt = 0; attempt < 119; attempt += 1)
      await h.run("/pin/login", { body: { pin: "x" }, device: device(attempt) });
    const unlock = await h.run("/pin/login", {
      token: accessToken,
      body: { cpf: CPF, pin: PIN },
    });
    expect(unlock.status).toBe(200);
    expect((await h.run("/pin/login", { body: { pin: "x" }, device: device(500) })).status).toBe(
      429,
    );
    const again = unlock.body.tokens as { accessToken: string } | undefined;
    expect(
      (
        await h.run("/pin/login", {
          token: again?.accessToken ?? accessToken,
          body: { cpf: CPF, pin: PIN },
        })
      ).status,
    ).toBe(200);
  });

  it("limits /refresh by IP before device_id, so rotating device_id adds no rows", async () => {
    const h = harness();
    const device = (index: number) =>
      `${index.toString(16).padStart(8, "0")}-4b5a-4987-8a6b-5c4d3e2f1a0b`;
    const refreshToken = `mrt_${"a".repeat(43)}`;
    for (let attempt = 0; attempt < 600; attempt += 1)
      await h.run("/refresh", { body: { refreshToken }, device: device(attempt) });
    const before = rateCalls(h);
    expect(await h.run("/refresh", { body: { refreshToken }, device: device(900) })).toEqual({
      status: 429,
      body: { error: "mobile_rate_limited" },
    });
    expect(rateCalls(h) - before).toBe(1);
  });

  it("counts a pending account's code attempts on its own CPF, whatever the body says", async () => {
    const h = harness();
    const created = await h.run("/registration/complete", { body: registrationBody });
    const { accessToken } = created.body.tokens as { accessToken: string };
    for (let attempt = 0; attempt < 10; attempt += 1) {
      const result = await h.run("/otp/verify", {
        token: accessToken,
        body: { code: "x", cpf: String(10_000_000_000 + attempt) },
      });
      expect(result).toEqual({ status: 400, body: { error: "invalid_request" } });
    }
    expect(
      await h.run("/otp/verify", {
        token: accessToken,
        body: { code: "x", cpf: "99999999999" },
      }),
    ).toEqual({ status: 429, body: { error: "mobile_rate_limited" } });
  });

  it("stops at the IP budget first, so rotating device_id adds no rate rows", async () => {
    const h = harness();
    const device = (index: number) =>
      `${index.toString(16).padStart(8, "0")}-4b5a-4987-8a6b-5c4d3e2f1a0b`;
    for (let attempt = 0; attempt < 120; attempt += 1)
      await h.run("/pin/login", { body: { pin: "x" }, device: device(attempt) });
    const before = rateCalls(h);
    const blocked = await h.run("/pin/login", { body: { pin: "x" }, device: device(500) });
    expect(blocked).toEqual({ status: 429, body: { error: "mobile_rate_limited" } });
    expect(rateCalls(h) - before).toBe(1);
  });

  it("gives a new token pair when another account signs in on the same session", async () => {
    const h = harness();
    const first = await h.login();
    h.setUser("66666666-6666-4666-8666-666666666666");
    const second = await h.run("/pin/login", {
      token: first.accessToken,
      body: { cpf: "11144477735", pin: PIN },
    });
    expect(second.status).toBe(200);
    const tokens = second.body.tokens as { accessToken: string };
    expect(tokens.accessToken).not.toBe(first.accessToken);
    expect(h.rows).toHaveLength(1);
    expect((await h.run("/session", { token: first.accessToken })).status).toBe(401);
  });

  it("keeps the SQL guards the fake above cannot prove", () => {
    const sql = readFileSync(
      "supabase/migrations/20261106120000_eva_patient_mobile_sessions.sql",
      "utf8",
    );
    const rate = sql.slice(sql.indexOf("if p_action = 'rate'"));
    expect(rate.indexOf("pg_advisory_xact_lock")).toBeGreaterThan(-1);
    expect(rate.indexOf("pg_advisory_xact_lock")).toBeLessThan(rate.indexOf("select count(*)"));
    expect(sql.slice(sql.indexOf("if p_action = 'revoke' then"))).toContain("jar = 'revoked'");
    expect(sql).toContain("'jar', v_row.jar, 'device_hash', v_row.device_hash");
    expect(sql.slice(sql.indexOf("if p_action = 'revoke_user'"))).toContain("jar = 'revoked'");
    const reuse = sql.slice(sql.indexOf("-- Reuso:"), sql.indexOf("-- O reuso pode vir"));
    expect(reuse).toContain("jar = 'revoked'");
    expect(sql).toContain("s.user_id = d.user_id and s.state = 'active'");
    const discard = sql.slice(sql.indexOf("if p_action = 'discard_registration'"));
    expect(discard.indexOf("u.phone_confirmed_at is null")).toBeLessThan(
      discard.indexOf("delete from auth.users"),
    );
  });
});
