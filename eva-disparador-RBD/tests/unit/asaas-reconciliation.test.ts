import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import { describe, expect, it, vi } from "vitest";
import {
  listReceivedAsaasPayments,
  readAsaasReconciliationConfig,
  readAsaasWebhookHealth,
  reconciliationCashEvent,
  reconciliationEvent,
  runAsaasReconciliation,
} from "../../supabase/functions/_shared/asaas-reconciliation.ts";
import { createAsaasInboxWorkerHandler } from "../../supabase/functions/_shared/asaas-payment-inbox-worker-handler.ts";

const EMPRESA = "8669ed16-61bf-41e1-a95a-35d27ea2972e";
const RUN = "0b7d2c4e-1111-4222-8333-944455556666";
const TOKEN = "$aact_test_unit_only";

const payment = (id: string, extra: Record<string, unknown> = {}) => ({
  object: "payment",
  id,
  status: "RECEIVED",
  value: 39.9,
  netValue: 38.9,
  paymentDate: "2026-10-23",
  externalReference: null,
  deleted: false,
  ...extra,
});

const jsonResponse = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), {
    status,
    headers: { "content-type": "application/json" },
  });

function env(values: Record<string, string>) {
  return (name: string) => values[name];
}

type Call = { name: string; parameters: Record<string, unknown> };

function service(overrides: Record<string, unknown> = {}) {
  const calls: Call[] = [];
  const responses: Record<string, unknown> = {
    eva_finance_asaas_reconciliation_begin: {
      started: true,
      runId: RUN,
      windowFrom: "2026-10-22",
      windowTo: "2026-10-24",
      externalEffects: false,
    },
    eva_finance_asaas_reconciliation_ingest: {
      present: 1,
      injected: 1,
      missing: 0,
      pendingGrace: 0,
      invalid: 0,
      paymentIds: ["pay_2"],
      externalEffects: false,
    },
    eva_finance_asaas_reconciliation_finish: {
      status: "DONE",
      alertsOpened: 0,
      externalEffects: false,
    },
    ...overrides,
  };
  return {
    calls,
    rpc: vi.fn(async (name: string, parameters: Record<string, unknown>) => {
      calls.push({ name, parameters });
      return { data: responses[name], error: null };
    }),
  };
}

function asaasFetcher(pages: unknown[], webhooks: unknown = { data: [] }) {
  const requests: { url: string; init?: RequestInit }[] = [];
  let page = 0;
  const fetcher = vi.fn(async (input: string | URL | Request, init?: RequestInit) => {
    const url = String(input);
    requests.push({ url, init });
    if (url.includes("/webhooks")) return jsonResponse(webhooks);
    return jsonResponse(pages[page++]);
  });
  return { fetcher, requests };
}

const connection = () => ({ empresaId: EMPRESA, accountRef: "acc-prod" });

describe("Asaas reconciliation config", () => {
  it("is off by default and fails closed on typos", () => {
    expect(readAsaasReconciliationConfig(env({}))).toEqual({
      mode: "off",
      alerts: false,
      cash: false,
      intervalSeconds: 900,
      graceSeconds: 600,
    });
    expect(
      readAsaasReconciliationConfig(
        env({
          EVA_ASAAS_RECONCILIATION_MODE: "repair",
          EVA_ASAAS_RECONCILIATION_ALERTS: "true",
          EVA_ASAAS_RECONCILIATION_INTERVAL_MINUTES: "30",
          EVA_ASAAS_RECONCILIATION_GRACE_MINUTES: "5",
        }),
      ),
    ).toEqual({
      mode: "repair",
      alerts: true,
      cash: false,
      intervalSeconds: 1800,
      graceSeconds: 300,
    });
    for (const values of [
      { EVA_ASAAS_RECONCILIATION_MODE: "on" },
      { EVA_ASAAS_RECONCILIATION_ALERTS: "yes" },
      { EVA_ASAAS_RECONCILIATION_INTERVAL_MINUTES: "1" },
      { EVA_ASAAS_RECONCILIATION_GRACE_MINUTES: "abc" },
    ]) {
      expect(() => readAsaasReconciliationConfig(env(values))).toThrow(
        "asaas_reconciliation_config_invalid",
      );
    }
  });
});

