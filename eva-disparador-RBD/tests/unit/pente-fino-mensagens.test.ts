import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import { describe, expect, it } from "vitest";
import { blacklistPhoneMatches } from "../../supabase/functions/_shared/blacklist";
import { reminderFailureOutcome } from "../../supabase/functions/_shared/appointment-reminder-outcome";
import { handleSendMedia, type SendMediaDeps } from "../../supabase/functions/send-media/handler";

const read = (path: string) => readFile(resolve(process.cwd(), path), "utf8");

function sendMediaRequest(overrides: Record<string, unknown> = {}) {
  return new Request("https://edge.test/send-media", {
    method: "POST",
    body: JSON.stringify({
      conversation_id: "conversation-1",
      media_url: "https://cdn.test/foto.png",
      media_type: "image",
      caption: "oi",
      idempotency_key: "chave-idempotente-0001",
      ...overrides,
    }),
  });
}

type Delivery = Parameters<SendMediaDeps["deliverMedia"]>[0];

function sendMediaDeps(options: { allowed?: { data: unknown; error: unknown } } = {}) {
  const deliveries: Delivery[] = [];
  // Outbox simulado: a mesma chave devolve o resultado gravado sem novo envio ao provedor.
  const outbox = new Map<string, { messageId: string }>();
  let sends = 0;
  const deps: SendMediaDeps = {
    corsHeaders: {},
    requireUser: async () => ({ id: "user-1" }),
    humanSendAllowed: async () => options.allowed ?? { data: true, error: null },
    loadConversation: async () => ({
      data: {
        id: "conversation-1",
        contact_number: "5541999955316",
        device_id: "device-conversa",
        devices: { id: "device-conversa", provider: "uazapi", instance_name: "chip" },
      },
      error: null,
    }),
    getDeviceCredentials: async () => ({ token: "t" }),
    deliverMedia: async (input) => {
      deliveries.push(input);
      const existing = outbox.get(input.idempotencyKey);
      if (existing) return existing;
      sends += 1;
      const result = { messageId: `msg-${sends}` };
      outbox.set(input.idempotencyKey, result);
      return result;
    },
    fail: () => undefined,
    failureReason: (_error, fallback) => fallback,
    onError: () => ({ status: 500 }),
  };
  return { deps, deliveries, providerSends: () => sends };
}

