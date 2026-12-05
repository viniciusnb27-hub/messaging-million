import { describe, expect, it } from "vitest";
import {
  cancelAsaasSubscription,
  readAsaasSubscriptionCancellation,
  rescheduleAsaasFinePayment,
  runContractChargeTask,
  moveAsaasSubscriptionForAnnual,
  runContractProviderSteps,
  updateAsaasSubscriptionValue,
  type ContractProviderService,
} from "../../supabase/functions/_shared/finance-contract-provider.ts";

const EMPRESA = "8669ed16-61bf-41e1-a95a-35d27ea2972e";
const PRODUCT = "60b8234a-cc43-4976-81ed-2919b3fde541";
const enabledEnv = {
  EVA_ASAAS_CHECKOUT_ENABLED: "true",
  EVA_ASAAS_CHECKOUT_AUTHORIZATIONS: JSON.stringify([
    { empresaId: EMPRESA, productCode: "MOBIMEDICAL", enabled: true },
  ]),
};
const connection = () => ({ empresaId: EMPRESA, accountRef: "acct_main" });
const json = (body: unknown, status = 200) => new Response(JSON.stringify(body), { status });

type Call = { name: string; parameters: Record<string, unknown> };

function fakeService(claim: unknown, overrides: Record<string, unknown> = {}) {
  const calls: Call[] = [];
  const service: ContractProviderService = {
    rpc: async (name, parameters = {}) => {
      calls.push({ name, parameters });
      if (name in overrides) return { data: overrides[name], error: null };
      switch (name) {
        case "eva_finance_contract_receivables_inbox_process":
          return {
            data: { claimed: 1, processed: 1, held: 0, externalEffects: false },
            error: null,
          };
        case "eva_finance_postpaid_invoices_issue_daily":
          return { data: { ran: true, issued: 2, externalEffects: false }, error: null };
        case "eva_billing_default_account_allowed":
          return {
            data: { allowed: parameters.p_empresa_id === EMPRESA, reason: "default_account_owner" },
            error: null,
          };
        case "eva_finance_asaas_runtime_secret":
          return { data: "token", error: null };
        case "eva_finance_contract_provider_claim":
          return { data: claim, error: null };
        case "eva_patient_plan_upgrade_provider_claim":
        case "eva_patient_plan_annual_provider_claim":
          return { data: { expired: 0, subscriptions: [], externalEffects: false }, error: null };
        case "eva_finance_contract_fine_collection_claim":
          return {
            data: {
              reschedules: [],
              handedToFinance: 0,
              retriesEnabled: false,
              externalEffects: false,
            },
            error: null,
          };
        default:
          return { data: { status: "ok", externalEffects: false }, error: null };
      }
    },
  };
  return { service, calls };
}

const cancelTask = (mode: "DISPATCH" | "RECONCILE") => ({
  taskId: "task-cancel",
  leaseId: "lease-cancel",
  mode,
  providerSubscriptionId: "sub_1",
  providerCustomerId: "cus_1",
  externalReference: "eva_patient_plan:ref",
});
const chargeTask = (mode: "DISPATCH" | "RECONCILE") => ({
  taskId: "task-charge",
  leaseId: "lease-charge",
  mode,
  kind: "CONTRACT_FINE",
  installmentId: "inst-1",
  externalReference: "eva-contract-charge:11111111-1111-4111-8111-111111111111",
  amountCents: 19767,
  dueDate: "2026-10-23",
  customer: { legalName: "Pessoa Teste", document: "52998224725", phone: "5511999000081" },
});
const finishes = (calls: Call[], name: string) =>
  calls.filter((call) => call.name === name).map((call) => call.parameters);

