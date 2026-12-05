import { describe, expect, it, vi } from "vitest";
import { createReconcileDeliveryHandler } from "../../workers/eva-queue/src/handlers/reconcile-delivery";
import type { ClaimedEvaJob } from "../../workers/eva-queue/src/types";

const job: ClaimedEvaJob = {
  msg_id: 72,
  read_ct: 1,
  enqueued_at: "2026-09-05T12:00:00.000Z",
  vt: "2026-09-05T12:01:00.000Z",
  message: {
    v: 1,
    job_type: "reconcile_delivery",
    empresa_id: "empresa-1",
    aggregate_id: "contact-1",
    correlation_id: "correlation-1",
    campaign_id: "campaign-1",
    created_at: "2026-09-05T12:00:00.000Z",
  },
};

type Branch = "confirmed" | "rejected" | "unknown";
type Filter = { operator: "eq" | "is"; column: string; value: unknown };

function matches(row: Record<string, unknown>, filters: Filter[]) {
  return filters.every((filter) => row[filter.column] === filter.value);
}

function createStatefulDb(options: {
  branch: Branch;
  initialStatus?: "delivery_unknown" | "processing";
  initialClaim?: "active" | "missing" | "invalid";
  takeoverAt?: "attempt" | "effect";
  failCampaignUpdate?: { remaining: number };
}) {
  const staleClaimedAt = new Date(Date.now() - 11 * 60 * 1000).toISOString();
  const activeClaimedAt = new Date().toISOString();
  const initialStatus = options.initialStatus ?? "delivery_unknown";
  const contact: Record<string, unknown> = {
    id: "contact-1",
    campaign_id: "campaign-1",
    status: options.initialClaim ? "processing" : initialStatus,
    provider_message_id: null,
    sent_device_id: null,
    error_message: "Entrega aguardando reconciliação.",
    queued_at: "2026-09-05T12:00:00.000Z",
    queue_message_id: 71,
    queue_lane: "eva_outbound_b2b",
    claimed_at:
      options.initialClaim === "missing"
        ? null
        : options.initialClaim === "invalid"
          ? "not-a-timestamp"
          : options.initialClaim === "active"
            ? activeClaimedAt
            : initialStatus === "processing"
              ? staleClaimedAt
              : null,
    claim_token: options.initialClaim
      ? "claim-b"
      : initialStatus === "processing"
        ? "claim-a"
        : null,
  };
  const campaign: Record<string, unknown> = {
    id: "campaign-1",
    empresa_id: "empresa-1",
    status: "running",
    interval_seconds: 30,
  };
  const rpcCalls: string[] = [];
  const updates: Array<{ table: string; patch: Record<string, unknown> }> = [];
  let tookOver = false;
  const takeOver = () => {
    if (tookOver) return;
    tookOver = true;
    Object.assign(contact, {
      status: "processing",
      claim_token: "claim-b",
      claimed_at: activeClaimedAt,
      queue_message_id: 71,
      queue_lane: "eva_outbound_b2b",
      queued_at: "2026-09-05T12:00:00.000Z",
    });
  };
  const rpc = vi.fn(async (name: string) => {
    rpcCalls.push(name);
    if (name === "eva_external_effect_status") {
      if (options.takeoverAt === "effect") takeOver();
      return {
        data: {
          status: options.branch,
          providerMessageId: options.branch === "confirmed" ? "provider-message-1" : null,
          safeError: options.branch === "rejected" ? "rejected" : "unknown",
        },
        error: null,
      };
    }
    return { data: null, error: null };
  });

  const from = vi.fn((table: string) => {
    const filters: Filter[] = [];
    let operation: "select" | "update" = "select";
    let patch: Record<string, unknown> = {};
    const result = () => {
      if (table === "blast_contacts") {
        if (operation === "update") {
          if (!matches(contact, filters)) return { data: null, error: null };
          updates.push({ table, patch });
          Object.assign(contact, patch);
          return { data: { id: contact.id }, error: null };
        }
        if (!matches(contact, filters)) return { data: null, error: null };
        return { data: { ...contact }, error: null };
      }
      if (table === "blast_campaigns") {
        if (operation === "update") {
          if (options.failCampaignUpdate && options.failCampaignUpdate.remaining > 0) {
            options.failCampaignUpdate.remaining -= 1;
            return { data: null, error: { message: "connection reset" } };
          }
          updates.push({ table, patch });
          Object.assign(campaign, patch);
          return { data: { id: campaign.id }, error: null };
        }
        return { data: { ...campaign }, error: null };
      }
      if (table === "blast_delivery_attempts") {
        if (options.takeoverAt === "attempt") takeOver();
        return {
          data:
            options.branch === "confirmed"
              ? { provider_message_id: "provider-message-1", device_id: "device-1" }
              : null,
          error: null,
        };
      }
      if (table === "conversations") return { data: [], count: 0, error: null };
      return { data: null, error: null };
    };
    const query: any = {
      select: vi.fn(() => query),
      update: vi.fn((value: Record<string, unknown>) => {
        operation = "update";
        patch = value;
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
      order: vi.fn(() => query),
      limit: vi.fn(() => query),
      maybeSingle: vi.fn(async () => result()),
      then: (
        resolveResult: (value: unknown) => unknown,
        rejectResult?: (reason: unknown) => unknown,
      ) => Promise.resolve(result()).then(resolveResult, rejectResult),
    };
    return query;
  });

  return { contact, campaign, updates, rpcCalls, db: { from, rpc } as any };
}

describe("reconcile delivery claim ownership", () => {
  it.each(["active", "missing", "invalid"] as const)(
    "fails closed for an initially observed %s processing claim",
    async (initialClaim) => {
      const { contact, updates, rpcCalls, db } = createStatefulDb({
        branch: "confirmed",
        initialClaim,
      });
      const handler = createReconcileDeliveryHandler({ db });

      await expect(handler(job)).resolves.toEqual({ kind: "ack" });

      expect(updates).toEqual([]);
      expect(rpcCalls).toEqual([]);
      expect(contact).toMatchObject({ status: "processing", claim_token: "claim-b" });
    },
  );

  it.each([
    ["confirmed", "attempt", "delivery_unknown"],
    ["rejected", "effect", "delivery_unknown"],
    ["rejected", "effect", "processing"],
    ["unknown", "effect", "delivery_unknown"],
  ] as const)(
    "acks without derived writes when A loses the %s reconciliation to B",
    async (branch, takeoverAt, initialStatus) => {
      const { contact, campaign, updates, rpcCalls, db } = createStatefulDb({
        branch,
        takeoverAt,
        initialStatus,
      });
      const handler = createReconcileDeliveryHandler({ db });

      await expect(handler(job)).resolves.toEqual({ kind: "ack" });

      expect(contact).toMatchObject({
        status: "processing",
        claim_token: "claim-b",
        queue_message_id: 71,
        queue_lane: "eva_outbound_b2b",
      });
      expect(campaign).toMatchObject({ status: "running" });
      expect(updates).toEqual([]);
      expect(rpcCalls).toEqual(["eva_external_effect_status"]);
    },
  );

  it.each([
    ["confirmed", "processing", "sent"],
    ["rejected", "delivery_unknown", "pending"],
    ["unknown", "processing", "delivery_unknown"],
  ] as const)(
    "keeps legitimate abandoned %s reconciliation functional",
    async (branch, initialStatus, expectedStatus) => {
      const { contact, campaign, updates, rpcCalls, db } = createStatefulDb({
        branch,
        initialStatus,
      });
      const handler = createReconcileDeliveryHandler({ db });

      await expect(handler(job)).resolves.toEqual({ kind: "ack" });

      expect(contact).toMatchObject({
        status: expectedStatus,
        claim_token: null,
        queue_message_id: null,
        queue_lane: null,
      });
      expect(updates.some((update) => update.table === "blast_contacts")).toBe(true);
      if (branch === "unknown") expect(campaign).toMatchObject({ status: "paused" });
      expect(rpcCalls).toContain("eva_blast_reconcile_campaign");
    },
  );

  it("retries when the campaign pause after delivery_unknown is not persisted", async () => {
    const failCampaignUpdate = { remaining: 1 };
    const { contact, campaign, rpcCalls, db } = createStatefulDb({
      branch: "unknown",
      initialStatus: "processing",
      failCampaignUpdate,
    });
    const handler = createReconcileDeliveryHandler({ db });

    await expect(handler(job)).resolves.toMatchObject({ kind: "retry" });
    expect(contact).toMatchObject({ status: "delivery_unknown" });
    expect(campaign).toMatchObject({ status: "running" });
    expect(rpcCalls).not.toContain("eva_blast_reconcile_campaign");

    await expect(handler(job)).resolves.toEqual({ kind: "ack" });
    expect(campaign).toMatchObject({ status: "paused" });
    expect(rpcCalls).toContain("eva_blast_reconcile_campaign");
  });
});
