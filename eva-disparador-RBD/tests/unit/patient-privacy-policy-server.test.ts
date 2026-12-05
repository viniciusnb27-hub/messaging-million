import { describe, expect, it } from "vitest";
import { createPatientAuthResponse } from "@/lib/patient-auth-server";
import { hashBrowserToken, patientAuthDigest, sealNativeSession } from "@/lib/patient-auth-crypto";
import { PATIENT_PRIVACY_POLICY } from "@/lib/patient-privacy-policy";

const ORIGIN = "https://app.mobimedical.com.br";
const TRUST_COOKIE = "__Host-eva-patient-trust";
const USER_ID = "22222222-2222-4222-8222-222222222222";
const SESSION_ID = "33333333-3333-4333-8333-333333333333";
const trustToken = "p".repeat(43);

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

function storedSession() {
  const accessToken = `header.${Buffer.from(JSON.stringify({ session_id: SESSION_ID })).toString("base64url")}.signature`;
  return {
    state: "authenticated",
    user_id: USER_ID,
    native_session_id: SESSION_ID,
    pin_configured: true,
    ciphertext: sealNativeSession(
      { access_token: accessToken, refresh_token: "synthetic-refresh", expires_at: 1_900_000_000 },
      testEnv().EVA_PATIENT_AUTH_ENCRYPTION_KEY!,
      hashBrowserToken(trustToken),
    ),
  };
}

function json(value: unknown, status = 200) {
  return new Response(JSON.stringify(value), {
    status,
    headers: { "content-type": "application/json" },
  });
}

function harness(rpc: (body: Record<string, unknown>) => Response) {
  const calls: Array<{ path: string; body: Record<string, unknown> | null }> = [];
  const fetchImpl: typeof fetch = async (input, init = {}) => {
    const url = new URL(input instanceof Request ? input.url : String(input));
    const body = typeof init.body === "string" ? JSON.parse(init.body) : null;
    calls.push({ path: url.pathname, body });
    if (url.pathname.endsWith("/rpc/eva_patient_auth_command"))
      return json(body?.p_action === "session" ? storedSession() : {});
    if (url.pathname.endsWith("/rpc/eva_patient_auth_session_gate")) return json(true);
    if (url.pathname.endsWith("/auth/v1/user")) return json({ id: USER_ID, user_metadata: {} });
    if (url.pathname.endsWith("/rpc/eva_patient_privacy_policy_accept")) return rpc(body ?? {});
    return json({});
  };
  return { fetchImpl, calls };
}

function accept(body: unknown, headers: Record<string, string> = {}) {
  return new Request(`${ORIGIN}/api/patient-auth/privacy/accept`, {
    method: "POST",
    headers: {
      origin: ORIGIN,
      "sec-fetch-site": "same-origin",
      "content-type": "application/json",
      cookie: `${TRUST_COOKIE}=${trustToken}`,
      "user-agent": "Synthetic Browser/1.0",
      ...headers,
    },
    body: JSON.stringify(body),
  });
}

const current = {
  versionId: PATIENT_PRIVACY_POLICY.versionId,
  contentSha256: PATIENT_PRIVACY_POLICY.contentSha256,
  accepted: true,
};

describe("patient Privacy Policy acceptance BFF", () => {
  it("records the shipped version with the server-observed user agent and no IP by default", async () => {
    const { fetchImpl, calls } = harness(() =>
      json({ accepted: true, ...current, acceptedAt: "2026-10-16T12:00:00Z" }),
    );
    const response = await createPatientAuthResponse(accept({ ...current, userAgent: "spoofed" }), {
      env: testEnv(),
      fetchImpl,
    });
    expect(response.status).toBe(200);
    expect(await response.json()).toMatchObject({ accepted: true, versionId: current.versionId });
    const rpc = calls.find((call) => call.path.endsWith("/eva_patient_privacy_policy_accept"));
    expect(rpc?.body).toEqual({
      p_version_id: PATIENT_PRIVACY_POLICY.versionId,
      p_content_sha256: PATIENT_PRIVACY_POLICY.contentSha256,
      p_user_agent: "Synthetic Browser/1.0",
      p_ip_hash: null,
    });
  });

  it("sends only a keyed IP digest behind a trusted ingress header", async () => {
    const { fetchImpl, calls } = harness(() => json({ accepted: true, ...current }));
    const env = testEnv({ EVA_PATIENT_AUTH_TRUSTED_IP_HEADER: "x-real-ip" });
    const response = await createPatientAuthResponse(
      accept(current, { "x-real-ip": "203.0.113.9" }),
      { env, fetchImpl },
    );
    expect(response.status).toBe(200);
    const rpc = calls.find((call) => call.path.endsWith("/eva_patient_privacy_policy_accept"));
    expect(rpc?.body?.p_ip_hash).toBe(
      patientAuthDigest(env.EVA_PATIENT_AUTH_PEPPER!, "privacy-ip", "203.0.113.9"),
    );
    expect(JSON.stringify(calls)).not.toContain("203.0.113.9");
  });

  it.each([
    ["another version", { ...current, versionId: "portal-paciente-privacidade-v0" }],
    ["another text", { ...current, contentSha256: "0".repeat(64) }],
    ["no explicit acceptance", { ...current, accepted: false }],
  ])("refuses %s before touching the session", async (_label, body) => {
    const { fetchImpl, calls } = harness(() => json({ accepted: true }));
    const response = await createPatientAuthResponse(accept(body), { env: testEnv(), fetchImpl });
    expect(response.status).toBe(409);
    expect(await response.json()).toEqual({ error: "policy_version_changed" });
    expect(calls).toHaveLength(0);
  });

  it.each([
    [400, 409, "policy_version_changed"],
    [403, 403, "operation_denied"],
    [401, 401, "authentication_required"],
    [500, 400, "patient_operation_failed"],
  ])(
    "maps an upstream %i to %i (only a real 401 ends the session)",
    async (status, expected, error) => {
      const { fetchImpl } = harness(() => json({ code: "x" }, status));
      const response = await createPatientAuthResponse(accept(current), {
        env: testEnv(),
        fetchImpl,
      });
      expect(response.status).toBe(expected);
      expect(await response.json()).toEqual({ error });
    },
  );

  it("requires a signed-in device", async () => {
    const { fetchImpl, calls } = harness(() => json({ accepted: true }));
    const request = new Request(`${ORIGIN}/api/patient-auth/privacy/accept`, {
      method: "POST",
      headers: {
        origin: ORIGIN,
        "sec-fetch-site": "same-origin",
        "content-type": "application/json",
      },
      body: JSON.stringify(current),
    });
    const response = await createPatientAuthResponse(request, { env: testEnv(), fetchImpl });
    expect(response.status).toBe(401);
    expect(calls.some((call) => call.path.endsWith("/eva_patient_privacy_policy_accept"))).toBe(
      false,
    );
  });
});