describe("Asaas subscription cancel adapter", () => {
  it("accepts only an exact deleted receipt", async () => {
    const methods: string[] = [];
    await expect(
      cancelAsaasSubscription({ token: "t", subscriptionId: "sub_1" }, async (url, init) => {
        methods.push(`${init?.method} ${String(url)}`);
        return json({ deleted: true, id: "sub_1" });
      }),
    ).resolves.toBe("CANCELLED");
    expect(methods).toEqual(["DELETE https://api.asaas.com/v3/subscriptions/sub_1"]);
    await expect(
      cancelAsaasSubscription({ token: "t", subscriptionId: "sub_1" }, async () =>
        json({ deleted: true, id: "sub_2" }),
      ),
    ).rejects.toMatchObject({ review: false, code: "receipt_mismatch" });
    await expect(
      cancelAsaasSubscription({ token: "t", subscriptionId: "sub_1" }, async () => {
        throw new Error("network");
      }),
    ).rejects.toMatchObject({ review: false, code: "unavailable" });
  });

  it("reads deleted, inactive and active subscriptions; contradictions go to review", async () => {
    const input = {
      token: "t",
      subscriptionId: "sub_1",
      providerCustomerId: "cus_1",
      externalReference: "ref",
    };
    const base = { id: "sub_1", customer: "cus_1", externalReference: "ref" };
    await expect(
      readAsaasSubscriptionCancellation(input, async () => json({ ...base, deleted: true })),
    ).resolves.toBe("CANCELLED");
    await expect(
      readAsaasSubscriptionCancellation(input, async () => json({ ...base, status: "INACTIVE" })),
    ).resolves.toBe("CANCELLED");
    await expect(
      readAsaasSubscriptionCancellation(input, async () =>
        json({ ...base, status: "ACTIVE", deleted: false }),
      ),
    ).resolves.toBe("ACTIVE");
    await expect(
      readAsaasSubscriptionCancellation(input, async () =>
        json({ ...base, customer: "cus_2", status: "ACTIVE" }),
      ),
    ).rejects.toMatchObject({ review: true, code: "customer_mismatch" });
    await expect(
      readAsaasSubscriptionCancellation(input, async () => json({}, 404)),
    ).rejects.toMatchObject({ review: true, code: "not_found" });
    await expect(
      readAsaasSubscriptionCancellation(input, async () => json({}, 503)),
    ).rejects.toMatchObject({ review: false, code: "unavailable" });
  });
});

