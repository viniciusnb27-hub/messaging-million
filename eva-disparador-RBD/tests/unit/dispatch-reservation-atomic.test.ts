import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import { TextEncoder } from "node:util";
import vm from "node:vm";
import ts from "typescript";
import { beforeAll, describe, expect, it, onTestFinished, vi } from "vitest";
import {
  ALL_DEVICES_EXHAUSTED_MESSAGE,
  ALL_DEVICES_EXHAUSTED_RETRY_MS,
  drawDevice,
  eligibleDevices,
  isCampaignScopedDenial,
  isDeviceScopedDenial,
  isPreviousDeliveryDenial,
  PAUSE_CODE_NO_HEALTHY_DEVICE,
  PAUSE_MESSAGE_NO_HEALTHY_DEVICE,
  paceSecondsPerMessage,
} from "../../supabase/functions/_shared/blastDeviceRotation";
import { readBlacklistMatches } from "../../supabase/functions/_shared/blacklist";
import {
  allSegmentOpeningMessages,
  pickOpeningTemplates,
} from "../../supabase/functions/_shared/blast-segment-opening";
import { shouldCheckWhatsAppOnSend } from "../../supabase/functions/_shared/whatsapp-check-on-send";
import {
  coolingChips,
  cidadeDoContato,
  lintOpeningTemplates,
  MESSAGE_LGPD_BASIS_MISSING,
  MESSAGE_OPENING_INVALID,
  OPENING_MAX_CHARS,
  PAUSE_CODE_LGPD_BASIS,
  PAUSE_CODE_MESSAGE_INVALID,
  rememberOpening,
  renderOpening,
} from "../../supabase/functions/_shared/blastCompliance";
import {
  admissionDenialPlan,
  AUTHORIZATION_RETRY_DELAY_MS,
  batchWaitMs,
  BLAST_BATCH_BUDGET_MS,
  BLAST_BATCH_MAX_CONTACTS,
  BLAST_CAMPAIGN_LEASE_SECONDS,
  MESSAGE_CONTACT_NOT_AUTHORIZED,
  MESSAGE_WHATSAPP_EFFECT_DISABLED,
  reservationDenialPlan,
} from "../../supabase/functions/_shared/blastBatch";
import * as blastThroughput from "../../supabase/functions/_shared/blastThroughput";

type DispatchResult = { allowed: boolean; reason?: string };
type ProcessCampaign = (client: unknown, campaign: unknown) => Promise<Record<string, unknown>>;

class SyntheticProviderError extends Error {
  constructor(
    readonly status: number,
    readonly providerCode: string,
    readonly message: string,
    readonly details: { outcome: "rejected" | "unknown"; category: string; code: string },
  ) {
    super(message);
  }

  get outcome() {
    return this.details.outcome;
  }

  get category() {
    return this.details.category;
  }

  get code() {
    return this.details.code;
  }
}

let processCampaign: ProcessCampaign;
let insideHardWindow = true;
let chipCooldown = 0;
const blastEnv: Record<string, string | undefined> = {};
let sendImplementation: (...args: unknown[]) => Promise<unknown> = async () => {
  throw new Error("sendText was not configured");
};
const sendBridge = vi.fn((...args: unknown[]) => sendImplementation(...args));

