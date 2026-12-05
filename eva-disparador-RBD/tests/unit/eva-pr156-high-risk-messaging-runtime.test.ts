import { describe, expect, it, vi } from "vitest";
import { createBlastContactHandler } from "../../workers/eva-queue/src/handlers/blast-contact";

// Janela dura 8h–20h (Brasília): os testes de envio rodam às 12h de Brasília.
const insideSendWindow = () => new Date("2026-11-16T15:00:00.000Z");
import { dispatchTextThroughProvider } from "../../workers/eva-queue/src/provider-adapter";
import type { ClaimedEvaJob } from "../../workers/eva-queue/src/types";

const job: ClaimedEvaJob = {
  msg_id: 71,
  read_ct: 1,
  enqueued_at: "2026-08-20T12:00:00.000Z",
  vt: "2026-08-20T12:01:00.000Z",
  message: {
    v: 1,
    job_type: "blast_contact",
    empresa_id: "empresa-1",
    aggregate_id: "contact-1",
    correlation_id: "correlation-1",
    campaign_id: "campaign-1",
    created_at: "2026-08-20T12:00:00.000Z",
  },
};

function queryResult(data: unknown) {
  const query = {
    select: vi.fn(() => query),
    eq: vi.fn(() => query),
    maybeSingle: vi.fn(async () => ({ data, error: null })),
  };
  return query;
}

describe("PR156 high-risk messaging: real queue handler boundaries", () => {
  it("[HIGH_RISK:mass_send_real_off_without_go] stops the actual blast entrypoint before any database, queue, or provider operation", async () => {
    const db = { from: vi.fn() } as any;
    const sendQueue = vi.fn();
    const provider = { getInstanceStatus: vi.fn(), sendText: vi.fn() };
    const handler = createBlastContactHandler({
      now: insideSendWindow,
      db,
      sendQueue,
      outboundMessagesEnabled: false,
      dispatchProvider: provider,
    });

    await expect(handler(job, new AbortController().signal)).resolves.toEqual({
      kind: "retry",
      delaySeconds: 300,
      safeError: "Envio externo desabilitado no worker.",
    });
    expect(db.from).not.toHaveBeenCalled();
    expect(sendQueue).not.toHaveBeenCalled();
    expect(provider.getInstanceStatus).not.toHaveBeenCalled();
    expect(provider.sendText).not.toHaveBeenCalled();
  });

  it("[HIGH_RISK:dispatch_unknown_no_blind_retry] routes an unknown delivery only to internal reconciliation and never to a provider", async () => {
    const contact = {
      id: "contact-1",
      campaign_id: "campaign-1",
      phone: "+5511999999999",
      name: null,
      metadata: null,
      status: "delivery_unknown",
      attempt_count: 1,
      claimed_at: null,
      claim_token: null,
      queue_message_id: 71,
      queue_lane: "eva_outbound_b2b",
      lead_id: null,
      cnpj_digits: null,
      destination_hash: null,
      provider_message_id: null,
    };
    const campaign = {
      id: "campaign-1",
      empresa_id: "empresa-1",
      user_id: "user-1",
      agent_id: "agent-1",
      status: "running",
      interval_seconds: 30,
    };
    const db = {
      from: vi.fn((table: string) => queryResult(table === "blast_contacts" ? contact : campaign)),
    } as any;
    const sendQueue = vi.fn(async () => undefined);
    const provider = { getInstanceStatus: vi.fn(), sendText: vi.fn() };
    const handler = createBlastContactHandler({
      now: insideSendWindow,
      db,
      sendQueue,
      outboundMessagesEnabled: true,
      dispatchProvider: provider,
    });

    await expect(handler(job, new AbortController().signal)).resolves.toEqual({ kind: "ack" });
    expect(sendQueue).toHaveBeenCalledWith(
      "eva_reconcile",
      expect.objectContaining({
        job_type: "reconcile_delivery",
        aggregate_id: "contact-1",
        empresa_id: "empresa-1",
      }),
      0,
    );
    expect(provider.getInstanceStatus).not.toHaveBeenCalled();
    expect(provider.sendText).not.toHaveBeenCalled();
  });

  it("[HIGH_RISK:one_provider_independent_dispatch_abstraction] routes the worker egress call through an injectable provider port", async () => {
    const internalFakeProvider = {
      getInstanceStatus: vi.fn(),
      sendText: vi.fn(async () => ({
        ok: true as const,
        outcome: "confirmed" as const,
        httpStatus: 200,
        providerCode: null,
        messageId: "fake-message-1",
        category: "ok" as const,
        message: "confirmed",
        raw: { externalEffects: false },
      })),
    };
    await expect(
      dispatchTextThroughProvider(
        internalFakeProvider,
        { instance_name: "internal-fake" },
        "+5511999999999",
        "mensagem de teste",
        { requestTimeoutMs: 50 },
      ),
    ).resolves.toMatchObject({ messageId: "fake-message-1" });
    expect(internalFakeProvider.sendText).toHaveBeenCalledWith(
      expect.objectContaining({ instance_name: "internal-fake" }),
      "+5511999999999",
      "mensagem de teste",
      { requestTimeoutMs: 50 },
    );
  });
});
