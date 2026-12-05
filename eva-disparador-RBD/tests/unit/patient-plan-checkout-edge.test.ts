import { beforeAll, beforeEach, describe, expect, it, vi } from "vitest";
import { z } from "zod";
type Handler = (request: Request) => Promise<Response>;
const m = vi.hoisted(() => ({
  handler: null as Handler | null,
  env: {} as Record<string, string>,
  user: vi.fn(),
  userRpc: vi.fn(),
  serviceRpc: vi.fn(),
  issue: vi.fn(),
  reconcile: vi.fn(),
  overdueFlag: vi.fn(),
  pix: vi.fn(),
  log: vi.fn(),
  effect: vi.fn(),
  enabled: vi.fn(),
  connection: vi.fn(),
  runTask: vi.fn(),
}));
vi.mock("../../supabase/functions/_shared/finance-contract-provider.ts", () => ({
  runContractChargeTask: m.runTask,
}));
vi.mock("../../supabase/functions/_shared/request-security.ts", () => ({
  HttpError: class extends Error {
    constructor(
      readonly status: number,
      readonly code: string,
      message: string,
    ) {
      super(message);
    }
  },
  createServiceClient: () => ({
    // Conta padrão (MobiMedical): o checkout confere antes da chave; aqui a empresa é a dona.
    rpc: (...args: [string, Record<string, unknown>?]) =>
      args[0] === "eva_billing_default_account_allowed"
        ? Promise.resolve({ data: { allowed: true }, error: null })
        : args[0] === "eva_patient_plan_checkout_overdue_enabled"
          ? m.overdueFlag()
          : m.serviceRpc(...args),
  }),
  createUserClient: () => ({ rpc: m.userRpc }),
  handlePreflight: () => null,
  requirePost: () => undefined,
  requireUser: m.user,
  readValidatedJson: async (
    r: Request,
    s: { safeParse: (v: unknown) => { success: boolean; data?: unknown } },
  ) => {
    const parsed = s.safeParse(await r.json());
    if (!parsed.success)
      throw Object.assign(new Error("invalid"), { status: 400, code: "invalid_request" });
    return parsed.data;
  },
  jsonResponse: (_: Request, status: number, body: unknown) => Response.json(body, { status }),
  logEvent: m.log,
  errorResponse: (_: Request, e: { status?: number; code?: string }) =>
    Response.json({ ok: false, error: e.code ?? "internal_error" }, { status: e.status ?? 500 }),
  z,
}));
vi.mock("../../supabase/functions/_shared/finance-sale-checkout-command.ts", () => ({
  isCheckoutEffectsEnabled: m.enabled,
}));
vi.mock("../../supabase/functions/_shared/asaas-webhook-auth.ts", () => ({
  resolveSingleProductionAsaasConnection: m.connection,
}));
vi.mock("../../supabase/functions/_shared/finance-patient-subscription.ts", () => ({
  issueAsaasPatientSubscription: m.issue,
  reconcileAsaasPatientSubscription: m.reconcile,
  readAsaasPaymentPixQrCode: m.pix,
  isAsaasPatientSubscriptionExternalEffectPossible: m.effect,
}));
const input = {
  plan_code: "INDIVIDUAL",
  dependent_cpfs: [],
  idempotency_key: "44444444-4444-4444-8444-444444444444",
};
const actorId = "11111111-1111-4111-8111-111111111111";
const nativeSessionId = "22222222-2222-4222-8222-222222222222";
const nativeProof = "a".repeat(64);
const claimsToken = `e30.${btoa(
  JSON.stringify({
    sub: actorId,
    session_id: nativeSessionId,
  }),
).replace(/=/g, "")}.signature`;
beforeAll(async () => {
  vi.stubGlobal("Deno", {
    env: { get: (k: string) => m.env[k], toObject: () => m.env },
    serve: (h: Handler) => {
      m.handler = h;
    },
  });
  await import("../../supabase/functions/eva-patient-plan-checkout/index.ts");
  // The Edge imports the contract provider runner too: a slower first transform under load.
}, 60_000);
beforeEach(() => {
  vi.clearAllMocks();
  m.user.mockResolvedValue({ id: actorId });
  m.userRpc.mockResolvedValue({
    data: {
      empresaId: "11111111-1111-4111-8111-111111111111",
      contractId: "c",
      installmentId: "i",
      productCode: "MOBIMEDICAL",
      benefitActivated: false,
    },
    error: null,
  });
  m.enabled.mockReturnValue(false);
  m.reconcile.mockReset();
  m.overdueFlag.mockReset();
  m.overdueFlag.mockResolvedValue({ data: false, error: null });
  m.pix.mockReset();
  m.effect.mockReset();
  m.effect.mockReturnValue(true);
});
const call = (body: unknown = input, headers: { token?: string; proof?: string } = {}) =>
  m.handler!(
    new Request("https://unit.invalid", {
      method: "POST",
      headers: {
        authorization: `Bearer ${headers.token ?? claimsToken}`,
        "x-eva-patient-proof": headers.proof ?? nativeProof,
      },
      body: JSON.stringify(body),
    }),
  );