describe("contract provider steps runner", () => {
  it("without the checkout effect permit, only issues invoices and posts paid receipts", async () => {
    const { service, calls } = fakeService({ cancels: [], charges: [] });
    const fetcher = async () => {
      throw new Error("must not call the provider");
    };
    for (const env of [
      {},
      { ...enabledEnv, EVA_ASAAS_CHECKOUT_ENABLED: "false" },
      {
        ...enabledEnv,
        EVA_ASAAS_CHECKOUT_AUTHORIZATIONS: JSON.stringify([
          { empresaId: EMPRESA, productCode: "MOBIMEDICAL", enabled: false },
        ]),
      },
    ]) {
      const receipt = await runContractProviderSteps({
        service,
        env,
        resolveConnection: connection,
        fetcher,
      });
      expect(receipt).toMatchObject({
        enabled: false,
        reason: "checkout_effects_disabled",
        // A database step: invoices exist even before the PIX can be created.
        postpaidIssue: { ran: true, issued: 2 },
        // Also a database step: a fine or post-paid PIX already paid is posted, or the
        // company keeps an open invoice and loses its lives (20261026650000).
        receivables: { claimed: 1, processed: 1, held: 0 },
        externalEffects: false,
      });
    }
    expect(calls.map((call) => call.name)).toEqual(
      Array(3)
        .fill([
          "eva_finance_postpaid_invoices_issue_daily",
          "eva_finance_contract_receivables_inbox_process",
        ])
        .flat(),
    );
    expect(
      finishes(calls, "eva_finance_contract_receivables_inbox_process").every(
        (parameters) =>
          parameters.p_account_ref === "acct_main" && parameters.p_empresa_id === EMPRESA,
      ),
    ).toBe(true);
  });

  it("only issues the day's post-paid invoices without the singleton production connection", async () => {
    const { service, calls } = fakeService({ cancels: [], charges: [] });
    for (const resolveConnection of [
      () => null,
      () => {
        throw new Error("asaas_webhook_auth_unavailable");
      },
      () => ({ empresaId: "00000000-0000-4000-8000-000000000000", accountRef: "x" }),
    ]) {
      const receipt = await runContractProviderSteps({
        service,
        env: enabledEnv,
        resolveConnection,
      });
      expect(receipt).toMatchObject({
        enabled: false,
        reason: "provider_unavailable",
        postpaidIssue: { ran: true, issued: 2 },
      });
    }
    expect(calls.map((call) => call.name)).toEqual(
      Array(3).fill("eva_finance_postpaid_invoices_issue_daily"),
    );
  });

  it("reconciles receipts, issues the day's invoices and claims for the server-resolved scope", async () => {
    const { service, calls } = fakeService({ cancels: [], charges: [] });
    const receipt = await runContractProviderSteps({
      service,
      env: enabledEnv,
      resolveConnection: connection,
      fetcher: async () => {
        throw new Error("no provider call without tasks");
      },
    });
    expect(calls.map((call) => call.name)).toEqual([
      "eva_finance_postpaid_invoices_issue_daily",
      "eva_finance_contract_receivables_inbox_process",
      "eva_billing_default_account_allowed",
      "eva_finance_asaas_runtime_secret",
      "eva_patient_plan_upgrade_provider_claim",
      "eva_patient_plan_annual_provider_claim",
      "eva_finance_contract_provider_claim",
      "eva_finance_contract_fine_collection_claim",
    ]);
    expect(calls[2].parameters).toEqual({ p_empresa_id: EMPRESA });
    expect(calls[4].parameters).toEqual({
      p_empresa_id: EMPRESA,
      p_product_id: PRODUCT,
      p_account_ref: "acct_main",
      p_limit: 10,
    });
    expect(calls[7].parameters).toEqual({
      p_empresa_id: EMPRESA,
      p_account_ref: "acct_main",
      p_limit: 10,
    });
    expect(calls[1].parameters).toEqual({
      p_empresa_id: EMPRESA,
      p_account_ref: "acct_main",
      p_limit: 25,
    });
    expect(calls[6].parameters).toEqual({
      p_empresa_id: EMPRESA,
      p_product_id: PRODUCT,
      p_account_ref: "acct_main",
      p_limit: 10,
    });
    expect(receipt).toMatchObject({
      enabled: true,
      receivables: { claimed: 1, processed: 1, held: 0 },
      postpaidIssue: { ran: true, issued: 2 },
      externalEffects: false,
    });
  });

  it("never uses the default (MobiMedical) account for a company without permission", async () => {
    const { service, calls } = fakeService(
      { cancels: [cancelTask("DISPATCH")], charges: [chargeTask("DISPATCH")] },
      {
        eva_billing_default_account_allowed: { allowed: false, reason: "billing_account_required" },
      },
    );
    const receipt = await runContractProviderSteps({
      service,
      env: enabledEnv,
      resolveConnection: connection,
      fetcher: async () => {
        throw new Error("no provider call without permission");
      },
    });
    expect(receipt).toMatchObject({
      enabled: false,
      reason: "billing_account_required",
      externalEffects: false,
    });
    const names = calls.map((call) => call.name);
    expect(names).not.toContain("eva_finance_asaas_runtime_secret");
    expect(names).not.toContain("eva_finance_contract_provider_claim");
    expect(names).not.toContain("eva_finance_contract_fine_collection_claim");
    expect(names).not.toContain("eva_patient_plan_upgrade_provider_claim");
  });

  it("claims nothing when the permission check itself fails", async () => {
    const { service, calls } = fakeService({ cancels: [cancelTask("DISPATCH")], charges: [] });
    const failing: ContractProviderService = {
      rpc: async (name, parameters = {}) =>
        name === "eva_billing_default_account_allowed"
          ? { data: null, error: { message: "down" } }
          : service.rpc(name, parameters),
    };
    await expect(
      runContractProviderSteps({
        service: failing,
        env: enabledEnv,
        resolveConnection: connection,
      }),
    ).rejects.toThrow("asaas_runtime_secret_unavailable");
    expect(calls.some((call) => call.name === "eva_finance_contract_provider_claim")).toBe(false);
  });

  it("claims nothing when the runtime token is missing", async () => {
    const { service, calls } = fakeService(
      { cancels: [cancelTask("DISPATCH")], charges: [] },
      { eva_finance_asaas_runtime_secret: " " },
    );
    await expect(
      runContractProviderSteps({ service, env: enabledEnv, resolveConnection: connection }),
    ).rejects.toThrow("asaas_runtime_secret_unavailable");
    expect(calls.some((call) => call.name === "eva_finance_contract_provider_claim")).toBe(false);
  });

  it("cancels the subscription and records CANCELLED", async () => {
    const { service, calls } = fakeService({ cancels: [cancelTask("DISPATCH")], charges: [] });
    const receipt = await runContractProviderSteps({
      service,
      env: enabledEnv,
      resolveConnection: connection,
      fetcher: async () => json({ deleted: true, id: "sub_1" }),
    });
    expect(finishes(calls, "eva_finance_contract_provider_cancel_finish")).toEqual([
      {
        p_task_id: "task-cancel",
        p_lease_id: "lease-cancel",
        p_outcome: "CANCELLED",
        p_error_code: null,
      },
    ]);
    expect(receipt.cancels.done).toBe(1);
    expect(receipt.externalEffects).toBe(true);
  });

  it("records an ambiguous DELETE as UNKNOWN, never retried in the same run", async () => {
    let deletes = 0;
    const { service, calls } = fakeService({ cancels: [cancelTask("DISPATCH")], charges: [] });
    await runContractProviderSteps({
      service,
      env: enabledEnv,
      resolveConnection: connection,
      fetcher: async () => {
        deletes += 1;
        return json({ errors: [] }, 504);
      },
    });
    expect(deletes).toBe(1);
    expect(finishes(calls, "eva_finance_contract_provider_cancel_finish")).toEqual([
      {
        p_task_id: "task-cancel",
        p_lease_id: "lease-cancel",
        p_outcome: "UNKNOWN",
        p_error_code: "unavailable",
      },
    ]);
  });

  it("reconciles an UNKNOWN cancel by GET only", async () => {
    for (const [body, status, outcome] of [
      [{ id: "sub_1", customer: "cus_1", deleted: true }, 200, "CANCELLED"],
      [{ id: "sub_1", customer: "cus_1", status: "ACTIVE" }, 200, "PENDING"],
      [{}, 404, "REVIEW"],
      [{}, 500, "UNKNOWN"],
    ] as const) {
      const methods: string[] = [];
      const { service, calls } = fakeService({ cancels: [cancelTask("RECONCILE")], charges: [] });
      await runContractProviderSteps({
        service,
        env: enabledEnv,
        resolveConnection: connection,
        fetcher: async (_url, init) => {
          methods.push(String(init?.method));
          return json(body, status);
        },
      });
      expect(methods).toEqual(["GET"]);
      expect(finishes(calls, "eva_finance_contract_provider_cancel_finish")[0].p_outcome).toBe(
        outcome,
      );
    }
  });

  it("issues the PIX once and stores the payment URL", async () => {
    const posts: string[] = [];
    const { service, calls } = fakeService({ cancels: [], charges: [chargeTask("DISPATCH")] });
    const receipt = await runContractProviderSteps({
      service,
      env: enabledEnv,
      resolveConnection: connection,
      fetcher: async (url, init) => {
        const path = String(url);
        if (init?.method === "POST") {
          posts.push(path);
          return json({
            id: "pay_fine",
            customer: "cus_1",
            value: 197.67,
            currency: "BRL",
            billingType: "PIX",
            dueDate: "2026-10-23",
            externalReference: chargeTask("DISPATCH").externalReference,
            invoiceUrl: "https://www.asaas.com/i/pay_fine",
            status: "PENDING",
          });
        }
        if (path.includes("/payments?")) return json({ data: [], hasMore: false });
        return json({ data: [{ id: "cus_1", cpfCnpj: "52998224725" }], hasMore: false });
      },
    });
    expect(posts).toEqual(["https://api.asaas.com/v3/payments"]);
    expect(finishes(calls, "eva_finance_contract_provider_charge_finish")).toEqual([
      {
        p_task_id: "task-charge",
        p_lease_id: "lease-charge",
        p_outcome: "CREATED",
        p_receipt: {
          customerId: "cus_1",
          paymentId: "pay_fine",
          paymentUrl: "https://www.asaas.com/i/pay_fine",
          amountCents: 19767,
          dueDate: "2026-10-23",
          externalReference: chargeTask("DISPATCH").externalReference,
        },
        p_error_code: null,
      },
    ]);
    expect(receipt.charges.done).toBe(1);
  });

  it("marks a lost POST answer UNKNOWN and a pre-POST failure PENDING", async () => {
    const lost = fakeService({ cancels: [], charges: [chargeTask("DISPATCH")] });
    await runContractProviderSteps({
      service: lost.service,
      env: enabledEnv,
      resolveConnection: connection,
      fetcher: async (url, init) => {
        if (init?.method === "POST") throw new Error("socket closed");
        if (String(url).includes("/payments?")) return json({ data: [], hasMore: false });
        return json({ data: [{ id: "cus_1", cpfCnpj: "52998224725" }], hasMore: false });
      },
    });
    expect(finishes(lost.calls, "eva_finance_contract_provider_charge_finish")[0]).toMatchObject({
      p_outcome: "UNKNOWN",
      p_error_code: "unavailable",
    });

    const early = fakeService({ cancels: [], charges: [chargeTask("DISPATCH")] });
    await runContractProviderSteps({
      service: early.service,
      env: enabledEnv,
      resolveConnection: connection,
      fetcher: async () => json({}, 503),
    });
    expect(finishes(early.calls, "eva_finance_contract_provider_charge_finish")[0]).toMatchObject({
      p_outcome: "PENDING",
    });
  });

  it("never POSTs while reconciling an UNKNOWN charge", async () => {
    const methods: string[] = [];
    const { service, calls } = fakeService({ cancels: [], charges: [chargeTask("RECONCILE")] });
    await runContractProviderSteps({
      service,
      env: enabledEnv,
      resolveConnection: connection,
      fetcher: async (_url, init) => {
        methods.push(String(init?.method ?? "GET"));
        return json({ data: [], hasMore: false });
      },
    });
    expect(methods.every((method) => method !== "POST")).toBe(true);
    expect(finishes(calls, "eva_finance_contract_provider_charge_finish")[0]).toMatchObject({
      p_outcome: "UNKNOWN",
      p_error_code: "reconcile_absent",
    });
  });

  it("sends another customer's payment found by the reference to review", async () => {
    const { service, calls } = fakeService({ cancels: [], charges: [chargeTask("DISPATCH")] });
    await runContractProviderSteps({
      service,
      env: enabledEnv,
      resolveConnection: connection,
      fetcher: async (url) => {
        if (String(url).includes("/payments?"))
          return json({
            data: [
              {
                id: "pay_x",
                customer: "cus_9",
                value: 197.67,
                externalReference: chargeTask("DISPATCH").externalReference,
                invoiceUrl: "https://www.asaas.com/i/pay_x",
                status: "PENDING",
              },
            ],
            hasMore: false,
          });
        return json({ id: "cus_9", cpfCnpj: "11111111111" });
      },
    });
    expect(finishes(calls, "eva_finance_contract_provider_charge_finish")[0]).toMatchObject({
      p_outcome: "REVIEW",
      p_error_code: "customer_mismatch",
    });
  });
});

