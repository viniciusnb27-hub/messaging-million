/**
 * C-Level alias (20261029460000): the patient portal user is the staff user itself, so the
 * BFF must never set or rotate the Auth password (the staff login) for it. The real BFF
 * (createPatientAuthResponse) runs against a synthetic Supabase; nothing leaves the machine.
 */
import { describe, expect, it } from "vitest";
import { createPatientAuthResponse } from "@/lib/patient-auth-server";
import { hashBrowserToken, sealNativeSession } from "@/lib/patient-auth-crypto";
import { patientSignupRecordPhoneMessage } from "@/lib/patient-signup-wizard";

const ORIGIN = "https://app.mobimedical.com.br";
const TRUST = "__Host-eva-patient-trust";
const KEY = Buffer.alloc(32, 17).toString("base64");
const USER_ID = "22222222-2222-4222-8222-222222222222";
const SESSION_ID = "33333333-3333-4333-8333-333333333333";
const LEASE = "66666666-6666-4666-8666-666666666666";
const LOGIN_ID = "55555555-5555-4555-8555-555555555555";
const CPF = "52998224725";
const t = (c: string) => c.repeat(43);

const env = (): NodeJS.ProcessEnv =>
  ({
    EVA_PATIENT_AUTH_ENABLED: "true",
    EVA_PATIENT_AUTH_ENCRYPTION_KEY: KEY,
    EVA_PATIENT_AUTH_PEPPER: Buffer.alloc(32, 29).toString("base64url"),
    SUPABASE_URL: "https://synthetic-project.supabase.co",
    SUPABASE_PUBLISHABLE_KEY: "synthetic-publishable-key",
    SUPABASE_SERVICE_ROLE_KEY: "synthetic-service-role-key",
  }) as NodeJS.ProcessEnv;

const accessToken = () =>
  `header.${Buffer.from(JSON.stringify({ session_id: SESSION_ID })).toString("base64url")}.signature`;
const user = { id: USER_ID, user_metadata: { full_name: "C-Level sintético" } };
const tokenResponse = () => ({
  access_token: accessToken(),
  refresh_token: "refresh-sintetico",
  expires_in: 3600,
  expires_at: 1_900_000_000,
  token_type: "bearer",
  user,
});
const sealedFor = (trust: string) =>
  sealNativeSession(
    { access_token: accessToken(), refresh_token: "refresh-sintetico", expires_at: 1_900_000_000 },
    KEY,
    hashBrowserToken(trust),
  );

type Hit = { path: string; method: string; body: Record<string, unknown> | null };

function bff(command: (action: string, payload: Record<string, unknown>) => unknown) {
  const hits: Hit[] = [];
  const json = (v: unknown, status = 200) =>
    new Response(JSON.stringify(v), { status, headers: { "content-type": "application/json" } });
  const fetchImpl: typeof fetch = async (input, init = {}) => {
    const url = new URL(input instanceof Request ? input.url : String(input));
    const body = typeof init.body === "string" ? JSON.parse(init.body) : null;
    hits.push({ path: url.pathname, method: init.method ?? "GET", body });
    if (url.pathname.endsWith("/rpc/eva_patient_auth_command"))
      return json(command(String(body?.p_action), body?.p_payload ?? {}) ?? {});
    if (url.pathname.endsWith("/rpc/eva_patient_auth_session_gate")) return json(true);
    if (url.pathname.endsWith("/auth/v1/admin/generate_link"))
      return json({ properties: { hashed_token: "synthetic_hashed_token_0123456789" } });
    if (url.pathname.startsWith("/auth/v1/admin/")) return json({});
    if (url.pathname.endsWith("/auth/v1/verify")) return json(tokenResponse());
    if (url.pathname.endsWith("/auth/v1/user")) return json(user);
    return json({});
  };
  const payload = (action: string) =>
    hits.find((h) => h.path.endsWith("/eva_patient_auth_command") && h.body?.p_action === action)
      ?.body?.p_payload as Record<string, unknown> | undefined;
  return { fetchImpl, hits, payload };
}

