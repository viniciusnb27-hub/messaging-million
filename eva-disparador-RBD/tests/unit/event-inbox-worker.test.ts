import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import { describe, expect, it } from "vitest";
import {
  eventInboxWorkerFlags,
  runEventInboxWorker,
} from "../../supabase/functions/_shared/event-inbox-worker.ts";

type Call = { name: string; parameters: Record<string, unknown> };

function fakeService(responses: Record<string, unknown[]>) {
  const calls: Call[] = [];
  return {
    calls,
    rpc: async (name: string, parameters: Record<string, unknown>) => {
      calls.push({ name, parameters });
      const queue = responses[name] ?? [];
      return { data: queue.length > 1 ? queue.shift() : queue[0], error: null };
    },
  };
}

const round = (claimed: number) => ({
  claimed,
  processed: claimed,
  waiting: 0,
  ignored: 0,
  dead: 0,
  externalEffects: false,
});

describe("caixa de eventos única (eva-event-inbox-worker)", () => {
  it("nasce com todas as flags desligadas", () => {
    expect(eventInboxWorkerFlags({})).toEqual({
      productEvents: false,
      asaasRequeueCorrelated: false,
      customerAccounts: false,
    });
    expect(
      eventInboxWorkerFlags({ EVA_EVENT_INBOX_PRODUCT_EVENTS_ENABLED: "1" }).productEvents,
    ).toBe(false);
  });

  it("sem flag não chama nenhuma RPC", async () => {
    const service = fakeService({});
    const receipt = await runEventInboxWorker(service, eventInboxWorkerFlags({}));
    expect(service.calls).toEqual([]);
    expect(receipt.externalEffects).toBe(false);
  });

  it("esvazia a fila em rodadas de 100 e para quando a rodada vem incompleta", async () => {
    const service = fakeService({ eva_event_inbox_process: [round(100), round(100), round(7)] });
    const receipt = await runEventInboxWorker(service, {
      productEvents: true,
      asaasRequeueCorrelated: false,
      customerAccounts: false,
    });
    expect(receipt.rounds).toBe(3);
    expect(receipt.claimed).toBe(207);
    expect(service.calls.every((call) => call.parameters.p_limit === 100)).toBe(true);
  });

  it("respeita o tempo da rodada", async () => {
    let clock = 0;
    const service = fakeService({ eva_event_inbox_process: [round(100)] });
    const receipt = await runEventInboxWorker(
      {
        rpc: async (name, parameters) => {
          clock += 30_000;
          return service.rpc(name, parameters);
        },
      },
      { productEvents: true, asaasRequeueCorrelated: false, customerAccounts: false },
      { budgetMs: 40_000, now: () => clock },
    );
    expect(receipt.rounds).toBe(2);
  });

  it("recusa resposta com efeito externo ou contagem inválida", async () => {
    await expect(
      runEventInboxWorker(
        fakeService({ eva_event_inbox_process: [{ ...round(1), externalEffects: true }] }),
        { productEvents: true, asaasRequeueCorrelated: false, customerAccounts: false },
      ),
    ).rejects.toThrow("event_inbox_worker_unavailable");
    await expect(
      runEventInboxWorker(
        fakeService({
          eva_finance_asaas_inbox_requeue_correlated: [{ requeued: -1, externalEffects: false }],
        }),
        { productEvents: false, asaasRequeueCorrelated: true, customerAccounts: false },
      ),
    ).rejects.toThrow("event_inbox_worker_unavailable");
  });

  it("chama destrave Asaas e contas de cliente só com as flags próprias", async () => {
    const service = fakeService({
      eva_finance_asaas_inbox_requeue_correlated: [{ requeued: 3, externalEffects: false }],
      eva_billing_customer_accounts_inbox_process: [{ accounts: [{}, {}], externalEffects: false }],
    });
    const receipt = await runEventInboxWorker(service, {
      productEvents: false,
      asaasRequeueCorrelated: true,
      customerAccounts: true,
    });
    expect(receipt.asaasRequeued).toBe(3);
    expect(receipt.customerAccounts).toBe(2);
    expect(service.calls.map((call) => call.name)).toEqual([
      "eva_finance_asaas_inbox_requeue_correlated",
      "eva_billing_customer_accounts_inbox_process",
    ]);
  });

  it("não mexe no worker da MobiMedical", async () => {
    const edge = await readFile(
      resolve(process.cwd(), "supabase/functions/eva-event-inbox-worker/index.ts"),
      "utf8",
    );
    expect(edge).toContain("requireInternalRequest(request)");
    expect(edge).not.toContain("asaas-payment-inbox-worker.ts");
    const scheduler = await readFile(resolve(process.cwd(), "scripts/eva-scheduler.mjs"), "utf8");
    expect(scheduler).toContain('env.EVA_EVENT_INBOX_WORKER_ENABLED === "true"');
  });
});
