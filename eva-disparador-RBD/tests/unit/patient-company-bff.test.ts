// @vitest-environment node
import { describe, expect, it, vi } from "vitest";
import { createPatientAuthResponse } from "../../src/lib/patient-auth-server";
import { hashBrowserToken, sealNativeSession } from "../../src/lib/patient-auth-crypto";

const helper = vi.hoisted(() => ({ lookup: vi.fn() }));
vi.mock("../../src/lib/patient-company-lookup-server", () => ({
  lookupPatientCompanyReference: helper.lookup,
}));

const origin = "https://app.mobimedical.com.br";
const project = "https://company-fixture.supabase.co";
const userId = "33333333-3333-4333-8333-333333333333";
const sessionId = "44444444-4444-4444-8444-444444444444";
const trust = "t".repeat(43);
const access = `fixture.${Buffer.from(JSON.stringify({ session_id: sessionId })).toString("base64url")}.unsigned`;
const env = {
  EVA_PATIENT_AUTH_ENABLED: "true",
  SUPABASE_URL: project,
  SUPABASE_PUBLISHABLE_KEY: "fixture-public",
  SUPABASE_SERVICE_ROLE_KEY: ["sb", "secret", "company", "fixture"].join("_"),
  EVA_PATIENT_AUTH_PEPPER: "fixture-pepper-".repeat(4),
  EVA_PATIENT_AUTH_ENCRYPTION_KEY: Buffer.alloc(32, 21).toString("base64"),
};
const receipt = {
  id: "55555555-5555-4555-8555-555555555555",
  cnpj: "11222333000181",
  status: "PENDING_DOCUMENTS",
  requiredDocuments: [
    "latest_articles_of_association",
    "mobimedical_adherence_term",
    "mobimedical_contract",
  ],
  createdAt: "2030-01-01T00:00:00Z",
};
type Call = {
  path: string;
  body: Record<string, unknown>;
  headers: Headers;
  redirect: RequestRedirect;
};
function fixture(
  options: {
    budget?: boolean;
    pin?: boolean;
    denied?: boolean;
    cpfInUse?: boolean;
    billing?: unknown;
  } = {},
) {
  const calls: Call[] = [];
  const fetchImpl: typeof fetch = async (input, init) => {
    const request = new Request(input, init);
    const path = new URL(request.url).pathname;
    const body = request.method === "POST" ? await request.json() : {};
    calls.push({ path, body, headers: request.headers, redirect: request.redirect });
    if (path.endsWith("eva_patient_company_lookup_budget"))
      return Response.json({ allowed: options.budget ?? true });
    if (path.endsWith("eva_patient_auth_command")) {
      if (body.p_action === "registration_verify_reserve")
        return Response.json({ phone: "+5541999998888", user_id: userId, lease: "fixture-lease" });
      return Response.json({
        state: "authenticated",
        user_id: userId,
        native_session_id: sessionId,
        pin_configured: options.pin ?? true,
        ciphertext: sealNativeSession(
          { access_token: access, refresh_token: "fixture-refresh", expires_at: 2_000_000_000 },
          env.EVA_PATIENT_AUTH_ENCRYPTION_KEY,
          hashBrowserToken(trust),
        ),
      });
    }
    if (path.endsWith("/auth/v1/verify"))
      return Response.json({
        access_token: access,
        refresh_token: "fixture-refresh",
        token_type: "bearer",
        expires_in: 3600,
        expires_at: 2_000_000_000,
        user: { id: userId, aud: "authenticated", user_metadata: {}, app_metadata: {} },
      });
    if (path.endsWith("/auth/v1/user"))
      return Response.json({
        id: userId,
        aud: "authenticated",
        user_metadata: {},
        app_metadata: {},
      });
    if (path.endsWith("eva_patient_auth_session_gate")) return Response.json(true);
    if (path.endsWith("eva-patient-self-registration-complete"))
      return Response.json(
        options.cpfInUse ? { completed: false, reason: "cpf_in_use" } : { completed: true },
      );
    if (path.endsWith("eva_patient_company_billing_authorizations")) {
      if (options.billing === undefined) return Response.json({}, { status: 404 });
      return Response.json(options.billing);
    }
    if (path.endsWith("eva_patient_company_request")) {
      if (options.denied) return Response.json({ error: "fixture-denied" }, { status: 403 });
      return Response.json(
        body.p_action === "list" ? { requests: [receipt] } : { request: receipt },
      );
    }
    throw new Error("unexpected_fixture_operation");
  };
  return { calls, fetchImpl };
}
function call(path: string, body: unknown, f = fixture(), authenticated = false, source = origin) {
  return createPatientAuthResponse(
    new Request(`${origin}/api/patient-auth${path}`, {
      method: "POST",
      headers: {
        origin: source,
        "content-type": "application/json",
        ...(authenticated ? { cookie: `__Host-eva-patient-trust=${trust}` } : {}),
      },
      body: JSON.stringify(body),
    }),
    { env, fetchImpl: f.fetchImpl },
  );
}

