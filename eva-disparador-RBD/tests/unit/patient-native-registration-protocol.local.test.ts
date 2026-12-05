// @vitest-environment node
// Opt-in end-to-end proof against the dedicated loopback-only registration stack.
// GoTrue/PostgREST and both Edge handlers are real; local WhatsApp delivery is stubbed.
import { execFileSync } from "node:child_process";
import { randomBytes } from "node:crypto";
import { afterEach, expect, test, vi } from "vitest";
import { createClient } from "@supabase/supabase-js";
import { createPatientAuthResponse } from "../../src/lib/patient-auth-server";
import { hashBrowserToken, openNativeSession } from "../../src/lib/patient-auth-crypto";

const run =
  process.env.EVA_PATIENT_NATIVE_LOCAL_TEST === "true" ||
  process.env.EVA_PATIENT_NATIVE_REGISTRATION_LOCAL_TEST === "true";
const PATIENT_PHONE = "5511999000004";
const FIXED_OTP = "654321";
const REGISTRATION_CPF = "93541134780";
const TRUST_COOKIE = "__Host-eva-patient-trust";
const REGISTRATION_COOKIE = "__Host-eva-patient-registration";

const handlerMocks = vi.hoisted(() => ({
  createServiceClient: vi.fn(),
  requireInternalOrServiceRoleRequest: vi.fn(),
  serviceKey: "",
}));

vi.mock("../../supabase/functions/_shared/request-security.ts", () => ({
  createServiceClient: () => handlerMocks.createServiceClient(),
  requireInternalOrServiceRoleRequest: (request: Request) =>
    handlerMocks.requireInternalOrServiceRoleRequest(request),
}));

afterEach(() => vi.unstubAllGlobals());