const rescheduleTask = {
  taskId: "task-fine",
  leaseId: "lease-fine",
  providerPaymentId: "pay_fine",
  amountCents: 19767,
  dueDate: "2026-11-03",
  round: 2,
};
const finePayment = {
  id: "pay_fine",
  value: 197.67,
  dueDate: "2026-11-03",
  status: "PENDING",
};
const collectionClaim = (reschedules: unknown[], handedToFinance = 0) => ({
  eva_finance_contract_fine_collection_claim: {
    reschedules,
    handedToFinance,
    retriesEnabled: true,
    externalEffects: false,
  },
});

describe("unpaid fine collection", () => {
  it("moves the same PIX to the new due date and records the round", async () => {
    const requests: Array<{ method: string; url: string; body: unknown }> = [];
    const { service, calls } = fakeService(
      { cancels: [], charges: [] },
      collectionClaim([rescheduleTask], 1),
    );
    const receipt = await runContractProviderSteps({
      service,
      env: enabledEnv,
      resolveConnection: connection,
      fetcher: async (url, init) => {
        requests.push({
          method: String(init?.method),
          url: String(url),
          body: JSON.parse(String(init?.body)),
        });
        return json(finePayment);
      },
    });
    expect(requests).toEqual([
      {
        method: "POST",
        url: "https://api.asaas.com/v3/payments/pay_fine",
        body: { dueDate: "2026-11-03" },
      },
    ]);
    expect(finishes(calls, "eva_finance_contract_fine_collection_finish")).toEqual([
      {
        p_task_id: "task-fine",
        p_lease_id: "lease-fine",
        p_outcome: "RESCHEDULED",
        p_receipt: {
          paymentId: "pay_fine",
          amountCents: 19767,
          dueDate: "2026-11-03",
          status: "PENDING",
        },
        p_error_code: null,
      },
    ]);
    expect(receipt.fineCollection).toMatchObject({ handedToFinance: 1, rescheduled: 1 });
    expect(receipt.externalEffects).toBe(true);
  });

  it("never calls Asaas when the database hands nothing to reschedule", async () => {
    const { service } = fakeService({ cancels: [], charges: [] }, collectionClaim([], 2));
    const receipt = await runContractProviderSteps({
      service,
      env: enabledEnv,
      resolveConnection: connection,
      fetcher: async () => {
        throw new Error("no provider call");
      },
    });
    expect(receipt.fineCollection.handedToFinance).toBe(2);
    expect(receipt.externalEffects).toBe(false);
  });

  it("retries lost answers and sends contradictions to the finance team", async () => {
    const input = { token: "t", paymentId: "pay_fine", dueDate: "2026-11-03", amountCents: 19767 };
    await expect(
      rescheduleAsaasFinePayment(input, async () => {
        throw new Error("socket closed");
      }),
    ).resolves.toEqual({ outcome: "RETRY", code: "unavailable" });
    await expect(rescheduleAsaasFinePayment(input, async () => json({}, 503))).resolves.toEqual({
      outcome: "RETRY",
      code: "unavailable",
    });
    await expect(rescheduleAsaasFinePayment(input, async () => json({}, 400))).resolves.toEqual({
      outcome: "RETRY",
      code: "rejected",
    });
    await expect(
      rescheduleAsaasFinePayment(input, async () => json({ ...finePayment, status: "RECEIVED" })),
    ).resolves.toEqual({ outcome: "RETRY", code: "payment_not_open" });
    await expect(rescheduleAsaasFinePayment(input, async () => json({}, 404))).resolves.toEqual({
      outcome: "MANUAL",
      code: "not_found",
    });
    await expect(
      rescheduleAsaasFinePayment(input, async () => json({ ...finePayment, value: 10 })),
    ).resolves.toEqual({ outcome: "MANUAL", code: "receipt_mismatch" });
    await expect(
      rescheduleAsaasFinePayment(input, async () => json({ ...finePayment, id: "pay_x" })),
    ).resolves.toEqual({ outcome: "MANUAL", code: "receipt_mismatch" });
  });

  it("stops before claiming fines when the checkout permit is off", async () => {
    const { service, calls } = fakeService(
      { cancels: [], charges: [] },
      collectionClaim([rescheduleTask]),
    );
    await runContractProviderSteps({ service, env: {}, resolveConnection: connection });
    expect(calls.some((call) => call.name === "eva_finance_contract_fine_collection_claim")).toBe(
      false,
    );
  });
});

