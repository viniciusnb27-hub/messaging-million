import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import { describe, expect, it, vi } from "vitest";
import { loadReportScope } from "../../supabase/functions/ai-report-openai/scope";
import { recordAndApplyResendEvent } from "../../supabase/functions/resend-webhook/process";

const read = (path: string) => readFile(resolve(process.cwd(), path), "utf8");

type Row = Record<string, unknown>;

// Cliente PostgREST mínimo: eq/in/gte/lte/order/range sobre arrays; erro forçado por tabela.
function fakeDb(tables: Record<string, Row[]>, failTable?: string) {
  return {
    from(table: string) {
      const filters: Array<(row: Row) => boolean> = [];
      let window: [number, number] | null = null;
      let orderBy: string | null = null;
      const query: Record<string, unknown> = {};
      const chain = (fn: (row: Row) => boolean) => {
        filters.push(fn);
        return query;
      };
      Object.assign(query, {
        select: () => query,
        eq: (c: string, v: unknown) => chain((r) => r[c] === v),
        in: (c: string, v: unknown[]) => chain((r) => v.includes(r[c])),
        gte: (c: string, v: string) => chain((r) => String(r[c]) >= v),
        lte: (c: string, v: string) => chain((r) => String(r[c]) <= v),
        order: (c: string) => {
          orderBy = c;
          return query;
        },
        range: (from: number, to: number) => {
          window = [from, to];
          return query;
        },
        then: (resolveResult: (value: unknown) => unknown) => {
          if (table === failTable)
            return Promise.resolve({ data: null, error: { message: "fail" } }).then(resolveResult);
          let data = (tables[table] ?? []).filter((r) => filters.every((f) => f(r)));
          if (orderBy) {
            const key = orderBy;
            data = [...data].sort((a, b) => String(a[key]).localeCompare(String(b[key])));
          }
          // PostgREST corta em 1000 linhas por requisição.
          data = window ? data.slice(window[0], window[1] + 1) : data.slice(0, 1000);
          return Promise.resolve({ data, error: null }).then(resolveResult);
        },
      });
      return query;
    },
  };
}

function eventsDb(options: { deleteError?: unknown }) {
  const rows = new Map<string, string>();
  let seq = 0;
  const db = {
    from: () => ({
      upsert: (record: { provider_event_id: string }) => ({
        select: async () => {
          if ([...rows.values()].includes(record.provider_event_id))
            return { data: [], error: null };
          const id = `row-${++seq}`;
          rows.set(id, record.provider_event_id);
          return { data: [{ id }], error: null };
        },
      }),
      delete: () => ({
        eq: async (_column: string, id: string) => {
          if (options.deleteError) return { error: options.deleteError };
          rows.delete(id);
          return { error: null };
        },
      }),
    }),
  };
  return { db, rows };
}

