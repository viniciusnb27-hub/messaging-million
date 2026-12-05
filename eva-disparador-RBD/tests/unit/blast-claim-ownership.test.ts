import { describe, expect, it, vi } from "vitest";
import { createBlastContactHandler } from "../../workers/eva-queue/src/handlers/blast-contact";

// Janela dura 8h–20h (Brasília): os testes de envio rodam às 12h de Brasília.
const insideSendWindow = () => new Date("2026-11-16T15:00:00.000Z");
import type { ClaimedEvaJob } from "../../workers/eva-queue/src/types";

const job: ClaimedEvaJob = {
  msg_id: 71,
  read_ct: 1,
  enqueued_at: "2026-09-05T12:00:00.000Z",
  vt: "2026-09-05T12:01:00.000Z",
  message: {
    v: 1,
    job_type: "blast_contact",
    empresa_id: "empresa-1",
    aggregate_id: "contact-1",
    correlation_id: "correlation-1",
    campaign_id: "campaign-1",
    created_at: "2026-09-05T12:00:00.000Z",
  },
};

type ContactState = Record<string, unknown>;
type Filter = { operator: "eq" | "is" | "in" | "neq" | "lt"; column: string; value: unknown };

function matches(row: Record<string, unknown>, filters: Filter[]) {
  return filters.every((filter) => {
    const value = row[filter.column];
    if (filter.operator === "eq" || filter.operator === "is") return value === filter.value;
    if (filter.operator === "neq") return value !== filter.value;
    if (filter.operator === "in")
      return Array.isArray(filter.value) && filter.value.includes(value);
    return typeof value === "string" && typeof filter.value === "string" && value < filter.value;
  });
}

