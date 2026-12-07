import { describe, expect, it, vi } from "vitest";

vi.mock("https://esm.sh/zod@4.4.3", async () => await import("zod"));

const { reconcileOfficialStatuses } =
  await import("../../supabase/functions/_shared/blastOfficialReconciliation");

type Contact = {
  id: number;
  campaign_id: string;
  campaign_status: string;
  official_message_id: string;
  official_status: string;
  official_checked_at: string | null;
};

const NOW = new Date("2026-12-07T02:00:00.000Z"); // 23h em Brasília: nenhum envio é permitido.
const messageId = (id: number) => `00000000-0000-4000-8000-${String(id).padStart(12, "0")}`;
const contact = (id: number, campaignStatus = "completed"): Contact => ({
  id,
  campaign_id: `campaign-${id}`,
  campaign_status: campaignStatus,
  official_message_id: messageId(id),
  official_status: "accepted",
  official_checked_at: null,
});

/** Reproduz os filtros/ordenação do PostgREST, preservando o estado entre dois ciclos. */
function receiptStore(rows: Contact[], failFor: string[] = []) {
  const rpc = vi.fn(async (_name: string, input: Record<string, unknown>) => {
    if (failFor.includes(String(input.p_message_id))) {
      return { data: null, error: { message: "synthetic write failure" } };
    }
    const row = rows.find((entry) => entry.official_message_id === input.p_message_id);
    if (!row) return { data: 0, error: null };
    const changed = Number(row.official_status !== input.p_status);
    row.official_status = String(input.p_status);
    return { data: changed, error: null };
  });
  const tables: string[] = [];
  const from = (table: string) => {
    tables.push(table);
    const filters: Array<(row: Contact) => boolean> = [];
    const query = {
      select: (_columns: string) => query,
      not: (_column: string, _operator: string, _value: null) => query,
      in: (_column: string, statuses: string[]) => {
        filters.push((row) => statuses.includes(row.official_status));
        return query;
      },
      or: (expression: string) => {
        const cutoff = expression.split(".lt.")[1];
        filters.push((row) => !row.official_checked_at || row.official_checked_at < cutoff);
        return query;
      },
      order: (_column: string, _options: unknown) => query,
      limit: async (limit: number) => ({
        data: rows
          .filter((row) => filters.every((filter) => filter(row)))
          .sort(
            (a, b) =>
              (a.official_checked_at ?? "").localeCompare(b.official_checked_at ?? "") ||
              a.id - b.id,
          )
          .slice(0, limit),
        error: null,
      }),
      update: (values: { official_checked_at: string }) => ({
        in: async (_column: string, ids: string[]) => {
          for (const row of rows) {
            if (ids.includes(row.official_message_id)) Object.assign(row, values);
          }
          return { error: null };
        },
      }),
    };
    return query;
  };
  return {
    client: { from, rpc } as unknown as Parameters<typeof reconcileOfficialStatuses>[0],
    rpc,
    tables,
  };
}

function messaging(statusFor: (id: string) => string | null, httpStatus = 200) {
  const calls: Array<{ url: string; ids: string[] }> = [];
  const fetchImpl: typeof fetch = async (input, init) => {
    const ids = (JSON.parse(String(init?.body)) as { ids: string[] }).ids;
    calls.push({ url: String(input), ids });
    return new Response(
      JSON.stringify({
        messages: ids.flatMap((id) => {
          const status = statusFor(id);
          return status === null ? [] : [{ id, status }];
        }),
      }),
      { status: httpStatus },
    );
  };
  return {
    calls,
    config: { baseUrl: "https://mm.example.test", apiKey: "synthetic", fetchImpl },
  };
}

