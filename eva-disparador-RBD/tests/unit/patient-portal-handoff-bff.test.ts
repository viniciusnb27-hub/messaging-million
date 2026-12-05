// @vitest-environment node
// POST /api/patient-auth/registration/handoff (20261031150000): the single-use token from the
// site's pre-registration becomes only { fullName, phone }; any refusal is the same empty answer.
import { afterEach, describe, expect, it, vi } from "vitest";
import { createPatientAuthResponse } from "../../src/lib/patient-auth-server";
import { hashBrowserToken, patientAuthDigest } from "../../src/lib/patient-auth-crypto";

const origin = "https://app.mobimedical.com.br";
const project = "https://handoff-fixture.supabase.co";
const env = {
  EVA_PATIENT_AUTH_ENABLED: "true",
  SUPABASE_URL: project,
  SUPABASE_PUBLISHABLE_KEY: "fixture-public",
  SUPABASE_SERVICE_ROLE_KEY: ["sb", "secret", "handoff", "fixture"].join("_"),
  EVA_PATIENT_AUTH_PEPPER: "fixture-pepper-".repeat(4),
  EVA_PATIENT_AUTH_ENCRYPTION_KEY: Buffer.alloc(32, 21).toString("base64"),
  EVA_PATIENT_AUTH_TRUSTED_IP_HEADER: "x-real-ip",
};
const token = "AbCdEfGhIjKlMnOpQrStUvWxYz0123456789_-abcde";
type Call = { path: string; body: Record<string, unknown>; headers: Headers };

function fixture(answer: () => Response) {
  const calls: Call[] = [];
  const fetchImpl: typeof fetch = async (input, init) => {
    const request = new Request(input, init);
    calls.push({
      path: new URL(request.url).pathname,
      body: request.method === "POST" ? await request.json() : {},
      headers: request.headers,
    });
    return answer();
  };
  return { calls, fetchImpl };
}
function call(body: unknown, f: ReturnType<typeof fixture>, headers: Record<string, string> = {}) {
  return createPatientAuthResponse(
    new Request(`${origin}/api/patient-auth/registration/handoff`, {
      method: "POST",
      headers: {
        origin,
        "content-type": "application/json",
        "x-real-ip": "203.0.113.7",
        ...headers,
      },
      body: JSON.stringify(body),
    }),
    { env, fetchImpl: f.fetchImpl },
  );
}

afterEach(() => vi.restoreAllMocks());

describe("patient BFF: site handoff", () => {
  it("redeems by hash through the service-only RPC and returns only name and national phone", async () => {
    const f = fixture(() =>
      Response.json({
        fullName: "Maria da Silva",
        phone: "5541999998888",
        // Anything else the database might ever add never crosses to the browser.
        lead_id: "11111111-1111-4111-8111-111111111111",
      }),
    );
    const response = await call({ token }, f);
    expect(response.status).toBe(200);
    expect(response.headers.get("cache-control")).toContain("no-store");
    expect(await response.json()).toEqual({ fullName: "Maria da Silva", phone: "41999998888" });
    expect(f.calls).toHaveLength(1);
    expect(f.calls[0].path).toBe("/rest/v1/rpc/eva_portal_handoff_redeem");
    expect(f.calls[0].body).toEqual({
      p_token_sha256: hashBrowserToken(token),
      p_ip_hash: patientAuthDigest(env.EVA_PATIENT_AUTH_PEPPER, "portal-handoff-ip", "203.0.113.7"),
    });
    // The raw token and the raw IP never go upstream.
    expect(JSON.stringify(f.calls[0].body)).not.toContain(token);
    expect(JSON.stringify(f.calls[0].body)).not.toContain("203.0.113.7");
    expect(f.calls[0].headers.get("apikey")).toBe(env.SUPABASE_SERVICE_ROLE_KEY);
    expect(response.headers.get("set-cookie")).toBeNull();
  });

  it("answers an unknown, used, expired or rate-limited token with the same empty object", async () => {
    const f = fixture(() => Response.json({}));
    const response = await call({ token }, f);
    expect(response.status).toBe(200);
    expect(await response.json()).toEqual({});
  });

  it.each([
    ["no token", {}],
    ["short token", { token: "abc" }],
    ["token with other characters", { token: `${token.slice(0, 42)}=` }],
    ["extra fields", { token, cpf: "52998224725" }],
    ["token not a string", { token: 123 }],
  ])("%s: empty answer without calling the database", async (_label, body) => {
    const f = fixture(() => Response.json({ fullName: "Maria da Silva", phone: "5541999998888" }));
    const response = await call(body, f);
    expect(response.status).toBe(200);
    expect(await response.json()).toEqual({});
    expect(f.calls).toHaveLength(0);
  });

  it.each([
    ["a landline", { fullName: "Maria da Silva", phone: "554133334444" }],
    ["a short name", { fullName: "M", phone: "5541999998888" }],
    ["no name", { phone: "5541999998888" }],
    ["an array", [{ fullName: "Maria da Silva", phone: "5541999998888" }]],
  ])("a database answer with %s becomes the empty answer", async (_label, answer) => {
    const f = fixture(() => Response.json(answer));
    expect(await (await call({ token }, f)).json()).toEqual({});
  });

  it("database down: the neutral unavailable error, logged without the token", async () => {
    const warn = vi.spyOn(console, "warn").mockImplementation(() => undefined);
    const f = fixture(() => new Response("boom", { status: 500 }));
    const response = await call({ token }, f);
    expect(response.status).toBe(503);
    expect(await response.json()).toEqual({ error: "patient_auth_unavailable" });
    const logged = warn.mock.calls.map((args) => args.join(" ")).join("\n");
    expect(logged).toContain("patient_registration_failure");
    expect(logged).not.toContain(token);
  });

  it("refuses another origin like every patient POST", async () => {
    const f = fixture(() => Response.json({ fullName: "Maria da Silva", phone: "5541999998888" }));
    vi.spyOn(console, "warn").mockImplementation(() => undefined);
    const response = await call({ token }, f, { origin: "https://evil.example" });
    expect(response.status).toBe(403);
    expect(f.calls).toHaveLength(0);
  });

  it("without the trusted IP header the shared unknown budget is used, never a forged value", async () => {
    const f = fixture(() => Response.json({}));
    await createPatientAuthResponse(
      new Request(`${origin}/api/patient-auth/registration/handoff`, {
        method: "POST",
        headers: { origin, "content-type": "application/json", "x-forwarded-for": "198.51.100.9" },
        body: JSON.stringify({ token }),
      }),
      { env, fetchImpl: f.fetchImpl },
    );
    expect(f.calls[0].body.p_ip_hash).toBe(
      patientAuthDigest(env.EVA_PATIENT_AUTH_PEPPER, "portal-handoff-ip", "unknown"),
    );
  });
});