describe("pente fino 09/11: envio de mensagens", () => {
  it("send-media: RPC de atendimento humano negada devolve 403 e não envia", async () => {
    for (const denied of [
      { data: false, error: null },
      { data: null, error: { code: "42501" } },
    ]) {
      const { deps, deliveries } = sendMediaDeps({ allowed: denied });
      const response = await handleSendMedia(sendMediaRequest(), deps);
      expect(response.status).toBe(403);
      expect(deliveries).toHaveLength(0);
    }
  });

  it("send-media: número do corpo é ignorado; vale o da conversa", async () => {
    const { deps, deliveries } = sendMediaDeps();
    const response = await handleSendMedia(
      sendMediaRequest({ contact_number: "5511900000000", agent_id: "agent-x" }),
      deps,
    );
    expect(response.status).toBe(200);
    expect(deliveries).toHaveLength(1);
    expect(deliveries[0].number).toBe("5541999955316");
    expect(deliveries[0].device.id).toBe("device-conversa");
  });

  it("send-media: mesma chave de idempotência não reenvia", async () => {
    const { deps, deliveries, providerSends } = sendMediaDeps();
    const first = await handleSendMedia(sendMediaRequest(), deps);
    const second = await handleSendMedia(sendMediaRequest(), deps);
    expect(first.status).toBe(200);
    expect(second.status).toBe(200);
    expect(deliveries.map((delivery) => delivery.idempotencyKey)).toEqual([
      "manual-media:chave-idempotente-0001",
      "manual-media:chave-idempotente-0001",
    ]);
    expect(providerSends()).toBe(1);
    await handleSendMedia(sendMediaRequest({ idempotency_key: "chave-idempotente-0002" }), deps);
    expect(providerSends()).toBe(2);
  });

  it("send-media: sem chave de idempotência ou com URL não https é recusado", async () => {
    const { deps, deliveries } = sendMediaDeps();
    expect(
      (await handleSendMedia(sendMediaRequest({ idempotency_key: undefined }), deps)).status,
    ).toBe(400);
    expect(
      (await handleSendMedia(sendMediaRequest({ media_url: "http://x.test/a.png" }), deps)).status,
    ).toBe(400);
    expect(deliveries).toHaveLength(0);
  });

  it("faixa de sempre com contexto transacional confere o SAIR do contato", async () => {
    const delivery = await read("supabase/functions/_shared/messageDelivery.ts");
    const fnAt = delivery.indexOf("export async function assertWhatsAppExternalEffectAllowed");
    const endAt = delivery.indexOf('return "default";', fnAt);
    const blockedAt = delivery.indexOf('"eva_whatsapp_contact_blocked"', fnAt);
    expect(blockedAt).toBeGreaterThan(fnAt);
    expect(blockedAt).toBeLessThan(endAt);
    expect(delivery.slice(blockedAt, endAt)).toContain("blocked !== false");
    expect(delivery.slice(blockedAt, endAt)).toContain("whatsapp_transactional_contact_blocked");
  });

  it("blacklist sem DDI ou formatada bate com o destino canônico", () => {
    expect(blacklistPhoneMatches("11999999999", "5511999999999")).toBe(true);
    expect(blacklistPhoneMatches("(11) 99999-9999", "5511999999999")).toBe(true);
    expect(blacklistPhoneMatches("+55 11 99999-9999", "5511999999999")).toBe(true);
    expect(blacklistPhoneMatches("551199999999", "5511999999999")).toBe(true);
    expect(blacklistPhoneMatches("5511999999999@s.whatsapp.net", "5511999999999")).toBe(true);
    expect(blacklistPhoneMatches("11988888888", "5511999999999")).toBe(false);
    // Celular antigo sem DDI e sem o nono dígito (10 dígitos) ganha 55 e o 9.
    expect(blacklistPhoneMatches("1199999999", "5511999999999")).toBe(true);
    expect(blacklistPhoneMatches("(11) 9999-9999", "5511999999999")).toBe(true);
    // Fixo sem DDI (10 dígitos) casa com o fixo de 12 dígitos e nunca vira celular.
    expect(blacklistPhoneMatches("1133334444", "551133334444")).toBe(true);
    expect(blacklistPhoneMatches("(11) 3333-4444", "551133334444")).toBe(true);
    expect(blacklistPhoneMatches("1133334444", "5511933334444")).toBe(false);
    expect(blacklistPhoneMatches("", "5511999999999")).toBe(false);
    expect(blacklistPhoneMatches(null, "5511999999999")).toBe(false);
  });

  it("follow-up, Flow e pós-consulta leem a blacklist do dono inteiro", async () => {
    for (const path of [
      "supabase/functions/followup-engine/index.ts",
      "supabase/functions/eva-flow-engine/index.ts",
      "supabase/functions/eva-postconsult-engine/index.ts",
      "supabase/functions/_shared/whatsapp-chat-followup.ts",
    ]) {
      const source = await read(path);
      expect(source, path).toContain("{ user_id: agent.user_id },");
      expect(source, path).not.toMatch(/readBlacklistRows\([^)]*device_id/s);
      expect(source, path).toContain("blacklistPhoneMatches(row.phone, canonical)");
    }
  });

  it("lembrete com erro não aborta o lote: recusa sai da fila, transitório fica pendente", async () => {
    const refused = [
      "whatsapp_transactional_contact_blocked",
      "whatsapp_transactional_destination_whatsapp_not_validated",
      "whatsapp_destination_not_allowed",
    ];
    for (const code of refused) {
      expect(reminderFailureOutcome({ status: 423, code }), code).toBe("refused");
    }
    const retry = [
      "whatsapp_transactional_suppression_unavailable",
      "whatsapp_destination_guard_unavailable",
      "external_effect_guard_unavailable",
      "external_effect_assignment_unavailable",
      "external_effect_disabled",
      "delivery_failed",
    ];
    for (const code of retry) {
      expect(reminderFailureOutcome({ status: 423, code }), code).toBe("retry");
    }
    expect(reminderFailureOutcome({ status: 423 })).toBe("retry");
    expect(reminderFailureOutcome({ status: 503, code: "" })).toBe("retry");
    expect(reminderFailureOutcome(new Error("network"))).toBe("retry");
    const cron = await read("supabase/functions/appointment-reminders-cron/index.ts");
    expect(cron).toContain('.order("start_time", { ascending: true })');
    expect(cron).toContain('sendReminderSafely(supabase, appointment, device, text, "2h")');
    expect(cron).toContain('sendReminderSafely(supabase, appointment, device, text, "24h")');
    expect(cron).toMatch(/try \{\s*const deliveryDevice/);
  });
});
