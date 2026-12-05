import { describe, expect, it, vi } from "vitest";

import mcp from "../../src/lib/mcp";
import {
  invokeTrustedData,
  TRUSTED_DATA_MCP_CAPABILITIES,
} from "../../src/lib/mcp/tools/trusted-data";

describe("Trusted Data MCP Control Plane", () => {
  it("exposes the five canonical Trusted Data tools through the authenticated Control Plane", () => {
    const toolNames = (mcp as { tools: Array<{ name: string }> }).tools.map((tool) => tool.name);
    expect(toolNames).toEqual(
      expect.arrayContaining([
        "lookup_company",
        "lookup_postal_code",
        "get_business_calendar",
        "lookup_bank",
        "get_economic_context",
      ]),
    );
    expect(Object.keys(TRUSTED_DATA_MCP_CAPABILITIES)).not.toContain("brasilapi");
  });

  it("routes company lookup to the Trusted Data gateway with Yatta authority contract", async () => {
    const fetchImpl = vi.fn<typeof fetch>().mockResolvedValue(
      new Response(
        JSON.stringify({
          data: { cnpj: "123" },
          metadata: { authority: "YATTA_COFRE_CNPJ", evidence_id: "e-1" },
        }),
        { status: 200 },
      ),
    );
    const result = await invokeTrustedData(
      "lookup_company",
      {
        tenant_id: "tenant-a",
        actor_id: "actor-a",
        input: { cnpj: "123" },
        trace_id: "trace-1234",
      },
      { env: { SUPABASE_URL: "https://supabase.example" }, fetchImpl },
    );
    expect(result).toMatchObject({
      capability: "company.cnpj.lookup",
      tenant_id: "tenant-a",
      actor_id: "actor-a",
      provenance: { authority: "YATTA_COFRE_CNPJ", evidence_id: "e-1" },
    });
    expect(fetchImpl).toHaveBeenCalledWith(
      "https://supabase.example/functions/v1/eva-public-data",
      expect.objectContaining({ method: "POST" }),
    );
    const request = fetchImpl.mock.calls[0]?.[1] as RequestInit;
    expect(JSON.parse(String(request.body))).toMatchObject({
      empresa_id: "tenant-a",
      capability: "company.cnpj.lookup",
      input: { cnpj: "123" },
      trace_id: "trace-1234",
      mode: "LIVE_READ",
    });
  });

  it("never accepts a provider URL or performs a browser provider call", async () => {
    const fetchImpl = vi
      .fn<typeof fetch>()
      .mockResolvedValue(new Response(JSON.stringify({ data: [], metadata: {} }), { status: 200 }));
    await expect(
      invokeTrustedData(
        "lookup_postal_code",
        {
          tenant_id: "tenant-a",
          actor_id: "actor-a",
          input: { cep: "01001000", url: "https://brasilapi.com.br/api/cep/v2/01001000" },
        },
        { env: { EVA_TRUSTED_DATA_GATEWAY_URL: "https://trusted.example/gateway" }, fetchImpl },
      ),
    ).rejects.toThrow("provider_address_not_allowed");
    expect(fetchImpl).not.toHaveBeenCalled();
  });

  it("does not allow a mismatched/provider-specific capability", async () => {
    expect(TRUSTED_DATA_MCP_CAPABILITIES).not.toHaveProperty("brasilapi_lookup");
    expect(TRUSTED_DATA_MCP_CAPABILITIES.lookup_company).toBe("company.cnpj.lookup");
  });
});
