import { describe, expect, it } from "vitest";
import { createPatientAuthResponse } from "@/lib/patient-auth-server";
import { hashBrowserToken, patientAuthDigest, sealNativeSession } from "@/lib/patient-auth-crypto";
import { PATIENT_TERMS_OF_USE } from "@/lib/patient-terms-of-use";

const ORIGIN = "https://app.mobimedical.com.br";
const TRUST_COOKIE = "__Host-eva-patient-trust";
const USER_ID = "22222222-2222-4222-8222-222222222222";
const SESSION_ID = "33333333-3333-4333-8333-333333333333";
const CONTRACT_ID = "44444444-4444-4444-8444-444444444444";
const QUOTE = "a".repeat(64);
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

const RPCS = [
  "eva_patient_terms_accept",
  "eva_patient_plan_cancel",
  "eva_patient_postpaid_billing_accept",
  "eva_patient_account_delete_request",
];

function harness(rpc: (name: string, body: Record<string, unknown>) => Response) {
  const calls: Array<{ path: string; body: Record<string, unknown> | null }> = [];
  const fetchImpl: typeof fetch = async (input, init = {}) => {
    const url = new URL(input instanceof Request ? input.url : String(input));
    const body = typeof init.body === "string" ? JSON.parse(init.body) : null;
    calls.push({ path: url.pathname, body });
    if (url.pathname.endsWith("/rpc/eva_patient_auth_command"))
      return json(body?.p_action === "session" ? storedSession() : {});
    if (url.pathname.endsWith("/rpc/eva_patient_auth_session_gate")) return json(true);
    if (url.pathname.endsWith("/auth/v1/user")) return json({ id: USER_ID, user_metadata: {} });
    const name = RPCS.find((candidate) => url.pathname.endsWith(`/rpc/${candidate}`));
    if (name) return rpc(name, body ?? {});
    return json({});
  };
  const rpcCall = (name: string) => calls.find((call) => call.path.endsWith(`/rpc/${name}`));
  return { fetchImpl, calls, rpcCall };
}

