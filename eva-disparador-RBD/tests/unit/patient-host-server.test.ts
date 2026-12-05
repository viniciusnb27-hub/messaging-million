import { describe, expect, it } from "vitest";
import server from "@/server";
import { EVA_PATIENT_HOST, PATIENT_RELEASE_PATH } from "@/lib/patient-host";

describe("patient hostname server boundary", () => {
  it.each([
    "/crm",
    "/mcp",
    "/internal/observability/v1/events",
    "/api/eva-llm/chat",
    "/api/patient-auth/company/lookup/admin",
    "/api/patient-auth/company/requests/admin",
    "/cliente/empresa/admin",
  ])("returns a generic 404 before dispatching %s", async (pathname) => {
    const response = await server.fetch(
      new Request(`https://runtime.invalid${pathname}`, { headers: { host: EVA_PATIENT_HOST } }),
      {},
      {},
    );

    expect(response.status).toBe(404);
    await expect(response.json()).resolves.toEqual({ error: "not_found" });
    expect(response.headers.get("x-frame-options")).toBe("DENY");
  });

  it.each(["/api/patient-auth/company/lookup", "/api/patient-auth/company/requests"])(
    "dispatches the exact company BFF route %s without enabling other paths",
    async (pathname) => {
      const previous = process.env.EVA_PATIENT_AUTH_ENABLED;
      process.env.EVA_PATIENT_AUTH_ENABLED = "true";
      try {
        const response = await server.fetch(
          new Request(`https://runtime.invalid${pathname}`, {
            method: "GET",
            headers: { host: EVA_PATIENT_HOST },
          }),
          {},
          {},
        );

        expect(response.status).toBe(405);
        await expect(response.json()).resolves.toEqual({ error: "method_not_allowed" });
      } finally {
        if (previous === undefined) delete process.env.EVA_PATIENT_AUTH_ENABLED;
        else process.env.EVA_PATIENT_AUTH_ENABLED = previous;
      }
    },
  );

  it("serves only same-SHA evidence at the patient release endpoint", async () => {
    const previous = process.env.GIT_SHA;
    const release = "3b1707a3bb9596e36620ff64bb18a63c8bb5a9ed";
    process.env.GIT_SHA = release;
    try {
      const response = await server.fetch(
        new Request(`https://runtime.invalid${PATIENT_RELEASE_PATH}`, {
          headers: { host: EVA_PATIENT_HOST },
        }),
        {},
        {},
      );

      expect(response.status).toBe(200);
      expect(response.headers.get("cache-control")).toContain("no-store");
      expect(response.headers.get("x-eva-release")).toBe(release);
      await expect(response.json()).resolves.toEqual({ status: "ok" });
    } finally {
      if (previous === undefined) delete process.env.GIT_SHA;
      else process.env.GIT_SHA = previous;
    }
  });
});