describe("patient company BFF pending-only boundary", () => {
  it("reserves a persistent budget before internal lookup without forwarding IP or returning credentials", async () => {
    const f = fixture();
    helper.lookup.mockResolvedValue({
      cnpj: receipt.cnpj,
      companyName: "Fixture",
      referenceOnly: true,
      source: "YATTA_COFRE_CNPJ",
    });
    const response = await call("/company/lookup", { cnpj: "11.222.333/0001-81" }, f);
    expect(response.status).toBe(200);
    expect(f.calls).toHaveLength(1);
    expect(f.calls[0].body).toEqual({ p_ip_hash: expect.stringMatching(/^[a-f0-9]{64}$/) });
    expect(f.calls[0].redirect).toBe("error");
    expect(helper.lookup).toHaveBeenCalledWith(expect.objectContaining({ cnpj: receipt.cnpj }));
    expect(await response.text()).not.toContain(env.SUPABASE_SERVICE_ROLE_KEY);
    expect(response.headers.get("cache-control")).toContain("no-store");
  });

  it.each([{ cnpj: "00000000000000" }, { cnpj: receipt.cnpj, approved: true }])(
    "rejects malformed lookup before any budget/provider operation",
    async (body) => {
      const f = fixture();
      helper.lookup.mockClear();
      expect((await call("/company/lookup", body, f)).status).toBe(400);
      expect(f.calls).toHaveLength(0);
      expect(helper.lookup).not.toHaveBeenCalled();
    },
  );
  it("does not lookup after exhausted budget or foreign origin", async () => {
    const f = fixture({ budget: false });
    helper.lookup.mockClear();
    expect((await call("/company/lookup", { cnpj: receipt.cnpj }, f)).status).toBe(429);
    expect(helper.lookup).not.toHaveBeenCalled();
    expect(
      (await call("/company/lookup", { cnpj: receipt.cnpj }, f, false, "https://foreign.invalid"))
        .status,
    ).toBe(403);
    expect(f.calls).toHaveLength(1);
  });
  it("requires proof-bound patient access and a configured PIN to manage pending requests", async () => {
    const anonymous = fixture();
    expect((await call("/company/requests", { action: "list" }, anonymous)).status).toBe(401);
    expect(anonymous.calls).toHaveLength(0);
    const noPin = fixture({ pin: false });
    expect((await call("/company/requests", { action: "list" }, noPin, true)).status).toBe(401);
    expect(noPin.calls.some((item) => item.path.endsWith("eva_patient_company_request"))).toBe(
      false,
    );
  });
  it("uses personal native JWT rather than service identity and revalidates after the response", async () => {
    const f = fixture();
    const response = await call(
      "/company/requests",
      {
        action: "submit",
        cnpj: receipt.cnpj,
        responsibleCpf: "52998224725",
        companyDetails: { companyName: "User-edited Fixture" },
      },
      f,
      true,
    );
    expect(response.status).toBe(200);
    const pending = f.calls.find((item) => item.path.endsWith("eva_patient_company_request"))!;
    expect(pending.headers.get("authorization")).toBe(`Bearer ${access}`);
    expect(pending.headers.get("x-eva-patient-proof")).toBeTruthy();
    expect(pending.redirect).toBe("error");
    expect(pending.body).toMatchObject({
      p_action: "submit",
      p_payload: {
        responsible_cpf: "52998224725",
        declared_company: { companyName: "User-edited Fixture" },
      },
    });
    expect(
      f.calls.filter((item) => item.path.endsWith("eva_patient_auth_session_gate")),
    ).toHaveLength(2);
    expect((await response.json()).request.status).toBe("PENDING_DOCUMENTS");
    expect(f.calls.some((item) => /clinic|checkout|trial/.test(item.path))).toBe(false);
  });
  it.each([
    { action: "approve", cnpj: receipt.cnpj },
    { action: "submit", cnpj: receipt.cnpj, responsibleCpf: "11111111111" },
    {
      action: "submit",
      cnpj: receipt.cnpj,
      responsibleCpf: "52998224725",
      companyDetails: { companyName: "Fixture", role: "owner" },
    },
    { action: "list", userId },
  ])("does not accept authorization or foreign-user fields", async (body) => {
    const f = fixture();
    expect((await call("/company/requests", body, f, true)).status).toBe(400);
    expect(f.calls).toHaveLength(0);
  });
  it.each([false, true])(
    "completes PF signup even if optional company persistence fails: %s",
    async (denied) => {
      const f = fixture({ denied });
      const response = await createPatientAuthResponse(
        new Request(`${origin}/api/patient-auth/registration/complete`, {
          method: "POST",
          headers: {
            origin,
            "content-type": "application/json",
            cookie: `__Host-eva-patient-browser=${"b".repeat(43)}; __Host-eva-patient-registration=${"r".repeat(43)}`,
          },
          body: JSON.stringify({
            fullName: "Fixture Person",
            cpf: "52998224725",
            phone: "41999998888",
            otp: "123456",
            challenge: "fixture.token",
            companyCnpj: receipt.cnpj,
            companyDetails: { companyName: "Fixture Company" },
          }),
        }),
        { env, fetchImpl: f.fetchImpl },
      );
      const result = await response.json();
      expect(response.status).toBe(200);
      expect(result.completed).toBe(true);
      expect(result.state).toBe("authenticated");
      if (denied) expect(result.companyRequestError).toBe(true);
      else expect(result.companyRequest.status).toBe("PENDING_DOCUMENTS");
      const edge = f.calls.find((item) =>
        item.path.endsWith("eva-patient-self-registration-complete"),
      )!;
      expect(edge.body).not.toHaveProperty("companyCnpj");
      expect(edge.body).not.toHaveProperty("companyDetails");
      const pending = f.calls.find((item) => item.path.endsWith("eva_patient_company_request"))!;
      expect(pending.headers.get("authorization")).toBe(`Bearer ${access}`);
      expect(JSON.stringify(result)).not.toMatch(/access_token|refresh_token|ciphertext/);
    },
  );
  it("tells a verified patient that the CPF already has an EVA access and releases the lease", async () => {
    const f = fixture({ cpfInUse: true });
    const response = await createPatientAuthResponse(
      new Request(`${origin}/api/patient-auth/registration/complete`, {
        method: "POST",
        headers: {
          origin,
          "content-type": "application/json",
          cookie: `__Host-eva-patient-browser=${"b".repeat(43)}; __Host-eva-patient-registration=${"r".repeat(43)}`,
        },
        body: JSON.stringify({
          fullName: "Fixture Person",
          cpf: "52998224725",
          phone: "41999998888",
          otp: "123456",
          challenge: "fixture.token",
        }),
      }),
      { env, fetchImpl: f.fetchImpl },
    );
    expect(response.status).toBe(409);
    const result = await response.json();
    expect(result).toEqual({ error: "registration_cpf_in_use" });
    expect(
      f.calls.some(
        (item) =>
          item.path.endsWith("eva_patient_auth_command") &&
          item.body.p_action === "registration_verify_fail",
      ),
    ).toBe(true);
    expect(f.calls.some((item) => item.path.endsWith("eva_patient_company_request"))).toBe(false);
    expect(response.headers.get("set-cookie") ?? "").not.toMatch(/eva-patient-trust=[^;]/);
  });

  it("adds the C-Level post-paid status to each listed company", async () => {
    const f = fixture({
      billing: {
        authorizations: [
          {
            cnpj: receipt.cnpj,
            status: "APPROVED",
            maxLives: 20,
            dueBusinessDay: 10,
            validFrom: "2026-10-22",
            validUntil: "2027-10-22",
            updatedAt: "2026-10-22T10:00:00Z",
          },
        ],
        externalEffects: false,
      },
    });
    const response = await call("/company/requests", { action: "list" }, f, true);
    expect(response.status).toBe(200);
    const result = await response.json();
    expect(result.requests[0].billingAuthorization).toEqual({
      status: "APPROVED",
      maxLives: 20,
      dueBusinessDay: 10,
      validFrom: "2026-10-22",
      validUntil: "2027-10-22",
    });
    const billingCall = f.calls.find((item) =>
      item.path.endsWith("eva_patient_company_billing_authorizations"),
    )!;
    expect(billingCall.headers.get("authorization")).toBe(`Bearer ${access}`);
    expect(billingCall.redirect).toBe("error");
  });

  it("keeps the list when the post-paid status is unavailable", async () => {
    const response = await call("/company/requests", { action: "list" }, fixture(), true);
    expect(response.status).toBe(200);
    const result = await response.json();
    expect(result.requests[0].billingAuthorization).toBeNull();
  });
});