beforeAll(async () => {
  const file = await readFile(
    resolve(process.cwd(), "supabase/functions/blast-processor/index.ts"),
    "utf8",
  );
  const start = file.indexOf("async function sha256Hex");
  const end = file.indexOf("\nserve(async", start);
  if (start < 0 || end < 0) throw new Error("blast processor helper boundary not found");

  // Execute the production helper body only. Edge imports and the HTTP listener
  // are deliberately excluded; every provider/database dependency is injected.
  const output = ts.transpileModule(
    `${file.slice(start, end)}\nglobalThis.__processCampaign = processCampaign;`,
    {
      compilerOptions: { module: ts.ModuleKind.None, target: ts.ScriptTarget.ES2022 },
    },
  ).outputText;
  const context: Record<string, unknown> = {
    crypto,
    console,
    TextEncoder,
    canonicalBrazilianWhatsAppPhone: (value: string) =>
      /^\+?55\d{11}$/.test(value.replace(/\D/g, "")) ? value.replace(/\D/g, "") : null,
    canonicalPhone: (value: string) => value.replace(/\D/g, ""),
    PRESENCE_DELAY_MS: 1_200,
    getInstanceStatus: async () => ({ status: "connected" }),
    ProviderError: SyntheticProviderError,
    sendText: sendBridge,
    hasActiveCampaignMembership: async () => true,
    // Teto de contato entre canais (contactFrequency.ts): no teste fica liberado, como no modo sombra.
    checkContactFrequency: async () => ({ allowed: true, reason: null, wouldBlock: false }),
    contactFrequencyRetryMs: () => 0,
    recordProactiveContact: async () => true,
    readBlacklistMatches,
    // Abertura por segmento e checagem de WhatsApp no envio (campanha por cidade).
    allSegmentOpeningMessages,
    pickOpeningTemplates,
    shouldCheckWhatsAppOnSend,
    checkWhatsAppOnSend: async () => "ok",
    // These fixture devices carry no Salvy link; salvy-dispatch-readiness.test.ts covers the guard.
    evaluateSalvyDeviceDispatchReadiness: async () => ({ ready: true, salvyLinked: false }),
    // Chip rotation rules are shared with the processor (blastDeviceRotation.ts).
    drawDevice,
    eligibleDevices,
    paceSecondsPerMessage,
    isCampaignScopedDenial,
    isDeviceScopedDenial,
    isPreviousDeliveryDenial,
    ALL_DEVICES_EXHAUSTED_MESSAGE,
    ALL_DEVICES_EXHAUSTED_RETRY_MS,
    PAUSE_CODE_NO_HEALTHY_DEVICE,
    PAUSE_MESSAGE_NO_HEALTHY_DEVICE,
    ...blastThroughput,
    // Regras do lote e da autorização negada (blastBatch.ts).
    admissionDenialPlan,
    AUTHORIZATION_RETRY_DELAY_MS,
    batchWaitMs,
    BLAST_BATCH_BUDGET_MS,
    BLAST_BATCH_MAX_CONTACTS,
    BLAST_CAMPAIGN_LEASE_SECONDS,
    reservationDenialPlan,
    // Disparo seguro (blastCompliance.ts). Ritmo e janela ficam determinísticos no teste: o ritmo
    // humano aleatório e o horário real do relógio têm testes próprios em blast-compliance.test.ts.
    chipCooldownMs: () => chipCooldown,
    coolingChips,
    humanizeDelayMs: (baseMs: number) => baseMs,
    isInsideHardSendWindow: () => insideHardWindow,
    cidadeDoContato,
    lintOpeningTemplates,
    MESSAGE_LGPD_BASIS_MISSING,
    MESSAGE_OPENING_INVALID,
    OPENING_MAX_CHARS,
    PAUSE_CODE_LGPD_BASIS,
    PAUSE_CODE_MESSAGE_INVALID,
    rememberOpening,
    renderOpening,
    // A espera entre contatos do lote é imediata no teste; o prazo (deadline) continua real.
    setTimeout: (callback: () => void) => {
      callback();
      return 0;
    },
    logEvent: () => {},
    Deno: { env: { get: (key: string) => blastEnv[key] } },
    globalThis: {},
  };
  vm.runInNewContext(output, context);
  processCampaign = (context.globalThis as { __processCampaign: ProcessCampaign })
    .__processCampaign;
});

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
        first_prospecting_message: "Olá",
        prospecting_messages: null,
        agent_persona_name: null,
        company_name: null,
      },
    ],
  },
};

