// Trem 47, F7: faixa transacional 1:1 do WhatsApp em _shared/messageDelivery.ts.
// Flag desligada = recusa idêntica à de hoje; opt-out e motivo fora da lista barram;
// campanha nunca usa a faixa; o envio liberado é registrado antes de sair.
import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import vm from "node:vm";
import ts from "typescript";
import { beforeAll, describe, expect, it, vi } from "vitest";
import { canonicalPhone } from "../../supabase/functions/_shared/phone";

class SyntheticProviderError extends Error {
  readonly status: number;
  readonly code: string;

  constructor(status: number, _unused: string, message: string, details: Record<string, string>) {
    super(message);
    this.status = status;
    this.code = details.code;
  }
}

type Guard = (context: Record<string, unknown>, destination: string) => Promise<string>;
type EffectGuard = (
  service: unknown,
  deviceId: string,
  effect: string,
  destination: string,
  campaignId: string | null,
  transactional: Record<string, string> | null,
) => Promise<string>;
let assertWhatsAppDeliveryAllowed: Guard;
let assertWhatsAppExternalEffectAllowed: EffectGuard;
type Reserve = (
  context: Record<string, unknown>,
  lane: string,
  destination: string,
  outboxId: string,
) => Promise<void>;
let reserveTransactionalDelivery: Reserve;
let source = "";

beforeAll(async () => {
  source = await readFile(
    resolve(process.cwd(), "supabase/functions/_shared/messageDelivery.ts"),
    "utf8",
  );
  const start = source.indexOf("export type DeliverySource");
  if (start < 0) throw new Error("messageDelivery helper boundary not found");
  const output = ts.transpileModule(
    `${source.slice(start).replaceAll("export ", "")}\nglobalThis.__guard = assertWhatsAppDeliveryAllowed;\nglobalThis.__effect = assertWhatsAppExternalEffectAllowed;\nglobalThis.__reserve = reserveTransactionalDelivery;`,
    { compilerOptions: { module: ts.ModuleKind.None, target: ts.ScriptTarget.ES2022 } },
  ).outputText;
  const context = {
    ProviderError: SyntheticProviderError,
    sendText: vi.fn(),
    sendMedia: vi.fn(),
    logEvent: vi.fn(),
    hasCampaignReplyContext: vi.fn(),
    evaluateSalvyDeviceDispatchReadiness: async () => ({ ready: true }),
    canonicalPhone,
    crypto,
    TextEncoder,
    Uint8Array,
    globalThis: {} as Record<string, unknown>,
  };
  vm.runInNewContext(output, context);
  assertWhatsAppDeliveryAllowed = context.globalThis.__guard as Guard;
  assertWhatsAppExternalEffectAllowed = context.globalThis.__effect as EffectGuard;
  reserveTransactionalDelivery = context.globalThis.__reserve as Reserve;
});

const CONTACT = "5541977710001";
const LEMBRETE = { reason: "lembrete_consulta", origin: "sistema" };

type Setup = {
  globalAllowed?: boolean;
  gate?: { data: unknown; error: unknown };
  validated?: { data: unknown; error: unknown };
  blocked?: { data: unknown; error: unknown };
};

function service(setup: Setup = {}) {
  const rpc = vi.fn(async (name: string) => {
    if (name === "eva_external_effect_allowed") return { data: true, error: null };
    if (name === "eva_whatsapp_destination_allowed")
      return { data: setup.globalAllowed ?? false, error: null };
    if (name === "eva_whatsapp_transactional_gate")
      return (
        setup.gate ?? { data: { allowed: false, code: "transactional_disabled" }, error: null }
      );
    if (name === "eva_whatsapp_destination_validated")
      return setup.validated ?? { data: true, error: null };
    if (name === "eva_whatsapp_contact_blocked")
      return setup.blocked ?? { data: false, error: null };
    return { data: null, error: null };
  });
  const from = vi.fn(() => {
    const query: Record<string, any> = {};
    for (const method of ["select", "eq", "is", "in", "limit"]) query[method] = () => query;
    query.maybeSingle = async () => ({ data: { empresa_id: "empresa-1" }, error: null });
    return query;
  });
  return { from, rpc };
}

