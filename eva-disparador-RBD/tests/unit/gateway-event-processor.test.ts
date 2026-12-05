import { afterEach, describe, expect, it, vi } from "vitest";
import { FakePaglogProvider } from "../../supabase/functions/_shared/payments/fake-paglog.ts";
import {
  createGatewayEventStore,
  processGatewayEvents,
  type ClaimedGatewayEvent,
  type GatewayEventAdapter,
  type GatewayEventFinish,
  type GatewayEventStatus,
  type GatewayEventStore,
} from "../../supabase/functions/_shared/payments/gateway-event-processor.ts";
import { paglogEventAdapter } from "../../supabase/functions/_shared/payments/paglog-webhook.ts";

// Caixa em memória com as regras de eva_gateway_event_finish que importam ao processador. O SQL de
// verdade é coberto por supabase/tests/database/eva_gateway_event_inbox.test.sql.
function memoryInbox(events: ClaimedGatewayEvent[]) {
  const pending = new Map(events.map((event) => [event.id, event]));
  const providerEvents = new Set<string>();
  const settlements = new Map<string, string>();
  const finished: GatewayEventFinish[] = [];
  const store: GatewayEventStore = {
    claim: async () => [...pending.values()],
    async finish(input) {
      finished.push(input);
      let status: GatewayEventStatus = input.status;
      let settled = false;
      if (input.canonical && providerEvents.has(input.canonical.eventId)) {
        status = "IGNORED";
      } else if (input.canonical) {
        providerEvents.add(input.canonical.eventId);
      }
      if (status === "PROCESSED" && input.canonical) {
        if (settlements.has(input.canonical.externalChargeId)) status = "IGNORED";
        else {
          settlements.set(input.canonical.externalChargeId, input.canonical.amountCents ?? "");
          settled = true;
        }
      }
      if (status !== "WAITING") pending.delete(input.id);
      return { status, settled };
    },
  };
  return { store, pending, settlements, finished };
}

const fake = new FakePaglogProvider("fixture-signing-secret");
const fakeAdapter: GatewayEventAdapter = { provider: fake, isBlocked: () => false };

async function signedEvent(id: string, payload: Record<string, unknown>) {
  const { body, signature } = await fake.signWebhook({
    occurredAt: "2026-11-05T12:00:00.000Z",
    chargeId: "charge-1",
    amountCents: "3990",
    ...payload,
  });
  return { id, rawBody: body, headers: { "x-fake-paglog-signature": signature } };
}

const run = (store: GatewayEventStore, adapter: GatewayEventAdapter) =>
  processGatewayEvents({ providerKey: "fake", adapter, store });

afterEach(() => vi.restoreAllMocks());