function createStatefulDb(options: {
  campaignStatus?: "paused" | "running";
  takeoverBeforeCampaign?: boolean;
  takeoverOnAuthorization?: boolean;
  takeoverAfterProviderConfirmation?: boolean;
  authorizationAllowed?: boolean;
  assignmentAvailable?: boolean;
  assignmentProductKey?: "MOBIMEDICAL" | "FREEMOBI" | null;
  previousEffect?: "confirmed" | "unknown";
  /** Contato de campanha por segmento (blast_campaign_segments). */
  segmento?: string;
  segmentStatus?: "idle" | "running" | "paused" | "completed";
  segmentOpening?: string[];
  segmentReadError?: { code?: string; message: string };
  whatsappCheck?: string;
  whatsappCheckReadError?: { code?: string; message: string };
  safetyPolicy?: { enforce: boolean; openingMaxChars?: number };
}) {
  const contact: ContactState = {
    id: "contact-1",
    campaign_id: "campaign-1",
    phone: "+5511999999999",
    name: "Contato",
    metadata: null,
    status: "pending",
    attempt_count: 0,
    claimed_at: null,
    claim_token: null,
    queue_message_id: 71,
    queue_lane: "eva_outbound_b2b",
    queued_at: "2026-09-05T12:00:00.000Z",
    lead_id: null,
    cnpj_digits: null,
    destination_hash: null,
    provider_message_id: null,
    segmento: options.segmento ?? null,
    whatsapp_check: options.whatsappCheck ?? null,
  };
  const campaign = {
    id: "campaign-1",
    empresa_id: "empresa-1",
    user_id: "user-1",
    agent_id: "agent-1",
    status: "running",
    interval_seconds: 30,
    agents: {
      agent_config: [
        {
          first_prospecting_message: "Olá, {{name}}",
          prospecting_messages: null,
          agent_persona_name: null,
          company_name: null,
        },
      ],
    },
  };
  const updates: Record<string, unknown>[] = [];
  const rpc = vi.fn(async (name: string) => {
    if (name === "get_device_credentials_for_service") {
      return { data: [{ api_url: "https://fake.invalid", api_token: "fake" }], error: null };
    }
    if (name === "eva_reserve_authorized_whatsapp_device_dispatch") {
      return { data: { allowed: true, reason: "authorized" }, error: null };
    }
    if (name === "eva_external_effect_begin") {
      if (options.previousEffect)
        return {
          data: {
            allowed: false,
            status: options.previousEffect,
            providerMessageId: "previous-receipt",
          },
          error: null,
        };
      return { data: { allowed: true, status: "started" }, error: null };
    }
    if (name === "eva_blast_safety_policy") {
      return { data: options.safetyPolicy ?? null, error: null };
    }
    if (name === "eva_whatsapp_contact_blocked_for_product") {
      return { data: false, error: null };
    }
    if (name === "eva_external_effect_finish") {
      return { data: { finalized: true }, error: null };
    }
    if (name === "eva_finalize_authorized_whatsapp_device_dispatch") {
      return { data: { finalized: true }, error: null };
    }
    if (name === "eva_campaign_dispatch_authorize") {
      if (options.takeoverOnAuthorization) {
        Object.assign(contact, {
          status: "processing",
          claim_token: "claim-b",
          claimed_at: "2026-09-05T12:05:00.000Z",
          queue_message_id: job.msg_id,
          queue_lane: "eva_outbound_b2b",
          queued_at: "2026-09-05T12:00:00.000Z",
        });
      }
      return { data: { allowed: options.authorizationAllowed ?? false }, error: null };
    }
    return { data: null, error: null };
  });

  const from = vi.fn((table: string) => {
    const filters: Filter[] = [];
    let operation: "select" | "update" | "insert" = "select";
    let update: Record<string, unknown> = {};
    let usesMaybeSingle = false;
    let selected = "";
    const result = () => {
      if (table === "blast_campaign_segments" && operation === "select") {
        if (options.segmentReadError) return { data: null, error: options.segmentReadError };
        const row = {
          segmento: options.segmento,
          status: options.segmentStatus ?? "running",
          opening_messages: options.segmentOpening ?? [],
        };
        return { data: usesMaybeSingle ? row : [row], error: null };
      }
      if (
        table === "blast_contacts" &&
        operation === "select" &&
        selected === "whatsapp_check" &&
        options.whatsappCheckReadError
      ) {
        return { data: null, error: options.whatsappCheckReadError };
      }
      if (operation === "update" && table === "blast_contacts") {
        if (!matches(contact, filters)) return { data: null, error: null };
        updates.push(update);
        Object.assign(contact, update);
        return { data: { id: contact.id }, error: null };
      }
      if (table === "blast_contacts") {
        if (
          filters.some(
            (filter) =>
              filter.operator === "eq" && filter.column === "id" && filter.value === contact.id,
          )
        ) {
          return { data: { ...contact }, error: null };
        }
        return { data: usesMaybeSingle ? null : [], error: null };
      }
      if (table === "blast_campaigns") {
        if (options.takeoverBeforeCampaign) {
          Object.assign(contact, {
            status: "processing",
            claim_token: "claim-b",
            claimed_at: "2026-09-05T12:05:00.000Z",
            queue_message_id: job.msg_id,
            queue_lane: "eva_outbound_b2b",
          });
        }
        return {
          data: { ...campaign, status: options.campaignStatus ?? campaign.status },
          error: null,
        };
      }
      if (table === "agent_devices") {
        return {
          data: [
            {
              weight: 1,
              daily_limit: 100,
              lifecycle: "active",
              devices: {
                id: "device-1",
                user_id: "user-1",
                provider: "evolution",
                instance_name: "fake-instance",
                status: "connected",
                health_score: 1,
                circuit_open_until: null,
                last_health_check_at: new Date().toISOString(),
                provider_state: "connected",
              },
            },
          ],
          error: null,
        };
      }
      if (table === "device_empresa_assignments") {
        return {
          data:
            options.assignmentAvailable === false
              ? []
              : [
                  {
                    device_id: "device-1",
                    empresa_id: campaign.empresa_id,
                    product_key: options.assignmentProductKey ?? "MOBIMEDICAL",
                    released_at: null,
                  },
                ],
          error: null,
        };
      }
      if (table === "agents") {
        return { data: { pipelines: { product_key: "MOBIMEDICAL" } }, error: null };
      }
      if (table === "device_daily_usage" || table === "blacklist") return { data: [], error: null };
      if (table === "blast_delivery_attempts" && operation === "insert") {
        if (options.takeoverAfterProviderConfirmation) {
          Object.assign(contact, {
            status: "processing",
            claim_token: "claim-b",
            claimed_at: "2026-09-05T12:05:00.000Z",
            queue_message_id: job.msg_id,
            queue_lane: "eva_outbound_b2b",
          });
          return { data: null, error: { message: "persistence_failed" } };
        }
        return { data: null, error: null };
      }
      if (table === "blast_delivery_attempts" || table === "crm_lead_identities") {
        return { data: null, error: null };
      }
      if (table === "crm_contact_suppressions") return { data: [], count: 0, error: null };
      if (table === "conversations" && operation === "insert") {
        return { data: { id: "conversation-1" }, error: null };
      }
      return { data: null, error: null };
    };
    const query: any = {
      select: vi.fn((columns?: string) => {
        selected = columns ?? "";
        return query;
      }),
      update: vi.fn((value: Record<string, unknown>) => {
        operation = "update";
        update = value;
        return query;
      }),
      insert: vi.fn(() => {
        operation = "insert";
        return query;
      }),
      eq: vi.fn((column: string, value: unknown) => {
        filters.push({ operator: "eq", column, value });
        return query;
      }),
      is: vi.fn((column: string, value: unknown) => {
        filters.push({ operator: "is", column, value });
        return query;
      }),
      in: vi.fn((column: string, value: unknown) => {
        filters.push({ operator: "in", column, value });
        return query;
      }),
      neq: vi.fn((column: string, value: unknown) => {
        filters.push({ operator: "neq", column, value });
        return query;
      }),
      lt: vi.fn((column: string, value: unknown) => {
        filters.push({ operator: "lt", column, value });
        return query;
      }),
      order: vi.fn(() => query),
      limit: vi.fn(() => query),
      range: vi.fn(() => query),
      maybeSingle: vi.fn(async () => {
        usesMaybeSingle = true;
        return result();
      }),
      single: vi.fn(async () => result()),
      then: (
        resolveResult: (value: unknown) => unknown,
        rejectResult?: (reason: unknown) => unknown,
      ) => Promise.resolve(result()).then(resolveResult, rejectResult),
    };
    return query;
  });

  return { contact, updates, db: { from, rpc } as any };
}

