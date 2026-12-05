import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import server from "@/server";
import { EVA_PATIENT_HOST } from "@/lib/patient-host";

const ENCRYPTION_KEY = Buffer.alloc(32, 53).toString("base64");
const PEPPER = "synthetic-patient-host-integration-pepper-0123456789";

function patientRequest(path: string, init: RequestInit = {}): Request {
  const headers = new Headers(init.headers);
  headers.set("host", EVA_PATIENT_HOST);
  return new Request(`https://runtime.invalid${path}`, { ...init, headers });
}

describe("limited first-access patient-host integration", () => {
  const externalFetch = vi.fn<typeof fetch>();

  beforeEach(() => {
    vi.stubEnv("EVA_PATIENT_AUTH_ENABLED", "true");
    vi.stubEnv("EVA_PATIENT_AUTH_ENCRYPTION_KEY", ENCRYPTION_KEY);
    vi.stubEnv("EVA_PATIENT_AUTH_PEPPER", PEPPER);
    vi.stubEnv("SUPABASE_URL", "https://synthetic-patient-host.supabase.co");
    vi.stubEnv("SUPABASE_PUBLISHABLE_KEY", "synthetic-invalid-publishable-key");
    vi.stubEnv("SUPABASE_SERVICE_ROLE_KEY", "synthetic-invalid-service-role-key");
    externalFetch.mockReset().mockRejectedValue(new Error("Unexpected external fetch"));
    vi.stubGlobal("fetch", externalFetch);
  });

  afterEach(() => {
    vi.unstubAllEnvs();
    vi.unstubAllGlobals();
    vi.restoreAllMocks();
  });

  it("dispatches the GET first-access session through the real host router without upstream access", async () => {
    const response = await server.fetch(
      patientRequest("/api/patient-auth/first-access/session"),
      {},
      {},
    );

    expect(response.status).toBe(200);
    expect(await response.json()).toEqual({ state: "unavailable", limited: true });
    expect(response.headers.get("cache-control")).toContain("no-store");
    expect(externalFetch).not.toHaveBeenCalled();
  });

  it("keeps the native patient session anonymous on the same host", async () => {
    const response = await server.fetch(patientRequest("/api/patient-auth/session"), {}, {});

    expect(response.status).toBe(200);
    expect(await response.json()).toEqual({ enabled: true, state: "anonymous" });
    expect(externalFetch).not.toHaveBeenCalled();
  });

  it.each([
    ["redeem", 400],
    ["pin", 401],
    ["unlock", 401],
    ["logout", 200],
  ] as const)(
    "dispatches same-origin %s to its own BFF validation without upstream access",
    async (action, status) => {
      const response = await server.fetch(
        patientRequest(`/api/patient-auth/first-access/${action}`, {
          method: "POST",
          headers: {
            origin: `https://${EVA_PATIENT_HOST}`,
            "sec-fetch-site": "same-origin",
            "content-type": "application/json",
          },
          body: "{}",
        }),
        {},
        {},
      );
      expect(response.status).toBe(status);
      expect(externalFetch).not.toHaveBeenCalled();
      if (action === "logout")
        expect(await response.json()).toEqual({ state: "unavailable", limited: true });
    },
  );

  it.each([
    "/api/patient-auth/first-access/not-a-route",
    "/api/patient-auth/first-access/admin",
    "/api/patient-auth/admin",
  ])("keeps unknown and admin endpoints out of the patient host: %s", async (path) => {
    const response = await server.fetch(patientRequest(path), {}, {});

    expect(response.status).toBe(404);
    await expect(response.json()).resolves.toEqual({ error: "not_found" });
    expect(externalFetch).not.toHaveBeenCalled();
  });

  it("rejects a cross-origin first-access POST before any external fetch", async () => {
    const response = await server.fetch(
      patientRequest("/api/patient-auth/first-access/pin", {
        method: "POST",
        headers: {
          origin: "https://attacker.invalid",
          "sec-fetch-site": "cross-site",
          "content-type": "application/json",
        },
        body: JSON.stringify({
          fullName: "Synthetic Patient",
          pin: "1234",
          confirmation: "1234",
          consentAccepted: true,
        }),
      }),
      {},
      {},
    );

    expect(response.status).toBe(403);
    await expect(response.json()).resolves.toEqual({ error: "origin_denied" });
    expect(externalFetch).not.toHaveBeenCalled();
  });
});