describe("recuperação de recibos oficiais", () => {
  it("confere campanhas concluídas, pausadas e canceladas fora da janela sem enfileirar", async () => {
    const rows = [contact(1), contact(2, "paused"), contact(3, "cancelled")];
    const store = receiptStore(rows);
    const mm = messaging((id) => (id === messageId(1) ? "EXPIRED" : "DELIVERED"));

    await expect(reconcileOfficialStatuses(store.client, mm.config, NOW)).resolves.toEqual({
      checked: 3,
      changed: 3,
      failed: 0,
      campaignIds: ["campaign-1", "campaign-2", "campaign-3"],
    });
    expect(rows.map((row) => row.official_status)).toEqual(["expired", "delivered", "delivered"]);
    expect(rows.map((row) => row.campaign_status)).toEqual(["completed", "paused", "cancelled"]);
    expect(new Set(store.tables)).toEqual(new Set(["blast_contacts"]));
    expect(mm.calls.map((call) => call.url)).toEqual([
      "https://mm.example.test/v1/messages/lookup",
    ]);
  });

  it("avança a conferência de ACCEPTED para não prender os demais após os primeiros 200", async () => {
    const rows = Array.from({ length: 205 }, (_, index) => contact(index + 1));
    const store = receiptStore(rows);
    const mm = messaging(() => "ACCEPTED");

    const first = await reconcileOfficialStatuses(store.client, mm.config, NOW);
    const second = await reconcileOfficialStatuses(
      store.client,
      mm.config,
      new Date(NOW.getTime() + 1_000),
    );

    expect(first).toMatchObject({ checked: 200, changed: 0, failed: 0 });
    expect(second).toMatchObject({ checked: 5, changed: 0, failed: 0 });
    expect(mm.calls[1].ids).toEqual(rows.slice(200).map((row) => row.official_message_id));
    expect(rows.every((row) => row.official_checked_at !== null)).toBe(true);
  });

  it("não avança a consulta se o MM falhou nem inventa um recibo recusado pelo banco", async () => {
    const rows = [contact(1)];
    const store = receiptStore(rows, [messageId(1)]);
    const unavailable = messaging(() => "DELIVERED", 503);
    await expect(
      reconcileOfficialStatuses(store.client, unavailable.config, NOW),
    ).resolves.toMatchObject({
      checked: 0,
      changed: 0,
      failed: 1,
    });
    expect(store.rpc).not.toHaveBeenCalled();
    expect(rows[0].official_checked_at).toBeNull();
    const mm = messaging(() => "DELIVERED");
    await expect(reconcileOfficialStatuses(store.client, mm.config, NOW)).resolves.toMatchObject({
      checked: 1,
      changed: 0,
      failed: 1,
    });
    expect(rows[0].official_checked_at).toBe(NOW.toISOString());
    expect(rows[0].official_status).toBe("accepted");
  });

  it("ids ausentes no MM não prendem os próximos recibos nem ganham status inventado", async () => {
    const rows = Array.from({ length: 205 }, (_, index) => contact(index + 1));
    const store = receiptStore(rows);
    const missingIds = new Set(rows.slice(0, 200).map((row) => row.official_message_id));
    const mm = messaging((id) => (missingIds.has(id) ? null : "DELIVERED"));

    await expect(reconcileOfficialStatuses(store.client, mm.config, NOW)).resolves.toMatchObject({
      checked: 200,
      changed: 0,
      failed: 200,
      campaignIds: [],
    });
    await expect(
      reconcileOfficialStatuses(store.client, mm.config, new Date(NOW.getTime() + 1_000)),
    ).resolves.toMatchObject({ checked: 5, changed: 5, failed: 0 });
    expect(mm.calls[1].ids).toEqual(rows.slice(200).map((row) => row.official_message_id));
    expect(rows.slice(0, 200).every((row) => row.official_status === "accepted")).toBe(true);
  });

  it("não consulta recibos terminais nem os já conferidos nos últimos 15 minutos", async () => {
    const rows = [
      { ...contact(1), official_status: "delivered" },
      { ...contact(2), official_checked_at: NOW.toISOString() },
      { ...contact(3), official_status: "unknown" },
    ];
    const store = receiptStore(rows);
    const mm = messaging(() => "FAILED");
    await reconcileOfficialStatuses(store.client, mm.config, NOW);
    expect(mm.calls[0].ids).toEqual([messageId(3)]);
    expect(store.rpc).toHaveBeenCalledWith("eva_blast_official_record_status", {
      p_message_id: messageId(3),
      p_status: "failed",
      p_error: null,
    });
  });
});