const followup = (svc: unknown, transactional: unknown = LEMBRETE) => ({
  service: svc,
  device: { id: "device-1" },
  conversationId: "conversation-1",
  source: "appointment_reminder",
  idempotencyKey: "appointment-reminder:1:24h",
  transactional,
});

const gateCalls = (svc: ReturnType<typeof service>) =>
  svc.rpc.mock.calls.filter(([name]) => name === "eva_whatsapp_transactional_gate");

describe("faixa transacional 1:1 do WhatsApp", () => {
  it("flag desligada: recusa com o mesmo código de hoje", async () => {
    const svc = service();
    await expect(assertWhatsAppDeliveryAllowed(followup(svc), CONTACT)).rejects.toMatchObject({
      status: 423,
      code: "whatsapp_destination_not_allowed",
    });
    expect(gateCalls(svc)).toHaveLength(1);
    expect(gateCalls(svc)[0][1]).toEqual({
      p_device_id: "device-1",
      p_destination: CONTACT,
      p_reason: "lembrete_consulta",
      p_origin: "sistema",
      p_outbox_id: null,
    });
  });

  it("sem motivo/origem a faixa nem é consultada (follow-up genérico fica como hoje)", async () => {
    const svc = service({ gate: { data: { allowed: true, code: "allowed" }, error: null } });
    await expect(assertWhatsAppDeliveryAllowed(followup(svc, null), CONTACT)).rejects.toMatchObject(
      { code: "whatsapp_destination_not_allowed" },
    );
    expect(gateCalls(svc)).toHaveLength(0);
  });

  it("faixa ausente ou com erro: a mesma recusa de hoje (falha fechada)", async () => {
    const svc = service({ gate: { data: null, error: { code: "PGRST202" } } });
    await expect(assertWhatsAppDeliveryAllowed(followup(svc), CONTACT)).rejects.toMatchObject({
      code: "whatsapp_destination_not_allowed",
    });
  });

  it.each([
    ["opt-out (SAIR)", "destination_opted_out"],
    ["motivo fora da lista", "reason_not_allowed"],
    ["WhatsApp não validado", "destination_whatsapp_not_validated"],
    ["aviso interno desligado", "internal_disabled"],
    ["fora do horário", "outside_window"],
    ["limite por contato", "contact_daily_limit"],
    ["limite do chip", "chip_pool_capacity"],
  ])("flag ligada, %s: recusa com o código da faixa", async (_label, code) => {
    const svc = service({ gate: { data: { allowed: false, code }, error: null } });
    await expect(assertWhatsAppDeliveryAllowed(followup(svc), CONTACT)).rejects.toMatchObject({
      status: 423,
      code: `whatsapp_transactional_${code}`,
    });
  });

  it("flag ligada e tudo certo: libera pela faixa transacional", async () => {
    const svc = service({ gate: { data: { allowed: true, code: "allowed" }, error: null } });
    await expect(assertWhatsAppDeliveryAllowed(followup(svc), CONTACT)).resolves.toBe(
      "transactional",
    );
  });

  it("disparo global ligado: segue o caminho de sempre, sem a faixa", async () => {
    const svc = service({ globalAllowed: true });
    await expect(assertWhatsAppDeliveryAllowed(followup(svc), CONTACT)).resolves.toBe("default");
    expect(gateCalls(svc)).toHaveLength(0);
  });

  it.each([[{ data: false, error: null }], [{ data: null, error: { code: "PGRST202" } }]])(
    "disparo global ligado: número sem WhatsApp validado não recebe o Flow (%#)",
    async (validated) => {
      const svc = service({ globalAllowed: true, validated });
      await expect(assertWhatsAppDeliveryAllowed(followup(svc), CONTACT)).rejects.toMatchObject({
        status: 423,
        code: "whatsapp_transactional_destination_whatsapp_not_validated",
      });
    },
  );

  it.each([
    [{ data: true, error: null }, "whatsapp_transactional_contact_blocked"],
    [{ data: null, error: { code: "PGRST202" } }, "whatsapp_transactional_suppression_unavailable"],
  ])("disparo global ligado: contato com SAIR não recebe lembrete (%#)", async (blocked, code) => {
    const svc = service({ globalAllowed: true, blocked });
    await expect(assertWhatsAppDeliveryAllowed(followup(svc), CONTACT)).rejects.toMatchObject({
      status: 423,
      code,
    });
  });

  it("disparo global ligado sem motivo: nada muda (sem checagem nova)", async () => {
    const svc = service({ globalAllowed: true, validated: { data: false, error: null } });
    await expect(assertWhatsAppDeliveryAllowed(followup(svc, null), CONTACT)).resolves.toBe(
      "default",
    );
  });

  it("campanha nunca usa a faixa, mesmo com motivo e faixa liberada", async () => {
    const svc = service({ gate: { data: { allowed: true, code: "allowed" }, error: null } });
    await expect(
      assertWhatsAppExternalEffectAllowed(
        svc,
        "device-1",
        "whatsapp",
        CONTACT,
        "campanha-1",
        LEMBRETE,
      ),
    ).rejects.toMatchObject({ code: "whatsapp_destination_not_allowed" });
    expect(gateCalls(svc)).toHaveLength(0);
  });

  it("cada envio da faixa é registrado (outbox) depois do guarda e antes do provedor", () => {
    for (const send of [
      "sendText(context.device, number, content)",
      "sendMedia(context.device, number, mediaUrl, mediaType, caption)",
      'sendMedia(context.device, number, audioDataUrl, "ptt", "")',
    ]) {
      const sendAt = source.indexOf(send);
      expect(sendAt).toBeGreaterThan(0);
      const block = source.slice(source.lastIndexOf("let result;", sendAt), sendAt);
      expect(block).toContain("const lane = await assertWhatsAppDeliveryAllowed(context, number);");
      expect(block).toContain(
        "await reserveTransactionalDelivery(context, lane, number, outbox.id);",
      );
    }
  });

  it("registro: caminho de sempre não registra; faixa registra pelo outbox", async () => {
    const svc = service({ gate: { data: { allowed: true, code: "reserved" }, error: null } });
    await reserveTransactionalDelivery(followup(svc), "default", CONTACT, "outbox-1");
    expect(gateCalls(svc)).toHaveLength(0);
    await reserveTransactionalDelivery(followup(svc), "transactional", CONTACT, "outbox-1");
    expect(gateCalls(svc)[0][1]).toMatchObject({ p_outbox_id: "outbox-1" });
  });

  it.each([
    [
      { data: { allowed: false, code: "contact_daily_limit" }, error: null },
      "whatsapp_transactional_contact_daily_limit",
    ],
    [
      { data: { allowed: false, code: "destination_opted_out" }, error: null },
      "whatsapp_transactional_destination_opted_out",
    ],
    [{ data: null, error: { code: "57014" } }, "whatsapp_transactional_guard_unavailable"],
  ])("registro recusado não envia (%#)", async (gate, code) => {
    const svc = service({ gate });
    await expect(
      reserveTransactionalDelivery(followup(svc), "transactional", CONTACT, "outbox-1"),
    ).rejects.toMatchObject({ status: 423, code });
  });

  it("lembrete de consulta e receita do Flow pedem a faixa com motivo e origem fixos", async () => {
    const reminders = await readFile(
      resolve(process.cwd(), "supabase/functions/appointment-reminders-cron/index.ts"),
      "utf8",
    );
    const flow = await readFile(
      resolve(process.cwd(), "supabase/functions/eva-flow-engine/index.ts"),
      "utf8",
    );
    expect(
      reminders.match(/transactional: \{ reason: "lembrete_consulta", origin: "sistema" \}/g),
    ).toHaveLength(2);
    // O motivo vem do modelo (lista fechada) e cai em flow_crm quando falta.
    expect(flow).toContain(
      'transactional: { reason: flowReason(action), origin: "flow" as const }',
    );
    expect(flow).toContain('FLOW_REASONS.find((r) => r === motivo) ?? "flow_crm"');
  });
});