function post(path: string, body: unknown, headers: Record<string, string> = {}) {
  return new Request(`${ORIGIN}/api/patient-auth${path}`, {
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

const terms = {
  versionId: PATIENT_TERMS_OF_USE.versionId,
  contentSha256: PATIENT_TERMS_OF_USE.contentSha256,
  accepted: true,
};
const cancel = { contractId: CONTRACT_ID, quoteSha256: QUOTE, confirmed: true };
const billing = {
  contractId: CONTRACT_ID,
  termsVersionId: PATIENT_TERMS_OF_USE.versionId,
  accepted: true,
};

describe("patient account deletion BFF", () => {
  const completed = {
    requestId: "b1c7e0de-0000-4000-8000-000000000001",
    status: "RECEIVED",
    retentionNotice: "Sua conta foi excluída.",
    resolution: { state: "COMPLETED", debt: null, chargeDelivery: null },
  };

  it("answers a completed deletion and clears the session cookies without checking it again", async () => {
    const { fetchImpl, calls, rpcCall } = harness(() => json(completed));
    const response = await createPatientAuthResponse(
      post("/account/delete-request", { confirmed: true, reason: "  sem uso  " }),
      { env: testEnv(), fetchImpl },
    );
    expect(response.status).toBe(200);
    expect(await response.json()).toEqual({ data: completed });
    expect(rpcCall("eva_patient_account_delete_request")?.body).toEqual({ p_reason: "sem uso" });
    expect(response.headers.get("set-cookie")).toContain(`${TRUST_COOKIE}=;`);
    const index = calls.findIndex((call) =>
      call.path.endsWith("/eva_patient_account_delete_request"),
    );
    expect(calls.slice(index + 1).some((call) => call.body?.p_action === "session")).toBe(false);
  });

  it("keeps the session when the request stays open", async () => {
    const open = {
      ...completed,
      resolution: {
        state: "PENDING_DEBT",
        debt: { amountCents: 9990, projectedFineCents: 0 },
        chargeDelivery: "NOT_SENT",
      },
    };
    const { fetchImpl } = harness(() => json(open));
    const response = await createPatientAuthResponse(
      post("/account/delete-request", { confirmed: true }),
      { env: testEnv(), fetchImpl },
    );
    expect(await response.json()).toEqual({ data: open });
    expect(response.headers.get("set-cookie") ?? "").not.toContain(`${TRUST_COOKIE}=;`);
  });

  it("refuses without the confirmation and never calls the database", async () => {
    const { fetchImpl, rpcCall } = harness(() => json(completed));
    const response = await createPatientAuthResponse(
      post("/account/delete-request", { confirmed: "true" }),
      { env: testEnv(), fetchImpl },
    );
    expect(response.status).toBe(400);
    expect(rpcCall("eva_patient_account_delete_request")).toBeUndefined();
  });

  it("does not open the deletion through the generic proxy", async () => {
    const { fetchImpl, rpcCall } = harness(() => json(completed));
    const response = await createPatientAuthResponse(
      post("/proxy", { kind: "rpc", name: "eva_patient_account_delete_request", args: {} }),
      { env: testEnv(), fetchImpl },
    );
    expect(response.status).toBe(403);
    expect(rpcCall("eva_patient_account_delete_request")).toBeUndefined();
  });
});

describe("patient contract consent BFF", () => {
  it("records the shipped Terms with the server-observed user agent", async () => {
    const { fetchImpl, rpcCall } = harness(() =>
      json({ accepted: true, versionId: terms.versionId, contentSha256: terms.contentSha256 }),
    );
    const response = await createPatientAuthResponse(
      post("/terms/accept", { ...terms, userAgent: "spoofed" }),
      { env: testEnv(), fetchImpl },
    );
    expect(response.status).toBe(200);
    expect(await response.json()).toMatchObject({ accepted: true, versionId: terms.versionId });
    expect(rpcCall("eva_patient_terms_accept")?.body).toEqual({
      p_version_id: PATIENT_TERMS_OF_USE.versionId,
      p_content_sha256: PATIENT_TERMS_OF_USE.contentSha256,
      p_user_agent: "Synthetic Browser/1.0",
      p_ip_hash: null,
    });
  });

  it("confirms a cancellation with the exact quote hash and a keyed IP digest", async () => {
    const { fetchImpl, calls, rpcCall } = harness(() =>
      json({ status: "CANCELLED", contractId: CONTRACT_ID, fineCents: 8379, remainingMonths: 7 }),
    );
    const env = testEnv({ EVA_PATIENT_AUTH_TRUSTED_IP_HEADER: "x-real-ip" });
    const response = await createPatientAuthResponse(
      post("/plan/cancel", { ...cancel, fineCents: 0 }, { "x-real-ip": "203.0.113.9" }),
      { env, fetchImpl },
    );
    expect(response.status).toBe(200);
    expect(await response.json()).toMatchObject({ status: "CANCELLED", fineCents: 8379 });
    // A browser-sent fine is ignored: the database recomputes and checks the quote.
    expect(rpcCall("eva_patient_plan_cancel")?.body).toEqual({
      p_contract_id: CONTRACT_ID,
      p_quote_sha256: QUOTE,
      p_user_agent: "Synthetic Browser/1.0",
      p_ip_hash: patientAuthDigest(env.EVA_PATIENT_AUTH_PEPPER!, "contract-ip", "203.0.113.9"),
    });
    expect(JSON.stringify(calls)).not.toContain("203.0.113.9");
  });

  it("sends the post-paid billing acceptance with the shipped Terms version", async () => {
    const { fetchImpl, rpcCall } = harness(() =>
      json({ accepted: true, contractId: CONTRACT_ID, contractActivated: true }),
    );
    const response = await createPatientAuthResponse(post("/billing/accept", billing), {
      env: testEnv(),
      fetchImpl,
    });
    expect(response.status).toBe(200);
    expect(await response.json()).toMatchObject({ accepted: true, contractActivated: true });
    expect(rpcCall("eva_patient_postpaid_billing_accept")?.body).toEqual({
      p_contract_id: CONTRACT_ID,
      p_terms_version_id: PATIENT_TERMS_OF_USE.versionId,
      p_user_agent: "Synthetic Browser/1.0",
      p_ip_hash: null,
    });
  });

  it.each([
    ["/terms/accept", { ...terms, contentSha256: "0".repeat(64) }, 409, "terms_version_changed"],
    ["/terms/accept", { ...terms, accepted: false }, 409, "terms_version_changed"],
    ["/plan/cancel", { ...cancel, confirmed: false }, 400, "patient_operation_failed"],
    ["/plan/cancel", { ...cancel, quoteSha256: "short" }, 400, "patient_operation_failed"],
    ["/plan/cancel", { ...cancel, contractId: "not-a-uuid" }, 400, "patient_operation_failed"],
    ["/billing/accept", { ...billing, termsVersionId: "v0" }, 409, "terms_version_changed"],
    ["/billing/accept", { ...billing, accepted: false }, 400, "patient_operation_failed"],
    ["/billing/accept", { ...billing, contractId: "nope" }, 400, "patient_operation_failed"],
  ])(
    "refuses an invalid %s body before touching the session",
    async (path, body, status, error) => {
      const { fetchImpl, calls } = harness(() => json({}));
      const response = await createPatientAuthResponse(post(path, body), {
        env: testEnv(),
        fetchImpl,
      });
      expect(response.status).toBe(status);
      expect(await response.json()).toEqual({ error });
      expect(calls).toHaveLength(0);
    },
  );

  it.each([
    ["/plan/cancel", cancel, 400, "patient_plan_cancel_quote_changed", 409, "quote_changed"],
    [
      "/billing/accept",
      billing,
      400,
      "patient_terms_version_mismatch",
      409,
      "terms_version_changed",
    ],
    ["/terms/accept", terms, 400, "patient_terms_version_mismatch", 409, "terms_version_changed"],
    // Any other refusal keeps its own code instead of "os valores mudaram".
    [
      "/plan/cancel",
      cancel,
      400,
      "patient_plan_cancel_invalid_request",
      400,
      "patient_plan_cancel_invalid_request",
    ],
    ["/plan/cancel", cancel, 400, "x", 400, "patient_operation_failed"],
    ["/plan/cancel", cancel, 403, "x", 403, "operation_denied"],
    [
      "/billing/accept",
      billing,
      403,
      "patient_terms_acceptance_required",
      403,
      "patient_terms_acceptance_required",
    ],
    ["/billing/accept", billing, 401, "x", 401, "authentication_required"],
    ["/terms/accept", terms, 500, "x", 400, "patient_operation_failed"],
  ])("maps %s upstream %i %s to %i", async (path, body, upstream, message, expected, error) => {
    const { fetchImpl } = harness(() => json({ code: "x", message }, upstream));
    const response = await createPatientAuthResponse(post(path, body), {
      env: testEnv(),
      fetchImpl,
    });
    expect(response.status).toBe(expected);
    expect(await response.json()).toEqual({ error });
  });

  it("requires a signed-in device", async () => {
    const { fetchImpl, calls } = harness(() => json({ status: "CANCELLED" }));
    const request = new Request(`${ORIGIN}/api/patient-auth/plan/cancel`, {
      method: "POST",
      headers: {
        origin: ORIGIN,
        "sec-fetch-site": "same-origin",
        "content-type": "application/json",
      },
      body: JSON.stringify(cancel),
    });
    const response = await createPatientAuthResponse(request, { env: testEnv(), fetchImpl });
    expect(response.status).toBe(401);
    expect(calls.some((call) => call.path.endsWith("/rpc/eva_patient_plan_cancel"))).toBe(false);
  });
});
