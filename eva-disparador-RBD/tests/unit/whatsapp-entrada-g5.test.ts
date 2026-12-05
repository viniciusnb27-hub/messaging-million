import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import { describe, expect, it, vi } from "vitest";
import {
  computeAgentMessageRetryDelayMs,
  computeAgentMessageRetryDelayMsForError,
  PROVIDER_RATE_LIMIT_MIN_RETRY_DELAY_MS,
} from "../../supabase/functions/_shared/inbound-worker-utils";
import { persistUnroutedInboundOptout } from "../../supabase/functions/_shared/optout.ts";
import {
  CAMPAIGN_REPLY_WINDOW_DAYS,
  resolveCampaignReplyLink,
} from "../../supabase/functions/_shared/campaignReply.ts";
import { normalizePhone } from "../../src/lib/phoneMatch";
import { normalizeBrazilianWhatsAppPhone } from "../../src/lib/whatsapp-phone";

const readProjectFile = (path: string) => readFile(resolve(process.cwd(), path), "utf8");

// Frente G5 (26/10): WhatsApp de entrada.
describe("CRM-03: landline never becomes somebody else's mobile", () => {
  it("campaign reply matcher keeps a 12-digit landline", () => {
    expect(normalizePhone("551133334444")).toBe("551133334444");
    expect(normalizePhone("554788887777")).toBe("5547988887777");
  });

  it("campaign import rejects a 10-digit landline instead of inventing a mobile", () => {
    expect(normalizeBrazilianWhatsAppPhone("1133334444")).toEqual({
      ok: false,
      error: "Número fixo não recebe WhatsApp de campanha; informe um celular.",
    });
    expect(normalizeBrazilianWhatsAppPhone("4188887777")).toEqual({
      ok: true,
      canonical: "5541988887777",
    });
  });

  it("the AI report uses the same rule", async () => {
    const source = await readProjectFile("supabase/functions/ai-report-openai/index.ts");
    expect(source).toContain("/^55\\d{2}[6-9]\\d{7}$/.test(digits)");
    expect(source).not.toContain('digits.startsWith("55") && digits.length === 12');
  });
});

describe("CRM-07: provider 429 retries after the chip circuit", () => {
  it("waits at least the 5-minute circuit, then backs off", () => {
    const rateLimited = "process_message_provider_rate_limit";
    expect(computeAgentMessageRetryDelayMsForError(rateLimited, 1)).toBe(
      PROVIDER_RATE_LIMIT_MIN_RETRY_DELAY_MS,
    );
    expect(computeAgentMessageRetryDelayMsForError(rateLimited, 5)).toBe(
      computeAgentMessageRetryDelayMs(5),
    );
    expect(computeAgentMessageRetryDelayMsForError(rateLimited, 6)).toBeGreaterThan(
      PROVIDER_RATE_LIMIT_MIN_RETRY_DELAY_MS,
    );
  });

  it("keeps the regular backoff for other failures", () => {
    expect(computeAgentMessageRetryDelayMsForError("process_message_http_error", 1)).toBe(30_000);
  });

  it("both job runners use the error-aware delay", async () => {
    for (const path of [
      "supabase/functions/process-message-worker/index.ts",
      "workers/eva-queue/src/handlers/agent-message.ts",
    ]) {
      expect(await readProjectFile(path)).toContain("computeAgentMessageRetryDelayMsForError(");
    }
  });
});

describe("CRM-13: opt-out to a chip without agent is recorded", () => {
  it("records through the device-scoped RPC with a stable event key", async () => {
    const rpc = vi.fn(async () => ({ data: { recorded: true }, error: null }));
    await persistUnroutedInboundOptout({ rpc } as never, {
      deviceId: "d1",
      destination: "554188887777",
      content: "SAIR",
      source: "uazapi_webhook",
    });
    await persistUnroutedInboundOptout({ rpc } as never, {
      deviceId: "d1",
      destination: "5541988887777",
      content: "sair",
      source: "uazapi_webhook",
    });
    const calls = rpc.mock.calls as unknown as Array<[string, Record<string, string>]>;
    expect(calls[0][0]).toBe("eva_record_unrouted_inbound_optout");
    expect(calls[0][1].p_destination).toBe("5541988887777");
    expect(calls[0][1].p_device_id).toBe("d1");
    expect(calls[0][1].p_event_key).toBe(calls[1][1].p_event_key);
  });

  it("the unrouted inbound path records the opt-out before the Sem atendente queue", async () => {
    const source = await readProjectFile("supabase/functions/_shared/inbound.ts");
    expect(source).toMatch(
      /async function recordUnroutedInbound\([\s\S]*?\{\n\s+await recordUnroutedInboundOptout\(input\);/,
    );
  });
});

describe("CRM-02: opt-out per product (flag OFF by default)", () => {
  it("the migration ships the flag off and keeps the company-wide default", async () => {
    const sql = await readProjectFile(
      "supabase/migrations/20261026190600_eva_optout_per_product.sql",
    );
    expect(sql).toMatch(/'eva\.optout_por_produto',\s*\n\s*false,/);
    expect(sql).toContain("private.eva_chips_flag(p_empresa_id, 'eva.optout_por_produto')");
    expect(sql).toContain("v_scope_product is null");
  });

  it("the campaign worker filters suppressions by the campaign product", async () => {
    const source = await readProjectFile("workers/eva-queue/src/handlers/blast-contact.ts");
    expect(source).toContain("pipelines(product_key)");
    expect(source).toContain("product_key.is.null,product_key.eq.");
    expect(source).toContain("campaignProduct(campaign)");
  });
});

describe("Agent 1 campaign route only within the send window", () => {
  it("looks up only sends of the last 7 days", async () => {
    const gte = vi.fn();
    const query: Record<string, unknown> = {};
    for (const method of ["select", "eq", "in", "order"]) query[method] = vi.fn(() => query);
    query.gte = vi.fn((column: string, value: string) => {
      gte(column, value);
      return query;
    });
    query.limit = vi.fn(async () => ({ data: [], error: null }));
    const campaigns = {
      select: vi.fn(() => campaigns),
      eq: vi.fn(async () => ({ data: [{ id: "c1" }], error: null })),
    };
    const supabase = {
      from: vi.fn((table: string) => (table === "blast_campaigns" ? campaigns : query)),
    };
    const before = Date.now();
    await resolveCampaignReplyLink(supabase, {
      agentId: "a1",
      deviceId: "d1",
      contactNumber: "5541988887777",
    });
    expect(CAMPAIGN_REPLY_WINDOW_DAYS).toBe(7);
    expect(gte).toHaveBeenCalledWith("sent_at", expect.any(String));
    const cutoff = Date.parse(gte.mock.calls[0][1]);
    expect(before - cutoff).toBeGreaterThanOrEqual(7 * 86_400_000 - 1_000);
    expect(before - cutoff).toBeLessThanOrEqual(7 * 86_400_000 + 1_000);
  });
});
