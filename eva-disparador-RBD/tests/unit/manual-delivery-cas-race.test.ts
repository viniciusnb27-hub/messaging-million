import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import vm from "node:vm";
import ts from "typescript";
import { beforeAll, describe, expect, it, vi } from "vitest";

class SyntheticProviderError extends Error {
  readonly status: number;
  readonly outcome: string;
  readonly category: string;
  readonly code: string;

  constructor(status: number, _unused: string, message: string, details: Record<string, string>) {
    super(message);
    this.status = status;
    this.outcome = details.outcome;
    this.category = details.category;
    this.code = details.code;
  }
}

type Deliver = (
  context: Record<string, unknown>,
  number: string,
  content: string,
) => Promise<unknown>;
let deliverTextMessage: Deliver;
const sendText = vi.fn(async () => ({ messageId: "provider-1" }));

beforeAll(async () => {
  const file = await readFile(
    resolve(process.cwd(), "supabase/functions/_shared/messageDelivery.ts"),
    "utf8",
  );
  const start = file.indexOf("export type DeliverySource");
  if (start < 0) throw new Error("messageDelivery helper boundary not found");
  // The provider guard is separately covered by its contract tests. Here the
  // real outbox/CAS body is injected with a provider stub to prove a racing
  // duplicate cannot cross the provider boundary twice.
  const body = file
    .slice(start)
    .replaceAll("export ", "")
    .replaceAll("await assertWhatsAppDeliveryAllowed(context, number);", "void context;")
    .replaceAll("await reserveReactiveReplyDeliveryScope(context, number);", "void context;");
  const output = ts.transpileModule(`${body}\nglobalThis.__deliver = deliverTextMessage;`, {
    compilerOptions: { module: ts.ModuleKind.None, target: ts.ScriptTarget.ES2022 },
  }).outputText;
  const context = {
    ProviderError: SyntheticProviderError,
    sendText,
    sendMedia: vi.fn(),
    logEvent: vi.fn(),
    hasCampaignReplyContext: vi.fn(),
    canonicalPhone: (value: string) => value.replace(/\D/g, ""),
    crypto,
    TextEncoder,
    globalThis: {},
  };
  vm.runInNewContext(output, context);
  deliverTextMessage = (context.globalThis as { __deliver: Deliver }).__deliver;
});

function raceService() {
  const row: Record<string, unknown> = {
    id: "outbox-1",
    conversation_id: "conversation-1",
    device_id: "device-1",
    source: "manual",
    status: "pending",
    provider_message_id: null,
    content: "olá",
    media_url: null,
    media_type: null,
    attempt_count: 0,
  };
  let initialFinds = 0;
  const messages: unknown[] = [];
  const from = vi.fn((table: string) => {
    let operation = "select";
    let update: Record<string, unknown> | null = null;
    const query: Record<string, any> = {};
    const result = async () => {
      if (operation === "insert") {
        if (table === "messages") {
          if (messages.length > 0) return { data: null, error: { code: "23505" } };
          messages.push({ id: `message-${messages.length + 1}` });
          return { data: { id: `message-${messages.length}` }, error: null };
        }
        if (!row.created) {
          row.created = true;
          return { data: { ...row }, error: null };
        }
        return { data: null, error: { code: "23505" } };
      }
      if (operation === "update") {
        if (update?.status === "sending") {
          if (row.status !== "pending") return { data: null, error: null };
          Object.assign(row, update);
          return { data: { id: row.id }, error: null };
        }
        Object.assign(row, update);
        return { data: { ...row }, error: null };
      }
      if (table === "message_delivery_outbox") {
        if (initialFinds < 2) {
          initialFinds += 1;
          await new Promise((done) => setTimeout(done, 10));
          return { data: null, error: null };
        }
        return { data: row.created ? { ...row } : null, error: null };
      }
      return { data: null, error: null };
    };
    query.select = () => query;
    query.insert = () => {
      operation = "insert";
      return query;
    };
    query.update = (value: Record<string, unknown>) => {
      operation = "update";
      update = value;
      return query;
    };
    for (const method of ["eq", "like"]) query[method] = () => query;
    query.maybeSingle = result;
    query.single = result;
    query.then = (resolveResult: (value: unknown) => unknown) =>
      Promise.resolve(result()).then(resolveResult);
    return query;
  });
  return { from, row, messages };
}

const manualContext = (service: unknown, key = "manual:aaaaaaaaaaaaaaaa") => ({
  service,
  device: { id: "device-1" },
  conversationId: "conversation-1",
  source: "manual",
  idempotencyKey: key,
});

describe("manual delivery outbox compare-and-set", () => {
  it("allows only one provider call when two same-key requests race from pending", async () => {
    const service = raceService();
    sendText.mockClear();
    const [first, second] = await Promise.allSettled([
      deliverTextMessage(manualContext(service), "5511999999999", "olá"),
      deliverTextMessage(manualContext(service), "5511999999999", "olá"),
    ]);

    expect(sendText).toHaveBeenCalledTimes(1);
    expect([first.status, second.status]).toContain("fulfilled");
    expect(service.row.status).toBe("accepted");
    expect(service.messages).toHaveLength(1);
  });

  it("denies a different content under the same idempotency key", async () => {
    const service = raceService();
    sendText.mockClear();
    await deliverTextMessage(manualContext(service), "5511999999999", "olá");
    await expect(
      deliverTextMessage(manualContext(service), "5511999999999", "outro texto"),
    ).rejects.toMatchObject({
      code: "idempotency_key_payload_mismatch",
    });
    expect(sendText).toHaveBeenCalledTimes(1);
  });
});
