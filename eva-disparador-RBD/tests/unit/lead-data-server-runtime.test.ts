import { describe, expect, it, vi } from "vitest";
import {
  createLeadDataRuntime,
  isLeadDataNodeRuntimeEnabled,
  isLeadDataNodeRuntimeConfigured,
  LEAD_DATA_ADAPTER_SCHEMA_VERSION,
} from "@/lib/eva/lead-vault/server-runtime";
import { createLeadVaultGatewayResponse } from "@/lib/eva/lead-vault/server-gateway";
describe("Lead Data server runtime", () => {
  it("fails closed without server secrets and never calls network", async () => {
    const fetchImpl = vi.fn();
    const runtime = createLeadDataRuntime({ env: {}, fetchImpl });
    const context = await runtime.resolveContext(
      new Request("https://crm.test", { headers: { authorization: "Bearer token" } }),
      "empresa",
    );
    expect(context).toBeNull();
    expect(fetchImpl).not.toHaveBeenCalled();
  });
  it("rejects missing node configuration before transport", async () => {
    const fetchImpl = vi.fn();
    const runtime = createLeadDataRuntime({ env: {}, fetchImpl });
    await expect(
      runtime.provider("overview", undefined, undefined, {
        tenantId: "t",
        empresaId: "e",
        ownerCLevel: true,
      }),
    ).rejects.toThrow("not_configured");
    expect(fetchImpl).not.toHaveBeenCalled();
  });

  it("has a pure, fail-closed deployment gate before session resolution", () => {
    expect(isLeadDataNodeRuntimeConfigured({})).toBe(false);
    expect(
      isLeadDataNodeRuntimeConfigured({
        SUPABASE_URL: "https://supabase.test",
        SUPABASE_PUBLISHABLE_KEY: "public",
        LEAD_DATA_NODE_PRIVATE_URL: "https://node.internal",
        LEAD_DATA_NODE_ALLOWED_HOSTS: "node.internal",
        LEAD_DATA_S2S_KEY_ID: "eva-key-1",
        LEAD_DATA_S2S_SECRET: "x".repeat(32),
      }),
    ).toBe(true);
    expect(LEAD_DATA_ADAPTER_SCHEMA_VERSION).toBe(1);
  });

  it("requires an explicit read-only runtime activation in addition to credentials", () => {
    const configured = {
      SUPABASE_URL: "https://supabase.test",
      SUPABASE_PUBLISHABLE_KEY: "public",
      LEAD_DATA_NODE_PRIVATE_URL: "https://node.internal",
      LEAD_DATA_NODE_ALLOWED_HOSTS: "node.internal",
      LEAD_DATA_S2S_KEY_ID: "eva-key-1",
      LEAD_DATA_S2S_SECRET: "x".repeat(32),
      LEAD_DATA_SOURCE_MODE: "NODE_PRIMARY",
    };
    expect(isLeadDataNodeRuntimeEnabled(configured)).toBe(false);
    expect(
      isLeadDataNodeRuntimeEnabled({ ...configured, LEAD_DATA_NODE_READ_ONLY_ENABLED: "true" }),
    ).toBe(true);
    expect(
      isLeadDataNodeRuntimeEnabled({ ...configured, LEAD_DATA_NODE_READ_ONLY_ENABLED: "TRUE" }),
    ).toBe(false);
  });

  it("signs a tenant-bound, versioned read-only request", async () => {
    const fetchImpl = vi.fn(
      async () =>
        new Response(
          JSON.stringify({
            externalEffects: false,
            data: {
              dataMode: "NODE_PRIMARY",
              sourceLabel: "private clone",
              freshness: "FRESH",
              observedAt: "2026-08-31T12:00:00.000Z",
              metrics: [],
              geography: [],
              markets: [],
              ifood: [],
              quality: [],
            },
          }),
          { status: 200 },
        ),
    );
    const runtime = createLeadDataRuntime({
      env: {
        LEAD_DATA_NODE_PRIVATE_URL: "https://node.internal",
        LEAD_DATA_NODE_ALLOWED_HOSTS: "node.internal",
        LEAD_DATA_S2S_KEY_ID: "eva-key-1",
        LEAD_DATA_S2S_SECRET: "x".repeat(32),
      },
      fetchImpl,
    });
    await runtime.provider("overview", undefined, undefined, {
      tenantId: "11111111-1111-4111-8111-111111111111",
      empresaId: "11111111-1111-4111-8111-111111111111",
      ownerCLevel: true,
    });
    const [, init] = fetchImpl.mock.calls[0] as [URL, RequestInit];
    expect(JSON.parse(String(init.body))).toMatchObject({
      schemaVersion: LEAD_DATA_ADAPTER_SCHEMA_VERSION,
      tenantId: "11111111-1111-4111-8111-111111111111",
      empresaId: "11111111-1111-4111-8111-111111111111",
      externalEffects: false,
    });
  });

  it("rejects a configured Node host unless it is explicitly allowlisted", async () => {
    const fetchImpl = vi.fn();
    const runtime = createLeadDataRuntime({
      env: {
        LEAD_DATA_NODE_PRIVATE_URL: "https://unexpected.internal",
        LEAD_DATA_S2S_SECRET: "x".repeat(32),
        LEAD_DATA_S2S_KEY_ID: "eva",
      },
      fetchImpl,
    });
    await expect(
      runtime.provider("overview", undefined, undefined, {
        tenantId: "t",
        empresaId: "e",
        ownerCLevel: true,
      }),
    ).rejects.toThrow("not_configured");
    expect(fetchImpl).not.toHaveBeenCalled();
  });

  it("bounds the same-origin request before resolving context", async () => {
    const resolveContext = vi.fn();
    const response = await createLeadVaultGatewayResponse(
      new Request("https://crm.test/api/lead-data/v1/query", {
        method: "POST",
        headers: { authorization: "Bearer token", "content-length": "12001" },
        body: JSON.stringify({}),
      }),
      { resolveContext, provider: vi.fn(), sourceMode: "NODE_PRIMARY" },
    );
    expect(response.status).toBe(413);
    expect(response.headers.get("cache-control")).toContain("no-store");
    expect(resolveContext).not.toHaveBeenCalled();
  });

  it("rejects unknown filters before resolving tenant context", async () => {
    const resolveContext = vi.fn();
    const response = await createLeadVaultGatewayResponse(
      new Request("https://crm.test/api/lead-data/v1/query", {
        method: "POST",
        headers: { authorization: "Bearer token" },
        body: JSON.stringify({
          empresaId: "11111111-1111-4111-8111-111111111111",
          operation: "segment.preview",
          filters: { arbitrarySqlLikeField: "blocked" },
        }),
      }),
      { resolveContext, provider: vi.fn(), sourceMode: "NODE_PRIMARY" },
    );
    expect(response.status).toBe(400);
    expect(resolveContext).not.toHaveBeenCalled();
  });

  it("fails closed when runtime context transport is unavailable", async () => {
    const runtime = createLeadDataRuntime({
      env: { SUPABASE_URL: "https://supabase.test", SUPABASE_PUBLISHABLE_KEY: "public" },
      fetchImpl: vi.fn(async () => {
        throw new Error("offline");
      }),
    });
    await expect(
      runtime.resolveContext(
        new Request("https://crm.test", { headers: { authorization: "Bearer token" } }),
        "11111111-1111-4111-8111-111111111111",
      ),
    ).resolves.toBeNull();
  });
});
