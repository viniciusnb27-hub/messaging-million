// @vitest-environment node
// Opt-in integration proof against the disposable, loopback-only Supabase stack.
// Native GoTrue/PostgREST are real. Delivery is deliberately stubbed: no Uazapi call.
import { execFileSync } from "node:child_process";
import { readFileSync } from "node:fs";
import { randomBytes } from "node:crypto";
import { expect, test } from "vitest";
import { createClient } from "@supabase/supabase-js";
import { createPatientAuthResponse } from "../../src/lib/patient-auth-server";
import { hashBrowserToken, openNativeSession } from "../../src/lib/patient-auth-crypto";

const run = process.env.EVA_PATIENT_NATIVE_LOCAL_TEST === "true";
test.skipIf(!run)(
  "real native OTP, private BFF session, durable PIN/lock and revoked refresh",
  async () => {
    const cli = process.env.EVA_PATIENT_NATIVE_LOCAL_CLI || "supabase";
    const workdir = process.env.EVA_PATIENT_NATIVE_LOCAL_WORKDIR;
    if (!workdir)
      throw new Error("EVA_PATIENT_NATIVE_LOCAL_WORKDIR must identify a disposable local stack");
    const local = JSON.parse(
      execFileSync(cli, ["status", "--workdir", workdir, "--output", "json"], {
        encoding: "utf8",
        stdio: ["ignore", "pipe", "ignore"],
      }),
    );
    expect(new URL(local.API_URL).hostname).toBe("127.0.0.1");
    const port = process.env.EVA_PATIENT_NATIVE_LOCAL_PORT || "58621";
    expect(["58621", "58721"]).toContain(port);
    expect(new URL(local.API_URL).port).toBe(port);
    const project =
      port === "58721"
        ? "eva_patient_native_auth_registration_202"
        : "eva_patient_native_auth_20261004";
    const safeFetch: typeof fetch = (input, init) => {
      const address = new URL(
        typeof input === "string" || input instanceof URL ? input.toString() : input.url,
      );
      if (address.origin !== `http://127.0.0.1:${port}`)
        throw new Error("Non-local request forbidden");
      return fetch(input, init);
    };
    const sdk = {
      auth: { persistSession: false, autoRefreshToken: false },
      global: { fetch: safeFetch },
    };
    const admin = createClient(local.API_URL, local.SERVICE_ROLE_KEY, sdk);
    const native = createClient(local.API_URL, local.ANON_KEY, sdk);
    const patient = await admin.auth.admin.createUser({
      phone: "5511999000001",
      phone_confirm: true,
      user_metadata: { full_name: "Synthetic patient" },
    });
    expect(patient.error?.message).toBeUndefined();
    const owner = await admin.auth.admin.createUser({
      email: "synthetic-auth-owner@example.invalid",
      email_confirm: true,
    });
    expect(owner.error?.message).toBeUndefined();
    const patientId = patient.data.user!.id,
      ownerId = owner.data.user!.id;
    const pg = (sql: string) =>
      execFileSync(
        "docker",
        [
          "exec",
          "-i",
          `supabase_db_${project}`,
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
      );
    pg(
      "create or replace function public.eva_patient_auth_local_delivery_stub(event jsonb) returns jsonb language sql as $$select '{}'::jsonb$$; revoke all on function public.eva_patient_auth_local_delivery_stub(jsonb) from public; grant execute on function public.eva_patient_auth_local_delivery_stub(jsonb) to supabase_auth_admin; notify pgrst, 'reload schema';",
    );
    const contract = readFileSync(
      new URL(
        "../../supabase/tests/database/eva_patient_native_auth_bff.test.sql",
        import.meta.url,
      ),
      "utf8",
    );
    const fixture = contract
      .slice(
        contract.indexOf("insert into public.profiles"),
        contract.indexOf("insert into auth.sessions"),
      )
      .replaceAll("a0410000-0000-4000-8000-000000000001", patientId)
      .replaceAll("a0410000-0000-4000-8000-000000000002", ownerId);
    pg(
      `${fixture}\ninsert into public.user_roles(user_id,role) values ('${ownerId}','c_level') on conflict do nothing;\ninsert into private.eva_c_level_owner(singleton,user_id,appointment_reason) values(true,'${ownerId}','Synthetic local protocol proof') on conflict(singleton) do update set user_id=excluded.user_id;`,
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
          release_sha: "a".repeat(40),
          authorization_reference: "Synthetic loopback-only test authorization",
        })
      ).completed,
    ).toBe(true);
    const settings = await safeFetch(`${local.API_URL}/auth/v1/settings`, {
      headers: { apikey: local.ANON_KEY },
    }).then((response) => response.json());
    expect(settings.external.phone).toBe(true);
    const deniedSignup = await native.auth.signUp({
      phone: "5511999000099",
      password: "Unused-synthetic-only-1!",
    });
    expect(deniedSignup.error?.message).toContain(
      "Phone registration requires verified patient registration.",
    );
    expect(deniedSignup.data.session).toBeNull();
    const env = {
      EVA_PATIENT_AUTH_ENABLED: "true",
      SUPABASE_URL: local.API_URL,
      SUPABASE_PUBLISHABLE_KEY: local.ANON_KEY,
      SUPABASE_SERVICE_ROLE_KEY: local.SERVICE_ROLE_KEY,
      EVA_PATIENT_AUTH_PEPPER: randomBytes(48).toString("base64url"),
      EVA_PATIENT_AUTH_ENCRYPTION_KEY: randomBytes(32).toString("base64"),
    };
    const jar = new Map<string, string>();
    const deferred: Promise<void>[] = [];
    const call = async (path: string, body?: object, cookies = jar) => {
      const response = await createPatientAuthResponse(
        new Request(`https://app.mobimedical.com.br/api/patient-auth${path}`, {
          method: body ? "POST" : "GET",
          headers: {
            origin: "https://app.mobimedical.com.br",
            "content-type": "application/json",
            cookie: [...cookies].map(([key, value]) => `${key}=${value}`).join("; "),
          },
          ...(body ? { body: JSON.stringify(body) } : {}),
        }),
        // The WhatsApp send is deferred off the response; finish it first.
        { env, fetchImpl: safeFetch, defer: (task) => void deferred.push(task) },
      );
      await Promise.all(deferred.splice(0));
      for (const line of response.headers.getSetCookie()) {
        const [key, value] = line.split(";", 1)[0].split("=");
        if (value) cookies.set(key, value);
        else cookies.delete(key);
      }
      const result = await response.json();
      expect(JSON.stringify(result)).not.toMatch(/access_token|refresh_token|ciphertext/);
      return { status: response.status, result };
    };
    expect((await call("/otp/request", { identifier: "52998224725" })).status).toBe(202);
    // Transport receipt stub only; GoTrue created and will verify its own fixed local test OTP.
    const hookHash = hashBrowserToken("local-native-protocol-transport-stub");
    expect(
      (
        await command("hook_claim", {
          hook_id_hash: hookHash,
          user_id: patientId,
          phone: "+5511999000001",
        })
      ).device_id,
    ).toBe("a0440000-0000-4000-8000-000000000001");
    expect(
      (
        await command("hook_finish", {
          hook_id_hash: hookHash,
          confirmed: true,
          message_id: "local-transport-stub-not-a-delivery",
        })
      ).completed,
    ).toBe(true);
    const verified = await call("/otp/verify", { code: "654321", cpf: "52998224725" });
    expect(verified.status).toBe(200);
    expect(verified.result.state).toBe("authenticated");
    expect(Number.isFinite(Date.parse(verified.result.unlockedUntil))).toBe(true);
    expect(verified.result.user.id).toBe(patientId);
    const trust = jar.get("__Host-eva-patient-trust")!;
    const stored = await command("session", { token_hash: hashBrowserToken(trust) });
    const credentials = openNativeSession(
      String(stored.ciphertext),
      env.EVA_PATIENT_AUTH_ENCRYPTION_KEY,
      hashBrowserToken(trust),
    );
    expect((await native.auth.getUser(credentials.access_token)).data.user?.id).toBe(patientId);
    const direct = await safeFetch(`${local.API_URL}/rest/v1/rpc/eva_patient_auth_session_gate`, {
      method: "POST",
      headers: {
        apikey: local.ANON_KEY,
        authorization: `Bearer ${credentials.access_token}`,
        "content-type": "application/json",
      },
      body: "{}",
    });
    expect(direct.status).toBe(403);
    expect((await call("/session")).result.state).toBe("authenticated");
    expect((await call("/pin", { pin: "1234", confirmation: "1234" })).result).toEqual({
      error: "pin_too_simple",
    });
    expect((await call("/pin", { pin: "5307", confirmation: "5307" })).status).toBe(200);
    // Creating the PIN moved this browser to a fresh native session; the OTP one is gone.
    expect(
      (await native.auth.refreshSession({ refresh_token: credentials.refresh_token })).error,
    ).not.toBeNull();
    expect((await call("/session")).result).toMatchObject({
      state: "authenticated",
      pinConfigured: true,
    });
    // One WhatsApp code changes the PIN once.
    expect((await call("/pin", { pin: "8146", confirmation: "8146" })).status).toBe(401);

    // Another browser, no cookie, no WhatsApp code: CPF + PIN is enough.
    const phoneJar = new Map<string, string>();
    expect(
      (await call("/pin/login", { cpf: "52998224725", pin: "8146" }, phoneJar)).result,
    ).toEqual({
      error: "pin_invalid",
    });
    expect(
      (await call("/pin/login", { cpf: "39053344705", pin: "5307" }, phoneJar)).result,
    ).toEqual({
      error: "pin_invalid",
    });
    const fromPhone = await call("/pin/login", { cpf: "52998224725", pin: "5307" }, phoneJar);
    expect(fromPhone.status).toBe(200);
    expect(fromPhone.result).toMatchObject({
      state: "authenticated",
      pinConfigured: true,
      user: { id: patientId },
    });
    expect((await call("/session", undefined, phoneJar)).result.state).toBe("authenticated");
    const phoneTrust = phoneJar.get("__Host-eva-patient-trust")!;
    const phoneStored = await command("session", { token_hash: hashBrowserToken(phoneTrust) });
    const phoneCredentials = openNativeSession(
      String(phoneStored.ciphertext),
      env.EVA_PATIENT_AUTH_ENCRYPTION_KEY,
      hashBrowserToken(phoneTrust),
    );
    const phoneDirect = await safeFetch(
      `${local.API_URL}/rest/v1/rpc/eva_patient_auth_session_gate`,
      {
        method: "POST",
        headers: {
          apikey: local.ANON_KEY,
          authorization: `Bearer ${phoneCredentials.access_token}`,
          "content-type": "application/json",
        },
        body: "{}",
      },
    );
    // The password-grant session is as BFF-bound as the OTP one.
    expect(phoneDirect.status).toBe(403);
    expect(
      pg(
        "select count(*) from private.eva_patient_auth_notices where kind='NEW_DEVICE_LOGIN'",
      ).trim(),
    ).toBe("1");
    // A PIN-only browser cannot change the PIN without a WhatsApp code.
    expect((await call("/pin", { pin: "3092", confirmation: "3092" }, phoneJar)).status).toBe(401);
    // The first browser keeps working and unlocks in place.
    expect((await call("/session")).result.state).toBe("authenticated");
    expect((await call("/lock", {})).status).toBe(200);
    expect((await call("/session")).result.state).toBe("locked");
    expect(
      (await call("/proxy", { kind: "rpc", name: "eva_clinic_patient_self_context" })).status,
    ).toBe(401);
    expect((await call("/unlock", { pin: "0583", cpf: "52998224725" })).status).toBe(401);
    expect((await call("/unlock", { pin: "5307", cpf: "52998224725" })).status).toBe(200);

    // Five wrong PINs pause the CPF for every browser, even with the right PIN.
    const attackerJar = new Map<string, string>();
    for (let attempt = 0; attempt < 5; attempt += 1)
      expect(
        (await call("/pin/login", { cpf: "52998224725", pin: "0583" }, attackerJar)).status,
      ).toBe(401);
    expect(
      (await call("/pin/login", { cpf: "52998224725", pin: "5307" }, attackerJar)).result,
    ).toEqual({
      error: "pin_locked",
    });
    expect(
      pg(
        "select outcome from private.eva_patient_auth_pin_attempts order by id desc limit 1",
      ).trim(),
    ).toBe("LOCKED");
    // The paused PIN does not end sessions that are already open.
    expect((await call("/session", undefined, phoneJar)).result.state).toBe("authenticated");
    expect((await call("/logout", {}, phoneJar)).status).toBe(200);
    expect((await call("/logout", {})).status).toBe(200);
    expect((await call("/session")).result.state).toBe("anonymous");
    const revoked = await native.auth.refreshSession({ refresh_token: credentials.refresh_token });
    expect(revoked.error).not.toBeNull();
    expect(revoked.data.session).toBeNull();
  },
  60_000,
);