describe("blast queue claim ownership", () => {
  it("fora da janela 8h–20h (Brasília) não assume o contato e volta depois das 8h", async () => {
    const { contact, db } = createStatefulDb({ authorizationAllowed: true });
    const provider = { getInstanceStatus: vi.fn(), sendText: vi.fn() } as any;
    const handler = createBlastContactHandler({
      // 21h de Brasília: faltam 11 horas para abrir.
      now: () => new Date("2026-11-17T00:00:00.000Z"),
      db,
      sendQueue: vi.fn(async () => undefined),
      outboundMessagesEnabled: true,
      dispatchProvider: provider,
    });

    const outcome = await handler(job, new AbortController().signal);
    expect(outcome).toMatchObject({
      kind: "retry",
      safeError: "Fora da janela de envio (8h às 20h, Brasília).",
    });
    const delay = (outcome as { delaySeconds: number }).delaySeconds;
    expect(delay).toBeGreaterThanOrEqual(11 * 3600);
    expect(delay).toBeLessThan(11 * 3600 + 300);
    expect(provider.sendText).not.toHaveBeenCalled();
    expect(contact).toMatchObject({ status: "pending", claim_token: null });
  });

  it("retries without sending when the device has no active assignment for the campaign company", async () => {
    const { contact, db } = createStatefulDb({
      authorizationAllowed: true,
      assignmentAvailable: false,
    });
    const provider = { getInstanceStatus: vi.fn(), sendText: vi.fn() } as any;
    const handler = createBlastContactHandler({
      now: insideSendWindow,
      db,
      sendQueue: vi.fn(async () => undefined),
      outboundMessagesEnabled: true,
      dispatchProvider: provider,
    });

    await expect(handler(job, new AbortController().signal)).resolves.toMatchObject({
      kind: "retry",
      safeError: "Nenhum dispositivo saudável com capacidade disponível.",
    });
    expect(provider.sendText).not.toHaveBeenCalled();
    expect(contact).toMatchObject({ status: "pending", claim_token: null });
  });

  it("retries without sending when the device assignment belongs to another product", async () => {
    const { contact, db } = createStatefulDb({
      authorizationAllowed: true,
      assignmentProductKey: "FREEMOBI",
    });
    const provider = { getInstanceStatus: vi.fn(), sendText: vi.fn() } as any;
    const handler = createBlastContactHandler({
      now: insideSendWindow,
      db,
      sendQueue: vi.fn(async () => undefined),
      outboundMessagesEnabled: true,
      dispatchProvider: provider,
    });

    await expect(handler(job, new AbortController().signal)).resolves.toMatchObject({
      kind: "retry",
      safeError: "Nenhum dispositivo saudável com capacidade disponível.",
    });
    expect(provider.sendText).not.toHaveBeenCalled();
    expect(contact).toMatchObject({ status: "pending", claim_token: null });
  });

  it("does not clear a successor claim during a pre-claim paused-campaign reconciliation", async () => {
    const { contact, db } = createStatefulDb({
      campaignStatus: "paused",
      takeoverBeforeCampaign: true,
    });
    const provider = { getInstanceStatus: vi.fn(), sendText: vi.fn() } as any;
    const handler = createBlastContactHandler({
      now: insideSendWindow,
      db,
      sendQueue: vi.fn(async () => undefined),
      outboundMessagesEnabled: true,
      dispatchProvider: provider,
    });

    await expect(handler(job, new AbortController().signal)).resolves.toEqual({ kind: "ack" });

    expect(provider.sendText).not.toHaveBeenCalled();
    expect(contact).toMatchObject({
      status: "processing",
      claim_token: "claim-b",
      queue_message_id: job.msg_id,
      queue_lane: "eva_outbound_b2b",
    });
  });

  it("acks a stale worker without clearing the successor claim when final authorization is denied", async () => {
    const { contact, db } = createStatefulDb({ takeoverOnAuthorization: true });
    const provider = { getInstanceStatus: vi.fn(), sendText: vi.fn() } as any;
    const handler = createBlastContactHandler({
      now: insideSendWindow,
      db,
      sendQueue: vi.fn(async () => undefined),
      outboundMessagesEnabled: true,
      dispatchProvider: provider,
    });

    await expect(handler(job, new AbortController().signal)).resolves.toEqual({ kind: "ack" });

    expect(provider.sendText).not.toHaveBeenCalled();
    expect(contact).toMatchObject({
      status: "processing",
      claim_token: "claim-b",
      queue_message_id: job.msg_id,
      queue_lane: "eva_outbound_b2b",
    });
  });

  it("clears its own claim after a legitimate authorization denial", async () => {
    const { contact, db } = createStatefulDb({ authorizationAllowed: false });
    const provider = { getInstanceStatus: vi.fn(), sendText: vi.fn() } as any;
    const handler = createBlastContactHandler({
      now: insideSendWindow,
      db,
      sendQueue: vi.fn(async () => undefined),
      outboundMessagesEnabled: true,
      dispatchProvider: provider,
    });

    await expect(handler(job, new AbortController().signal)).resolves.toEqual({ kind: "ack" });

    expect(provider.sendText).not.toHaveBeenCalled();
    expect(contact).toMatchObject({
      status: "pending",
      claim_token: null,
      queue_message_id: null,
      queue_lane: null,
    });
  });

  it.each(["confirmed", "unknown"] as const)(
    "never resends a previous %s external effect",
    async (previousEffect) => {
      const { contact, db } = createStatefulDb({ authorizationAllowed: true, previousEffect });
      const provider = { getInstanceStatus: vi.fn(), sendText: vi.fn() } as any;
      const handler = createBlastContactHandler({
        now: insideSendWindow,
        db,
        sendQueue: vi.fn(async () => undefined),
        outboundMessagesEnabled: true,
        dispatchProvider: provider,
      });
      await expect(handler(job, new AbortController().signal)).resolves.toEqual({ kind: "ack" });
      expect(provider.sendText).not.toHaveBeenCalled();
      expect(contact.status).toBe(previousEffect === "confirmed" ? "sent" : "delivery_unknown");
      expect(db.rpc.mock.calls.map(([name]: [string]) => name)).not.toContain(
        "eva_reserve_authorized_whatsapp_device_dispatch",
      );
    },
  );

  it("marks the contact sent when the owning worker receives a provider confirmation", async () => {
    const { contact, db } = createStatefulDb({ authorizationAllowed: true });
    const provider = {
      getInstanceStatus: vi.fn(),
      sendText: vi.fn(async () => ({
        ok: true as const,
        outcome: "confirmed" as const,
        httpStatus: 200,
        providerCode: null,
        messageId: "provider-message-1",
        category: "ok" as const,
        message: "confirmed",
        raw: {},
      })),
    } as any;
    const handler = createBlastContactHandler({
      now: insideSendWindow,
      db,
      sendQueue: vi.fn(async () => undefined),
      outboundMessagesEnabled: true,
      dispatchProvider: provider,
    });

    await expect(handler(job, new AbortController().signal)).resolves.toEqual({ kind: "ack" });

    expect(provider.sendText).toHaveBeenCalledOnce();
    expect(contact).toMatchObject({
      status: "sent",
      claim_token: null,
      queue_message_id: null,
      provider_message_id: "provider-message-1",
    });
  });

  it("does not enqueue reconciliation after provider confirmation loses the successor claim", async () => {
    const { contact, db } = createStatefulDb({
      authorizationAllowed: true,
      takeoverAfterProviderConfirmation: true,
    });
    const sendQueue = vi.fn(async () => undefined);
    const provider = {
      getInstanceStatus: vi.fn(),
      sendText: vi.fn(async () => ({
        ok: true as const,
        outcome: "confirmed" as const,
        httpStatus: 200,
        providerCode: null,
        messageId: "provider-message-1",
        category: "ok" as const,
        message: "confirmed",
        raw: {},
      })),
    } as any;
    const handler = createBlastContactHandler({
      now: insideSendWindow,
      db,
      sendQueue,
      outboundMessagesEnabled: true,
      dispatchProvider: provider,
    });

    await expect(handler(job, new AbortController().signal)).resolves.toEqual({ kind: "ack" });

    expect(provider.sendText).toHaveBeenCalledOnce();
    expect(sendQueue).not.toHaveBeenCalled();
    expect(contact).toMatchObject({
      status: "processing",
      claim_token: "claim-b",
      queue_message_id: job.msg_id,
      queue_lane: "eva_outbound_b2b",
    });
  });

  it("keeps the queue mapping for a legitimate retriable provider rejection", async () => {
    const { contact, db } = createStatefulDb({ authorizationAllowed: true });
    const provider = {
      getInstanceStatus: vi.fn(),
      sendText: vi.fn(async () => {
        throw { status: 429, category: "rate_limit", outcome: "rejected" };
      }),
    } as any;
    const handler = createBlastContactHandler({
      now: insideSendWindow,
      db,
      sendQueue: vi.fn(async () => undefined),
      outboundMessagesEnabled: true,
      dispatchProvider: provider,
    });

    await expect(handler(job, new AbortController().signal)).resolves.toMatchObject({
      kind: "retry",
    });

    expect(provider.sendText).toHaveBeenCalledOnce();
    expect(contact).toMatchObject({
      status: "pending",
      claim_token: null,
      queue_message_id: job.msg_id,
      queue_lane: "eva_outbound_b2b",
    });
  });

  it("acks a stale rate-limit retry without releasing the successor claim", async () => {
    const { contact, db } = createStatefulDb({ authorizationAllowed: true });
    const provider = {
      getInstanceStatus: vi.fn(),
      sendText: vi.fn(async () => {
        Object.assign(contact, {
          status: "processing",
          claim_token: "claim-b",
          claimed_at: "2026-09-05T12:05:00.000Z",
          queue_message_id: job.msg_id,
          queue_lane: "eva_outbound_b2b",
        });
        throw { status: 429, category: "rate_limit", outcome: "rejected" };
      }),
    } as any;
    const handler = createBlastContactHandler({
      now: insideSendWindow,
      db,
      sendQueue: vi.fn(async () => undefined),
      outboundMessagesEnabled: true,
      dispatchProvider: provider,
    });

    await expect(handler(job, new AbortController().signal)).resolves.toEqual({ kind: "ack" });

    expect(provider.sendText).toHaveBeenCalledOnce();
    expect(contact).toMatchObject({
      status: "processing",
      claim_token: "claim-b",
      queue_message_id: job.msg_id,
      queue_lane: "eva_outbound_b2b",
    });
  });

  it("acks a stale terminal retry without clearing the successor claim", async () => {
    const { contact, db } = createStatefulDb({ authorizationAllowed: true });
    const provider = {
      getInstanceStatus: vi.fn(),
      sendText: vi.fn(async () => {
        Object.assign(contact, {
          status: "processing",
          claim_token: "claim-b",
          claimed_at: "2026-09-05T12:05:00.000Z",
          queue_message_id: job.msg_id,
          queue_lane: "eva_outbound_b2b",
        });
        throw { status: 429, category: "rate_limit", outcome: "rejected" };
      }),
    } as any;
    const handler = createBlastContactHandler({
      now: insideSendWindow,
      db,
      sendQueue: vi.fn(async () => undefined),
      outboundMessagesEnabled: true,
      maxAttempts: 1,
      dispatchProvider: provider,
    });

    await expect(handler(job, new AbortController().signal)).resolves.toEqual({ kind: "ack" });

    expect(provider.sendText).toHaveBeenCalledOnce();
    expect(contact).toMatchObject({
      status: "processing",
      claim_token: "claim-b",
      queue_message_id: job.msg_id,
      queue_lane: "eva_outbound_b2b",
    });
  });

  describe("campanha por segmento", () => {
    const confirmed = {
      ok: true as const,
      outcome: "confirmed" as const,
      httpStatus: 200,
      providerCode: null,
      messageId: "provider-message-1",
      category: "ok" as const,
      message: "confirmed",
      raw: {},
    };
    function run(options: Parameters<typeof createStatefulDb>[0]) {
      const state = createStatefulDb({ authorizationAllowed: true, segmento: "mei", ...options });
      const provider = {
        getInstanceStatus: vi.fn(),
        sendText: vi.fn(async () => confirmed),
      } as any;
      const handler = createBlastContactHandler({
        now: insideSendWindow,
        db: state.db,
        sendQueue: vi.fn(async () => undefined),
        outboundMessagesEnabled: true,
        dispatchProvider: provider,
      });
      return { ...state, provider, result: handler(job, new AbortController().signal) };
    }

    it("não envia e volta a pending quando o segmento foi pausado", async () => {
      const { contact, provider, result } = run({ segmentStatus: "paused" });
      await expect(result).resolves.toEqual({ kind: "ack" });
      expect(provider.sendText).not.toHaveBeenCalled();
      expect(contact).toMatchObject({
        status: "pending",
        claim_token: null,
        queue_message_id: null,
      });
    });

    it("não envia quando não consegue ler o estado do segmento", async () => {
      const { provider, result } = run({ segmentReadError: { message: "boom" } });
      await expect(result).resolves.toMatchObject({ kind: "retry" });
      expect(provider.sendText).not.toHaveBeenCalled();
    });

    it("envia quando o segmento está rodando", async () => {
      const { provider, result } = run({ segmentStatus: "running" });
      await expect(result).resolves.toEqual({ kind: "ack" });
      expect(provider.sendText).toHaveBeenCalledOnce();
    });

    it("erro ao ler whatsapp_check que não seja 42703 solta o claim e não envia", async () => {
      const { contact, provider, result } = run({
        whatsappCheckReadError: { code: "XX000", message: "falha" },
      });
      await expect(result).resolves.toMatchObject({ kind: "retry" });
      expect(provider.sendText).not.toHaveBeenCalled();
      expect(contact).toMatchObject({ status: "pending", claim_token: null });
    });

    it("coluna inexistente (42703) segue como esquema antigo e envia", async () => {
      const { provider, result } = run({
        whatsappCheckReadError: { code: "42703", message: "column does not exist" },
      });
      await expect(result).resolves.toEqual({ kind: "ack" });
      expect(provider.sendText).toHaveBeenCalledOnce();
    });

    it("provedor sem /chat/check com whatsapp_check pending não envia", async () => {
      const { provider, result } = run({ whatsappCheck: "pending" });
      await result;
      expect(provider.sendText).not.toHaveBeenCalled();
    });

    it("abertura do segmento longa demais pausa a campanha com a política ligada e não envia", async () => {
      const { contact, provider, updates, result } = run({
        segmentOpening: ["x".repeat(400)],
        safetyPolicy: { enforce: true, openingMaxChars: 320 },
      });
      await expect(result).resolves.toEqual({ kind: "ack" });
      expect(provider.sendText).not.toHaveBeenCalled();
      expect(contact).toMatchObject({ status: "pending", claim_token: null });
      expect(updates.length).toBeGreaterThan(0);
    });

    it("abertura do segmento longa demais só avisa com a política desligada", async () => {
      const warn = vi.spyOn(console, "warn").mockImplementation(() => undefined);
      const { provider, result } = run({
        segmentOpening: ["x".repeat(400)],
        safetyPolicy: { enforce: false },
      });
      await result;
      expect(warn).toHaveBeenCalledWith("blast_opening_lint_warning", expect.anything());
      expect(provider.sendText).toHaveBeenCalledOnce();
      warn.mockRestore();
    });
  });
});
