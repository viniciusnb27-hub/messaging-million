// Trem 47, F7 (recheck Opus): item da fila recusado por motivo passageiro volta e é reenviado.
// A 1ª tentativa fecha o outbox como "failed"; a mesma chave daria idempotent_delivery_closed.
// Com o nº da tentativa na chave (como o worker eva-whatsapp-avisos faz), a nova tentativa envia.
import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import vm from "node:vm";
import ts from "typescript";
import { beforeAll, describe, expect, it, vi } from "vitest";

class SyntheticProviderError extends Error {
  readonly status: number;
  readonly code: string;
  readonly outcome: string;
  readonly category: string;

  constructor(status: number, _raw: string, message: string, details: Record<string, string>) {
    super(message);
    this.status = status;
    this.code = details.code;
    this.outcome = details.outcome;
    this.category = details.category;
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
  // Guardas de efeito/destino ficam de fora (cobertas em whatsapp-transactional-lane.test.ts):
  // a faixa já liberou; o registro (reserveTransactionalDelivery) é o real e recusa na 1ª vez.
  const body = file
    .slice(start)
    .replaceAll("export ", "")
    .replaceAll("await assertDeliveryAllowedLogged(context, number);", "void context;")
    .replaceAll(
      "const lane = await assertWhatsAppDeliveryAllowed(context, number);",
      'const lane = "transactional";',
    )
    .replaceAll("await reserveReactiveReplyDeliveryScope(context, number);", "void context;");
  const output = ts.transpileModule(`${body}\nglobalThis.__deliver = deliverTextMessage;`, {
    compilerOptions: { module: ts.ModuleKind.None, target: ts.ScriptTarget.ES2022 },
  }).outputText;
  const context = {
    ProviderError: SyntheticProviderError,
    sendText,
    sendMedia: vi.fn(),
    logEvent: vi.fn(),
    logFailure: vi.fn(),
    failureReason: () => "x",
    hasCampaignReplyContext: vi.fn(),
    evaluateSalvyDeviceDispatchReadiness: async () => ({ ready: true }),
    canonicalPhone: (value: string) => value.replace(/\D/g, ""),
    crypto,
    TextEncoder,
    Uint8Array,
    globalThis: {} as Record<string, unknown>,
  };
  vm.runInNewContext(output, context);
  deliverTextMessage = context.globalThis.__deliver as Deliver;
});

/** Outbox em memória por idempotency_key; a faixa recusa na 1ª chamada de registro. */
function outboxService() {
  const rows = new Map<string, Record<string, unknown>>();
  let gateCalls = 0;
  const rpc = vi.fn(async (name: string) => {
    if (name !== "eva_whatsapp_transactional_gate") return { data: null, error: null };
    gateCalls += 1;
    return gateCalls === 1
      ? { data: { allowed: false, code: "outside_window" }, error: null }
      : { data: { allowed: true, code: "reserved" }, error: null };
  });
  const from = vi.fn((table: string) => {
    let operation = "select";
    let payload: Record<string, unknown> = {};
    const filters: Record<string, unknown> = {};
    const find = () => {
      if (filters.idempotency_key) return rows.get(String(filters.idempotency_key)) ?? null;
      return [...rows.values()].find((row) => row.id === filters.id) ?? null;
    };
    const result = async () => {
      if (table !== "message_delivery_outbox") return { data: null, error: null };
      if (operation === "insert") {
        const row = { id: `outbox-${rows.size + 1}`, attempt_count: 0, ...payload };
        rows.set(String(row.idempotency_key), row);
        return { data: { ...row }, error: null };
      }
      const row = find();
      if (operation === "update") {
        if (!row || (filters.status && row.status !== filters.status))
          return { data: null, error: null };
        Object.assign(row, payload);
        return { data: { id: row.id }, error: null };
      }
      return { data: row ? { ...row } : null, error: null };
    };
    const query: Record<string, any> = {};
    query.select = () => query;
    query.insert = (value: Record<string, unknown>) => {
      operation = "insert";
      payload = value;
      return query;
    };
    query.update = (value: Record<string, unknown>) => {
      operation = "update";
      payload = value;
      return query;
    };
    query.eq = (column: string, value: unknown) => {
      filters[column] = value;
      return query;
    };
    query.maybeSingle = result;
    query.single = result;
    query.then = (done: (value: unknown) => unknown) => Promise.resolve(result()).then(done);
    return query;
  });
  return { from, rpc, rows };
}

const reminder = (service: unknown, key: string) => ({
  service,
  device: { id: "device-1" },
  conversationId: null,
  source: "appointment_reminder",
  idempotencyKey: key,
  transactional: { reason: "lembrete_consulta", origin: "sistema" },
});

describe("reenvio depois de recusa passageira da faixa", () => {
  it("recusa passageira → nova tentativa com outra chave → envio", async () => {
    const service = outboxService();
    sendText.mockClear();
    await expect(
      deliverTextMessage(reminder(service, "retorno:r1:100"), "5541977710001", "Lembrete"),
    ).rejects.toMatchObject({ code: "whatsapp_transactional_outside_window" });
    expect(sendText).not.toHaveBeenCalled();
    expect(service.rows.get("retorno:r1:100")?.status).toBe("failed");

    // A mesma chave fica fechada (era o defeito: o item virava "falhou").
    await expect(
      deliverTextMessage(reminder(service, "retorno:r1:100"), "5541977710001", "Lembrete"),
    ).rejects.toMatchObject({ code: "idempotent_delivery_closed" });

    // A nova tentativa (outra faixa de tempo / nº da tentativa) envia.
    await expect(
      deliverTextMessage(reminder(service, "retorno:r1:101"), "5541977710001", "Lembrete"),
    ).resolves.toMatchObject({ messageId: "provider-1" });
    expect(sendText).toHaveBeenCalledTimes(1);
    expect(service.rows.get("retorno:r1:101")?.status).toBe("accepted");
  });

  it("o worker põe o nº da tentativa nas três chaves", async () => {
    const src = await readFile(
      resolve(process.cwd(), "supabase/functions/eva-whatsapp-avisos/index.ts"),
      "utf8",
    );
    expect(src).toContain("idempotencyKey: `retorno:${reminder.reminderId}:${retryBucket(30)}`");
    expect(src).toContain("idempotencyKey: `link:${request.eventId}:${request.attempt ?? 1}`");
    expect(src).toContain("idempotencyKey: `aviso:${source.name}:${aviso.id}:${retryBucket(15)}`");
    expect(src).toContain("return Math.floor(now / (minutes * 60_000));");
  });
});
