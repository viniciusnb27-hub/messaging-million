import { describe, expect, it } from "vitest";
import { createPatientAuthResponse, PATIENT_SITE_SIGNUP_ORIGIN } from "@/lib/patient-auth-server";
import { EVA_PATIENT_HOST, EVA_PATIENT_HOST_ENV } from "@/lib/patient-host";

const ENV = { EVA_PATIENT_AUTH_ENABLED: "true" };
const HOMOLOG_HOST = "paciente-homolog.yattatecnologia.com";

function request(
  path: string,
  init: { method?: string; origin?: string; site?: string; host?: string; headers?: object } = {},
) {
  const host = init.host ?? EVA_PATIENT_HOST;
  return new Request(`https://${host}/api/patient-auth${path}`, {
    method: init.method ?? "POST",
    headers: {
      host,
      origin: init.origin ?? PATIENT_SITE_SIGNUP_ORIGIN,
      "sec-fetch-site": init.site ?? "same-site",
      "content-type": "application/json",
      ...init.headers,
    },
    ...((init.method ?? "POST") === "POST" ? { body: "{}" } : {}),
  });
}

const preflight = (path: string, init: Parameters<typeof request>[1] = {}) =>
  request(path, {
    ...init,
    method: "OPTIONS",
    headers: {
      "access-control-request-method": "POST",
      "access-control-request-headers": "content-type",
    },
  });

describe("site pre-registration on the patient BFF", () => {
  it("answers the site's preflight for the sign-up routes, with credentials", async () => {
    for (const path of [
      "/registration/start",
      "/registration/complete",
      "/pin",
      "/privacy/accept",
      "/terms/accept",
    ]) {
      const response = await createPatientAuthResponse(preflight(path), { env: ENV });
      expect(response.status, path).toBe(204);
      expect(response.headers.get("access-control-allow-origin")).toBe(PATIENT_SITE_SIGNUP_ORIGIN);
      expect(response.headers.get("access-control-allow-credentials")).toBe("true");
      expect(response.headers.get("access-control-allow-methods")).toBe("POST");
      expect(response.headers.get("access-control-allow-headers")).toBe("content-type");
    }
  });

  it("lets the site's POST through to the sign-up handler, with CORS on the answer", async () => {
    const response = await createPatientAuthResponse(request("/registration/start"), { env: ENV });
    expect(response.status).not.toBe(403);
    expect(await response.json()).not.toEqual({ error: "origin_denied" });
    expect(response.headers.get("access-control-allow-origin")).toBe(PATIENT_SITE_SIGNUP_ORIGIN);
    expect(response.headers.get("vary")).toContain("Origin");
  });

  it("keeps every other route closed to the site origin", async () => {
    for (const path of [
      "/otp/request",
      "/session",
      "/profile",
      "/proxy",
      "/registration/handoff",
    ]) {
      const options = await createPatientAuthResponse(preflight(path), { env: ENV });
      expect(options.status, path).toBe(405);
      expect(options.headers.get("access-control-allow-origin")).toBeNull();
      const post = await createPatientAuthResponse(request(path), { env: ENV });
      expect(post.status, path).toBe(403);
      expect(await post.json()).toEqual({ error: "origin_denied" });
      expect(post.headers.get("access-control-allow-origin")).toBeNull();
    }
  });

  it("refuses a lookalike origin, a cross-site request and the homologation host", async () => {
    for (const denied of [
      request("/registration/start", { origin: "https://mobimedical.com.br" }),
      request("/registration/start", { origin: "https://www.mobimedical.com.br.evil.com" }),
      request("/registration/start", { site: "cross-site" }),
      request("/registration/start", { site: "same-origin" }),
    ]) {
      const response = await createPatientAuthResponse(denied, { env: ENV });
      expect(response.status).toBe(403);
      expect(response.headers.get("access-control-allow-origin")).toBeNull();
    }
    const homolog = await createPatientAuthResponse(
      request("/registration/start", { host: HOMOLOG_HOST }),
      { env: { ...ENV, [EVA_PATIENT_HOST_ENV]: HOMOLOG_HOST } },
    );
    expect(homolog.status).toBe(403);
    expect(homolog.headers.get("access-control-allow-origin")).toBeNull();
  });

  it("accepts an old Safari that sends no sec-fetch-site, still only from the site origin", async () => {
    const old = new Request(`https://${EVA_PATIENT_HOST}/api/patient-auth/registration/start`, {
      method: "POST",
      headers: {
        host: EVA_PATIENT_HOST,
        origin: PATIENT_SITE_SIGNUP_ORIGIN,
        "content-type": "application/json",
      },
      body: "{}",
    });
    const response = await createPatientAuthResponse(old, { env: ENV });
    expect(response.status).not.toBe(403);
    expect(response.headers.get("access-control-allow-origin")).toBe(PATIENT_SITE_SIGNUP_ORIGIN);
  });

  it("refuses a preflight for anything but POST", async () => {
    const response = await createPatientAuthResponse(
      request("/registration/start", {
        method: "OPTIONS",
        headers: { "access-control-request-method": "DELETE" },
      }),
      { env: ENV },
    );
    expect(response.status).toBe(405);
    expect(response.headers.get("access-control-allow-methods")).toBeNull();
  });

  it("leaves the portal's own same-origin calls without any CORS header", async () => {
    const response = await createPatientAuthResponse(
      request("/registration/start", {
        origin: `https://${EVA_PATIENT_HOST}`,
        site: "same-origin",
      }),
      { env: ENV },
    );
    expect(response.status).not.toBe(403);
    expect(response.headers.get("access-control-allow-origin")).toBeNull();
  });
});