test.skipIf(!run)(
  "real native registration, Auth verification, atomic BFF session and first PIN in a no-delivery stack",
  async () => {
    const cli = process.env.EVA_PATIENT_NATIVE_LOCAL_CLI || "supabase";
    const workdir = process.env.EVA_PATIENT_NATIVE_LOCAL_WORKDIR;
    if (!workdir)
      throw new Error(
        "EVA_PATIENT_NATIVE_LOCAL_WORKDIR must identify the dedicated disposable local stack",
      );

    const local = JSON.parse(
      execFileSync(cli, ["status", "--workdir", workdir, "--output", "json"], {
        encoding: "utf8",
        stdio: ["ignore", "pipe", "ignore"],
      }),
    );
    const API_PORT = process.env.EVA_PATIENT_NATIVE_LOCAL_PORT || "58621";
    expect(["58621", "58721"]).toContain(API_PORT);
    const PROJECT =
      API_PORT === "58721"
        ? "eva_patient_native_auth_registration_202"
        : "eva_patient_native_auth_20261004";
    const localUrl = new URL(local.API_URL);
    expect(localUrl.hostname).toBe("127.0.0.1");
    expect(localUrl.port).toBe(API_PORT);

    const edgeHandlers = new Map<string, (request: Request) => Promise<Response>>();
    const safeFetch: typeof fetch = async (input, init) => {
      const address = new URL(
        typeof input === "string" || input instanceof URL ? input.toString() : input.url,
      );
      if (address.origin !== `http://127.0.0.1:${API_PORT}`)
        throw new Error("Non-local request forbidden");
      const edgePath = address.pathname.split("/").at(-1);
      const edgeHandler =
        edgePath === "eva-patient-self-registration-start" ||
        edgePath === "eva-patient-self-registration-complete"
          ? edgeHandlers.get(edgePath)
          : undefined;
      if (edgeHandler) return edgeHandler(new Request(input, init));
      return fetch(input, init);
    };
    const sdk = {
      auth: { persistSession: false, autoRefreshToken: false, detectSessionInUrl: false },
      global: { fetch: safeFetch },
    };
    const admin = createClient(local.API_URL, local.SERVICE_ROLE_KEY, sdk);
    const native = createClient(local.API_URL, local.ANON_KEY, sdk);

    const pg = (sql: string) =>
      execFileSync(
        "docker",
        [
          "exec",
          "-i",
          `supabase_db_${PROJECT}`,
          "psql",
          "-X",
          "-U",
          "postgres",
          "-d",
          "postgres",
          "-v",
          "ON_ERROR_STOP=1",
          "-At",
        ],
        { input: sql, encoding: "utf8", stdio: ["pipe", "pipe", "pipe"] },
      ).trim();

    // Reuse the single canonical synthetic sender route established by the
    // preceding native-auth local protocol test; this test must not add a
    // second active company/agent/device candidate.
    expect(pg("select count(*) from private.eva_patient_self_registration_active_route()")).toBe(
      "1",
    );
    const owner = await admin.auth.admin.createUser({
      email: `synthetic-native-registration-owner-${randomBytes(5).toString("hex")}@example.invalid`,
      email_confirm: true,
    });
    expect(owner.error?.message).toBeUndefined();
    const ownerId = owner.data.user!.id;
    pg(
      `insert into public.profiles(id,name,active) values ('${ownerId}','Synthetic registration owner',true) on conflict(id) do update set active=true;
       insert into public.user_roles(user_id,role) values ('${ownerId}','c_level') on conflict do nothing;
       insert into private.eva_c_level_owner(singleton,user_id,appointment_reason)
       values(true,'${ownerId}','Synthetic local native registration protocol test')
       on conflict(singleton) do update set user_id=excluded.user_id;`,
    );

    // The local Auth Send SMS hook is explicitly a no-op. These command calls
    // record only the synthetic transport claim/receipt; they never contact a provider.
    pg(
      "create or replace function public.eva_patient_auth_local_delivery_stub(event jsonb) returns jsonb language sql as $$select '{}'::jsonb$$; revoke all on function public.eva_patient_auth_local_delivery_stub(jsonb) from public; grant execute on function public.eva_patient_auth_local_delivery_stub(jsonb) to supabase_auth_admin; notify pgrst, 'reload schema';",
    );
    const command = async (action: string, payload: Record<string, unknown>) => {
      const result = await admin.rpc("eva_patient_auth_command", {
        p_action: action,
        p_payload: payload,
      });
      expect(result.error?.message).toBeUndefined();
      return result.data as Record<string, unknown>;
    };
    expect((await command("activation_preflight", {})).migrationReady).toBe(true);
    expect(
      (
        await command("activate_cutover", {
          actor_user_id: ownerId,
          release_sha: "b".repeat(40),
          authorization_reference: "Synthetic loopback-only native registration test",
        })
      ).completed,
    ).toBe(true);

    const settings = await safeFetch(`${local.API_URL}/auth/v1/settings`, {
      headers: { apikey: local.ANON_KEY },
    }).then((response) => response.json());
    expect(settings.external.phone).toBe(true);

    const env = {
      EVA_PATIENT_AUTH_ENABLED: "true",
      SUPABASE_URL: local.API_URL,
      SUPABASE_PUBLISHABLE_KEY: local.ANON_KEY,
      SUPABASE_SERVICE_ROLE_KEY: local.SERVICE_ROLE_KEY,
      EVA_PATIENT_AUTH_PEPPER: randomBytes(48).toString("base64url"),
      EVA_PATIENT_AUTH_ENCRYPTION_KEY: randomBytes(32).toString("base64"),
    };
    handlerMocks.serviceKey = local.SERVICE_ROLE_KEY;
    handlerMocks.createServiceClient.mockReturnValue(admin);
    handlerMocks.requireInternalOrServiceRoleRequest.mockImplementation((request: Request) => {
      if (request.headers.get("apikey") !== handlerMocks.serviceKey)
        throw new Error("Synthetic local service-role request required");
    });
    const edgeEnv = new Map<string, string>([
      ["EVA_PATIENT_AUTH_ENABLED", "true"],
      ["EVA_PATIENT_SELF_REGISTRATION_ENABLED", "true"],
      ["SUPABASE_URL", local.API_URL],
      ["SUPABASE_SERVICE_ROLE_KEY", local.SERVICE_ROLE_KEY],
      ["EVA_PATIENT_SELF_REGISTRATION_CHALLENGE_SECRET", randomBytes(48).toString("base64url")],
      ["EVA_PATIENT_SELF_REGISTRATION_IDENTITY_HMAC_SECRET", randomBytes(48).toString("base64url")],
    ]);
    const denoHandlers: Array<(request: Request) => Promise<Response>> = [];
    vi.stubGlobal("Deno", {
      env: { get: (key: string) => edgeEnv.get(key) },
      serve: (handler: (request: Request) => Promise<Response>) => denoHandlers.push(handler),
    });
    await import("../../supabase/functions/eva-patient-self-registration-start/index.ts");
    await import("../../supabase/functions/eva-patient-self-registration-complete/index.ts");
    expect(denoHandlers).toHaveLength(2);
    edgeHandlers.set("eva-patient-self-registration-start", denoHandlers[0]);
    edgeHandlers.set("eva-patient-self-registration-complete", denoHandlers[1]);
    const jar = new Map<string, string>();
    const calls: Array<{ path: string; status: number }> = [];
    const call = async (path: string, body?: object) => {
      const response = await createPatientAuthResponse(
        new Request(`https://app.mobimedical.com.br/api/patient-auth${path}`, {
          method: body ? "POST" : "GET",
          headers: {
            origin: "https://app.mobimedical.com.br",
            "sec-fetch-site": "same-origin",
            "content-type": "application/json",
            cookie: [...jar].map(([key, value]) => `${key}=${value}`).join("; "),
          },
          ...(body ? { body: JSON.stringify(body) } : {}),
        }),
        { env, fetchImpl: safeFetch },
      );
      for (const line of response.headers.getSetCookie()) {
        const [key, value] = line.split(";", 1)[0].split("=");
        if (value) jar.set(key, value);
        else jar.delete(key);
      }
      const result = await response.json();
      expect(JSON.stringify(result)).not.toMatch(/access_token|refresh_token|ciphertext/);
      calls.push({ path, status: response.status });
      return { status: response.status, result };
    };

    const identity = {
      fullName: "Synthetic native registration patient",
      cpf: REGISTRATION_CPF,
      phone: PATIENT_PHONE,
      consentVersion: "portal-patient-registration-v1",
      consentAccepted: true,
    };
    const started = await call("/registration/start", identity);
    expect(started.status).toBe(202);
    expect(started.result.accepted).toBe(true);
    expect(typeof started.result.challenge).toBe("string");
    const challenge = String(started.result.challenge);
    const challengeId = challenge.split(".", 1)[0];
    expect(challengeId).toMatch(/^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$/i);

    const registrationUserId = pg(
      `select user_id::text from private.eva_patient_registration_native where challenge_id='${challengeId}' and status='PENDING'`,
    );
    expect(registrationUserId).toMatch(/^[0-9a-f-]{36}$/i);
    const created = await admin.auth.admin.getUserById(registrationUserId);
    expect(created.error?.message).toBeUndefined();
    expect(created.data.user?.phone?.replace(/^\+/, "")).toBe(PATIENT_PHONE);
    expect(created.data.user?.phone_confirmed_at ?? null).toBeNull();
    expect(
      pg(`select phone_confirmed_at is null from auth.users where id='${registrationUserId}'`),
    ).toBe("t");
    expect(created.data.user?.app_metadata).toMatchObject({
      eva_patient_native_registration: true,
      eva_patient_self_registration_challenge_id: challengeId,
    });

    const hookHash = hashBrowserToken("local-native-registration-transport-stub");
    expect(
      (
        await command("hook_claim", {
          hook_id_hash: hookHash,
          user_id: registrationUserId,
          phone: `+${PATIENT_PHONE}`,
        })
      ).device_id,
    ).toMatch(/^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$/i);
    expect(
      (
        await command("hook_finish", {
          hook_id_hash: hookHash,
          confirmed: true,
          message_id: "local-native-registration-stub-not-a-delivery",
        })
      ).completed,
    ).toBe(true);

    const completed = await call("/registration/complete", {
      fullName: identity.fullName,
      cpf: identity.cpf,
      phone: identity.phone,
      consentVersion: identity.consentVersion,
      challenge,
      otp: FIXED_OTP,
    });
    expect(completed.status).toBe(200);
    expect(completed.result).toMatchObject({
      enabled: true,
      state: "authenticated",
      completed: true,
      user: { id: registrationUserId },
      pinConfigured: false,
    });
    expect(Number.isFinite(Date.parse(completed.result.unlockedUntil))).toBe(true);
    expect(jar.has(TRUST_COOKIE)).toBe(true);
    expect(jar.has(REGISTRATION_COOKIE)).toBe(false);

    const session = await call("/session");
    expect(session.status).toBe(200);
    expect(session.result).toMatchObject({
      enabled: true,
      state: "authenticated",
      user: { id: registrationUserId },
      pinConfigured: false,
    });
    const trust = jar.get(TRUST_COOKIE)!;
    const stored = await command("session", { token_hash: hashBrowserToken(trust) });
    expect(stored.state).toBe("authenticated");
    const credentials = openNativeSession(
      String(stored.ciphertext),
      env.EVA_PATIENT_AUTH_ENCRYPTION_KEY,
      hashBrowserToken(trust),
    );
    expect((await native.auth.getUser(credentials.access_token)).data.user?.id).toBe(
      registrationUserId,
    );
    const pin = await call("/pin", { pin: "5307" });
    expect(pin.status).toBe(200);
    expect((await call("/session")).result).toMatchObject({
      state: "authenticated",
      user: { id: registrationUserId },
      pinConfigured: true,
    });
    expect((await call("/lock", {})).status).toBe(200);
    expect((await call("/unlock", { pin: "5307", cpf: REGISTRATION_CPF })).status).toBe(200);

    const durableState = pg(
      `select c.status||'|'||e.status from private.eva_patient_self_registration_challenges c join private.eva_patient_registration_native e on e.challenge_id=c.id where c.id='${challengeId}'`,
    );
    expect(durableState).toBe("COMPLETED|COMPLETED");
    expect(calls).toEqual([
      { path: "/registration/start", status: 202 },
      { path: "/registration/complete", status: 200 },
      { path: "/session", status: 200 },
      { path: "/pin", status: 200 },
      { path: "/session", status: 200 },
      { path: "/lock", status: 200 },
      { path: "/unlock", status: 200 },
    ]);
    expect(calls.some(({ path }) => path === "/otp/request")).toBe(false);
  },
  60_000,
);