describe("processador da caixa de eventos de gateway", () => {
  it("dá baixa de cobrança com evento verificado, sem levar o corpo adiante", async () => {
    const inbox = memoryInbox([
      await signedEvent("row-1", { id: "evt-1", type: "PAYMENT_CONFIRMED", name: "Fulana" }),
    ]);
    const receipt = await run(inbox.store, fakeAdapter);
    expect(receipt).toMatchObject({ claimed: 1, processed: 1, settled: 1, externalEffects: false });
    expect(inbox.settlements.get("charge-1")).toBe("3990");
    expect(JSON.stringify(inbox.finished)).not.toContain("Fulana");
  });

  it("evento repetido não repete o efeito, nem na mesma rodada nem na seguinte", async () => {
    const event = { id: "evt-1", type: "PAYMENT_CONFIRMED" };
    const inbox = memoryInbox([
      await signedEvent("row-1", event),
      await signedEvent("row-2", { ...event, extra: "outro corpo" }),
    ]);
    const receipt = await run(inbox.store, fakeAdapter);
    expect(receipt).toMatchObject({ processed: 1, ignored: 1, settled: 1 });
    expect(inbox.settlements.size).toBe(1);
    expect(await run(inbox.store, fakeAdapter)).toMatchObject({ claimed: 0, settled: 0 });
  });

  it("confirmado e liquidado da mesma cobrança dão uma baixa só", async () => {
    const inbox = memoryInbox([
      await signedEvent("row-1", { id: "evt-1", type: "PAYMENT_CONFIRMED" }),
      await signedEvent("row-2", { id: "evt-2", type: "PAYMENT_SETTLED" }),
    ]);
    expect(await run(inbox.store, fakeAdapter)).toMatchObject({ settled: 1, ignored: 1 });
  });

  it("assinatura inválida vira DEAD, sem efeito e sem evento canônico", async () => {
    const event = await signedEvent("row-1", { id: "evt-1", type: "PAYMENT_CONFIRMED" });
    const inbox = memoryInbox([
      { ...event, headers: { "x-fake-paglog-signature": "0".repeat(64) } },
    ]);
    expect(await run(inbox.store, fakeAdapter)).toMatchObject({ dead: 1, settled: 0 });
    expect(inbox.finished).toEqual([
      {
        id: "row-1",
        status: "DEAD",
        reason: "verification_failed",
        canonical: null,
        effect: null,
      },
    ]);
  });

  it("adapter bloqueado deixa o evento pendente em toda rodada e nunca dá baixa", async () => {
    const inbox = memoryInbox([
      await signedEvent("row-1", { id: "evt-1", type: "PAYMENT_CONFIRMED" }),
    ]);
    for (let round = 0; round < 3; round += 1) {
      expect(await run(inbox.store, paglogEventAdapter)).toMatchObject({ waiting: 1, settled: 0 });
    }
    expect(inbox.pending.has("row-1")).toBe(true);
    expect(inbox.settlements.size).toBe(0);
    expect(inbox.finished.every((item) => item.reason === "provider_adapter_blocked")).toBe(true);
  });

  it("evento pendente é baixado depois que o adapter deixa de estar bloqueado", async () => {
    const inbox = memoryInbox([
      await signedEvent("row-1", { id: "evt-1", type: "PAYMENT_CONFIRMED" }),
    ]);
    await run(inbox.store, paglogEventAdapter);
    expect(await run(inbox.store, fakeAdapter)).toMatchObject({ processed: 1, settled: 1 });
  });

  it("tipo sem tratamento fica pendente com o evento canônico, sem efeito", async () => {
    const inbox = memoryInbox([
      await signedEvent("row-1", { id: "evt-1", type: "TRANSFER_DONE" }),
      await signedEvent("row-2", { id: "evt-2", type: "CHARGEBACK" }),
    ]);
    expect(await run(inbox.store, fakeAdapter)).toMatchObject({ waiting: 2, settled: 0 });
    expect(inbox.finished[0]).toMatchObject({
      status: "WAITING",
      reason: "event_handler_missing",
      canonical: { eventType: "TRANSFER_DONE" },
    });
  });

  it("id canônico inválido vira DEAD", async () => {
    const inbox = memoryInbox([
      await signedEvent("row-1", { id: "id com espaço", type: "PAYMENT_CONFIRMED" }),
    ]);
    expect(await run(inbox.store, fakeAdapter)).toMatchObject({ dead: 1, settled: 0 });
  });

  it("falha ao fechar um evento não derruba a rodada nem loga corpo", async () => {
    const log = vi.spyOn(console, "error").mockImplementation(() => undefined);
    const events = [
      await signedEvent("row-1", { id: "evt-1", type: "PAYMENT_CONFIRMED", name: "Fulana" }),
      await signedEvent("row-2", { id: "evt-2", type: "PAYMENT_CONFIRMED", chargeId: "charge-2" }),
    ];
    const inbox = memoryInbox(events);
    const finish = inbox.store.finish;
    let calls = 0;
    const store: GatewayEventStore = {
      ...inbox.store,
      finish: async (input) => {
        calls += 1;
        if (calls === 1) throw new Error("gateway_event_finish_unavailable");
        return finish(input);
      },
    };
    expect(await run(store, fakeAdapter)).toMatchObject({ failed: 1, processed: 1, settled: 1 });
    const logged = JSON.stringify(log.mock.calls);
    expect(logged).not.toContain("Fulana");
    expect(logged).not.toContain("x-fake-paglog-signature");
  });
});

describe("adaptador de dados da caixa", () => {
  it("devolve os bytes exatos do corpo e manda só o canônico ao banco", async () => {
    const event = await signedEvent("row-1", { id: "evt-1", type: "PAYMENT_CONFIRMED" });
    const rpc = vi.fn(async (name: string) =>
      name === "eva_gateway_event_claim"
        ? {
            data: {
              events: [
                {
                  id: event.id,
                  rawBodyBase64: btoa(String.fromCharCode(...event.rawBody)),
                  headers: event.headers,
                },
              ],
            },
            error: null,
          }
        : { data: { status: "PROCESSED", settled: true }, error: null },
    );
    const receipt = await processGatewayEvents({
      providerKey: "fake",
      adapter: fakeAdapter,
      store: createGatewayEventStore({ rpc }),
    });
    expect(receipt).toMatchObject({ processed: 1, settled: 1 });
    expect(rpc).toHaveBeenLastCalledWith("eva_gateway_event_finish", {
      p_event_id: "row-1",
      p_status: "PROCESSED",
      p_reason: null,
      p_canonical: {
        eventId: "evt-1",
        eventType: "PAYMENT_CONFIRMED",
        occurredAt: "2026-11-05T12:00:00.000Z",
        externalChargeId: "charge-1",
        amountCents: "3990",
      },
      p_effect: "charge_settlement",
    });
  });

  it("banco indisponível na leitura sobe erro sem detalhe", async () => {
    const store = createGatewayEventStore({
      rpc: async () => ({ data: null, error: { message: "boom" } }),
    });
    await expect(store.claim("fake", 10)).rejects.toThrow("gateway_event_claim_unavailable");
  });
});