describe("Asaas reads", () => {
  it("lists RECEIVED payments of the window, page by page, with GET only", async () => {
    const { fetcher, requests } = asaasFetcher([
      { data: [payment("pay_1")], hasMore: true },
      { data: [payment("pay_2")], hasMore: false },
    ]);
    const result = await listReceivedAsaasPayments(fetcher, TOKEN, "2026-10-22", "2026-10-24");
    expect(result.truncated).toBe(false);
    expect(result.payments.map((item) => item.id)).toEqual(["pay_1", "pay_2"]);
    expect(requests).toHaveLength(2);
    const first = new URL(requests[0].url);
    expect(first.origin + first.pathname).toBe("https://api.asaas.com/v3/payments");
    expect(first.searchParams.get("status")).toBe("RECEIVED");
    expect(first.searchParams.get("paymentDate[ge]")).toBe("2026-10-22");
    expect(first.searchParams.get("paymentDate[le]")).toBe("2026-10-24");
    expect(new URL(requests[1].url).searchParams.get("offset")).toBe("100");
    for (const request of requests) {
      expect(request.init?.method).toBe("GET");
      expect((request.init?.headers as Record<string, string>).access_token).toBe(TOKEN);
    }
  });

  it("fails with a stable code when Asaas answers an error", async () => {
    const fetcher = vi.fn(async () => jsonResponse({ errors: [] }, 503));
    await expect(
      listReceivedAsaasPayments(fetcher, TOKEN, "2026-10-22", "2026-10-24"),
    ).rejects.toMatchObject({ code: "payments_http_503" });
  });

  it("detects a paused, disabled or missing EVA webhook", async () => {
    const url = "https://cuzhggjtfamlhdvbzafj.supabase.co/functions/v1/asaas-webhook";
    const health = (data: unknown[]) =>
      readAsaasWebhookHealth(
        vi.fn(async () => jsonResponse({ data })),
        TOKEN,
      );
    expect(await health([{ url, enabled: true, interrupted: false }])).toEqual({
      state: "ok",
      webhooks: 1,
    });
    expect(await health([{ url, enabled: true, interrupted: true }])).toEqual({
      state: "interrupted",
      webhooks: 1,
    });
    expect(await health([{ url, enabled: false, interrupted: false }])).toEqual({
      state: "disabled",
      webhooks: 1,
    });
    expect(await health([{ url: "https://other.example/hook", enabled: true }])).toEqual({
      state: "not_found",
      webhooks: 0,
    });
    expect(
      await readAsaasWebhookHealth(
        vi.fn(async () => {
          throw new Error("network");
        }),
        TOKEN,
      ),
    ).toEqual({ state: "unavailable" });
  });

  it("falls back to the legacy single webhook endpoint", async () => {
    const fetcher = vi.fn(async (input: string | URL | Request) =>
      String(input).includes("/webhooks")
        ? jsonResponse({}, 404)
        : jsonResponse({
            url: "https://x.supabase.co/functions/v1/asaas-webhook",
            enabled: true,
            interrupted: true,
          }),
    );
    expect(await readAsaasWebhookHealth(fetcher, TOKEN)).toEqual({
      state: "interrupted",
      webhooks: 1,
    });
  });
});

describe("reconciliation events", () => {
  it("builds the webhook's PAYMENT_RECEIVED with a deterministic event id", () => {
    expect(reconciliationEvent(payment("pay_1"))).toEqual({
      eventId: "eva_reconcile_pay_1",
      eventType: "PAYMENT_RECEIVED",
      paymentId: "pay_1",
      paymentStatus: "RECEIVED",
      grossAmountCents: 3990,
      netAmountCents: 3890,
      externalReference: null,
      paymentDate: "2026-10-23",
      category: "RECEIVED",
    });
  });

  it("keeps the monthly subscription evidence the renewal hook needs", () => {
    expect(
      reconciliationEvent(
        payment("pay_9", {
          subscription: "sub_1",
          customer: "cus_000001",
          dueDate: "2026-10-23",
          invoiceUrl: "https://www.asaas.com/i/abc",
        }),
      ),
    ).toMatchObject({
      subscriptionId: "sub_1",
      customerId: "cus_000001",
      dueDate: "2026-10-23",
      paymentUrl: "https://www.asaas.com/i/abc",
    });
  });

  it("skips deleted, not received or malformed payments", () => {
    expect(reconciliationEvent(payment("pay_1", { deleted: true }))).toBeNull();
    expect(reconciliationEvent(payment("pay_1", { status: "CONFIRMED" }))).toBeNull();
    expect(reconciliationEvent(payment("pay_1", { value: 39.999 }))).toBeNull();
    expect(reconciliationEvent(payment("x".repeat(242)))).toBeNull();
  });
});

