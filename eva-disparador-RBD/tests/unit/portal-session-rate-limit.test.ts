import { describe, expect, it } from "vitest";
import { createPortalSessionResponse } from "@/server";

const env = { EVA_PATIENT_AUTH_TRUSTED_IP_HEADER: "x-real-ip" } as unknown as NodeJS.ProcessEnv;

function portalRequest(headers: Record<string, string>): Request {
  return new Request("https://eva.local/auth/portal-session", {
    method: "POST",
    headers: { "content-type": "application/json", ...headers },
    body: JSON.stringify({ token: "t".repeat(32) }),
  });
}

describe("portal session rate limit", () => {
  it("limita a 10 chamadas por minuto por IP e não afeta outros IPs", async () => {
    const request = () => portalRequest({ "x-real-ip": "203.0.113.9" });
    for (let i = 0; i < 10; i += 1) {
      // Sem as demais envs o endpoint responde 503; o que importa é não ser 429.
      expect((await createPortalSessionResponse(request(), { env })).status).toBe(503);
    }
    const eleventh = await createPortalSessionResponse(request(), { env });
    expect(eleventh.status).toBe(429);
    expect(await eleventh.json()).toMatchObject({ error: "too_many_requests" });

    const otherIp = portalRequest({ "x-real-ip": "203.0.113.10" });
    expect((await createPortalSessionResponse(otherIp, { env })).status).toBe(503);
  });

  it("não abre cota nova quando o chamador forja X-Forwarded-For", async () => {
    const forged = (i: number) =>
      portalRequest({ "x-real-ip": "203.0.113.20", "x-forwarded-for": `198.51.100.${i}` });
    for (let i = 0; i < 10; i += 1) {
      expect((await createPortalSessionResponse(forged(i), { env })).status).toBe(503);
    }
    expect((await createPortalSessionResponse(forged(99), { env })).status).toBe(429);
  });
});

describe("portal session tombstone (V8, flag desligada por padrão)", () => {
  it("ligada, responde 410 sem chamar o Portal", async () => {
    let fetched = false;
    const fetchImpl = (async () => {
      fetched = true;
      return new Response("{}");
    }) as typeof fetch;
    const tombstoneEnv = {
      EVA_PORTAL_SESSION_TOMBSTONE_ENABLED: "true",
      YATTA_PORTAL_INTERNAL_URL: "https://portal.example.test",
      CENTRAL_API_KEY: "k",
      SUPABASE_URL: "https://project.example.test",
      SUPABASE_SERVICE_ROLE_KEY: "s",
    } as unknown as NodeJS.ProcessEnv;
    const response = await createPortalSessionResponse(
      portalRequest({ "x-real-ip": "203.0.113.30" }),
      { env: tombstoneEnv, fetchImpl },
    );
    expect(response.status).toBe(410);
    expect(await response.json()).toEqual({ error: "function_disabled" });
    expect(response.headers.get("cache-control")).toContain("no-store");
    expect(fetched).toBe(false);
  });

  it("desligada (padrão), a rota segue como hoje", async () => {
    const response = await createPortalSessionResponse(
      portalRequest({ "x-real-ip": "203.0.113.31" }),
      { env },
    );
    expect(response.status).toBe(503);
  });
});
