// @vitest-environment node
// Opt-in proof against one disposable loopback Supabase stack. It uses only
// synthetic identities and GoTrue's fixed local test OTP; no real SMS/provider.
import { execFileSync } from "node:child_process";
import { randomBytes, randomUUID } from "node:crypto";
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { expect, test } from "vitest";
import { createClient } from "@supabase/supabase-js";
import { createPatientAuthResponse } from "../../src/lib/patient-auth-server";
import {
  hashBrowserToken,
  openNativeSession,
  patientAuthDigest,
} from "../../src/lib/patient-auth-crypto";

const run = process.env.EVA_PATIENT_BINDING_LOCAL_TEST === "true";
const localOtp = "654321";
const candidatePhone = "+5511999000011";
const canonicalCpf = "52998224725";
const empresaId = "a1111000-0000-4000-8000-000000000001";
const clientId = "a1119000-0000-4000-8000-000000000001";
const historicalIds = [1, 2, 3, 4].map(
  (n) => `a1114000-0000-4000-8000-${String(n).padStart(12, "0")}`,
);

function nativeSessionId(accessToken: string): string {
  const payload = JSON.parse(Buffer.from(accessToken.split(".")[1], "base64url").toString("utf8"));
  return String(payload.session_id);
}

test.skipIf(!run)(
  "separate principal uses canonical CPF, denies pending sessions, and requires fresh native OTP",
  async () => {
    const cli = process.env.EVA_PATIENT_BINDING_LOCAL_CLI || "supabase";
    const workdir = process.env.EVA_PATIENT_BINDING_LOCAL_WORKDIR;
    if (!workdir)
      throw new Error("EVA_PATIENT_BINDING_LOCAL_WORKDIR must identify the disposable local stack");
    const local = JSON.parse(
      execFileSync(cli, ["status", "--workdir", workdir, "--output", "json"], {
        encoding: "utf8",
        stdio: ["ignore", "pipe", "ignore"],
      }),
    );
    const port = process.env.EVA_PATIENT_BINDING_LOCAL_PORT || "58821";
    expect(port).toBe("58821");
    expect(new URL(local.API_URL).hostname).toBe("127.0.0.1");
    expect(new URL(local.API_URL).port).toBe(port);
    const project = process.env.EVA_PATIENT_BINDING_LOCAL_PROJECT || "eva_patient_binding_20261011";
    const configPath =
      process.env.EVA_PATIENT_BINDING_LOCAL_CONFIG || join(workdir, "supabase/config.toml");
    const config = readFileSync(configPath, "utf8");
    const otpTable = config.match(/\[auth\.sms\.test_otp\]([\s\S]*?)(?=\n\[|$)/)?.[1] ?? "";
    expect(otpTable).toMatch(/^\s*["']?\+?5511999000011["']?\s*=\s*"654321"/m);
    const smsHook = config.match(/\[auth\.hook\.send_sms\]([\s\S]*?)(?=\n\[|$)/)?.[1] ?? "";
    expect(smsHook).toMatch(/^\s*enabled\s*=\s*true\s*$/m);
    expect(smsHook).toMatch(
      /^\s*uri\s*=\s*["']pg-functions:\/\/postgres\/public\/eva_patient_auth_local_delivery_stub["']\s*$/m,
    );

    const safeFetch: typeof fetch = (input, init) => {
      const address = new URL(
        typeof input === "string" || input instanceof URL ? input.toString() : input.url,
      );
      if (address.origin !== `http://127.0.0.1:${port}`)
        throw new Error("Non-local request forbidden");
      return fetch(input, init);
    };
    const sdk = {
      auth: { persistSession: false, autoRefreshToken: false, detectSessionInUrl: false },
      global: { fetch: safeFetch },
    };
    const admin = createClient(local.API_URL, local.SERVICE_ROLE_KEY, sdk);
    const publicClient = createClient(local.API_URL, local.ANON_KEY, sdk);
    const canonicalPassword = `${randomBytes(30).toString("base64url")}Aa1!`;
    const candidatePassword = `${randomBytes(30).toString("base64url")}Bb2!`;
    const reviewerPassword = `${randomBytes(30).toString("base64url")}Cc3!`;
    const suffix = randomBytes(6).toString("hex");
    const canonicalCreated = await admin.auth.admin.createUser({
      email: `synthetic-canonical-${suffix}@example.invalid`,
      password: canonicalPassword,
      email_confirm: true,
      user_metadata: { full_name: "Synthetic canonical C-Level" },
    });
    const candidateCreated = await admin.auth.admin.createUser({
      phone: candidatePhone,
      password: candidatePassword,
      phone_confirm: true,
      app_metadata: {
        eva_patient_native_registration: true,
        eva_patient_self_registration_challenge_id: historicalIds[0],
      },
      user_metadata: { full_name: "Synthetic separate patient" },
    });
    const reviewerCreated = await admin.auth.admin.createUser({
      email: `synthetic-independent-reviewer-${suffix}@example.invalid`,
      password: reviewerPassword,
      email_confirm: true,
      user_metadata: { full_name: "Synthetic independent reviewer" },
    });
    expect(canonicalCreated.error?.message).toBeUndefined();
    expect(candidateCreated.error?.message).toBeUndefined();
    expect(reviewerCreated.error?.message).toBeUndefined();
    const canonicalId = canonicalCreated.data.user!.id;
    const candidateId = candidateCreated.data.user!.id;
    const reviewerId = reviewerCreated.data.user!.id;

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
        "../../supabase/tests/database/eva_patient_separate_principal_core.test.sql",
        import.meta.url,
      ),
      "utf8",
    );
    const fixtureStart = contract.indexOf("-- FIXTURE BEGIN");
    const fixtureEnd = contract.indexOf("-- FIXTURE END", fixtureStart);
    expect(fixtureStart).toBeGreaterThanOrEqual(0);
    expect(fixtureEnd).toBeGreaterThan(fixtureStart);
    let fixture = contract.slice(fixtureStart, fixtureEnd);
    const authInsertStart = fixture.indexOf("insert into auth.users");
    const authInsertEnd = fixture.indexOf(";\ninsert into public.profiles", authInsertStart);
    expect(authInsertStart).toBeGreaterThanOrEqual(0);
    expect(authInsertEnd).toBeGreaterThan(authInsertStart);
    fixture = fixture.slice(0, authInsertStart) + fixture.slice(authInsertEnd + 2);
    fixture = fixture
      .replaceAll("a1110000-0000-4000-8000-000000000001", canonicalId)
      .replaceAll("a1110000-0000-4000-8000-000000000002", candidateId)
      .replaceAll("a1110000-0000-4000-8000-000000000003", reviewerId);
    pg(
      `${fixture}\n` +
        `insert into public.user_roles(user_id,role) values ('${canonicalId}','c_level') on conflict do nothing;\n` +
        `update private.eva_c_level_owner set user_id='${canonicalId}',appointed_by='${canonicalId}',appointment_reason='Synthetic canonical C-Level owner for local native test' where singleton;\n`,
    );

    const canonical = createClient(local.API_URL, local.ANON_KEY, sdk);
    const actorLogin = await canonical.auth.signInWithPassword({
      email: canonicalCreated.data.user!.email!,
      password: canonicalPassword,
    });
    expect(actorLogin.error?.message).toBeUndefined();
    expect(actorLogin.data.user?.id).toBe(canonicalId);
    const candidate = createClient(local.API_URL, local.ANON_KEY, sdk);
    const oldLogin = await candidate.auth.signInWithPassword({
      phone: candidatePhone,
      password: candidatePassword,
    });
    expect(oldLogin.error?.message).toBeUndefined();
    expect(oldLogin.data.session?.user.id).toBe(candidateId);
    const oldAccessToken = oldLogin.data.session!.access_token;
    const oldSessionId = nativeSessionId(oldAccessToken);

    const canonicalSnapshot = () =>
      `select jsonb_build_object(
        'auth',(select to_jsonb(u) from auth.users u where id='${canonicalId}'),
        'profile',(select to_jsonb(p) from public.profiles p where id='${canonicalId}'),
        'identity',(select to_jsonb(i) from public.eva_identity_profiles i where user_id='${canonicalId}'),
        'roles',(select jsonb_agg(to_jsonb(r) order by role) from public.user_roles r where user_id='${canonicalId}'),
        'links',(select jsonb_agg(to_jsonb(l) order by id) from public.eva_client_auth_links l where user_id='${canonicalId}'),
        'memberships',(select jsonb_agg(to_jsonb(m) order by empresa_id) from public.crm_empresa_members m where user_id='${canonicalId}'),
        'sessions',(select jsonb_agg(to_jsonb(s) order by id) from auth.sessions s where user_id='${canonicalId}')
      )::text`;
    const canonicalBefore = pg(canonicalSnapshot());
    const businessRowsBefore = pg(
      "select jsonb_build_object('leads',(select count(*) from public.crm_leads),'links',(select count(*) from public.eva_client_auth_links))::text",
    );

    const reviewIds = historicalIds.map((id) => id);
    const previewArgs = {
      p_empresa: empresaId,
      p_canonical: canonicalId,
      p_patient: candidateId,
      p_client: clientId,
      p_reviewed_registration_ids: reviewIds,
    };
    const preview = await canonical.rpc("eva_patient_principal_preview", previewArgs);
    expect(preview.error?.message).toBeUndefined();
    expect(preview.data.available).toBe(true);
    expect(preview.data.externalEffects).toBe(false);
    const bindingReason = "Synthetic reviewed match for local-only principal binding";
    const selfApprovalReason = "Canonical C-Level confirms this exact same-person binding";
    const idempotencyKey = randomUUID();
    const confirmArgs = {
      ...previewArgs,
      p_expected_fingerprint: preview.data.fingerprint,
      p_same_person_confirmed: true,
      p_reason: bindingReason,
      p_idempotency_key: idempotencyKey,
      p_self_approval: true,
      p_self_approval_reason: selfApprovalReason,
    };
    const independentOnly = await canonical.rpc("eva_patient_principal_confirm", {
      ...confirmArgs,
      p_self_approval: false,
      p_self_approval_reason: null,
    });
    expect(independentOnly.error?.message).toContain("patient_principal_self_approval_denied");
    const confirmation = await canonical.rpc("eva_patient_principal_confirm", confirmArgs);
    expect(confirmation.error?.message).toBeUndefined();
    expect(confirmation.data.status).toBe("PENDING");
    expect(confirmation.data.approvalMode).toBe("SELF_PATIENT_BINDING");
    expect(confirmation.data.policyVersion).toBe("patient-self-binding-v1");
    expect(confirmation.data.selfApprovalReasonHash).toMatch(/^[0-9a-f]{64}$/);
    expect(JSON.stringify(confirmation.data)).not.toContain(selfApprovalReason);
    const replay = await canonical.rpc("eva_patient_principal_confirm", confirmArgs);
    expect(replay.error?.message).toBeUndefined();
    expect(replay.data).toEqual(confirmation.data);
    expect(pg(`select count(*) from public.profiles where id='${candidateId}'`)).toBe("0");
    expect(
      pg(
        `select count(*) from private.eva_patient_principal_reservations where binding_id='${confirmation.data.bindingId}'`,
      ),
    ).toBe("0");

    const oldGate = await safeFetch(`${local.API_URL}/rest/v1/rpc/eva_patient_auth_session_gate`, {
      method: "POST",
      headers: {
        apikey: local.ANON_KEY,
        authorization: `Bearer ${oldAccessToken}`,
        "content-type": "application/json",
      },
      body: "{}",
    });
    expect(oldGate.status).toBe(403);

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
    const call = async (path: string, body?: object) => {
      const response = await createPatientAuthResponse(
        new Request(`https://app.mobimedical.com.br/api/patient-auth${path}`, {
          method: body ? "POST" : "GET",
          headers: {
            origin: "https://app.mobimedical.com.br",
            "content-type": "application/json",
            cookie: [...jar].map(([key, value]) => `${key}=${value}`).join("; "),
          },
          ...(body ? { body: JSON.stringify(body) } : {}),
        }),
        // The WhatsApp send is deferred off the response; finish it first.
        { env, fetchImpl: safeFetch, defer: (task) => void deferred.push(task) },
      );
      await Promise.all(deferred.splice(0));
      for (const line of response.headers.getSetCookie()) {
        const [key, value] = line.split(";", 1)[0].split("=");
        if (value) jar.set(key, value);
        else jar.delete(key);
      }
      const result = await response.json();
      expect(JSON.stringify(result)).not.toMatch(/access_token|refresh_token|ciphertext/);
      return { status: response.status, result };
    };
    expect((await call("/otp/request", { identifier: canonicalCpf })).status).toBe(202);
    const serviceCommand = async (action: string, payload: Record<string, unknown>) => {
      const result = await admin.rpc("eva_patient_auth_command", {
        p_action: action,
        p_payload: payload,
      });
      expect(result.error?.message).toBeUndefined();
      return result.data as Record<string, unknown>;
    };
    // Controlled local receipt exercises the production auth-hook contract.
    // The configured pg function is a no-op and this isolated project has no
    // delivery worker, so neither an external message nor provider can run.
    const hookHash = hashBrowserToken("local-separate-principal-transport-stub");
    expect(
      (
        await serviceCommand("hook_claim", {
          hook_id_hash: hookHash,
          user_id: candidateId,
          phone: candidatePhone,
        })
      ).device_id,
    ).toBe("a1112000-0000-4000-8000-000000000001");
    expect(
      (
        await serviceCommand("hook_finish", {
          hook_id_hash: hookHash,
          confirmed: true,
          message_id: "local-transport-stub-not-a-delivery",
        })
      ).completed,
    ).toBe(true);
    // GoTrue verifies its fixed local test code; no SMS is delivered.
    const verified = await call("/otp/verify", { code: localOtp, cpf: canonicalCpf });
    expect(verified.status).toBe(200);
    expect(verified.result.state).toBe("authenticated");
    expect(verified.result.user.id).toBe(candidateId);
    expect(
      pg(
        `select purpose || ':' || status from private.eva_patient_principal_reservations where binding_id='${confirmation.data.bindingId}'`,
      ),
    ).toBe("PATIENT_SEPARATE_PRINCIPAL_BINDING:COMPLETED");

    const trust = jar.get("__Host-eva-patient-trust")!;
    const stored = await serviceCommand("session", { token_hash: hashBrowserToken(trust) });
    const credentials = openNativeSession(
      String(stored.ciphertext),
      env.EVA_PATIENT_AUTH_ENCRYPTION_KEY,
      hashBrowserToken(trust),
    );
    expect((await publicClient.auth.getUser(credentials.access_token)).data.user?.id).toBe(
      candidateId,
    );
    expect(nativeSessionId(credentials.access_token)).not.toBe(oldSessionId);
    expect(
      pg(
        `select (native.created_at >= reservation.created_at)::text from auth.sessions native join private.eva_patient_principal_reservations reservation on reservation.native_session_id=native.id where native.id='${nativeSessionId(credentials.access_token)}' and reservation.binding_id='${confirmation.data.bindingId}'`,
      ),
    ).toBe("true");
    expect((await call("/session")).result.state).toBe("authenticated");
    const scopedContext = await safeFetch(
      `${local.API_URL}/rest/v1/rpc/eva_clinic_patient_self_context`,
      {
        method: "POST",
        headers: {
          apikey: local.ANON_KEY,
          authorization: `Bearer ${credentials.access_token}`,
          "x-eva-patient-proof": patientAuthDigest(env.EVA_PATIENT_AUTH_PEPPER, "proof", trust),
          "content-type": "application/json",
        },
        body: "{}",
      },
    );
    expect(scopedContext.status).toBe(200);
    const context = await scopedContext.json();
    expect(JSON.stringify(context)).toContain(clientId);
    expect(
      pg(
        `select status from private.eva_patient_principal_bindings where patient_auth_user_id='${candidateId}'`,
      ),
    ).toBe("ACTIVE");
    expect(
      pg(
        `select cpf_digits is null and cnpj_digits is null and eva_role='client' and identity_source='patient_separate_principal' from public.eva_identity_profiles where user_id='${candidateId}'`,
      ),
    ).toBe("t");
    expect(
      pg(`select count(*) from public.eva_client_auth_links where user_id='${candidateId}'`),
    ).toBe("0");
    expect(pg(`select count(*) from public.crm_leads where id='${clientId}'`)).toBe("1");

    const bindingId = String(confirmation.data.bindingId);
    const revoked = await canonical.rpc("eva_patient_principal_revoke", {
      p_binding: bindingId,
      p_reason: "Synthetic revocation after fresh native OTP proof",
      p_idempotency_key: randomUUID(),
    });
    expect(revoked.error?.message).toBeUndefined();
    expect(revoked.data.status).toBe("REVOKED");
    const revokedGate = await safeFetch(
      `${local.API_URL}/rest/v1/rpc/eva_patient_auth_session_gate`,
      {
        method: "POST",
        headers: {
          apikey: local.ANON_KEY,
          authorization: `Bearer ${credentials.access_token}`,
          "x-eva-patient-proof": patientAuthDigest(env.EVA_PATIENT_AUTH_PEPPER, "proof", trust),
          "content-type": "application/json",
        },
        body: "{}",
      },
    );
    expect(revokedGate.status).toBe(403);
    expect(
      (await candidate.auth.refreshSession({ refresh_token: credentials.refresh_token })).data
        .session,
    ).toBeNull();
    expect(pg(canonicalSnapshot())).toBe(canonicalBefore);
    expect(
      pg(
        "select jsonb_build_object('leads',(select count(*) from public.crm_leads),'links',(select count(*) from public.eva_client_auth_links))::text",
      ),
    ).toBe(businessRowsBefore);
  },
  90_000,
);