describe("runAsaasReconciliation", () => {
  it("does nothing while the mode flag is off", async () => {
    const rpc = service();
    const { fetcher } = asaasFetcher([]);
    const token = vi.fn();
    expect(
      await runAsaasReconciliation({
        service: rpc,
        env: env({}),
        resolveConnection: connection,
        token,
        fetcher,
      }),
    ).toEqual({ enabled: false, ran: false, reason: "disabled", externalEffects: false });
    expect(rpc.rpc).not.toHaveBeenCalled();
    expect(fetcher).not.toHaveBeenCalled();
    expect(token).not.toHaveBeenCalled();
  });

  it("reports a bad setting without touching Asaas", async () => {
    const rpc = service();
    const { fetcher } = asaasFetcher([]);
    const receipt = await runAsaasReconciliation({
      service: rpc,
      env: env({ EVA_ASAAS_RECONCILIATION_MODE: "fix" }),
      resolveConnection: connection,
      token: async () => TOKEN,
      fetcher,
    });
    expect(receipt.configError).toBe("asaas_reconciliation_config_invalid");
    expect(fetcher).not.toHaveBeenCalled();
  });

  it("needs the singleton production connection", async () => {
    const rpc = service();
    const receipt = await runAsaasReconciliation({
      service: rpc,
      env: env({ EVA_ASAAS_RECONCILIATION_MODE: "repair" }),
      resolveConnection: () => null,
      token: async () => TOKEN,
    });
    expect(receipt).toMatchObject({ ran: false, reason: "provider_unavailable" });
    expect(rpc.rpc).not.toHaveBeenCalled();
  });

  it("skips Asaas when the database says the run is not due", async () => {
    const rpc = service({
      eva_finance_asaas_reconciliation_begin: {
        started: false,
        reason: "not_due",
        externalEffects: false,
      },
    });
    const { fetcher } = asaasFetcher([]);
    const receipt = await runAsaasReconciliation({
      service: rpc,
      env: env({ EVA_ASAAS_RECONCILIATION_MODE: "repair" }),
      resolveConnection: connection,
      token: async () => TOKEN,
      fetcher,
    });
    expect(receipt).toMatchObject({ ran: false, reason: "not_due" });
    expect(fetcher).not.toHaveBeenCalled();
    expect(rpc.calls.map((call) => call.name)).toEqual(["eva_finance_asaas_reconciliation_begin"]);
  });

  it("hands normalized events to the database and finishes with the webhook state", async () => {
    const rpc = service();
    const { fetcher } = asaasFetcher(
      [{ data: [payment("pay_1"), payment("pay_2")], hasMore: false }],
      {
        data: [
          {
            url: "https://x.supabase.co/functions/v1/asaas-webhook",
            enabled: true,
            interrupted: true,
          },
        ],
      },
    );
    const log = vi.spyOn(console, "error").mockImplementation(() => {});
    const receipt = await runAsaasReconciliation({
      service: rpc,
      env: env({
        EVA_ASAAS_RECONCILIATION_MODE: "repair",
        EVA_ASAAS_RECONCILIATION_ALERTS: "true",
      }),
      resolveConnection: connection,
      token: async () => ` ${TOKEN} `,
      fetcher,
    });
    log.mockRestore();
    expect(rpc.calls.map((call) => call.name)).toEqual([
      "eva_finance_asaas_reconciliation_begin",
      "eva_finance_asaas_reconciliation_ingest",
      "eva_finance_asaas_reconciliation_finish",
    ]);
    expect(rpc.calls[0].parameters).toEqual({
      p_empresa_id: EMPRESA,
      p_account_ref: "acc-prod",
      p_mode: "repair",
      p_min_interval_seconds: 900,
    });
    const ingest = rpc.calls[1].parameters;
    expect(ingest.p_run_id).toBe(RUN);
    expect(ingest.p_grace_seconds).toBe(600);
    expect((ingest.p_events as { eventId: string }[]).map((event) => event.eventId)).toEqual([
      "eva_reconcile_pay_1",
      "eva_reconcile_pay_2",
    ]);
    expect(rpc.calls[2].parameters).toEqual({
      p_run_id: RUN,
      p_error_code: null,
      p_truncated: false,
      p_webhook: { state: "interrupted", webhooks: 1 },
      p_alerts: true,
    });
    expect(receipt).toMatchObject({
      enabled: true,
      ran: true,
      fetched: 2,
      present: 1,
      injected: 1,
      webhook: "interrupted",
      externalEffects: false,
    });
    for (const [, init] of fetcher.mock.calls) expect(init?.method).toBe("GET");
  });

  it("closes the run as failed when Asaas cannot be read", async () => {
    const rpc = service();
    const fetcher = vi.fn(async () => jsonResponse({}, 503));
    const receipt = await runAsaasReconciliation({
      service: rpc,
      env: env({ EVA_ASAAS_RECONCILIATION_MODE: "observe" }),
      resolveConnection: connection,
      token: async () => TOKEN,
      fetcher,
    });
    expect(receipt.errorCode).toBe("payments_http_503");
    const finish = rpc.calls.find(
      (call) => call.name === "eva_finance_asaas_reconciliation_finish",
    );
    expect(finish?.parameters).toMatchObject({
      p_error_code: "payments_http_503",
      p_webhook: { state: "unavailable" },
      p_alerts: false,
    });
  });

  it("closes the run as failed without a credential", async () => {
    const rpc = service();
    const { fetcher } = asaasFetcher([]);
    const receipt = await runAsaasReconciliation({
      service: rpc,
      env: env({ EVA_ASAAS_RECONCILIATION_MODE: "repair" }),
      resolveConnection: connection,
      token: async () => null,
      fetcher,
    });
    expect(receipt.errorCode).toBe("credential_unavailable");
    expect(fetcher).not.toHaveBeenCalled();
  });
});