describe("patient plan checkout edge", () => {
  describe("annual plan (20261024270600)", () => {
    const contractId = "55555555-5555-4555-8555-555555555555";
    const requested = {
      requested: true,
      annualId: "88888888-8888-4888-8888-888888888888",
      empresaId: "11111111-1111-4111-8111-111111111111",
      totalCents: 57504,
      externalEffects: false,
    };
    it("renews as annual on the holder contract; no PIX while the permit is off", async () => {
      m.userRpc.mockResolvedValue({ data: requested, error: null });
      const r = await call({
        annual_contract_id: contractId,
        plan_code: "DUAL",
        expected_total_cents: 57504,
        idempotency_key: "66666666-6666-4666-8666-666666666666",
      });
      expect(r.status).toBe(200);
      expect(await r.json()).toMatchObject({
        status: "DRAFT_PREPARED",
        annualId: requested.annualId,
        totalCents: 57504,
      });
      expect(m.userRpc).toHaveBeenCalledWith("eva_patient_plan_annual_request", {
        p_contract_id: contractId,
        p_plan_code: "DUAL",
        p_expected_total_cents: 57504,
        p_idempotency_key: "66666666-6666-4666-8666-666666666666",
      });
      expect(m.serviceRpc).not.toHaveBeenCalled();
    });
    it("buys as annual: prepares the draft, then the annual PIX instead of the monthly subscription", async () => {
      m.userRpc.mockImplementation(async (name: string) =>
        name === "eva_patient_plan_prepare"
          ? {
              data: {
                empresaId: requested.empresaId,
                contractId,
                installmentId: "i",
                productCode: "MOBIMEDICAL",
                benefitActivated: false,
              },
              error: null,
            }
          : { data: requested, error: null },
      );
      m.enabled.mockReturnValue(true);
      m.connection.mockReturnValue({ empresaId: requested.empresaId, accountRef: "acct" });
      m.serviceRpc.mockImplementation(async (name: string) =>
        name === "eva_finance_asaas_runtime_secret"
          ? { data: "token", error: null }
          : name === "eva_patient_plan_annual_charge_claim"
            ? {
                data: {
                  status: "CREATED",
                  paymentUrl: "https://www.asaas.com/i/annual",
                  paymentId: "pay_annual",
                },
                error: null,
              }
            : { data: null, error: { message: "unexpected" } },
      );
      m.pix.mockResolvedValue(null);
      const r = await call({
        ...input,
        plan_code: "DUAL",
        billing: "ANNUAL",
        expected_total_cents: 57504,
      });
      expect(r.status).toBe(200);
      expect(await r.json()).toMatchObject({
        status: "CREATED",
        paymentUrl: "https://www.asaas.com/i/annual",
      });
      expect(m.userRpc).toHaveBeenNthCalledWith(1, "eva_patient_plan_prepare", {
        p_input: { plan_code: "DUAL", dependent_cpfs: [], idempotency_key: input.idempotency_key },
      });
      expect(m.userRpc).toHaveBeenNthCalledWith(2, "eva_patient_plan_annual_request", {
        p_contract_id: contractId,
        p_plan_code: "DUAL",
        p_expected_total_cents: 57504,
        p_idempotency_key: input.idempotency_key,
      });
      expect(m.serviceRpc).not.toHaveBeenCalledWith(
        "eva_patient_plan_subscription_command",
        expect.anything(),
      );
      expect(m.issue).not.toHaveBeenCalled();
    });
    it("refuses an annual company plan or an annual without the shown value", async () => {
      expect((await call({ ...input, billing: "ANNUAL" })).status).toBe(400);
      expect(
        (
          await call({
            ...input,
            plan_code: "COMPANY_1",
            company: { cnpj: "11222333000181", name: "Empresa Teste" },
            billing: "ANNUAL",
            expected_total_cents: 1,
          })
        ).status,
      ).toBe(400);
      expect(m.userRpc).not.toHaveBeenCalled();
    });
  });
  describe("upgrade with a prorated value (20261024270500)", () => {
    const contractId = "55555555-5555-4555-8555-555555555555";
    const upgradeInput = {
      upgrade_contract_id: contractId,
      plan_code: "FAMILY",
      expected_prorata_cents: 1500,
      idempotency_key: "66666666-6666-4666-8666-666666666666",
    };
    const requested = {
      requested: true,
      upgradeId: "77777777-7777-4777-8777-777777777777",
      empresaId: "11111111-1111-4111-8111-111111111111",
      prorataCents: 1500,
      externalEffects: false,
    };
    it("records the request with the shown value; no PIX while the permit is off", async () => {
      m.userRpc.mockResolvedValue({ data: requested, error: null });
      const r = await call(upgradeInput);
      expect(r.status).toBe(200);
      expect(await r.json()).toMatchObject({
        status: "DRAFT_PREPARED",
        prorataCents: 1500,
        pix: null,
      });
      expect(m.userRpc).toHaveBeenCalledWith("eva_patient_plan_upgrade_request", {
        p_contract_id: contractId,
        p_plan_code: "FAMILY",
        p_expected_prorata_cents: 1500,
        p_idempotency_key: upgradeInput.idempotency_key,
      });
      expect(m.serviceRpc).not.toHaveBeenCalled();
    });
    it("passes the database refusal on", async () => {
      m.userRpc.mockResolvedValue({
        data: null,
        error: { message: "patient_plan_upgrade_quote_changed" },
      });
      const r = await call(upgradeInput);
      expect(r.status).toBe(409);
      expect((await r.json()).error).toBe("patient_plan_upgrade_quote_changed");
    });
    it("refuses a downgrade or a client-made price", async () => {
      expect((await call({ ...upgradeInput, plan_code: "INDIVIDUAL" })).status).toBe(400);
      expect((await call({ ...upgradeInput, amount_cents: 1 })).status).toBe(400);
      expect(m.userRpc).not.toHaveBeenCalled();
    });
    it("returns the PIX already issued, never a second POST", async () => {
      m.userRpc.mockResolvedValue({ data: requested, error: null });
      m.enabled.mockReturnValue(true);
      m.connection.mockReturnValue({ empresaId: requested.empresaId, accountRef: "acct" });
      m.serviceRpc.mockImplementation(async (name: string, args: Record<string, unknown>) => {
        if (name === "eva_finance_asaas_runtime_secret") return { data: "token", error: null };
        if (name === "eva_patient_plan_upgrade_charge_claim") {
          expect(args.p_actor_user_id).toBe(actorId);
          expect(args.p_input).toMatchObject({
            upgradeId: requested.upgradeId,
            accountRef: "acct",
            nativeSessionId,
            nativeProof,
          });
          return {
            data: {
              status: "CREATED",
              paymentUrl: "https://www.asaas.com/i/up",
              paymentId: "pay_up",
            },
            error: null,
          };
        }
        return { data: null, error: { message: "unexpected" } };
      });
      m.pix.mockResolvedValue(null);
      const r = await call(upgradeInput);
      expect(r.status).toBe(200);
      expect(await r.json()).toMatchObject({
        status: "CREATED",
        paymentUrl: "https://www.asaas.com/i/up",
      });
      expect(m.pix).toHaveBeenCalledWith({ token: "token", paymentId: "pay_up" });
      expect(m.issue).not.toHaveBeenCalled();
    });
    it("waits while another click holds the lease", async () => {
      m.userRpc.mockResolvedValue({ data: requested, error: null });
      m.enabled.mockReturnValue(true);
      m.connection.mockReturnValue({ empresaId: requested.empresaId, accountRef: "acct" });
      m.serviceRpc.mockImplementation(async (name: string) =>
        name === "eva_finance_asaas_runtime_secret"
          ? { data: "token", error: null }
          : { data: { status: "IN_PROGRESS" }, error: null },
      );
      const r = await call(upgradeInput);
      expect(r.status).toBe(202);
      expect((await r.json()).status).toBe("IN_PROGRESS");
    });
  });
  describe("PIX created but the read-only claim fails afterwards (prod 503, 2026-10-29)", () => {
    const empresaId = "11111111-1111-4111-8111-111111111111";
    const cases = [
      [
        "upgrade",
        "eva_patient_plan_upgrade_charge_claim",
        "eva_patient_plan_upgrade_request",
        {
          upgrade_contract_id: "55555555-5555-4555-8555-555555555555",
          plan_code: "FAMILY",
          expected_prorata_cents: 1677,
          idempotency_key: "66666666-6666-4666-8666-666666666666",
        },
        { upgradeId: "77777777-7777-4777-8777-777777777777", prorataCents: 1677 },
      ],
      [
        "annual",
        "eva_patient_plan_annual_charge_claim",
        "eva_patient_plan_annual_request",
        {
          annual_contract_id: "55555555-5555-4555-8555-555555555555",
          plan_code: "FAMILY",
          expected_total_cents: 9000,
          idempotency_key: "66666666-6666-4666-8666-666666666666",
        },
        { annualId: "88888888-8888-4888-8888-888888888888", totalCents: 9000 },
      ],
      [
        "consultation",
        "eva_clinic_paid_consultation_charge_claim",
        "eva_clinic_paid_consultation_request",
        {
          consultation_request_id: "99999999-9999-4999-8999-999999999999",
          expected_cents: 5000,
          idempotency_key: "66666666-6666-4666-8666-666666666666",
        },
        { consultationId: "99999999-9999-4999-8999-999999999999", amountCents: 5000 },
      ],
    ] as const;
    const arrange = (claimRpc: string, body: Record<string, unknown>, claims: unknown[]) => {
      m.userRpc.mockResolvedValue({ data: { empresaId, ...body }, error: null });
      m.enabled.mockReturnValue(true);
      m.connection.mockReturnValue({ empresaId, accountRef: "acct" });
      m.pix.mockResolvedValue(null);
      const queue = [...claims];
      m.serviceRpc.mockImplementation(async (name: string) =>
        name === "eva_finance_asaas_runtime_secret"
          ? { data: "token", error: null }
          : name === claimRpc
            ? (queue.shift() ?? { data: null, error: { message: "unexpected" } })
            : { data: null, error: { message: "unexpected" } },
      );
    };
    const dispatch = { data: { status: "DISPATCH", task: { taskId: "t" } }, error: null };
    const denied = {
      data: null,
      error: { code: "42501", message: "patient_plan_upgrade_access_denied" },
    };
    it.each(cases)(
      "%s: answers with the stored charge instead of 503",
      async (_kind, claimRpc, _request, input, body) => {
        arrange(claimRpc, body, [dispatch, denied]);
        m.runTask.mockResolvedValue({
          externalEffect: true,
          counts: { done: 1 },
          created: { paymentId: "pay_1", paymentUrl: "https://www.asaas.com/i/created" },
        });
        const r = await call(input);
        expect(r.status).toBe(200);
        expect(await r.json()).toMatchObject({
          status: "CREATED",
          paymentUrl: "https://www.asaas.com/i/created",
        });
        expect(m.pix).toHaveBeenCalledWith({ token: "token", paymentId: "pay_1" });
        expect(m.runTask).toHaveBeenCalledTimes(1);
      },
    );
    it("stays 503 when no charge was stored and the read fails", async () => {
      const [, claimRpc, , input, body] = cases[0];
      arrange(claimRpc, body, [dispatch, denied]);
      m.runTask.mockResolvedValue({ externalEffect: false, counts: { retry: 1 }, created: null });
      const r = await call(input);
      expect(r.status).toBe(503);
      expect((await r.json()).error).toBe("patient_plan_checkout_unavailable");
    });
  });
  it("resumes the own immutable contract without another provider call", async () => {
    m.userRpc.mockResolvedValue({
      data: {
        empresaId: "company",
        contractId: "c",
        installmentId: "i",
        productCode: "MOBIMEDICAL",
        benefitActivated: false,
        checkoutStatus: "CREATED",
        paymentUrl: "https://www.asaas.com/c/existing",
      },
      error: null,
    });
    const contractId = "44444444-4444-4444-8444-444444444444";
    const response = await call({ resume_contract_id: contractId });
    expect(response.status).toBe(200);
    expect((await response.json()).paymentUrl).toBe("https://www.asaas.com/c/existing");
    expect(m.userRpc).toHaveBeenCalledWith("eva_patient_plan_resume", {
      p_contract_id: contractId,
    });
    expect(m.issue).not.toHaveBeenCalled();
    expect(m.serviceRpc).not.toHaveBeenCalled();
  });
  it.each([
    ["patient_plan_existing_coverage", "patient_plan_existing_coverage"],
    ["patient_terms_acceptance_required", "patient_terms_acceptance_required"],
    // Anything that is not a stable business code stays neutral.
    ["permission denied for function eva_patient_plan_prepare", "patient_plan_not_available"],
  ])("passes the database refusal %s on as %s", async (message, code) => {
    m.userRpc.mockResolvedValue({ data: null, error: { message } });
    const response = await call();
    expect(response.status).toBe(409);
    expect((await response.json()).error).toBe(code);
    expect(m.issue).not.toHaveBeenCalled();
  });
  it("rejects caller-selected amount, actor and company", async () => {
    const r = await call({
      ...input,
      amount_cents: 1,
      actor_id: "other",
      empresa_id: "other",
      nativeSessionId,
      nativeProof,
    });
    expect(r.status).toBe(400);
    expect(m.userRpc).not.toHaveBeenCalled();
    expect(m.issue).not.toHaveBeenCalled();
  });
  it("requires a verified bearer subject, native session UUID, and server-forwarded proof", async () => {
    const mismatchToken = `e30.${btoa(
      JSON.stringify({ sub: "33333333-3333-4333-8333-333333333333", session_id: nativeSessionId }),
    ).replace(/=/g, "")}.signature`;
    const mismatched = await call(input, { token: mismatchToken });
    expect(mismatched.status).toBe(403);
    const missingProof = await call(input, { proof: "invalid" });
    expect(missingProof.status).toBe(403);
    expect(m.userRpc).not.toHaveBeenCalled();
    expect(m.serviceRpc).not.toHaveBeenCalled();
  });
  it("gate off never calls provider SDK", async () => {
    const r = await call();
    expect(r.status).toBe(200);
    expect((await r.json()).status).toBe("DRAFT_PREPARED");
    expect(m.issue).not.toHaveBeenCalled();
  });
  it("forwards an Empresa selection with its CNPJ to the database preparation", async () => {
    const company = { cnpj: "11222333000181", name: "Padaria Exemplo Ltda" };
    const r = await call({ ...input, plan_code: "COMPANY_1", dependent_cpfs: [], company });
    expect(r.status).toBe(200);
    expect(m.userRpc).toHaveBeenCalledWith("eva_patient_plan_prepare", {
      p_input: expect.objectContaining({ plan_code: "COMPANY_1", company }),
    });
  });
  it("forwards Familiar + 1/2 pessoas with up to 4 dependents to the database preparation", async () => {
    const cpfs = ["11111111111", "22222222222", "33333333333", "44444444444"];
    for (const [plan_code, dependent_cpfs] of [
      ["FAMILY_PLUS_1", cpfs.slice(0, 3)],
      ["FAMILY_PLUS_2", cpfs],
    ] as const) {
      m.userRpc.mockClear();
      const r = await call({ ...input, plan_code, dependent_cpfs: [...dependent_cpfs] });
      expect(r.status).toBe(200);
      expect(m.userRpc).toHaveBeenCalledWith("eva_patient_plan_prepare", {
        p_input: expect.objectContaining({ plan_code, dependent_cpfs }),
      });
    }
    m.userRpc.mockClear();
    const tooMany = await call({
      ...input,
      plan_code: "FAMILY_PLUS_2",
      dependent_cpfs: [...cpfs, "55555555555"],
    });
    expect(tooMany.status).toBe(400);
    expect(m.userRpc).not.toHaveBeenCalled();
  });
  it("forwards the mobile phone of each dependent to the database preparation", async () => {
    const dependent_cpfs = ["11144477735", "39053344705"];
    const dependent_phones = ["41992345678", "11987654321"];
    m.userRpc.mockClear();
    const r = await call({ ...input, plan_code: "FAMILY", dependent_cpfs, dependent_phones });
    expect(r.status).toBe(200);
    expect(m.userRpc).toHaveBeenCalledWith("eva_patient_plan_prepare", {
      p_input: expect.objectContaining({ plan_code: "FAMILY", dependent_cpfs, dependent_phones }),
    });
  });
  it("rejects a malformed phone list before RPC", async () => {
    m.userRpc.mockClear();
    for (const dependent_phones of ["41992345678", [41992345678], Array(5).fill("41992345678")]) {
      const r = await call({ ...input, dependent_phones });
      expect(r.status).toBe(400);
    }
    expect(m.userRpc).not.toHaveBeenCalled();
  });
  it("rejects Empresa without CNPJ and a CNPJ on a personal plan", async () => {
    const company = { cnpj: "11222333000181", name: "Padaria Exemplo Ltda" };
    expect((await call({ ...input, plan_code: "COMPANY_2" })).status).toBe(400);
    expect((await call({ ...input, company })).status).toBe(400);
    expect(
      (await call({ ...input, plan_code: "COMPANY_1", company: { ...company, cnpj: "1122" } }))
        .status,
    ).toBe(400);
    expect(m.userRpc).not.toHaveBeenCalled();
  });
  it("rejects malformed input before RPC", async () => {
    const r = await call({ ...input, dependent_cpfs: ["bad"] });
    expect(r.status).toBe(400);
    expect(m.userRpc).not.toHaveBeenCalled();
  });
  it("claim UNKNOWN never calls provider", async () => {
    m.enabled.mockReturnValue(true);
    m.connection.mockReturnValue({ accountRef: "a" });
    m.serviceRpc
      .mockResolvedValueOnce({ data: "token", error: null })
      .mockResolvedValueOnce({ data: { status: "UNKNOWN", intentId: "intent" }, error: null })
      .mockResolvedValueOnce({
        data: {
          status: "UNKNOWN",
          externalReference: "eva_patient_plan:contract-1:cycle-1",
          amountCents: 4990,
          dueDate: "2026-10-21",
          customer: { legalName: "Pessoa", document: "52998224725", phone: "11999999999" },
          subscriptionId: "sub_saved",
        },
        error: null,
      })
      .mockResolvedValueOnce({
        data: { status: "UNKNOWN", subscriptionId: "sub_saved", benefitActivated: false },
        error: null,
      });
    m.reconcile.mockResolvedValue({
      status: "UNKNOWN",
      subscriptionId: "sub_saved",
      customerId: "cus_saved",
      payment: null,
    });
    const r = await call();
    expect(r.status).toBe(202);
    expect(m.issue).not.toHaveBeenCalled();
    expect(m.reconcile).toHaveBeenCalledWith(
      expect.objectContaining({ subscriptionId: "sub_saved" }),
    );
    expect(m.serviceRpc).toHaveBeenLastCalledWith(
      "eva_patient_plan_subscription_command",
      expect.objectContaining({
        p_action: "reconcile",
        p_input: expect.objectContaining({
          subscriptionId: "sub_saved",
          firstPayment: null,
        }),
      }),
    );
    expect(m.serviceRpc).toHaveBeenLastCalledWith(
      "eva_patient_plan_subscription_command",
      expect.objectContaining({
        p_input: expect.objectContaining({
          nativeSessionId,
          nativeProof,
        }),
      }),
    );
  });
  it("overdue recovery flag on: reconciles keeping the id and accepting OVERDUE", async () => {
    m.overdueFlag.mockResolvedValue({ data: true, error: null });
    m.enabled.mockReturnValue(true);
    m.connection.mockReturnValue({ accountRef: "a" });
    m.serviceRpc
      .mockResolvedValueOnce({ data: "token", error: null })
      .mockResolvedValueOnce({ data: { status: "UNKNOWN", intentId: "intent" }, error: null })
      .mockResolvedValueOnce({
        data: {
          status: "UNKNOWN",
          externalReference: "eva_patient_plan:contract-1:cycle-1",
          amountCents: 4990,
          dueDate: "2026-10-21",
          customer: { legalName: "Pessoa", document: "52998224725", phone: "11999999999" },
          subscriptionId: "sub_saved",
        },
        error: null,
      })
      .mockResolvedValueOnce({
        data: { status: "UNKNOWN", subscriptionId: "sub_saved", benefitActivated: false },
        error: null,
      });
    m.reconcile.mockResolvedValue({
      status: "UNKNOWN",
      subscriptionId: "sub_saved",
      customerId: "cus_saved",
      payment: null,
    });
    await call();
    expect(m.reconcile).toHaveBeenCalledWith(
      expect.objectContaining({ subscriptionId: "sub_saved" }),
      expect.any(Function),
      { unissuableIsUnknown: true, overdueIsIssuable: true },
    );
  });
  it("overdue recovery flag read failure: reconciles exactly as today", async () => {
    m.overdueFlag.mockRejectedValue(new Error("flag read failed"));
    m.enabled.mockReturnValue(true);
    m.connection.mockReturnValue({ accountRef: "a" });
    m.serviceRpc
      .mockResolvedValueOnce({ data: "token", error: null })
      .mockResolvedValueOnce({ data: { status: "UNKNOWN", intentId: "intent" }, error: null })
      .mockResolvedValueOnce({
        data: {
          status: "UNKNOWN",
          externalReference: "eva_patient_plan:contract-1:cycle-1",
          amountCents: 4990,
          dueDate: "2026-10-21",
          customer: { legalName: "Pessoa", document: "52998224725", phone: "11999999999" },
          subscriptionId: "sub_saved",
        },
        error: null,
      })
      .mockResolvedValueOnce({
        data: { status: "UNKNOWN", subscriptionId: "sub_saved", benefitActivated: false },
        error: null,
      });
    m.reconcile.mockResolvedValue({
      status: "UNKNOWN",
      subscriptionId: "sub_saved",
      customerId: "cus_saved",
      payment: null,
    });
    await call();
    expect(m.reconcile).toHaveBeenCalledWith(
      expect.objectContaining({ subscriptionId: "sub_saved" }),
    );
  });
  it("claim IN_PROGRESS never calls provider", async () => {
    m.enabled.mockReturnValue(true);
    m.connection.mockReturnValue({ accountRef: "a" });
    m.serviceRpc
      .mockResolvedValueOnce({ data: "token", error: null })
      .mockResolvedValueOnce({ data: { status: "IN_PROGRESS" }, error: null });
    const r = await call();
    expect(r.status).toBe(202);
    expect(m.issue).not.toHaveBeenCalled();
  });
  it("replays an existing CREATED claim without issuing another charge", async () => {
    m.enabled.mockReturnValue(true);
    m.connection.mockReturnValue({ accountRef: "a" });
    m.serviceRpc.mockResolvedValueOnce({ data: "token", error: null }).mockResolvedValueOnce({
      data: { status: "CREATED", paymentUrl: "https://www.asaas.com/c/existing" },
      error: null,
    });
    const r = await call();
    expect(r.status).toBe(200);
    expect((await r.json()).paymentUrl).toBe("https://www.asaas.com/c/existing");
    expect(m.issue).not.toHaveBeenCalled();
    expect(m.serviceRpc).toHaveBeenCalledTimes(2);
  });
  it("finish failure records UNKNOWN and returns 202", async () => {
    m.enabled.mockReturnValue(true);
    m.connection.mockReturnValue({ accountRef: "a" });
    m.serviceRpc
      .mockResolvedValueOnce({ data: "token", error: null })
      .mockResolvedValueOnce({ data: { status: "CLAIMED", intentId: "intent" }, error: null })
      .mockResolvedValueOnce({
        data: {
          currency: "BRL",
          customer: { legalName: "A", document: "1", phone: "1" },
          externalReference: "e",
          amountCents: 3990,
          dueDate: "2026-01-01",
        },
        error: null,
      })
      .mockResolvedValueOnce({ data: { status: "CLAIMED" }, error: null })
      .mockResolvedValueOnce({ data: {}, error: null });
    m.issue.mockResolvedValue({
      status: "CREATED",
      subscriptionId: "sub_1",
      customerId: "c",
      payment: {
        paymentId: "p",
        invoiceUrl: "https://www.asaas.com/c/x",
        amountCents: 3990,
        dueDate: "2026-01-01",
        externalReference: "e",
        customerId: "c",
        subscriptionId: "sub_1",
      },
    });
    const r = await call();
    expect(r.status).toBe(202);
    expect((await r.json()).status).toBe("UNKNOWN");
    expect(m.issue).toHaveBeenCalledTimes(1);
    expect(m.serviceRpc).toHaveBeenLastCalledWith(
      "eva_patient_plan_subscription_command",
      expect.objectContaining({ p_action: "unknown" }),
    );
  });
  it("returns generic preparation error without leaking CPF", async () => {
    m.userRpc.mockResolvedValue({ data: null, error: new Error("cpf=52998224725") });
    const r = await call();
    expect(r.status).toBe(409);
    expect(JSON.stringify(await r.json())).not.toContain("52998224725");
    expect(m.issue).not.toHaveBeenCalled();
  });
  describe("PIX QR code", () => {
    const pix = {
      qrCodeBase64: "iVBORw0KGgo",
      copyPaste: "000201synthetic",
      expiresAt: "2026-10-30T23:59:59-03:00",
    };
    const invoiceUrl = "https://www.asaas.com/i/existing";
    const dispatch = {
      externalReference: "eva_sale:c:i",
      amountCents: 3990,
      dueDate: "2026-10-24",
      customer: { legalName: "Pessoa", document: "52998224725", phone: "11999999999" },
      subscriptionId: "sub_1",
      accountRef: "a",
    };
    const createdReceipt = {
      status: "CREATED",
      subscriptionId: "sub_1",
      customerId: "cus_1",
      payment: {
        paymentId: "pay_1",
        invoiceUrl,
        amountCents: 3990,
        dueDate: "2026-10-24",
        externalReference: "eva_sale:c:i",
        customerId: "cus_1",
        subscriptionId: "sub_1",
      },
    };
    const resumeCreated = () =>
      m.userRpc.mockResolvedValue({
        data: {
          empresaId: "company",
          contractId: "c",
          installmentId: "i",
          productCode: "MOBIMEDICAL",
          benefitActivated: false,
          checkoutStatus: "CREATED",
          paymentUrl: invoiceUrl,
        },
        error: null,
      });
    const resume = () => call({ resume_contract_id: "44444444-4444-4444-8444-444444444444" });

    it("returns the PIX of a newly issued first payment", async () => {
      m.enabled.mockReturnValue(true);
      m.connection.mockReturnValue({ accountRef: "a" });
      m.serviceRpc
        .mockResolvedValueOnce({ data: "token", error: null })
        .mockResolvedValueOnce({ data: { status: "CLAIMED", intentId: "intent" }, error: null })
        .mockResolvedValueOnce({ data: { ...dispatch, subscriptionId: null }, error: null })
        .mockResolvedValueOnce({
          data: { status: "CREATED", benefitActivated: false, paymentUrl: invoiceUrl },
          error: null,
        });
      m.issue.mockResolvedValue(createdReceipt);
      m.pix.mockResolvedValue(pix);
      const r = await call();
      expect(r.status).toBe(200);
      expect(await r.json()).toMatchObject({ status: "CREATED", paymentUrl: invoiceUrl, pix });
      expect(m.pix).toHaveBeenCalledWith({ token: "token", paymentId: "pay_1" });
    });

    it("a PIX read failure after the receipt never turns CREATED into UNKNOWN", async () => {
      m.enabled.mockReturnValue(true);
      m.connection.mockReturnValue({ accountRef: "a" });
      m.serviceRpc
        .mockResolvedValueOnce({ data: "token", error: null })
        .mockResolvedValueOnce({ data: { status: "CLAIMED", intentId: "intent" }, error: null })
        .mockResolvedValueOnce({ data: { ...dispatch, subscriptionId: null }, error: null })
        .mockResolvedValueOnce({
          data: { status: "CREATED", benefitActivated: false, paymentUrl: invoiceUrl },
          error: null,
        });
      m.issue.mockResolvedValue(createdReceipt);
      m.pix.mockRejectedValue(new Error("asaas down"));
      const r = await call();
      expect(r.status).toBe(200);
      expect(await r.json()).toMatchObject({ status: "CREATED", pix: null });
      expect(m.serviceRpc).not.toHaveBeenCalledWith(
        "eva_patient_plan_subscription_command",
        expect.objectContaining({ p_action: "unknown" }),
      );
    });

    it("resume of a CREATED checkout finds the payment read-only and returns its PIX", async () => {
      resumeCreated();
      m.enabled.mockReturnValue(true);
      m.connection.mockReturnValue({ accountRef: "a" });
      m.serviceRpc
        .mockResolvedValueOnce({ data: "token", error: null })
        .mockResolvedValueOnce({
          data: {
            status: "CREATED",
            intentId: "intent",
            subscriptionId: "sub_1",
            paymentUrl: invoiceUrl,
          },
          error: null,
        })
        .mockResolvedValueOnce({ data: dispatch, error: null });
      m.reconcile.mockResolvedValue(createdReceipt);
      m.pix.mockResolvedValue(pix);
      const r = await resume();
      expect(r.status).toBe(200);
      expect(await r.json()).toMatchObject({ status: "CREATED", paymentUrl: invoiceUrl, pix });
      expect(m.issue).not.toHaveBeenCalled();
      expect(m.reconcile).toHaveBeenCalledWith(
        expect.objectContaining({ token: "token", subscriptionId: "sub_1" }),
      );
      expect(m.pix).toHaveBeenCalledWith({ token: "token", paymentId: "pay_1" });
      // Only the caller's own claim/context, always with the native proof.
      for (const [name, args] of m.serviceRpc.mock.calls.slice(1)) {
        expect(name).toBe("eva_patient_plan_subscription_command");
        expect(args).toMatchObject({
          p_actor_user_id: actorId,
          p_input: expect.objectContaining({ nativeSessionId, nativeProof }),
        });
        expect(["claim", "context"]).toContain(args.p_action);
      }
    });

    it("never shows the PIX of a payment whose invoice is not this checkout", async () => {
      resumeCreated();
      m.enabled.mockReturnValue(true);
      m.connection.mockReturnValue({ accountRef: "a" });
      m.serviceRpc
        .mockResolvedValueOnce({ data: "token", error: null })
        .mockResolvedValueOnce({
          data: { status: "CREATED", intentId: "intent", subscriptionId: "sub_1" },
          error: null,
        })
        .mockResolvedValueOnce({ data: dispatch, error: null });
      m.reconcile.mockResolvedValue({
        ...createdReceipt,
        payment: { ...createdReceipt.payment, invoiceUrl: "https://www.asaas.com/i/other" },
      });
      const r = await resume();
      expect(r.status).toBe(200);
      expect(await r.json()).toMatchObject({ status: "CREATED", pix: null });
      expect(m.pix).not.toHaveBeenCalled();
    });

    it("gate off keeps the invoice link and reads nothing from Asaas", async () => {
      resumeCreated();
      const r = await resume();
      expect(await r.json()).toMatchObject({ paymentUrl: invoiceUrl, pix: null });
      expect(m.serviceRpc).not.toHaveBeenCalled();
      expect(m.pix).not.toHaveBeenCalled();
    });
  });
  describe("provider failure before any POST", () => {
    const refusal = () =>
      Object.assign(new Error("asaas_patient_subscription_unavailable"), {
        name: "AsaasPatientSubscriptionError",
        code: "unavailable",
        externalEffectPossible: false,
        diagnostic: { httpStatus: 401, path: "/customers" },
      });
    const claimAndContext = () => {
      m.enabled.mockReturnValue(true);
      m.connection.mockReturnValue({ accountRef: "a" });
      m.serviceRpc
        .mockResolvedValueOnce({ data: "token", error: null })
        .mockResolvedValueOnce({ data: { status: "CLAIMED", intentId: "intent" }, error: null })
        .mockResolvedValueOnce({
          data: {
            externalReference: "eva_sale:c:i",
            amountCents: 3990,
            dueDate: "2026-10-24",
            customer: { legalName: "Pessoa", document: "52998224725", phone: "11999999999" },
          },
          error: null,
        })
        .mockResolvedValueOnce({ data: { recorded: true }, error: null });
    };

    it("answers 409 with the business code and records FAILED", async () => {
      claimAndContext();
      m.effect.mockReturnValue(false);
      m.issue.mockRejectedValue(refusal());
      const r = await call();
      expect(r.status).toBe(409);
      expect((await r.json()).error).toBe("patient_plan_provider_unavailable");
      expect(m.serviceRpc).toHaveBeenLastCalledWith(
        "eva_patient_plan_subscription_command",
        expect.objectContaining({ p_action: "failed" }),
      );
    });

    it("logs only the code, HTTP status and path, never token or CPF", async () => {
      claimAndContext();
      m.effect.mockReturnValue(false);
      m.issue.mockRejectedValue(refusal());
      await call();
      expect(m.log).toHaveBeenCalledWith("patient_plan_checkout_provider_failure", {
        code: "asaas_patient_subscription_unavailable",
        provider_error_code: "unavailable",
        error_type: "AsaasPatientSubscriptionError",
        http_status: 401,
        provider_path: "/customers",
        external_effect_possible: false,
        reconciling: false,
      });
      const logged = JSON.stringify(m.log.mock.calls);
      expect(logged).not.toContain("token");
      expect(logged).not.toContain("52998224725");
      expect(logged).not.toContain("11999999999");
    });

    it("drops a path that is not a plain provider path", async () => {
      claimAndContext();
      m.effect.mockReturnValue(false);
      m.issue.mockRejectedValue(
        Object.assign(refusal(), { diagnostic: { path: "/customers?cpfCnpj=52998224725" } }),
      );
      await call();
      expect(m.log.mock.calls[0][1]).toMatchObject({ provider_path: null, http_status: null });
    });

    it("an unclassified failure keeps the generic 503", async () => {
      claimAndContext();
      m.effect.mockReturnValue(false);
      m.issue.mockRejectedValue(new Error("boom"));
      const r = await call();
      expect(r.status).toBe(503);
      expect(m.log.mock.calls[0][1]).toMatchObject({
        provider_error_code: null,
        error_type: "Error",
      });
    });
  });

  describe("F10: cartão recorrente pela fatura do Asaas (20261031236000)", () => {
    const cardFlow = (billingType: string) => {
      m.enabled.mockReturnValue(true);
      m.connection.mockReturnValue({ accountRef: "a" });
      m.serviceRpc
        .mockResolvedValueOnce({ data: "token", error: null })
        .mockResolvedValueOnce({ data: { status: "CLAIMED", intentId: "intent" }, error: null })
        .mockResolvedValueOnce({
          data: {
            externalReference: "eva_sale:c:i",
            amountCents: 3990,
            dueDate: "2026-10-24",
            billingType,
            customer: { legalName: "Pessoa", document: "52998224725", phone: "11999999999" },
          },
          error: null,
        })
        .mockResolvedValueOnce({
          data: {
            status: "CREATED",
            benefitActivated: false,
            paymentUrl: "https://www.asaas.com/i/card",
            subscriptionId: "sub",
          },
          error: null,
        });
      m.issue.mockResolvedValue({
        status: "CREATED",
        subscriptionId: "sub",
        customerId: "cus",
        payment: {
          paymentId: "pay",
          invoiceUrl: "https://www.asaas.com/i/card",
          amountCents: 3990,
          dueDate: "2026-10-24",
          externalReference: "eva_sale:c:i",
          customerId: "cus",
          subscriptionId: "sub",
        },
      });
    };

    it("pede o cartão no claim, cria a assinatura CREDIT_CARD e não lê PIX", async () => {
      cardFlow("CREDIT_CARD");
      const r = await call({ ...input, payment_method: "CREDIT_CARD" });
      expect(r.status).toBe(200);
      expect(await r.json()).toMatchObject({
        status: "CREATED",
        billingType: "CREDIT_CARD",
        paymentUrl: "https://www.asaas.com/i/card",
        pix: null,
      });
      expect(m.serviceRpc).toHaveBeenCalledWith(
        "eva_patient_plan_subscription_command",
        expect.objectContaining({
          p_action: "claim",
          p_input: expect.objectContaining({ billingType: "CREDIT_CARD" }),
        }),
      );
      expect(m.issue.mock.calls[0][0]).toMatchObject({ billingType: "CREDIT_CARD" });
      expect(m.serviceRpc).toHaveBeenCalledWith(
        "eva_patient_plan_subscription_command",
        expect.objectContaining({
          p_action: "finish",
          p_input: expect.objectContaining({ billingType: "CREDIT_CARD" }),
        }),
      );
      expect(m.pix).not.toHaveBeenCalled();
      // Nunca dados de cartão no pedido ao banco.
      expect(JSON.stringify(m.serviceRpc.mock.calls)).not.toMatch(/creditCard|cvv|expiry/i);
    });

    it("sem pedido de cartão o PIX segue como antes (sem o campo no adaptador)", async () => {
      cardFlow("PIX");
      m.pix.mockResolvedValue(null);
      const r = await call();
      expect(r.status).toBe(200);
      const body = await r.json();
      expect(body).not.toHaveProperty("billingType");
      expect(m.issue.mock.calls[0][0]).not.toHaveProperty("billingType");
      const claim = m.serviceRpc.mock.calls.find(
        (entry) => (entry[1] as { p_action?: string } | undefined)?.p_action === "claim",
      );
      expect((claim?.[1] as { p_input: Record<string, unknown> }).p_input).not.toHaveProperty(
        "billingType",
      );
    });

    it("cartão com plano anual é recusado na borda", async () => {
      const r = await call({
        ...input,
        payment_method: "CREDIT_CARD",
        billing: "ANNUAL",
        expected_total_cents: 38304,
      });
      expect(r.status).toBe(400);
    });
  });
});
