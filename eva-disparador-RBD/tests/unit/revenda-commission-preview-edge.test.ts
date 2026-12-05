import { beforeEach, describe, expect, it, vi } from "vitest";

const mock = vi.hoisted(() => ({
  requireUser: vi.fn(),
  createUserClient: vi.fn(),
  rpc: vi.fn(),
}));

vi.mock("../../supabase/functions/_shared/request-security.ts", async () => {
  const { z } = await import("zod");
  class TestHttpError extends Error {
    constructor(
      readonly status: number,
      readonly code: string,
      message: string,
    ) {
      super(message);
    }
  }
  return {
    z,
    HttpError: TestHttpError,
    requireUser: mock.requireUser,
    createUserClient: mock.createUserClient,
    handlePreflight: () => null,
    requirePost: (request: Request) => {
      if (request.method !== "POST")
        throw new TestHttpError(405, "method_not_allowed", "POST required");
    },
    readValidatedJson: async (
      request: Request,
      schema: { parseAsync(value: unknown): Promise<unknown> },
    ) => {
      try {
        return await schema.parseAsync(await request.json());
      } catch {
        throw new TestHttpError(400, "invalid_payload", "Payload inválido.");
      }
    },
    jsonResponse: (_request: Request, status: number, body: unknown) =>
      new Response(JSON.stringify(body), {
        status,
        headers: { "Content-Type": "application/json" },
      }),
    errorResponse: (_request: Request, error: unknown) => {
      const status = error instanceof TestHttpError ? error.status : 500;
      return new Response(JSON.stringify({ error: { message: "failed" } }), { status });
    },
  };
});

import { handleCommissionPreview } from "../../supabase/functions/eva-revenda-commission-preview/index.ts";

const empresaId = "11111111-1111-4111-8111-111111111111";
const businessUnitId = "22222222-2222-4222-8222-222222222222";
const sellerId = "33333333-3333-4333-8333-333333333333";

function request(body: unknown, headers: Record<string, string> = {}) {
  return new Request("https://eva.test/eva-revenda-commission-preview", {
    method: "POST",
    headers: { "Content-Type": "application/json", ...headers },
    body: JSON.stringify(body),
  });
}

function source(
  overrides: Partial<{
    id: string;
    sellerUserId: string;
    firstPaymentAt: string;
    contractAmountCents: number;
    billingMode: "monthly" | "annual_upfront";
  }> = {},
) {
  return {
    id: "contract-1",
    sellerUserId: sellerId,
    firstPaymentAt: "2026-10-01T10:00:00Z",
    contractAmountCents: 800_000,
    billingMode: "monthly" as const,
    ...overrides,
  };
}

function setupRpc(data: unknown, error: unknown = null) {
  mock.rpc.mockResolvedValue({ data, error });
  mock.createUserClient.mockReturnValue({ rpc: mock.rpc });
}

describe("MobiMedical reseller commission preview Edge Function", () => {
  beforeEach(() => {
    vi.clearAllMocks();
    mock.requireUser.mockResolvedValue({ id: "44444444-4444-4444-8444-444444444444" });
    setupRpc({ businessUnitId, periodMonth: "2026-10-01", contracts: [] });
  });

  it("uses the authenticated source RPC and calculates monthly and annual installments", async () => {
    setupRpc({
      businessUnitId,
      periodMonth: "2026-10-01",
      contracts: [
        source({ id: "monthly-a", contractAmountCents: 800_000 }),
        source({
          id: "annual-b",
          firstPaymentAt: "2026-10-02T10:00:00Z",
          contractAmountCents: 600_000,
          billingMode: "annual_upfront",
        }),
      ],
    });

    const response = await handleCommissionPreview(
      request({
        empresa_id: empresaId,
        business_unit_id: businessUnitId,
        period_month: "2026-10-01",
      }),
    );
    const body = await response.json();

    expect(response.status).toBe(200);
    expect(mock.requireUser).toHaveBeenCalledOnce();
    expect(mock.createUserClient).toHaveBeenCalledOnce();
    expect(mock.rpc).toHaveBeenCalledWith("eva_revenda_commission_sources", {
      p_empresa_id: empresaId,
      p_business_unit_id: businessUnitId,
      p_period_month: "2026-10-01",
    });
    expect(body).toMatchObject({
      businessUnitId,
      periodMonth: "2026-10-01",
      mode: "preview",
      externalEffects: false,
      sellers: [
        {
          sellerUserId: sellerId,
          monthlyProductionCents: 850_000,
          excessCents: 350_000,
          totalCommissionCents: 175_000,
          contracts: [
            {
              id: "monthly-a",
              productionCents: 800_000,
              excessCents: 300_000,
              commissionCents: 150_000,
              installmentAmountsCents: [50_000, 50_000, 50_000],
            },
            {
              id: "annual-b",
              productionCents: 50_000,
              excessCents: 50_000,
              commissionCents: 25_000,
              installmentAmountsCents: [25_000],
            },
          ],
        },
      ],
    });
  });

  it("does not accept client-provided seller, contract amount, plan, or commission data", async () => {
    const response = await handleCommissionPreview(
      request({
        empresa_id: empresaId,
        sellerUserId: sellerId,
        contractAmountCents: 800_000,
        billingMode: "monthly",
        commissionRateBps: 9_999,
      }),
    );

    expect(response.status).toBe(400);
    expect(mock.rpc).not.toHaveBeenCalled();
  });

  it("fails closed when the authenticated RPC denies source access", async () => {
    setupRpc(null, { code: "42501" });
    const response = await handleCommissionPreview(request({ empresa_id: empresaId }));

    expect(response.status).toBe(403);
    expect(mock.rpc).toHaveBeenCalledOnce();
  });

  it("reports source-service failures as unavailable rather than as authorization denials", async () => {
    setupRpc(null, { code: "42883" });
    const response = await handleCommissionPreview(request({ empresa_id: empresaId }));

    expect(response.status).toBe(503);
  });

  it("requires a verified user before creating the user-scoped client", async () => {
    const { HttpError } = await import("../../supabase/functions/_shared/request-security.ts");
    mock.requireUser.mockRejectedValue(new HttpError(401, "unauthorized", "Unauthorized"));
    const response = await handleCommissionPreview(request({ empresa_id: empresaId }));

    expect(response.status).toBe(401);
    expect(mock.createUserClient).not.toHaveBeenCalled();
    expect(mock.rpc).not.toHaveBeenCalled();
  });

  it("rejects malformed month scopes and malformed RPC source rows", async () => {
    const invalidMonth = await handleCommissionPreview(
      request({ empresa_id: empresaId, period_month: "2026-13-01" }),
    );
    expect(invalidMonth.status).toBe(400);
    expect(mock.rpc).not.toHaveBeenCalled();

    setupRpc({
      businessUnitId,
      periodMonth: "2026-10-01",
      contracts: [source({ contractAmountCents: Number.MAX_SAFE_INTEGER + 1 })],
    });
    const invalidSource = await handleCommissionPreview(request({ empresa_id: empresaId }));
    expect(invalidSource.status).toBe(502);
  });
});