async function call(path: string, body: unknown, server: ReturnType<typeof bff>, cookie = "") {
  const response = await createPatientAuthResponse(
    new Request(`${ORIGIN}/api/patient-auth${path}`, {
      method: "POST",
      headers: {
        cookie,
        origin: ORIGIN,
        "sec-fetch-site": "same-origin",
        "content-type": "application/json",
      },
      body: JSON.stringify(body),
    }),
    { env: env(), fetchImpl: server.fetchImpl },
  );
  const text = await response.text();
  return { status: response.status, body: text ? JSON.parse(text) : {} };
}

const touchesPassword = (s: ReturnType<typeof bff>) =>
  s.hits.some(
    (h) =>
      (h.path.startsWith("/auth/v1/admin/users/") && h.method === "PUT") ||
      h.path.endsWith("/auth/v1/token") ||
      h.path.endsWith("/auth/v1/logout"),
  );

describe("C-Level alias no portal do paciente", () => {
  it("CPF + PIN em outro navegador abre a sessão pelo link do e-mail, sem tocar a senha", async () => {
    const s = bff((action) => {
      if (action === "pin_login")
        return {
          mode: "session",
          user_id: USER_ID,
          login_id: LOGIN_ID,
          lease: LEASE,
          phone: "+5541999006327",
          credential_mode: "email_link",
          email: "clevel@example.invalid",
        };
      if (action === "pin_login_complete")
        return { completed: true, unlocked_until: "2099-01-01T00:00:00Z" };
      return {};
    });
    const r = await call("/pin/login", { cpf: CPF, pin: "5307" }, s);
    expect(r.status).toBe(200);
    expect(r.body).toMatchObject({ state: "authenticated", pinConfigured: true });
    expect(s.hits.some((h) => h.path.endsWith("/auth/v1/admin/generate_link"))).toBe(true);
    expect(s.payload("pin_login_complete")).toMatchObject({ native_session_id: SESSION_ID });
    expect(touchesPassword(s)).toBe(false);
  });

  it("sem e-mail válido, o login por PIN em outro navegador falha sem tocar a senha", async () => {
    const s = bff((action) =>
      action === "pin_login"
        ? {
            mode: "session",
            user_id: USER_ID,
            login_id: LOGIN_ID,
            lease: LEASE,
            phone: "+5541999006327",
            credential_mode: "email_link",
          }
        : {},
    );
    const r = await call("/pin/login", { cpf: CPF, pin: "5307" }, s);
    expect(r.status).toBe(503);
    expect(touchesPassword(s)).toBe(false);
    expect(s.payload("pin_login_abort")).toBeDefined();
  });

  it("criar o PIN mantém a sessão atual do aparelho e nunca troca a senha", async () => {
    const trust = t("a");
    const s = bff((action) => {
      if (action === "session")
        return {
          state: "authenticated",
          user_id: USER_ID,
          native_session_id: SESSION_ID,
          pin_configured: false,
          ciphertext: sealedFor(trust),
          unlocked_until: "2099-01-01T00:00:00Z",
        };
      if (action === "account_pin_prepare")
        return {
          lease: LEASE,
          user_id: USER_ID,
          phone: "+5541999006327",
          had_pin: false,
          credential_version: 1,
          credential_mode: "current_session",
        };
      if (action === "account_pin_set") return { completed: true, reset: false };
      return {};
    });
    const r = await call("/pin", { pin: "5307", confirmation: "5307" }, s, `${TRUST}=${trust}`);
    expect(r.status).toBe(200);
    expect(r.body).toMatchObject({ state: "authenticated", pinConfigured: true });
    expect(s.payload("account_pin_set")).toMatchObject({
      native_session_id: SESSION_ID,
      lease: LEASE,
    });
    expect(s.payload("account_pin_set")).not.toHaveProperty("credential_version");
    expect(touchesPassword(s)).toBe(false);
  });

  it("o cadastro com outro celular mostra só o final do número do cadastro", () => {
    const message = patientSignupRecordPhoneMessage("27");
    expect(message).toContain("terminado em 27");
    expect(message).toContain("WhatsApp");
  });
});