describe("cash receipts and SaaS references", () => {
  const webhooks = { data: [] };
  const run = (rpc: ReturnType<typeof service>, fetcher: never, extra = {}) =>
    runAsaasReconciliation({
      service: rpc,
      env: env({ EVA_ASAAS_RECONCILIATION_MODE: "repair", ...extra }),
      resolveConnection: connection,
      token: async () => TOKEN,
      fetcher,
    });

  it("normalizes a cash receipt as observation only", () => {
    expect(reconciliationCashEvent(payment("pay_1", { status: "RECEIVED_IN_CASH" }))).toMatchObject(
      {
        eventId: "eva_reconcile_cash_pay_1",
        eventType: "PAYMENT_RECEIVED_IN_CASH",
        paymentStatus: "RECEIVED_IN_CASH",
        category: "OBSERVE",
      },
    );
    expect(reconciliationCashEvent(payment("pay_1"))).toBeNull();
    expect(
      reconciliationCashEvent(payment("pay_1", { status: "RECEIVED_IN_CASH", deleted: true })),
    ).toBeNull();
  });

  it("does not read cash without the switch", async () => {
    const rpc = service();
    const { fetcher, requests } = asaasFetcher(
      [{ data: [payment("pay_1")], hasMore: false }],
      webhooks,
    );
    await run(rpc, fetcher as never);
    expect(requests.filter((request) => request.url.includes("RECEIVED_IN_CASH"))).toEqual([]);
  });

  it("reads cash after the received ingest and sums the database receipts", async () => {
    const rpc = service({
      eva_finance_asaas_reconciliation_ingest: {
        present: 0,
        injected: 0,
        missing: 0,
        pendingGrace: 0,
        invalid: 0,
        saasSkipped: 1,
        cashSeen: 1,
        paymentIds: [],
        externalEffects: false,
      },
    });
    const { fetcher, requests } = asaasFetcher(
      [
        { data: [payment("pay_1")], hasMore: false },
        { data: [payment("pay_2", { status: "RECEIVED_IN_CASH" })], hasMore: false },
      ],
      webhooks,
    );
    const receipt = await run(rpc, fetcher as never, { EVA_ASAAS_RECONCILIATION_CASH: "true" });
    expect(requests.some((request) => request.url.includes("status=RECEIVED_IN_CASH"))).toBe(true);
    expect(receipt).toMatchObject({ fetched: 2, saasSkipped: 2, cashSeen: 2 });
    const ingests = rpc.calls.filter(
      (call) => call.name === "eva_finance_asaas_reconciliation_ingest",
    );
    expect(
      ingests.map((call) => (call.parameters.p_events as { eventId: string }[])[0].eventId),
    ).toEqual(["eva_reconcile_pay_1", "eva_reconcile_cash_pay_2"]);
  });

  it("keeps the received ingest when the cash read fails", async () => {
    const rpc = service();
    let page = 0;
    const fetcher = vi.fn(async (input: string | URL | Request) => {
      if (String(input).includes("/webhooks")) return jsonResponse(webhooks);
      page += 1;
      return page === 1
        ? jsonResponse({ data: [payment("pay_1")], hasMore: false })
        : jsonResponse({}, 500);
    });
    const receipt = await run(rpc, fetcher as never, { EVA_ASAAS_RECONCILIATION_CASH: "true" });
    expect(receipt.errorCode).toBe("payments_http_500");
    expect(
      rpc.calls.filter((call) => call.name === "eva_finance_asaas_reconciliation_ingest"),
    ).toHaveLength(1);
  });

  it("refuses a typo in the cash switch", () => {
    expect(() =>
      readAsaasReconciliationConfig(env({ EVA_ASAAS_RECONCILIATION_CASH: "yes" })),
    ).toThrow("asaas_reconciliation_config_invalid");
  });
});

