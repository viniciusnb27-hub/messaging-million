import { describe, expect, it, vi } from "vitest";
import server, {
  createLivenessResponse,
  createPortalProbeResponse,
  createPortalSessionResponse,
  createReadinessResponse,
} from "@/server";

describe("server health and readiness", () => {
  it("probes the portal /releasez server-side and relays only status and release", async () => {
    const release = "a".repeat(40);
    const fetcher = vi.fn(async (..._args: unknown[]) =>
      Response.json(
        { secret: "x" },
        { headers: { "x-eva-release": release, "set-cookie": "a=b" } },
      ),
    );
    const response = await createPortalProbeResponse(
      fetcher as unknown as typeof fetch,
      {
        EVA_PATIENT_HOST: "paciente-homolog.yattatecnologia.com",
      } as NodeJS.ProcessEnv,
    );
    expect(fetcher.mock.calls[0][0]).toBe("https://paciente-homolog.yattatecnologia.com/releasez");
    expect(fetcher.mock.calls[0][1]).toMatchObject({ method: "GET", credentials: "omit" });
    expect(response.status).toBe(200);
    expect(response.headers.get("x-eva-release")).toBe(release);
    expect(response.headers.get("set-cookie")).toBeNull();
    expect(response.headers.get("access-control-allow-origin")).toBeNull();
    await expect(response.json()).resolves.toEqual({ status: "ok" });
  });

  it("reports 502 when the portal fails or is unreachable", async () => {
    const down = await createPortalProbeResponse((async () => {
      throw new Error("boom");
    }) as unknown as typeof fetch);
    expect(down.status).toBe(502);
    const bad = await createPortalProbeResponse(
      (async () => new Response("x", { status: 500 })) as unknown as typeof fetch,
    );
    expect(bad.status).toBe(502);
    expect(bad.headers.get("x-eva-release")).toBeNull();
  });

  it("keeps /healthz as a non-cacheable liveness response", async () => {
    const release = "3b1707a3bb9596e36620ff64bb18a63c8bb5a9ed";
    const response = createLivenessResponse({ GIT_SHA: release } as NodeJS.ProcessEnv);

    expect(response.status).toBe(200);
    expect(response.headers.get("cache-control")).toContain("no-store");
    expect(response.headers.get("x-eva-release")).toBe(release);
    await expect(response.json()).resolves.toEqual({ status: "ok" });
  });

  it("returns 503 when required Supabase runtime config is missing", async () => {
    const response = await createReadinessResponse({
      env: {
        SUPABASE_URL: "https://project.supabase.co",
      } as NodeJS.ProcessEnv,
    });

    expect(response.status).toBe(503);
    await expect(response.json()).resolves.toEqual({
      status: "error",
      checks: {
        config: {
          status: "error",
          missing: ["SUPABASE_PUBLISHABLE_KEY"],
        },
        supabase: {
          status: "error",
          reason: "missing_config",
        },
      },
    });
  });

  it("checks Supabase connectivity without echoing secrets back to the caller", async () => {
    const secret = "super-secret-service-role";
    const fetchImpl = vi.fn<typeof fetch>().mockResolvedValue(
      new Response("{}", {
        status: 200,
        headers: {
          "content-type": "application/json",
        },
      }),
    );

    const response = await createReadinessResponse({
      env: {
        SUPABASE_URL: "https://project.supabase.co/",
        SUPABASE_PUBLISHABLE_KEY: secret,
      } as NodeJS.ProcessEnv,
      fetchImpl,
    });

    expect(response.status).toBe(200);
    expect(fetchImpl).toHaveBeenCalledWith(
      "https://project.supabase.co/auth/v1/health",
      expect.objectContaining({
        method: "GET",
        headers: expect.objectContaining({
          apikey: secret,
        }),
      }),
    );

    const body = await response.json();
    expect(body).toEqual({
      status: "ok",
      checks: {
        config: { status: "ok" },
        supabase: { status: "ok" },
      },
    });
    expect(JSON.stringify(body)).not.toContain(secret);
  });

  it("returns 503 when the Supabase probe times out", async () => {
    const abortError = new Error("timed out");
    abortError.name = "AbortError";

    const response = await createReadinessResponse({
      env: {
        SUPABASE_URL: "https://project.supabase.co",
        SUPABASE_PUBLISHABLE_KEY: "secret",
      } as NodeJS.ProcessEnv,
      fetchImpl: vi.fn<typeof fetch>().mockRejectedValue(abortError),
      timeoutMs: 100,
    });

    expect(response.status).toBe(503);
    await expect(response.json()).resolves.toEqual({
      status: "error",
      checks: {
        config: { status: "ok" },
        supabase: {
          status: "error",
          reason: "timeout",
        },
      },
    });
  });

  it("hides MCP routes and discovery metadata while MCP is disabled", async () => {
    const previous = process.env.MCP_ENABLED;
    process.env.MCP_ENABLED = "false";
    try {
      for (const path of ["/mcp", "/.mcp/list-tools", "/.well-known/oauth-protected-resource"]) {
        const response = await server.fetch(new Request(`https://eva.test${path}`), {}, {});
        expect(response.status).toBe(404);
      }
    } finally {
      if (previous === undefined) delete process.env.MCP_ENABLED;
      else process.env.MCP_ENABLED = previous;
    }
  });

  it("preserves the backend-only portal compatibility exchange", async () => {
    const fetchImpl = vi
      .fn<typeof fetch>()
      .mockResolvedValueOnce(
        Response.json({
          productId: "disparador_freemobi",
          user: { email: "socio@example.com" },
        }),
      )
      .mockResolvedValueOnce(Response.json({ hashed_token: "hashed-magic-link-token" }));

    const response = await createPortalSessionResponse(
      new Request("https://eva.test/auth/portal-session", {
        method: "POST",
        headers: { "content-type": "application/json" },
        body: JSON.stringify({ token: "one-time-portal-token" }),
      }),
      {
        env: {
          YATTA_PORTAL_INTERNAL_URL: "http://portal.internal:4100",
          CENTRAL_API_KEY: "portal-server-key",
          SUPABASE_URL: "https://project.supabase.co",
          SUPABASE_SERVICE_ROLE_KEY: "supabase-service-key",
        } as NodeJS.ProcessEnv,
        fetchImpl,
      },
    );

    expect(response.status).toBe(200);
    expect(response.headers.get("cache-control")).toContain("no-store");
    await expect(response.json()).resolves.toEqual({ tokenHash: "hashed-magic-link-token" });
    expect(fetchImpl).toHaveBeenNthCalledWith(
      1,
      "http://portal.internal:4100/api/sso/validate",
      expect.objectContaining({
        method: "POST",
        body: JSON.stringify({
          productId: "disparador_freemobi",
          token: "one-time-portal-token",
        }),
      }),
    );
    expect(fetchImpl).toHaveBeenNthCalledWith(
      2,
      "https://project.supabase.co/auth/v1/admin/generate_link",
      expect.objectContaining({
        method: "POST",
        body: JSON.stringify({ type: "magiclink", email: "socio@example.com" }),
      }),
    );
    expect(JSON.stringify(fetchImpl.mock.calls)).not.toContain("password");
  });

  it("rejects invalid portal compatibility grants without issuing a session", async () => {
    const fetchImpl = vi
      .fn<typeof fetch>()
      .mockResolvedValue(Response.json({ error: "invalid" }, { status: 401 }));
    const response = await createPortalSessionResponse(
      new Request("https://eva.test/auth/portal-session", {
        method: "POST",
        body: JSON.stringify({ token: "invalid-token" }),
      }),
      {
        env: {
          YATTA_PORTAL_INTERNAL_URL: "http://portal.internal:4100",
          CENTRAL_API_KEY: "portal-server-key",
          SUPABASE_URL: "https://project.supabase.co",
          SUPABASE_SERVICE_ROLE_KEY: "supabase-service-key",
        } as NodeJS.ProcessEnv,
        fetchImpl,
      },
    );

    expect(response.status).toBe(401);
    expect(fetchImpl).toHaveBeenCalledTimes(1);
  });
});
