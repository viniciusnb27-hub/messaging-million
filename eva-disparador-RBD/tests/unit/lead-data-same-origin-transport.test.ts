import { describe, expect, it, vi } from "vitest";
import {
  LeadDataGatewayError,
  createSameOriginLeadDataTransport,
} from "@/lib/eva/lead-vault/same-origin-transport";

describe("Lead Data same-origin transport", () => {
  it("posts only the allowlisted query envelope to EVA's gateway", async () => {
    const fetchImpl = vi.fn(
      async () =>
        new Response(JSON.stringify({ data: { ok: true }, meta: { externalEffects: false } }), {
          status: 200,
        }),
    );
    const transport = createSameOriginLeadDataTransport({ accessToken: "token", fetchImpl });
    await expect(
      transport({
        empresaId: "11111111-1111-4111-8111-111111111111",
        operation: "overview",
      }),
    ).resolves.toEqual({ ok: true });
    expect(fetchImpl).toHaveBeenCalledWith(
      "/api/lead-data/v1/query",
      expect.objectContaining({
        method: "POST",
        credentials: "same-origin",
        headers: expect.objectContaining({ authorization: "Bearer token" }),
      }),
    );
  });

  it("does not call the gateway without a session token", async () => {
    const fetchImpl = vi.fn();
    const transport = createSameOriginLeadDataTransport({ fetchImpl });
    await expect(
      transport({ empresaId: "11111111-1111-4111-8111-111111111111", operation: "overview" }),
    ).rejects.toMatchObject({
      status: 401,
      code: "LEAD_DATA_CONTEXT_REQUIRED",
    } satisfies Partial<LeadDataGatewayError>);
    expect(fetchImpl).not.toHaveBeenCalled();
  });
});