describe("inbox worker wiring", () => {
  it("isolates a failed SaaS reconciliation and keeps the receipt without it", async () => {
    const process = async () => ({ claimed: 0, processed: 0, held: 0, externalEffects: false });
    const failing = createAsaasInboxWorkerHandler({
      authorize: () => true,
      process,
      saasReconcile: async () => {
        throw new Error("boom");
      },
    });
    const log = vi.spyOn(console, "error").mockImplementation(() => {});
    const failed = await failing(new Request("https://unit.invalid", { method: "POST" }));
    log.mockRestore();
    expect(failed.status).toBe(200);
    expect(await failed.json()).toMatchObject({
      gestorSaasReconciliation: { error: "gestor_saas_reconciliation_unavailable" },
    });
    const idle = createAsaasInboxWorkerHandler({
      authorize: () => true,
      process,
      saasReconcile: async () => null,
    });
    const quiet = await idle(new Request("https://unit.invalid", { method: "POST" }));
    expect(await quiet.json()).toEqual(await process());
  });

  it("reconciles before posting and isolates a reconciliation failure", async () => {
    const order: string[] = [];
    const handler = createAsaasInboxWorkerHandler({
      authorize: () => true,
      reconcile: async () => {
        order.push("reconcile");
        throw new Error("boom");
      },
      process: async () => {
        order.push("process");
        return { claimed: 1, processed: 1, held: 0, externalEffects: false };
      },
    });
    const response = await handler(new Request("https://unit.invalid", { method: "POST" }));
    expect(response.status).toBe(200);
    expect(order).toEqual(["reconcile", "process"]);
    expect(await response.json()).toEqual({
      claimed: 1,
      processed: 1,
      held: 0,
      externalEffects: false,
      asaasReconciliation: { error: "asaas_reconciliation_unavailable", externalEffects: false },
    });
  });

  it("is wired in the Edge Function with the server-side connection and token", async () => {
    const source = await readFile(
      resolve(process.cwd(), "supabase/functions/asaas-payment-inbox-worker/index.ts"),
      "utf8",
    );
    expect(source).toContain("runAsaasReconciliation({");
    expect(source).toContain("resolveConnection: resolveSingleProductionAsaasConnection");
    expect(source).toContain("asaasRuntimeToken(service)");
  });
});
