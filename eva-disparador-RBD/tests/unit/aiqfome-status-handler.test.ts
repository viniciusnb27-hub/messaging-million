import { afterAll, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";

type Handler = (request: Request) => Promise<Response>;
const m = vi.hoisted(() => ({
  handler: null as Handler | null,
  rpc: vi.fn(),
  user: vi.fn(),
  env: {} as Record<string, string | undefined>,
}));

vi.mock("../../supabase/functions/_shared/request-security.ts", async () => {
  const { z } = await import("zod");
  return {
    HttpError: class extends Error {
      constructor(
        readonly status: number,
        readonly code: string,
        message: string,
      ) {
        super(message);
      }
    },
    createUserClient: () => ({ rpc: m.rpc }),
    errorResponse: (_request: Request, error: { status?: number; code?: string }) =>
      Response.json(
        { ok: false, error: error.code ?? "internal_error" },
        {
          status: error.status ?? 500,
        },
      ),
    handlePreflight: () => null,
    jsonResponse: (_request: Request, status: number, body: unknown) =>
      Response.json(body, { status }),
    readValidatedJson: async (request: Request, schema: { parse: (value: unknown) => unknown }) =>
      schema.parse(await request.json()),
    requirePost: () => undefined,
    requireUser: m.user,
    z,
  };
});

const call = () =>
  m.handler!(
    new Request("https://unit.invalid", {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({ action: "status" }),
    }),
  );

beforeAll(async () => {
  vi.stubGlobal("Deno", {
    serve: (handler: Handler) => {
      m.handler = handler;
    },
    env: { get: (name: string) => m.env[name] },
  });
  await import("../../supabase/functions/aiqfome-integration-status/index.ts");
});

afterAll(() => vi.unstubAllGlobals());

beforeEach(() => {
  vi.clearAllMocks();
  m.user.mockResolvedValue({ id: "synthetic-user" });
  m.rpc.mockResolvedValue({
    data: { integration: "aiqfome", connectionState: "configured" },
    error: null,
  });
  m.env = {
    AIQFOME_CATALOG_SYNC_ENABLED: "true",
    AIQFOME_CATALOG_SYNC_ACK: "CLINIC_FINALIZED",
    AIQFOME_CATALOG_SYNC_SECRET: "c".repeat(32),
    AIQFOME_BASE_ENRICHMENT_ENABLED: "true",
    AIQFOME_BASE_ENRICHMENT_ACK: "ADDITIVE_BASE_CONFIRMED",
    AIQFOME_BASE_ENRICHMENT_SECRET: "e".repeat(32),
  };
});

describe("Aiqfome integration status Edge Function", () => {
  it.each([
    ["CATALOG_SYNC", "CLINIC_FINALIZED", "catalogIngestEnabled"],
    ["BASE_ENRICHMENT", "ADDITIVE_BASE_CONFIRMED", "enrichmentIngestEnabled"],
  ])("accepts UTF-8 secrets at both byte boundaries for %s", async (kind, ack, flag) => {
    const config = `AIQFOME_${kind}`;
    for (const secret of ["é".repeat(16), "é".repeat(2048)]) {
      m.env[`${config}_SECRET`] = secret;
      m.env[`${config}_ACK`] = ack;
      const response = await call();
      expect(response.status).toBe(200);
      expect(await response.json()).toMatchObject({ [flag]: true });
    }
  });

  it.each([
    ["CATALOG_SYNC", "CLINIC_FINALIZED", "catalogIngestEnabled"],
    ["BASE_ENRICHMENT", "ADDITIVE_BASE_CONFIRMED", "enrichmentIngestEnabled"],
  ])("rejects UTF-8 secrets outside the byte bounds for %s", async (kind, ack, flag) => {
    const config = `AIQFOME_${kind}`;
    for (const secret of ["é".repeat(15), "é".repeat(2049)]) {
      m.env[`${config}_SECRET`] = secret;
      m.env[`${config}_ACK`] = ack;
      const response = await call();
      expect(response.status).toBe(200);
      expect(await response.json()).toMatchObject({ [flag]: false });
    }
  });

  it("does not query the snapshot when authentication fails", async () => {
    m.user.mockRejectedValueOnce(
      Object.assign(new Error("private auth detail"), {
        status: 401,
        code: "unauthorized",
      }),
    );

    const response = await call();

    expect(response.status).toBe(401);
    expect(m.rpc).not.toHaveBeenCalled();
    expect(await response.text()).not.toContain("private auth detail");
  });

  it("returns 403 when the snapshot RPC denies access", async () => {
    m.rpc.mockResolvedValueOnce({
      data: null,
      error: { message: "sensitive database and credential details" },
    });

    const response = await call();

    expect(response.status).toBe(403);
    expect(await response.json()).toEqual({ ok: false, error: "aiqfome_integration_denied" });
  });

  it("never includes configured secrets in the status response", async () => {
    const catalogSecret = "catalog-private-secret-" + "c".repeat(32);
    const enrichmentSecret = "enrichment-private-secret-" + "e".repeat(32);
    m.env.AIQFOME_CATALOG_SYNC_SECRET = catalogSecret;
    m.env.AIQFOME_BASE_ENRICHMENT_SECRET = enrichmentSecret;

    const response = await call();
    const body = await response.text();

    expect(response.status).toBe(200);
    expect(body).not.toContain(catalogSecret);
    expect(body).not.toContain(enrichmentSecret);
  });
});
