import { afterAll, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";
import { z } from "zod";

const m = vi.hoisted(() => ({
  handler: null as null | ((request: Request) => Promise<Response>),
  rpc: vi.fn(),
  issue: vi.fn(),
}));

vi.mock("../../supabase/functions/_shared/asaas-webhook-auth.ts", () => ({
  resolveSingleProductionAsaasConnection: () => ({ accountRef: "account" }),
}));
vi.mock("../../supabase/functions/_shared/finance-sale-checkout.ts", () => ({
  issueAsaasSaleCheckout: m.issue,
  reconcileAsaasSaleCheckout: vi.fn(),
  isAsaasCheckoutExternalEffectPossible: () => false,
}));
vi.mock("../../supabase/functions/_shared/finance-sale-checkout-command.ts", () => ({
  isCheckoutEffectsEnabled: () => true,
}));
vi.mock("../../supabase/functions/_shared/request-security.ts", () => ({
  z,
  HttpError: class extends Error {
    constructor(
      readonly status: number,
      readonly code: string,
      message: string,
    ) {
      super(message);
    }
  },
  handlePreflight: () => null,
  requirePost: () => undefined,
  requireUser: async () => ({ id: "11111111-1111-4111-8111-111111111111" }),
  readValidatedJson: async (request: Request, schema: z.ZodType) =>
    schema.parse(await request.json()),
  createServiceClient: () => ({
    // Conta padrão (MobiMedical): o checkout confere antes da chave; aqui a empresa é a dona.
    rpc: (...args: [string, Record<string, unknown>?]) =>
      args[0] === "eva_billing_default_account_allowed"
        ? Promise.resolve({ data: { allowed: true }, error: null })
        : m.rpc(...args),
  }),
  jsonResponse: (_: Request, status: number, body: unknown) => Response.json(body, { status }),
  errorResponse: (_: Request, error: { status?: number; code?: string }) =>
    Response.json({ error: error.code }, { status: error.status ?? 500 }),
}));

beforeAll(async () => {
  vi.stubGlobal("Deno", {
    serve: (handler: typeof m.handler) => {
      m.handler = handler;
    },
    env: { toObject: () => ({}) },
  });
  await import("../../supabase/functions/eva-finance-sale-checkout/index.ts");
});
afterAll(() => vi.unstubAllGlobals());
beforeEach(() => {
  vi.clearAllMocks();
  m.issue.mockResolvedValue({
    customerId: "customer",
    paymentId: "payment",
    checkoutUrl: "https://www.asaas.com/i/payment",
    amountCents: 3990,
    currency: "BRL",
    externalReference: "ref",
  });
  m.rpc.mockImplementation(async (name: string) => {
    if (name === "eva_finance_accepted_sale_checkout_claim")
      return {
        data: { outcome: "claimed", intentId: "22222222-2222-4222-8222-222222222222" },
        error: null,
      };
    if (name === "eva_finance_accepted_sale_checkout_authorization_context")
      return { data: { productCode: "MOBIMEDICAL" }, error: null };
    if (name === "eva_finance_asaas_runtime_secret") return { data: "token", error: null };
    if (name === "eva_finance_accepted_sale_checkout_context")
      return {
        data: {
          intentId: "22222222-2222-4222-8222-222222222222",
          externalReference: "ref",
          amountCents: 3990,
          dueDate: "2026-09-09",
          currency: "BRL",
          customer: { legalName: "Pessoa", document: "12345678901", phone: "11999999999" },
        },
        error: null,
      };
    if (name === "eva_finance_accepted_sale_checkout_finish")
      return { data: null, error: { message: "write failed" } };
    return { data: null, error: null };
  });
});

describe("checkout finish durability", () => {
  it("marks UNKNOWN when finish fails after a provider receipt", async () => {
    const response = await m.handler!(
      new Request("https://eva.invalid/checkout", {
        method: "POST",
        body: JSON.stringify({
          action: "issue",
          empresa_id: "33333333-3333-4333-8333-333333333333",
          contract_id: "44444444-4444-4444-8444-444444444444",
          installment_id: "55555555-5555-4555-8555-555555555555",
          idempotency_key: "key",
          acknowledge_external_effect: true,
          reason: "test",
        }),
      }),
    );
    expect(response.status).toBe(202);
    expect(m.rpc).toHaveBeenCalledWith(
      "eva_finance_accepted_sale_checkout_unknown",
      expect.objectContaining({ p_error_code: "provider_outcome_unknown" }),
    );
    expect(
      m.rpc.mock.calls.some(
        ([name]) => name === "eva_finance_accepted_sale_checkout_failed_before_dispatch",
      ),
    ).toBe(false);
  });
});