describe("plan upgrade (20261024270500)", () => {
  const valueTask = {
    taskId: "upgrade-1",
    leaseId: "lease-upgrade",
    providerSubscriptionId: "sub_1",
    providerCustomerId: "cus_1",
    externalReference: "eva_sale:ref",
    amountCents: 8990,
  };
  const subscription = {
    id: "sub_1",
    customer: "cus_1",
    externalReference: "eva_sale:ref",
    status: "ACTIVE",
    value: 89.9,
  };

  it("sets the new monthly on the Asaas subscription and records it", async () => {
    const { service, calls } = fakeService(
      { cancels: [], charges: [] },
      {
        eva_patient_plan_upgrade_provider_claim: {
          expired: 1,
          subscriptions: [valueTask],
          externalEffects: false,
        },
      },
    );
    const requests: { url: string; init?: RequestInit }[] = [];
    const receipt = await runContractProviderSteps({
      service,
      env: enabledEnv,
      resolveConnection: connection,
      fetcher: async (url, init) => {
        requests.push({ url: String(url), init });
        return json(subscription);
      },
    });
    expect(requests).toHaveLength(1);
    expect(requests[0].url).toMatch(/\/subscriptions\/sub_1$/);
    expect(requests[0].init?.method).toBe("POST");
    expect(JSON.parse(String(requests[0].init?.body))).toEqual({
      value: 89.9,
      updatePendingPayments: true,
    });
    const finish = calls.find((call) => call.name === "eva_patient_plan_upgrade_provider_finish");
    expect(finish?.parameters).toEqual({
      p_task_id: "upgrade-1",
      p_lease_id: "lease-upgrade",
      p_outcome: "UPDATED",
      p_receipt: { subscriptionId: "sub_1", amountCents: 8990, status: "ACTIVE" },
      p_error_code: null,
    });
    expect(receipt.planUpgrades).toMatchObject({ expired: 1, updated: 1 });
    expect(receipt.externalEffects).toBe(true);
    // Expiry runs before the charge claim, so an expired upgrade PIX is never issued.
    const names = calls.map((call) => call.name);
    expect(names.indexOf("eva_patient_plan_upgrade_provider_claim")).toBeLessThan(
      names.indexOf("eva_finance_contract_provider_claim"),
    );
  });

  it("retries a lost or unapplied answer and sends contradictions to a person", async () => {
    const input = {
      token: "t",
      subscriptionId: "sub_1",
      providerCustomerId: "cus_1",
      externalReference: "eva_sale:ref",
      amountCents: 8990,
    };
    await expect(
      updateAsaasSubscriptionValue(input, async () => {
        throw new Error("socket closed");
      }),
    ).resolves.toEqual({ outcome: "RETRY", code: "unavailable" });
    await expect(
      updateAsaasSubscriptionValue(input, async () => json({ ...subscription, value: 59.9 })),
    ).resolves.toEqual({ outcome: "RETRY", code: "value_not_applied" });
    await expect(updateAsaasSubscriptionValue(input, async () => json({}, 404))).resolves.toEqual({
      outcome: "MANUAL",
      code: "not_found",
    });
    await expect(
      updateAsaasSubscriptionValue(input, async () => json({ ...subscription, customer: "cus_x" })),
    ).resolves.toEqual({ outcome: "MANUAL", code: "receipt_mismatch" });
    await expect(
      updateAsaasSubscriptionValue(input, async () =>
        json({ ...subscription, status: "INACTIVE" }),
      ),
    ).resolves.toEqual({ outcome: "MANUAL", code: "subscription_not_active" });
  });

  it("issues the prorated PIX as a PLAN_UPGRADE charge task", async () => {
    const { service, calls } = fakeService({ cancels: [], charges: [] });
    const task = { ...chargeTask("DISPATCH"), kind: "PLAN_UPGRADE", amountCents: 1000 };
    const result = await runContractChargeTask(task, "token", service, async (url, init) => {
      const target = String(url);
      if (target.includes("/payments?externalReference")) return json({ data: [], hasMore: false });
      if (target.includes("/customers?")) return json({ data: [], hasMore: false });
      if (target.endsWith("/customers") && init?.method === "POST")
        return json({ id: "cus_1", cpfCnpj: "52998224725", name: "Synthetic" });
      if (target.endsWith("/payments") && init?.method === "POST")
        return json({
          id: "pay_1",
          customer: "cus_1",
          value: 10,
          billingType: "PIX",
          dueDate: "2026-10-23",
          externalReference: task.externalReference,
          invoiceUrl: "https://www.asaas.com/i/pay_1",
          status: "PENDING",
        });
      return json({}, 500);
    });
    expect(result.externalEffect).toBe(true);
    const finish = calls.find(
      (call) => call.name === "eva_finance_contract_provider_charge_finish",
    );
    expect(finish?.parameters.p_outcome).toBe("CREATED");
    expect(result.created).toEqual({
      paymentId: "pay_1",
      paymentUrl: "https://www.asaas.com/i/pay_1",
    });
  });
});