function fixture(options: {
  admission?: DispatchResult | null;
  deviceAvailable?: boolean;
  assignmentAvailable?: boolean;
  atomic?: DispatchResult | null;
  atomicError?: boolean;
  pauseError?: boolean;
  releaseError?: boolean;
  providerError?: "rejected" | "unknown";
  attemptCount?: number;
  /** Quantas vezes o claim devolve o contato antes de devolver vazio (padrão: sempre). */
  claims?: number;
  /** Respostas de RPC sobrescritas por nome (disparo seguro). */
  rpc?: Record<string, (args: Record<string, unknown>) => unknown>;
  /** Contato de campanha por segmento e estado do segmento (blast_campaign_segments). */
  segmento?: string;
  segmentStatus?: string;
  segmentReadError?: { code?: string; message: string };
  whatsappCheckReadError?: { code?: string; message: string };
}) {
  const contact: Record<string, unknown> = {
    id: "contact-1",
    campaign_id: campaign.id,
    phone: "+5511999999999",
    name: "Contato",
    lead_id: null,
    cnpj_digits: null,
    destination_hash: null,
    metadata: null,
    attempt_count: options.attemptCount ?? 1,
    status: "processing",
    claim_token: null,
    ...(options.segmento ? { segmento: options.segmento } : {}),
  };
  let claimsLeft = options.claims ?? Number.POSITIVE_INFINITY;
  const updates: Array<{ table: string; value: Record<string, unknown> }> = [];
  const calls: Array<[string, Record<string, unknown>]> = [];
  const events: string[] = [];
  let claimedToken: unknown = null;
  const provider = vi.fn(async () => {
    events.push("provider:sendText");
    if (!options.providerError) return { messageId: "provider-message-1" };
    throw new SyntheticProviderError(
      options.providerError === "unknown" ? 503 : 400,
      "synthetic",
      "synthetic provider failure",
      {
        outcome: options.providerError,
        category: options.providerError === "unknown" ? "timeout" : "validation",
        code: `synthetic_${options.providerError}`,
      },
    );
  });
  sendImplementation = provider;

  const rpc = vi.fn((name: string, args: Record<string, unknown>) => {
    calls.push([name, args]);
    events.push(`rpc:${name}`);
    if (options.rpc?.[name]) return Promise.resolve({ data: options.rpc[name](args), error: null });
    if (name === "acquire_job_lease") return Promise.resolve({ data: true, error: null });
    if (
      name === "eva_whatsapp_contact_blocked" ||
      name === "eva_whatsapp_contact_blocked_for_product"
    )
      return Promise.resolve({ data: false, error: null });
    if (name === "claim_blast_contacts") {
      if (claimsLeft <= 0) return Promise.resolve({ data: [], error: null });
      claimsLeft -= 1;
      const workerId = args.p_worker_id;
      // Como o RPC real: o contato reclamado volta a "processing" com o token do worker.
      contact.status = "processing";
      contact.claim_token = workerId;
      claimedToken = workerId;
      return Promise.resolve({ data: [{ ...contact }], error: null });
    }
    if (name === "eva_campaign_dispatch_authorize")
      return Promise.resolve({ data: options.admission ?? { allowed: true }, error: null });
    if (name === "eva_reserve_authorized_whatsapp_device_dispatch") {
      if (options.atomicError)
        return Promise.resolve({ data: null, error: { message: "atomic unavailable" } });
      return Promise.resolve({ data: options.atomic ?? { allowed: true }, error: null });
    }
    if (name === "get_device_credentials_for_service")
      return {
        maybeSingle: async () => ({
          data: { api_url: "https://provider.invalid", api_token: "synthetic" },
          error: null,
        }),
      };
    if (name === "eva_finalize_authorized_whatsapp_device_dispatch")
      return Promise.resolve({ data: { finalized: true }, error: null });
    return Promise.resolve({ data: null, error: null });
  });

  const from = vi.fn((table: string) => {
    let operation = "select";
    let update: Record<string, unknown> = {};
    let collection = false;
    const query: Record<string, any> = {};
    let selected = "";
    const result = () => {
      if (operation === "select" && table === "blast_campaign_segments" && options.segmento) {
        if (options.segmentReadError) return { data: null, error: options.segmentReadError };
        return { data: { status: options.segmentStatus ?? "running" }, error: null };
      }
      if (
        operation === "select" &&
        table === "blast_contacts" &&
        selected === "whatsapp_check" &&
        options.whatsappCheckReadError
      )
        return { data: null, error: options.whatsappCheckReadError };
      if (operation === "update") {
        updates.push({ table, value: update });
        if (options.pauseError && table === "blast_campaigns" && update.status === "paused")
          return { data: null, error: { message: "synthetic pause persistence failure" } };
        if (options.releaseError && table === "blast_contacts" && update.status === "pending")
          return { data: null, error: { message: "synthetic claim persistence failure" } };
        if (table === "blast_contacts") Object.assign(contact, update);
        return { data: null, error: null };
      }
      if (table === "blast_campaigns")
        return { data: { status: "running", error_message: null }, error: null };
      if (table === "blast_contacts")
        return { data: collection ? [] : { ...contact }, error: null };
      if (table === "agent_devices") {
        return {
          data:
            options.deviceAvailable === false
              ? []
              : [
                  {
                    weight: 1,
                    daily_limit: 100,
                    lifecycle: "active",
                    devices: {
                      id: "device-1",
                      user_id: "user-1",
                      provider: "evolution",
                      instance_name: "instance-1",
                      status: "connected",
                      health_score: 1,
                      circuit_open_until: null,
                    },
                  },
                ],
          error: null,
        };
      }
      if (table === "device_empresa_assignments")
        return {
          data:
            options.assignmentAvailable === false
              ? []
              : [{ device_id: "device-1", empresa_id: campaign.empresa_id, released_at: null }],
          error: null,
        };
      if (
        table === "device_daily_usage" ||
        table === "blacklist" ||
        table === "crm_contact_suppressions"
      )
        return { data: [], count: 0, error: null };
      if (table === "crm_lead_identities") return { data: null, error: null };
      if (table === "conversations")
        return {
          data: operation === "insert" ? { id: "conversation-1" } : null,
          error: null,
        };
      return { data: null, error: null };
    };
    query.select = (columns?: string) => {
      selected = columns ?? "";
      return query;
    };
    query.update = (value: Record<string, unknown>) => {
      operation = "update";
      update = value;
      return query;
    };
    query.insert = () => {
      operation = "insert";
      return query;
    };
    query.in = (column: string) => {
      if (table === "blast_contacts" && column === "sent_device_id") collection = true;
      return query;
    };
    for (const method of ["eq", "or", "order", "limit", "range", "is", "gte"])
      query[method] = () => query;
    query.neq = () => {
      collection = true;
      return query;
    };
    query.maybeSingle = async () => result();
    query.single = async () => result();
    query.then = (
      resolveResult: (value: unknown) => unknown,
      rejectResult?: (reason: unknown) => unknown,
    ) => Promise.resolve(result()).then(resolveResult, rejectResult);
    return query;
  });

  const client = { rpc, from };
  return {
    client,
    calls,
    get claimedToken() {
      return claimedToken;
    },
    contact,
    events,
    provider,
    updates,
  };
}