describe("pente fino 09/11: Edges e planner", () => {
  it("ai-report-openai: escopo só do usuário, paginado e com erro = falha", async () => {
    const db = fakeDb({
      agents: [
        { id: "agent-a", name: "A", user_id: "user-1" },
        { id: "agent-b", name: "B", user_id: "user-2" },
      ],
      blast_campaigns: [
        { id: "camp-a", name: "Minha", agent_id: "agent-a", created_at: "2026-11-01" },
        { id: "camp-b", name: "Outra empresa", agent_id: "agent-b", created_at: "2026-11-01" },
      ],
      blast_contacts: [
        ...Array.from({ length: 1500 }, (_, i) => ({
          id: `c-${String(i).padStart(5, "0")}`,
          campaign_id: "camp-a",
          phone: "5541999955316",
          status: "sent",
          sent_at: "2026-11-05",
          sent_device_id: null,
        })),
        {
          id: "c-outra",
          campaign_id: "camp-b",
          phone: "5511900000000",
          status: "sent",
          sent_at: "2026-11-05",
          sent_device_id: null,
        },
      ],
    });
    const scope = await loadReportScope(db, {
      userId: "user-1",
      campaignsSince: "2026-10-01",
      fromIso: "2026-11-01",
      toIso: "2026-11-30",
    });
    expect(scope.campaigns.map((c) => c.name)).toEqual(["Minha"]);
    expect(scope.blastContacts).toHaveLength(1500);
    expect(scope.blastContacts.every((c) => c.campaign_id === "camp-a")).toBe(true);

    const failing = fakeDb(
      { agents: [{ id: "agent-a", name: "A", user_id: "user-1" }] },
      "blast_campaigns",
    );
    await expect(
      loadReportScope(failing, {
        userId: "user-1",
        campaignsSince: "2026-10-01",
        fromIso: "2026-11-01",
        toIso: "2026-11-30",
      }),
    ).rejects.toMatchObject({ step: "campaigns" });
    const src = await read("supabase/functions/ai-report-openai/index.ts");
    expect(src).toContain("loadReportScope(admin as unknown as ScopeClient");
    expect(src).not.toMatch(/from\("blast_contacts"\)/);
  });

  it("email-delivery-worker conta por status em vez de ler o outbox inteiro", async () => {
    const src = await read("supabase/functions/email-delivery-worker/index.ts");
    const fn = src.slice(
      src.indexOf("async function refreshCampaign"),
      src.indexOf("async function processOutbox"),
    );
    expect(fn).toContain('{ count: "exact", head: true }');
    expect(fn).toContain('countByStatus(["delivery_unknown"])');
    expect(fn).toContain('countByStatus(["pending", "sending"])');
    expect(fn).not.toContain('.select("status")');
  });

  it("resend-webhook: efeito com erro libera o dedupe; delete com erro vira alerta", async () => {
    const record = {
      outbox_id: "outbox-1",
      provider_event_id: "evt-1",
      event_type: "email.bounced",
      occurred_at: "2026-11-09T12:00:00.000Z",
      detail: {},
    };
    const ok = eventsDb({});
    const effects = vi.fn(async () => undefined);
    await expect(recordAndApplyResendEvent(ok.db, record, effects, vi.fn())).resolves.toBe(
      "accepted",
    );
    await expect(recordAndApplyResendEvent(ok.db, record, effects, vi.fn())).resolves.toBe(
      "duplicate",
    );
    expect(effects).toHaveBeenCalledTimes(1);

    const retry = eventsDb({});
    const boom = new Error("suppression write failed");
    await expect(
      recordAndApplyResendEvent(retry.db, record, async () => Promise.reject(boom), vi.fn()),
    ).rejects.toBe(boom);
    expect(retry.rows.size).toBe(0);
    const again = vi.fn(async () => undefined);
    await expect(recordAndApplyResendEvent(retry.db, record, again, vi.fn())).resolves.toBe(
      "accepted",
    );
    expect(again).toHaveBeenCalledTimes(1);

    const stuck = eventsDb({ deleteError: { message: "db down" } });
    const log = vi.fn();
    await expect(
      recordAndApplyResendEvent(stuck.db, record, async () => Promise.reject(boom), log),
    ).rejects.toBe(boom);
    expect(log).toHaveBeenCalledWith(
      "resend_webhook_dedupe_release_failed",
      expect.objectContaining({ outbox_id: "outbox-1", event_type: "email.bounced" }),
    );

    const src = await read("supabase/functions/resend-webhook/index.ts");
    expect(src).toContain("function mustWrite");
    expect(src).toContain("recordAndApplyResendEvent(");
  });

  it("planner loga e manda ao Sentry o erro de eva_campanhas_lotes_advance", async () => {
    const src = await read("workers/eva-queue/src/planner.ts");
    expect(src).toContain("createWorkerSentry");
    expect(src).toContain("eva_queue_planner_lotes_advance_error");
    expect(src).toContain("sentry?.captureException(lotes.error");
  });

  it("report-delivery-worker mantém acentos em UTF-8 válido", async () => {
    const buf = await readFile(
      resolve(process.cwd(), "supabase/functions/report-delivery-worker/index.ts"),
    );
    const text = buf.toString("utf8");
    expect(text).not.toContain("\uFFFD");
    expect(text).not.toMatch(/[\u00c2\u00c3][\u0080-\u00bf]/);
    expect(text).toContain("RELAT\u00d3RIO OPERACIONAL");
    expect(text).toContain("Sem confirma\u00e7\u00e3o");
  });
});