describe("annual plan (20261024270600)", () => {
  const input = {
    token: "t",
    subscriptionId: "sub_1",
    providerCustomerId: "cus_1",
    externalReference: "eva_sale:ref",
    amountCents: 8990,
    nextDueDate: "2027-11-24",
    clearFrom: "2026-11-24",
    clearBefore: "2027-11-24",
  };
  const moved = {
    id: "sub_1",
    customer: "cus_1",
    externalReference: "eva_sale:ref",
    status: "ACTIVE",
    value: 89.9,
    nextDueDate: "2027-11-24",
  };
  const payment = (id: string, dueDate: string, status: string) => ({
    id,
    dueDate,
    status,
    subscription: "sub_1",
  });

  it("moves the next due date to the end of the paid year and deletes the charges inside it", async () => {
    const requests: { url: string; method?: string; body?: string }[] = [];
    const result = await moveAsaasSubscriptionForAnnual(input, async (url, init) => {
      const target = String(url);
      requests.push({ url: target, method: init?.method, body: init?.body as string | undefined });
      if (target.endsWith("/subscriptions/sub_1") && init?.method === "POST") return json(moved);
      if (target.includes("/subscriptions/sub_1/payments"))
        return json({
          data: [
            payment("pay_paid_before", "2026-10-24", "RECEIVED"),
            payment("pay_next", "2026-11-24", "PENDING"),
            payment("pay_after", "2027-11-24", "PENDING"),
          ],
          hasMore: false,
        });
      if (target.endsWith("/payments/pay_next") && init?.method === "DELETE")
        return json({ deleted: true, id: "pay_next" });
      return json({}, 500);
    });
    expect(result).toEqual({
      outcome: "UPDATED",
      receipt: {
        subscriptionId: "sub_1",
        amountCents: 8990,
        nextDueDate: "2027-11-24",
        deletedPaymentIds: ["pay_next"],
      },
    });
    expect(JSON.parse(String(requests[0].body))).toEqual({
      value: 89.9,
      nextDueDate: "2027-11-24",
      updatePendingPayments: false,
    });
    expect(requests.filter((request) => request.method === "DELETE")).toHaveLength(1);
  });

  it("never deletes a paid charge inside the year: a person decides", async () => {
    const result = await moveAsaasSubscriptionForAnnual(input, async (url, init) => {
      const target = String(url);
      if (init?.method === "POST") return json(moved);
      if (target.includes("/payments?"))
        return json({ data: [payment("pay_next", "2026-11-24", "CONFIRMED")], hasMore: false });
      throw new Error("no delete expected");
    });
    expect(result).toEqual({ outcome: "MANUAL", code: "paid_charge_inside_block" });
  });

  it("retries when Asaas did not move the date yet", async () => {
    await expect(
      moveAsaasSubscriptionForAnnual(input, async () =>
        json({ ...moved, nextDueDate: "2026-11-24" }),
      ),
    ).resolves.toEqual({ outcome: "RETRY", code: "subscription_not_moved" });
    await expect(
      moveAsaasSubscriptionForAnnual(input, async () => json({ ...moved, customer: "cus_x" })),
    ).resolves.toEqual({ outcome: "MANUAL", code: "receipt_mismatch" });
  });

  it("the runner records the move", async () => {
    const { service, calls } = fakeService(
      { cancels: [], charges: [] },
      {
        eva_patient_plan_annual_provider_claim: {
          expired: 0,
          subscriptions: [
            {
              taskId: "annual-1",
              leaseId: "lease-annual",
              providerSubscriptionId: "sub_1",
              providerCustomerId: "cus_1",
              externalReference: "eva_sale:ref",
              amountCents: 8990,
              nextDueDate: "2027-11-24",
              clearFrom: "2026-11-24",
              clearBefore: "2027-11-24",
            },
          ],
          externalEffects: false,
        },
      },
    );
    const receipt = await runContractProviderSteps({
      service,
      env: enabledEnv,
      resolveConnection: connection,
      fetcher: async (url, init) =>
        init?.method === "POST"
          ? json(moved)
          : String(url).includes("/payments?")
            ? json({ data: [], hasMore: false })
            : json({}, 500),
    });
    const finish = calls.find((call) => call.name === "eva_patient_plan_annual_provider_finish");
    expect(finish?.parameters).toMatchObject({ p_task_id: "annual-1", p_outcome: "UPDATED" });
    expect(receipt.planAnnuals.updated).toBe(1);
  });
});