function atomicCalls(calls: Array<[string, Record<string, unknown>]>) {
  return calls.filter(([name]) => name === "eva_reserve_authorized_whatsapp_device_dispatch");
}

describe("legacy blast atomic destination reservation", () => {
  it("does not reserve when admission is denied or no healthy device exists", async () => {
    const denied = fixture({ admission: { allowed: false, reason: "approval_not_current" } });
    await processCampaign(denied.client, campaign);
    expect(atomicCalls(denied.calls)).toHaveLength(0);
    expect(denied.provider).not.toHaveBeenCalled();
    expect(denied.contact.status).toBe("pending");

    const unhealthy = fixture({ deviceAvailable: false });
    await processCampaign(unhealthy.client, campaign);
    expect(atomicCalls(unhealthy.calls)).toHaveLength(0);
    expect(unhealthy.provider).not.toHaveBeenCalled();
    expect(unhealthy.contact.status).toBe("pending");
  });

  it("does not reserve when the device has no active assignment for the campaign company", async () => {
    const state = fixture({ assignmentAvailable: false });
    await processCampaign(state.client, campaign);
    expect(atomicCalls(state.calls)).toHaveLength(0);
    expect(state.provider).not.toHaveBeenCalled();
    expect(state.contact.status).toBe("pending");
  });

  it.each([
    ["deny", { atomic: { allowed: false, reason: "dispatch_not_authorized" } }],
    ["error", { atomicError: true }],
  ] as const)(
    "keeps the contact pending and never calls provider when atomic RPC returns %s",
    async (_case, options) => {
      const state = fixture(options);
      await processCampaign(state.client, campaign);
      expect(atomicCalls(state.calls)).toHaveLength(1);
      expect(state.provider).not.toHaveBeenCalled();
      expect(state.contact.status).toBe("pending");
    },
  );

  it("keeps an unavailable destination blocked without reaching provider", async () => {
    const state = fixture({ atomic: { allowed: false, reason: "reservation_unavailable" } });
    await processCampaign(state.client, campaign);
    expect(atomicCalls(state.calls)).toHaveLength(1);
    expect(state.provider).not.toHaveBeenCalled();
    expect(state.contact.status).toBe("pending");
    expect(state.contact.claim_token).toBeNull();
    expect(state.contact.next_attempt_at).toEqual(expect.any(String));
    expect(state.updates).toContainEqual({
      table: "blast_campaigns",
      value: {
        status: "paused",
        pause_code: "authorization",
        error_message: "Envio pausado; reserva ou autorização indisponível.",
      },
    });
  });

  it.each(["device_daily_capacity_exhausted", "device_not_dispatchable"])(
    "keeps the campaign running and retries later when the only chip is denied with %s",
    async (reason) => {
      const state = fixture({ atomic: { allowed: false, reason } });
      await expect(processCampaign(state.client, campaign)).resolves.toMatchObject({
        outcome: "all_devices_exhausted",
      });
      expect(state.provider).not.toHaveBeenCalled();
      expect(state.contact.status).toBe("pending");
      expect(state.calls.map(([name]) => name)).not.toContain(
        "eva_finalize_authorized_whatsapp_device_dispatch",
      );
      expect(state.updates).toContainEqual({
        table: "blast_campaigns",
        value: { error_message: ALL_DEVICES_EXHAUSTED_MESSAGE },
      });
      expect(
        state.updates.some(
          (row) => row.table === "blast_campaigns" && row.value.status === "paused",
        ),
      ).toBe(false);
    },
  );

  it.each([
    "previous_delivery_reserved",
    "previous_delivery_unknown",
    "previous_delivery_confirmed",
  ])(
    "pauses without transport or finalization when final device gate returns %s",
    async (reason) => {
      const state = fixture({ atomic: { allowed: false, reason } });
      await processCampaign(state.client, campaign);
      expect(state.provider).not.toHaveBeenCalled();
      expect(state.contact.status).toBe("pending");
      expect(state.calls.map(([name]) => name)).not.toContain(
        "eva_finalize_authorized_whatsapp_device_dispatch",
      );
      expect(state.updates).toContainEqual({
        table: "blast_campaigns",
        value: {
          status: "paused",
          pause_code: "authorization",
          error_message: "Envio pausado; reserva ou autorização indisponível.",
        },
      });
    },
  );

  it.each([
    "previous_delivery_reserved",
    "previous_delivery_unknown",
    "previous_delivery_confirmed",
  ])(
    "com EVA_BLAST_PREVIOUS_DELIVERY_ISOLATE=true, %s deixa o contato sem confirmação e nunca reenvia",
    async (reason) => {
      blastEnv.EVA_BLAST_PREVIOUS_DELIVERY_ISOLATE = "true";
      onTestFinished(() => {
        delete blastEnv.EVA_BLAST_PREVIOUS_DELIVERY_ISOLATE;
      });
      const state = fixture({ atomic: { allowed: false, reason } });
      await expect(processCampaign(state.client, campaign)).resolves.toMatchObject({
        outcome: "previous_delivery_open",
      });
      expect(state.provider).not.toHaveBeenCalled();
      expect(state.contact.status).toBe("delivery_unknown");
      expect(state.contact.claim_token).toBeNull();
      expect(state.calls.map(([name]) => name)).not.toContain(
        "eva_finalize_authorized_whatsapp_device_dispatch",
      );
      expect(state.updates).not.toContainEqual({
        table: "blast_campaigns",
        value: {
          status: "paused",
          pause_code: "authorization",
          error_message: "Envio pausado; reserva ou autorização indisponível.",
        },
      });
    },
  );

  it.each([
    [{ pauseError: true }, "pause_persistence_unavailable"],
    [{ releaseError: true }, "claim_release_unavailable"],
  ] as const)("does not release or send on persistence failure %j", async (error, outcome) => {
    const state = fixture({
      ...error,
      atomic: { allowed: false, reason: "reservation_unavailable" },
    });
    await expect(processCampaign(state.client, campaign)).resolves.toMatchObject({ outcome });
    expect(state.provider).not.toHaveBeenCalled();
    expect(state.contact.status).toBe("processing");
    expect(state.contact.claim_token).toEqual(expect.any(String));
  });

  it("sends a successful allowed reservation and binds every atomic RPC input", async () => {
    const state = fixture({});
    sendBridge.mockClear();
    await processCampaign(state.client, campaign);
    const [[, params]] = atomicCalls(state.calls);
    expect(params).toMatchObject({
      p_empresa_id: campaign.empresa_id,
      p_campaign_id: campaign.id,
      p_delivery_id: state.contact.id,
      p_claim_token: state.claimedToken,
      p_destination: "5511999999999",
    });
    expect(params.p_attempt_key).toMatch(
      /^[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i,
    );
    expect(sendBridge).toHaveBeenCalledTimes(1);
    expect(state.provider).toHaveBeenCalledTimes(1);
    expect(state.contact).toMatchObject({ status: "sent", error_message: null });
    expect(params.p_device_id).toEqual(expect.any(String));
    expect(state.calls).toContainEqual([
      "eva_finalize_authorized_whatsapp_device_dispatch",
      { p_attempt_key: params.p_attempt_key, p_outcome: "confirmed" },
    ]);
    expect(state.calls.map(([name]) => name)).not.toContain("increment_device_usage");
  });

  it.each(["rejected", "unknown"] as const)(
    "sends immediately after an allowed reservation and never requests a post-provider refund on %s",
    async (outcome) => {
      const state = fixture({ providerError: outcome });
      sendBridge.mockClear();
      await processCampaign(state.client, campaign);
      expect(atomicCalls(state.calls)).toHaveLength(1);
      expect(sendBridge).toHaveBeenCalledTimes(1);
      expect(state.provider).toHaveBeenCalledTimes(1);
      expect(state.events.indexOf("provider:sendText")).toBe(
        state.events.indexOf("rpc:eva_reserve_authorized_whatsapp_device_dispatch") + 1,
      );
      const names = state.calls.map(([name]) => name);
      expect(names).not.toContain("eva_reserve_whatsapp_destination");
      expect(names).not.toContain("eva_whatsapp_destination_reservation_valid");
      expect(names).not.toContain("eva_release_whatsapp_destination");
      expect(state.calls).toContainEqual([
        "eva_finalize_authorized_whatsapp_device_dispatch",
        { p_attempt_key: atomicCalls(state.calls)[0][1].p_attempt_key, p_outcome: outcome },
      ]);
      expect(state.contact.status).toBe(outcome === "unknown" ? "delivery_unknown" : "error");
    },
  );
});

describe("autorização negada: sem laço infinito", () => {
  it("pausa a campanha com aviso em PT-BR quando o portão de WhatsApp está desligado", async () => {
    const state = fixture({ admission: { allowed: false, reason: "external_effect_disabled" } });
    await expect(processCampaign(state.client, campaign)).resolves.toMatchObject({
      outcome: "dispatch_not_authorized",
    });
    expect(state.provider).not.toHaveBeenCalled();
    expect(state.contact.status).toBe("pending");
    expect(state.updates).toContainEqual({
      table: "blast_campaigns",
      value: {
        status: "paused",
        pause_code: "authorization",
        error_message: MESSAGE_WHATSAPP_EFFECT_DISABLED,
      },
    });
  });

  it("solta o contato com espera (nunca agora) quando a negativa não é da campanha", async () => {
    const before = Date.now();
    const state = fixture({ admission: { allowed: false, reason: "approval_not_current" } });
    await processCampaign(state.client, campaign);
    expect(state.contact.status).toBe("pending");
    const nextAttempt = new Date(String(state.contact.next_attempt_at)).getTime();
    expect(nextAttempt - before).toBeGreaterThanOrEqual(AUTHORIZATION_RETRY_DELAY_MS - 1_000);
    expect(
      state.updates.some((row) => row.table === "blast_campaigns" && row.value.status === "paused"),
    ).toBe(false);
  });

  it("no teto de tentativas, marca erro no contato e segue a campanha", async () => {
    const state = fixture({
      atomic: { allowed: false, reason: "dispatch_not_authorized" },
      attemptCount: 5,
      claims: 1,
    });
    await expect(processCampaign(state.client, campaign)).resolves.toMatchObject({
      processed: 1,
    });
    expect(state.provider).not.toHaveBeenCalled();
    expect(state.contact).toMatchObject({
      status: "error",
      error_message: MESSAGE_CONTACT_NOT_AUTHORIZED,
    });
    expect(
      state.updates.some((row) => row.table === "blast_campaigns" && row.value.status === "paused"),
    ).toBe(false);
  });
});

describe("lote por chamada", () => {
  const fastCampaign = { ...campaign, interval_seconds: 5 };

  it("envia vários contatos vencidos na mesma chamada, um pool de chips por chamada", async () => {
    const state = fixture({ claims: 3 });
    sendBridge.mockClear();
    await expect(processCampaign(state.client, fastCampaign)).resolves.toMatchObject({
      processed: 3,
    });
    expect(state.provider).toHaveBeenCalledTimes(3);
    expect(atomicCalls(state.calls)).toHaveLength(3);
    // O pool (credenciais + status no provedor) é carregado uma vez por chamada.
    expect(
      state.calls.filter(([name]) => name === "get_device_credentials_for_service"),
    ).toHaveLength(1);
    expect(state.contact.status).toBe("sent");
  });

  it("para no prazo da chamada quando o próximo contato só vence depois dele", async () => {
    const state = fixture({ claims: 3 });
    sendBridge.mockClear();
    await expect(
      processCampaign(state.client, fastCampaign, Date.now() + 1_000),
    ).resolves.toMatchObject({ processed: 1 });
    expect(state.provider).toHaveBeenCalledTimes(1);
  });

  it("envio sem confirmação pausa a campanha por padrão (como antes)", async () => {
    const state = fixture({ claims: 3, providerError: "unknown" });
    sendBridge.mockClear();
    await processCampaign(state.client, fastCampaign);
    expect(state.provider).toHaveBeenCalledTimes(1);
    expect(state.contact.status).toBe("delivery_unknown");
    const campaignUpdates = state.updates.filter((update) => update.table === "blast_campaigns");
    expect(campaignUpdates.some((update) => update.value.status === "paused")).toBe(true);
  });

  it("com EVA_BLAST_UNKNOWN_DELIVERY_PAUSES=false o envio sem confirmação fica isolado no contato e não pausa a campanha", async () => {
    blastEnv.EVA_BLAST_UNKNOWN_DELIVERY_PAUSES = "false";
    onTestFinished(() => {
      delete blastEnv.EVA_BLAST_UNKNOWN_DELIVERY_PAUSES;
    });
    const state = fixture({ claims: 3, providerError: "unknown" });
    sendBridge.mockClear();
    await expect(processCampaign(state.client, fastCampaign)).resolves.toMatchObject({
      processed: 1,
      outcome: "provider_failure",
    });
    // Uma única chamada ao provedor: o contato incerto nunca é reenviado.
    expect(state.provider).toHaveBeenCalledTimes(1);
    expect(state.contact.status).toBe("delivery_unknown");
    // A campanha segue: nenhuma atualização a pausa.
    const campaignUpdates = state.updates.filter((update) => update.table === "blast_campaigns");
    expect(campaignUpdates.some((update) => update.value.status === "paused")).toBe(false);
    // O chip que não confirmou sai do grupo nesta chamada (saúde gravada como falha).
    expect(state.calls).toContainEqual([
      "record_device_health",
      expect.objectContaining({ p_healthy: false }),
    ]);
  });

  it("para o lote depois de uma falha do provedor para recarregar a saúde dos chips", async () => {
    const state = fixture({ claims: 3, providerError: "rejected" });
    sendBridge.mockClear();
    await expect(processCampaign(state.client, fastCampaign)).resolves.toMatchObject({
      processed: 1,
      outcome: "provider_failure",
    });
    expect(state.provider).toHaveBeenCalledTimes(1);
    expect(state.contact.status).toBe("error");
  });

  it("para quando não há mais contato vencido", async () => {
    const state = fixture({ claims: 2 });
    sendBridge.mockClear();
    await processCampaign(state.client, fastCampaign);
    expect(state.provider).toHaveBeenCalledTimes(2);
    expect(state.calls.filter(([name]) => name === "claim_blast_contacts")).toHaveLength(3);
  });
});

describe("disparo seguro (S5)", () => {
  const companyCampaign = {
    ...campaign,
    interval_seconds: 5,
    agents: {
      agent_config: [
        {
          first_prospecting_message:
            "Oi {{nome_contato}}, {tudo bem|como vai}? Posso ajudar com saúde?",
          prospecting_messages: null,
          agent_persona_name: "Ana",
          company_name: "Yatta Saúde",
        },
      ],
    },
  };

  it("não dispara fora de 8h às 20h, mesmo com a janela da campanha aberta", async () => {
    insideHardWindow = false;
    try {
      const state = fixture({});
      await expect(processCampaign(state.client, campaign)).resolves.toMatchObject({
        skipped: "outside_hard_window",
      });
      expect(state.calls.map(([name]) => name)).not.toContain("claim_blast_contacts");
      expect(state.provider).not.toHaveBeenCalled();
    } finally {
      insideHardWindow = true;
    }
  });

  it.each([
    ["cliente", "active_client", "Contato já é cliente; fora do disparo frio."],
    ["cancelado", "cancelled_client", "Cliente cancelado não recebe disparo."],
  ])("pula quem é %s sem mandar nada", async (gate, outcome, message) => {
    const state = fixture({ claims: 1, rpc: { eva_blast_contact_client_gate: () => gate } });
    await expect(processCampaign(state.client, campaign)).resolves.toMatchObject({ processed: 1 });
    expect(state.provider).not.toHaveBeenCalled();
    expect(state.contact).toMatchObject({ status: "cancelled", error_message: message });
    expect(state.calls.map(([name]) => name)).not.toContain(
      "eva_reserve_authorized_whatsapp_device_dispatch",
    );
    expect(outcome).toBeTruthy();
  });

  it("se não der para ler o status do cliente, o contato volta para a fila sem enviar", async () => {
    const state = fixture({
      claims: 1,
      rpc: { eva_blast_contact_client_gate: () => "indisponivel" },
    });
    await processCampaign(state.client, campaign);
    expect(state.provider).not.toHaveBeenCalled();
    expect(state.contact.status).toBe("pending");
  });

  it("monta a abertura na hora: spintax expandido, empresa identificada e 'responda SAIR'", async () => {
    const state = fixture({ claims: 1 });
    sendBridge.mockClear();
    await processCampaign(state.client, companyCampaign);
    expect(sendBridge).toHaveBeenCalledTimes(1);
    const text = String(sendBridge.mock.calls[0][2]);
    expect(text).not.toMatch(/[{}|]/);
    expect(text).toContain("Yatta Saúde");
    expect(text).toMatch(/\bSAIR\b/);
    expect(state.contact.metadata).toMatchObject({
      message_variation_index: 0,
      message_text_hash: expect.stringMatching(/^[0-9a-f]{8}$/),
    });
  });

  it("registra a base legal e a origem de cada envio confirmado", async () => {
    const state = fixture({ claims: 1 });
    await processCampaign(state.client, campaign);
    const record = state.calls.find(([name]) => name === "eva_blast_lgpd_record");
    expect(record?.[1]).toMatchObject({
      p_campaign_id: campaign.id,
      p_contact_id: state.contact.id,
      p_device_id: expect.any(String),
    });
  });

  it("tira do rodízio o chip pausado por reputação e pausa a campanha por falta de chip", async () => {
    const state = fixture({ claims: 1, rpc: { eva_chip_blast_paused_ids: () => ["device-1"] } });
    await expect(processCampaign(state.client, campaign)).resolves.toMatchObject({
      outcome: "no_healthy_device",
    });
    expect(state.provider).not.toHaveBeenCalled();
    expect(atomicCalls(state.calls)).toHaveLength(0);
  });

  it("depois de enviar, o banco avalia o chip e, se ele foi pausado, o lote para de usá-lo", async () => {
    const state = fixture({
      claims: 3,
      rpc: {
        eva_blast_safety_policy: () => ({
          enforce: true,
          lgpdBasis: "legitimate_interest_b2b",
          openingMaxChars: 320,
          checkEverySends: 1,
        }),
        eva_chip_reputation_check: () => ({ paused: true, reason: "denuncias" }),
      },
    });
    sendBridge.mockClear();
    await processCampaign(state.client, companyCampaign);
    expect(sendBridge).toHaveBeenCalledTimes(1);
    expect(state.calls.filter(([name]) => name === "eva_chip_reputation_check")).toHaveLength(1);
  });

  it("não deixa o mesmo chip disparar em rajada: o contato espera o intervalo mínimo do chip", async () => {
    chipCooldown = 600_000;
    try {
      const state = fixture({ claims: 3 });
      sendBridge.mockClear();
      await processCampaign(state.client, { ...campaign, interval_seconds: 5 });
      expect(sendBridge).toHaveBeenCalledTimes(1);
    } finally {
      chipCooldown = 0;
    }
  });

  it("com a flag ligada, campanha sem base legal pausa antes de reclamar contato", async () => {
    const state = fixture({
      rpc: {
        eva_blast_safety_policy: () => ({
          enforce: true,
          lgpdBasis: null,
          openingMaxChars: 320,
          checkEverySends: 10,
        }),
      },
    });
    await expect(processCampaign(state.client, campaign)).resolves.toMatchObject({
      outcome: "lgpd_basis_missing",
    });
    expect(state.updates).toContainEqual({
      table: "blast_campaigns",
      value: {
        status: "paused",
        pause_code: PAUSE_CODE_LGPD_BASIS,
        error_message: MESSAGE_LGPD_BASIS_MISSING,
      },
    });
    expect(state.calls.map(([name]) => name)).not.toContain("claim_blast_contacts");
  });

  it("com a flag ligada, abertura longa demais pausa a campanha; desligada, só avisa e envia", async () => {
    const long = {
      ...campaign,
      agents: {
        agent_config: [
          {
            first_prospecting_message: "Olá! ".padEnd(600, "x"),
            prospecting_messages: null,
            agent_persona_name: null,
            company_name: "Yatta",
          },
        ],
      },
    };
    const enforced = fixture({
      rpc: {
        eva_blast_safety_policy: () => ({
          enforce: true,
          lgpdBasis: "legitimate_interest_b2b",
          openingMaxChars: 320,
          checkEverySends: 10,
        }),
      },
    });
    await expect(processCampaign(enforced.client, long)).resolves.toMatchObject({
      outcome: "opening_invalid",
    });
    expect(enforced.updates).toContainEqual({
      table: "blast_campaigns",
      value: {
        status: "paused",
        pause_code: PAUSE_CODE_MESSAGE_INVALID,
        error_message: MESSAGE_OPENING_INVALID,
      },
    });
    expect(enforced.provider).not.toHaveBeenCalled();

    const shadow = fixture({ claims: 1 });
    await processCampaign(shadow.client, long);
    expect(shadow.provider).toHaveBeenCalledTimes(1);
  });

  it("segmento pausado depois do claim devolve o contato a pending sem enviar", async () => {
    const state = fixture({ claims: 1, segmento: "mei", segmentStatus: "paused" });
    await expect(processCampaign(state.client, campaign)).resolves.toMatchObject({
      outcome: "segment_not_running",
    });
    expect(state.provider).not.toHaveBeenCalled();
    expect(state.contact.status).toBe("pending");
    expect(state.contact.claim_token).toBeNull();
  });

  it("não envia quando o estado do segmento não pode ser lido", async () => {
    const state = fixture({ claims: 1, segmento: "mei", segmentReadError: { message: "boom" } });
    await expect(processCampaign(state.client, campaign)).resolves.toMatchObject({
      outcome: "segment_state_unavailable",
    });
    expect(state.provider).not.toHaveBeenCalled();
    expect(state.contact.status).toBe("pending");
  });

  it("segmento rodando envia normalmente", async () => {
    const state = fixture({ claims: 1, segmento: "mei", segmentStatus: "running" });
    await processCampaign(state.client, campaign);
    expect(state.provider).toHaveBeenCalledTimes(1);
  });

  it("erro ao ler whatsapp_check diferente de 42703 solta o claim e não envia", async () => {
    const state = fixture({ claims: 1, whatsappCheckReadError: { code: "XX000", message: "x" } });
    await expect(processCampaign(state.client, campaign)).resolves.toMatchObject({
      outcome: "whatsapp_check_unavailable",
    });
    expect(state.provider).not.toHaveBeenCalled();
    expect(state.contact.status).toBe("pending");
    expect(state.contact.claim_token).toBeNull();
  });

  it("coluna whatsapp_check inexistente (42703) segue como esquema antigo e envia", async () => {
    const state = fixture({
      claims: 1,
      whatsappCheckReadError: { code: "42703", message: "column does not exist" },
    });
    await processCampaign(state.client, campaign);
    expect(state.provider).toHaveBeenCalledTimes(1);
  });
});
