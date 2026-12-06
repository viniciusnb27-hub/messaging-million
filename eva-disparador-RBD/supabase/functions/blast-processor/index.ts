import { serve } from "https://deno.land/std@0.168.0/http/server.ts";
import { type SupabaseClient } from "https://esm.sh/@supabase/supabase-js@2.49.4";
import {
  checkWhatsAppOnSend,
  shouldCheckWhatsAppOnSend,
  whatsAppCheckDecision,
} from "../_shared/whatsapp-check-on-send.ts";
import {
  getInstanceStatus,
  ProviderError,
  sendPresence,
  sendText,
  type WhatsAppDevice,
} from "../_shared/whatsappProvider.ts";
import {
  createServiceClient,
  errorResponse,
  handlePreflight,
  jsonResponse,
  logEvent,
  readValidatedJson,
  requireInternalOrServiceRoleRequest,
  z,
} from "../_shared/request-security.ts";
import { canonicalBrazilianWhatsAppPhone, canonicalPhone } from "../_shared/phone.ts";
import {
  comporMensagem,
  criarRandom,
  FORMATO_SAUDACAO_EVA,
  MARCAS,
  marcaValida,
  segmentoDoLead,
  seedDoLead,
  type Composicao,
  type Peca,
  type LeadInput,
  type SegmentoDef,
} from "../_shared/mensagensVariadas.ts";
import { proximoHorarioDeSegmento } from "../_shared/mensagensVariadasSchedule.ts";
import { blacklistPhoneMatches, readBlacklistMatches } from "../_shared/blacklist.ts";
import {
  checkContactFrequency,
  contactFrequencyRetryMs,
  recordProactiveContact,
} from "../_shared/contactFrequency.ts";
import { hasActiveCampaignMembership } from "../_shared/optout.ts";
import {
  allSegmentOpeningMessages,
  pickOpeningTemplates,
  type SegmentOpeningRow,
} from "../_shared/blast-segment-opening.ts";
import {
  evaluateSalvyDeviceDispatchReadiness,
  type SalvyReadinessClient,
} from "../_shared/salvyDispatchReadiness.ts";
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
} from "../_shared/blastDeviceRotation.ts";
import {
  admissionDenialPlan,
  AUTHORIZATION_RETRY_DELAY_MS,
  batchWaitMs,
  BLAST_BATCH_BUDGET_MS,
  BLAST_BATCH_MAX_CONTACTS,
  BLAST_CAMPAIGN_LEASE_SECONDS,
  reservationDenialPlan,
  resolveBlastBatchConfig,
} from "../_shared/blastBatch.ts";
import {
  chipCooldownMs,
  coolingChips,
  humanizeDelayMs,
  isInsideHardSendWindow,
  cidadeDoContato,
  lintOpeningTemplates,
  MESSAGE_LGPD_BASIS_MISSING,
  MESSAGE_OPENING_INVALID,
  OPENING_MAX_CHARS,
  PAUSE_CODE_LGPD_BASIS,
  PAUSE_CODE_MESSAGE_INVALID,
  rememberOpening,
  renderOpening,
} from "../_shared/blastCompliance.ts";
import {
  type BlastThroughputConfig,
  campaignPaceSeconds,
  chipRestEnabled,
  coolingDevices,
  DEFAULT_THROUGHPUT,
  isMissingRpc,
  isStatusFresh,
  mapWithConcurrency,
  resolveBlastThroughputConfig,
  rotateCampaigns,
  targetPaceSeconds,
} from "../_shared/blastThroughput.ts";
import {
  buildOfficialTemplate,
  OFFICIAL_CHANNEL,
  officialCampaignKey,
  officialConsentReference,
  officialExpiresAt,
  officialProblemMessage,
  officialRecipient,
  pickOfficialSender,
  readOfficialConfig,
  type OfficialConfig,
} from "../_shared/blastOfficial.ts";
import {
  enqueueOfficialMessages,
  lookupOfficialMessages,
  messagingMillionConfigFromEnv,
  officialStatusFromMessagingMillion,
  type MessagingMillionConfig,
} from "../_shared/providers/messaging-million.ts";

const inputSchema = z.object({ campaign_id: z.string().uuid().optional() });
// Campanhas running lidas por chamada para o rodízio (as processadas continuam limitadas por
// EVA_BLAST_MAX_CAMPAIGNS_PER_RUN).
const MAX_RUNNING_CAMPAIGNS_SCANNED = 100;
const PRESENCE_DELAY_MS = 1_200;
const FORMAT8_RETRY_DELAY_MS = 10 * 60_000;
// Disparo oficial (contas BM via Messaging Million).
const PAUSE_CODE_OFFICIAL_CONFIG = "official_config";
const OFFICIAL_RETRY_DELAY_MS = 2 * 60_000;
// Conferência no Messaging Million do que o webhook ainda não confirmou.
const OFFICIAL_RECONCILE_AFTER_MS = 15 * 60_000;
const OFFICIAL_RECONCILE_BATCH = 200;

type FailureCategory =
  | "validation"
  | "authentication"
  | "disconnected"
  | "rate_limit"
  | "unavailable"
  | "timeout"
  | "licensing"
  | "unknown";

type ProviderFailure = {
  status: number | null;
  code: string | null;
  category: FailureCategory;
  outcome: "rejected" | "unknown";
  safeMessage: string;
};

type PoolDevice = WhatsAppDevice & {
  id: string;
  user_id: string;
  provider: string;
  status: string;
  health_score: number;
  weight: number;
  daily_limit: number;
  sent_today: number;
  circuit_open_until: string | null;
};

// Estado de UMA chamada do processador, compartilhado pelas campanhas que rodam em paralelo:
// o grupo de chips é carregado uma vez por agente+empresa, o último envio de cada chip vale
// para todas as campanhas e os 429 são contados na chamada inteira.
type RunContext = {
  config: BlastThroughputConfig;
  pools: Map<string, Promise<PoolDevice[]>>;
  lastSentAt: Map<string, number>;
  rateLimits: number;
  /** Campanhas da mesma empresa nesta chamada: dividem o ritmo da meta da empresa. */
  campaignsByEmpresa: Map<string, number>;
};

type Campaign = {
  id: string;
  empresa_id: string;
  user_id: string;
  agent_id: string;
  status: string;
  interval_seconds: number;
  sent_count: number;
  error_count: number;
  /** Formatos de abertura forçados na campanha (ex.: [8]); null = sorteio normal. */
  mv_formatos?: number[] | null;
  /** Produto da campanha: mobimedical | freemobi (um produto por campanha). */
  mv_marca?: string | null;
  /** 'uazapi' (chips, padrão) ou 'meta_official' (contas BM via Messaging Million). */
  channel?: string | null;
  agents: {
    id: string;
    user_id: string;
    agent_config: Array<{
      first_prospecting_message: string | null;
      prospecting_messages: unknown;
      agent_persona_name: string | null;
      company_name: string | null;
    }> | null;
  } | null;
};

type BlastContact = {
  id: string;
  campaign_id: string;
  lead_id: string | null;
  cnpj_digits?: string | null;
  destination_hash?: string | null;
  phone: string;
  name: string | null;
  metadata: Record<string, unknown> | null;
  attempt_count: number;
  /** mei | b2b | restaurante; null = campanha sem segmentos (legado). */
  segmento?: string | null;
};

type DispatchAuthorization = {
  allowed: boolean;
  reason?: string;
};

// Cópia local de propósito: tests/unit/campaign-opt-out-hash-consumers.test.ts extrai este
// trecho do código-fonte para testar o filtro de supressão. Mesmo resultado de _shared/hash.ts.
async function sha256Hex(value: string): Promise<string> {
  const bytes = new TextEncoder().encode(value);
  const digest = await crypto.subtle.digest("SHA-256", bytes);
  return Array.from(new Uint8Array(digest), (byte) => byte.toString(16).padStart(2, "0")).join("");
}

function failureFrom(error: unknown): ProviderFailure {
  const structured = error as Error & {
    status?: number;
    providerCode?: string | null;
    code?: string | null;
    category?: FailureCategory;
    outcome?: "rejected" | "unknown";
    safeMessage?: string;
  };
  const status = error instanceof ProviderError ? error.status : (structured.status ?? null);
  const code = structured.providerCode ?? structured.code ?? null;
  const message = error instanceof Error ? error.message : "";
  const normalized = `${code ?? ""} ${message}`.toLowerCase();

  const providerCategory = String(structured.category ?? "unknown");
  let category: FailureCategory =
    providerCategory === "auth"
      ? "authentication"
      : providerCategory === "validation"
        ? "validation"
        : providerCategory === "licensing"
          ? "licensing"
          : providerCategory === "disconnected"
            ? "disconnected"
            : providerCategory === "rate_limit"
              ? "rate_limit"
              : providerCategory === "timeout"
                ? "timeout"
                : providerCategory === "unavailable"
                  ? "unavailable"
                  : "unknown";
  if (category === "unknown") {
    if (normalized.includes("license")) category = "licensing";
    else if (normalized.includes("disconnect") || normalized.includes("not connected"))
      category = "disconnected";
    else if (status === 401 || status === 403) category = "authentication";
    else if (status === 429) category = "rate_limit";
    else if (status === 408 || normalized.includes("timeout") || normalized.includes("abort"))
      category = "timeout";
    else if (status !== null && [502, 503, 504].includes(status)) category = "unavailable";
    else if (status !== null && status >= 400 && status < 500) category = "validation";
  }

  const unknownDelivery =
    structured.outcome === "unknown" ||
    category === "timeout" ||
    (status !== null && [502, 503, 504].includes(status));
  const safeMessage =
    structured.safeMessage ??
    (category === "licensing"
      ? "Provider não ativado."
      : category === "disconnected"
        ? "Instância desconectada."
        : category === "authentication"
          ? "Credencial do provider rejeitada."
          : category === "rate_limit"
            ? "Limite temporário do provider."
            : category === "timeout"
              ? "O provider não confirmou o envio a tempo."
              : category === "unavailable"
                ? "Provider temporariamente indisponível."
                : category === "validation"
                  ? "O provider rejeitou os dados da mensagem."
                  : "Falha não classificada no provider.");

  return {
    status,
    code,
    category,
    outcome: unknownDelivery ? "unknown" : "rejected",
    safeMessage,
  };
}

function newRunContext(config: BlastThroughputConfig = DEFAULT_THROUGHPUT): RunContext {
  return {
    config,
    pools: new Map(),
    lastSentAt: new Map(),
    rateLimits: 0,
    campaignsByEmpresa: new Map(),
  };
}

const RATE_LIMIT_CIRCUIT_MS = 300_000;
// Chip que não confirmou um envio fica fora do grupo nesta chamada (o banco já abriu o circuito).
const UNKNOWN_DELIVERY_CIRCUIT_MS = 60_000;
// Envio sem confirmação do provedor pausa a campanha para revisão (comportamento de sempre).
// EVA_BLAST_UNKNOWN_DELIVERY_PAUSES=false liga o modo novo: isola o contato e o chip e segue.
function unknownDeliveryPausesCampaign(): boolean {
  return Deno.env.get("EVA_BLAST_UNKNOWN_DELIVERY_PAUSES") !== "false";
}
// Pente fino: tentativa anterior aberta isola o contato como "sem confirmação" (DESLIGADA).
function previousDeliveryIsolated(): boolean {
  return Deno.env.get("EVA_BLAST_PREVIOUS_DELIVERY_ISOLATE") === "true";
}
const PREVIOUS_DELIVERY_OPEN_MESSAGE =
  "Uma tentativa anterior deste contato não foi concluída. Confira antes de reenviar.";
const DAILY_TARGET_REACHED_MESSAGE =
  "Meta de disparos do dia atingida. O envio continua no próximo dia de envio.";

type DailyTargetReservation =
  | { kind: "not_enforced" }
  | { kind: "reserved"; day: string; remaining: number | null; windowSecondsLeft: number | null }
  | { kind: "reached" }
  | { kind: "unavailable" };

// Sem a migration, não pergunta de novo por 10 min (a instância da Edge vive pouco).
let dailyTargetRpcMissingUntil = 0;

/**
 * Reserva 1 envio da meta do dia (eva_blast_daily_target_reserve). Sem a migration aplicada,
 * segue como antes (a cota por chip continua valendo); qualquer outro erro solta o contato.
 */
async function reserveDailyTarget(
  client: SupabaseClient,
  campaignId: string,
): Promise<DailyTargetReservation> {
  if (Date.now() < dailyTargetRpcMissingUntil) return { kind: "not_enforced" };
  const { data, error } = await client.rpc("eva_blast_daily_target_reserve", {
    p_campaign_id: campaignId,
  });
  if (error) {
    if (isMissingRpc(error)) {
      dailyTargetRpcMissingUntil = Date.now() + 10 * 60_000;
      return { kind: "not_enforced" };
    }
    return { kind: "unavailable" };
  }
  const row = (data ?? {}) as Record<string, unknown>;
  if (row.enforced !== true) {
    return row.allowed === false ? { kind: "unavailable" } : { kind: "not_enforced" };
  }
  if (row.allowed !== true) return { kind: "reached" };
  const remaining = Number(row.remaining);
  const windowLeft = Number(row.windowSecondsLeft);
  return {
    kind: "reserved",
    day: String(row.day ?? saoPauloDay()),
    remaining: Number.isFinite(remaining) ? remaining : null,
    windowSecondsLeft: Number.isFinite(windowLeft) ? windowLeft : null,
  };
}

async function releaseDailyTarget(client: SupabaseClient, campaignId: string, day: string) {
  const { error } = await client.rpc("eva_blast_daily_target_release", {
    p_campaign_id: campaignId,
    p_day: day,
  });
  if (error) logEvent("blast_daily_target_release_failed", { campaign_id: campaignId });
}

function saoPauloDay(): string {
  return new Intl.DateTimeFormat("en-CA", { timeZone: "America/Sao_Paulo" }).format(new Date());
}

// Teto de tentativas por contato: depois dele o erro de limite do provedor deixa de voltar para a
// fila (antes o contato voltava para "pending" para sempre).
const MAX_DELIVERY_ATTEMPTS = 5;

function backoffSeconds(attemptCount: number): number {
  return Math.min(15 * 60, 30 * 2 ** Math.max(0, attemptCount - 1));
}

async function recordHealth(
  client: SupabaseClient,
  deviceId: string,
  healthy: boolean,
  providerState: string,
  failure?: ProviderFailure,
) {
  await client.rpc("record_device_health", {
    p_device_id: deviceId,
    p_healthy: healthy,
    p_provider_state: providerState,
    p_error_code: failure?.code ?? failure?.category ?? null,
    p_circuit_seconds: healthy ? 0 : failure?.category === "rate_limit" ? 300 : 60,
  });
}

/** Um grupo por agente+empresa por chamada; campanhas do mesmo agente dividem o mesmo grupo. */
function loadPoolShared(
  client: SupabaseClient,
  campaign: Campaign,
  run: RunContext,
): Promise<PoolDevice[]> {
  const key = `${campaign.agent_id}:${campaign.empresa_id}`;
  let pending = run.pools.get(key);
  if (!pending) {
    pending = loadPool(client, campaign, run.config).then(async (pool) => {
      await loadLastSentAt(client, pool, run.lastSentAt);
      return pool;
    });
    // Falha na carga não fica em cache: a próxima campanha tenta de novo.
    pending.catch(() => run.pools.delete(key));
    run.pools.set(key, pending);
  }
  return pending;
}

/** Último envio conhecido por chip, compartilhado por cooldown fixo e descanso por saúde. */
async function loadLastSentAt(
  client: SupabaseClient,
  pool: PoolDevice[],
  lastSentAt: Map<string, number>,
) {
  const ids = pool.map((device) => device.id);
  if (ids.length === 0) return;
  const [attempts, contacts] = await Promise.all([
    client
      .from("blast_delivery_attempts")
      .select("device_id, created_at")
      .in("device_id", ids)
      .eq("outcome", "confirmed")
      .gte("created_at", new Date(Date.now() - 60 * 60_000).toISOString())
      .order("created_at", { ascending: false })
      .limit(Math.min(1000, ids.length * 5)),
    client
      .from("blast_contacts")
      .select("sent_device_id, sent_at")
      .in("sent_device_id", ids)
      .order("sent_at", { ascending: false, nullsFirst: false })
      .limit(Math.max(50, ids.length * 3)),
  ]);
  for (const row of (attempts.data ?? []) as Array<{ device_id: string; created_at: string }>) {
    const at = new Date(row.created_at).getTime();
    if (Number.isFinite(at) && at > (lastSentAt.get(row.device_id) ?? 0)) {
      lastSentAt.set(row.device_id, at);
    }
  }
  for (const row of (contacts.data ?? []) as Array<{
    sent_device_id: string | null;
    sent_at: string | null;
  }>) {
    if (!row.sent_device_id || !row.sent_at) continue;
    const at = new Date(row.sent_at).getTime();
    if (Number.isFinite(at) && at > (lastSentAt.get(row.sent_device_id) ?? 0)) {
      lastSentAt.set(row.sent_device_id, at);
    }
  }
}

async function loadPool(
  client: SupabaseClient,
  campaign: Campaign,
  config: BlastThroughputConfig = DEFAULT_THROUGHPUT,
): Promise<PoolDevice[]> {
  const { data: bindings, error } = await client
    .from("agent_devices")
    .select(
      "weight, daily_limit, lifecycle, devices(id, user_id, provider, instance_name, status, health_score, circuit_open_until, last_health_check_at)",
    )
    .eq("agent_id", campaign.agent_id)
    .eq("lifecycle", "active");
  if (error) throw error;

  const day = saoPauloDay();
  const deviceIds = (bindings ?? [])
    .map((row: any) => (Array.isArray(row.devices) ? row.devices[0] : row.devices)?.id)
    .filter(Boolean);
  const { data: usage } =
    deviceIds.length > 0
      ? await client
          .from("device_daily_usage")
          .select("device_id, sent_count")
          .in("device_id", deviceIds)
          .eq("day", day)
      : { data: [] };
  const usageByDevice = new Map(
    (usage ?? []).map((row: any) => [row.device_id, Number(row.sent_count ?? 0)]),
  );

  // Chips tirados do disparo pela reputação (resposta caiu, descadastro/denúncia subiu). O banco
  // também nega o chip pausado na reserva; aqui só evitamos tentar.
  const pausedDeviceIds = new Set<string>();
  if (deviceIds.length > 0) {
    try {
      const { data: paused } = await client.rpc("eva_chip_blast_paused_ids", {
        p_device_ids: deviceIds,
      });
      if (Array.isArray(paused)) for (const id of paused) pausedDeviceIds.add(String(id));
    } catch {
      // Sem a lista, segue: a reserva no banco continua negando o chip pausado.
    }
  }

  const pool: PoolDevice[] = [];
  const assignedDeviceIds = new Set<string>();
  if (deviceIds.length > 0) {
    const { data: assignments, error: assignmentError } = await client
      .from("device_empresa_assignments")
      .select("device_id")
      .eq("empresa_id", campaign.empresa_id)
      .is("released_at", null)
      .in("device_id", deviceIds);
    if (assignmentError) throw assignmentError;
    for (const assignment of assignments ?? []) assignedDeviceIds.add(assignment.device_id);
  }

  // Cada chip é checado de forma independente; com EVA_BLAST_POOL_LOAD_CONCURRENCY > 1 vários
  // ao mesmo tempo (antes: um por vez, ~200 ms cada no provedor). A ordem do grupo é mantida.
  const checked = await mapWithConcurrency(
    (bindings ?? []) as unknown[],
    config.poolLoadConcurrency,
    (binding) => checkPoolDevice(client, campaign, binding, assignedDeviceIds, config),
  );
  for (const device of checked) if (device) pool.push(device);
  return pool;

  async function checkPoolDevice(
    client: SupabaseClient,
    campaign: Campaign,
    binding: unknown,
    assignedDeviceIds: Set<string>,
    config: BlastThroughputConfig,
  ): Promise<PoolDevice | null> {
    const device = Array.isArray((binding as any).devices)
      ? (binding as any).devices[0]
      : (binding as any).devices;
    // EVA owns the device inventory. The active company assignment, rather than
    // the legacy creator user, authorizes use for this campaign's empresa.
    if (!device || !assignedDeviceIds.has(device.id)) return null;
    // O número oficial (meta_cloud) nunca entra no rodízio de disparo em massa.
    if (device.provider === "meta_cloud") return null;
    if (pausedDeviceIds.has(device.id)) {
      logEvent("blast_device_paused_reputation", {
        campaign_id: campaign.id,
        device_id: device.id,
      });
      return null;
    }

    const { data: credential, error: credentialError } = await client
      .rpc("get_device_credentials_for_service", { p_device_id: device.id })
      .maybeSingle();
    const credentialRow = credential as {
      api_url: string | null;
      api_token: string | null;
      admin_token: string | null;
      instance_token: string | null;
    } | null;
    if (credentialError || !credentialRow?.api_url) {
      await recordHealth(client, device.id, false, "configuration", {
        status: null,
        code: "missing_credentials",
        category: "authentication",
        outcome: "rejected",
        safeMessage: "Credencial do dispositivo não configurada.",
      });
      return null;
    }

    const activeDevice: PoolDevice = {
      id: device.id,
      user_id: device.user_id,
      provider: device.provider,
      instance_name: device.instance_name,
      status: device.status,
      health_score: Number(device.health_score ?? 1),
      weight: Number((binding as any).weight ?? 1),
      daily_limit: Number((binding as any).daily_limit ?? 200),
      sent_today: usageByDevice.get(device.id) ?? 0,
      circuit_open_until: device.circuit_open_until,
      api_url: credentialRow.api_url,
      api_token: credentialRow.api_token,
      admin_token: credentialRow.admin_token,
      instance_token: credentialRow.instance_token,
    };

    if (
      activeDevice.circuit_open_until &&
      new Date(activeDevice.circuit_open_until).getTime() > Date.now()
    ) {
      return null;
    }

    // A Salvy-backed chip joins the rotation only after its WhatsApp
    // activation was confirmed; any other device passes this check.
    const salvyReadiness = await evaluateSalvyDeviceDispatchReadiness(
      client as unknown as SalvyReadinessClient,
      activeDevice.id,
    );
    if (!salvyReadiness.ready) {
      logEvent("blast_device_salvy_not_ready", {
        campaign_id: campaign.id,
        device_id: activeDevice.id,
        code: salvyReadiness.code,
      });
      return null;
    }

    // Status checado há menos de EVA_BLAST_POOL_STATUS_FRESH_MS (por esta Edge, pelo webhook
    // ou pelo diagnóstico) vale: não pergunta de novo ao provedor. Padrão 0 = sempre pergunta.
    // Se o chip caiu nesse meio-tempo, o envio falha como "disconnected" e a saúde é gravada.
    if (isStatusFresh(device.status, device.last_health_check_at, config.poolStatusFreshMs)) {
      activeDevice.status = "connected";
      return activeDevice;
    }

    try {
      const health = await getInstanceStatus(activeDevice);
      if (health.status !== "connected") {
        await recordHealth(client, activeDevice.id, false, "disconnected", {
          status: null,
          code: "instance_disconnected",
          category: "disconnected",
          outcome: "rejected",
          safeMessage: "Instância desconectada.",
        });
        return null;
      }
      activeDevice.status = "connected";
      await recordHealth(client, activeDevice.id, true, "connected");
      return activeDevice;
    } catch (healthError) {
      const failure = failureFrom(healthError);
      await recordHealth(client, activeDevice.id, false, failure.category, failure);
      return null;
    }
  }
}

// Modelos de abertura da campanha (N2): cada um pode trazer spintax {a|b|c}. O texto final de cada
// envio é montado na hora, com o chip já escolhido (ver renderOpening em blastCompliance.ts).
function openingTemplates(campaign: Campaign) {
  const config = campaign.agents?.agent_config?.[0];
  const templates =
    Array.isArray(config?.prospecting_messages) && config.prospecting_messages.length > 0
      ? config.prospecting_messages.filter(
          (message): message is string => typeof message === "string" && Boolean(message.trim()),
        )
      : config?.first_prospecting_message
        ? [config.first_prospecting_message]
        : [];
  return {
    templates,
    agentName: config?.agent_persona_name?.trim() || null,
    companyName: config?.company_name?.trim() || null,
  };
}

async function loadSegmentOpenings(
  client: SupabaseClient,
  campaignId: string,
): Promise<SegmentOpeningRow[]> {
  const { data, error } = await client
    .from("blast_campaign_segments")
    .select("segmento, opening_messages")
    .eq("campaign_id", campaignId);
  if (error || !Array.isArray(data)) return [];
  return data as SegmentOpeningRow[];
}

function metadataText(metadata: Record<string, unknown>, keys: string[]): string | null {
  for (const key of keys) {
    const value = metadata[key];
    if (typeof value === "string" && value.trim()) return value.trim();
  }
  return null;
}

function metadataBool(metadata: Record<string, unknown>, keys: string[]): boolean | null {
  for (const key of keys) {
    const value = metadata[key];
    if (typeof value === "boolean") return value;
    if (typeof value === "string") {
      const normalized = value.trim().toLowerCase();
      if (["true", "sim", "s", "1"].includes(normalized)) return true;
      if (["false", "nao", "não", "n", "0"].includes(normalized)) return false;
    }
  }
  return null;
}

/** undefined = chave ausente; null = chave presente sem valor; string = valor. */
function primeiroNomeDoMetadata(metadata: Record<string, unknown>): string | null | undefined {
  for (const key of ["primeiro_nome", "primeiroNome"]) {
    if (!(key in metadata)) continue;
    const value = metadata[key];
    return typeof value === "string" && value.trim() ? value.trim() : null;
  }
  return undefined;
}

function leadFromContact(contact: BlastContact, permitirGenerico = false): LeadInput | null {
  const metadata = contact.metadata ?? {};
  const meiValue =
    metadata.mei ??
    metadata.is_mei ??
    metadata.isMei ??
    metadata.opcao_mei ??
    metadata.tipo_empresa;
  let mei: boolean | null = null;
  if (typeof meiValue === "boolean") mei = meiValue;
  else if (typeof meiValue === "string") {
    const normalized = meiValue.trim().toLowerCase();
    if (["s", "sim", "true", "1", "mei"].includes(normalized)) mei = true;
    if (["n", "nao", "não", "false", "0", "b2b", "empresa"].includes(normalized)) mei = false;
  }
  const porte = metadataText(metadata, ["porte"])?.toLowerCase() ?? null;
  if (mei === null && porte && ["mei", "me", "epp", "demais"].includes(porte))
    mei = porte === "mei";
  // Campanha no formato 8 aceita contato sem `mei` (ex.: dono de delivery): lead genérico,
  // só saudação, Eva + marca e SAIR.
  if (mei === null && !permitirGenerico) return null;
  const generico = mei === null;
  if (mei === null) mei = false;
  return {
    generico,
    mei,
    primeiroNome: primeiroNomeDoMetadata(metadata),
    porte,
    temIfood: metadataBool(metadata, ["tem_ifood", "temIfood"]),
    razaoSocial:
      metadataText(metadata, ["razao_social", "razaoSocial", "legal_name"]) ?? contact.name,
    nomeFantasia: metadataText(metadata, ["nome_fantasia", "nomeFantasia", "trade_name"]),
    cnae: metadataText(metadata, ["cnae", "cnae_fiscal", "cnae_principal"]),
    bairro: metadataText(metadata, ["bairro", "neighborhood"]),
    cidade: metadataText(metadata, ["cidade", "municipio", "city"]),
    dataAbertura: metadataText(metadata, ["data_abertura", "dataAbertura", "opened_at"]),
  };
}

type MessageVariationContext = {
  ativo?: boolean;
  config?: Record<string, unknown>;
  segmentos?: SegmentoDef[];
  pecas?: Peca[];
  usoHoje?: Record<string, number>;
  volumeDia?: number;
  recentesChip?: Array<{ simhash: string; formato: number }>;
  recentesGeral?: Array<{ simhash: string; formato: number }>;
};

type MessageVariationPlan = {
  lead: LeadInput;
  segmento: string;
  contexto: MessageVariationContext;
  composicao: Composicao | null;
};

async function segmentosVariadosDaEmpresa(
  client: SupabaseClient,
  empresaId: string,
  batch: BatchState,
): Promise<SegmentoDef[] | null> {
  if (batch.segmentosVariados !== undefined) return batch.segmentosVariados;
  try {
    const { data, error } = await client
      .from("eva_mv_segmentos")
      .select("slug, nome, audiencia, cnaes, ordem, horarios, ativo")
      .eq("empresa_id", empresaId)
      .eq("produto", "mobimedical")
      .eq("ativo", true)
      .is("arquivado_em", null);
    if (error) {
      batch.segmentosVariados = null;
      return null;
    }
    batch.segmentosVariados = (data ?? []) as SegmentoDef[];
    return batch.segmentosVariados;
  } catch {
    batch.segmentosVariados = null;
    return null;
  }
}

async function prepararMensagemVariada(
  client: SupabaseClient,
  campaign: Campaign,
  contact: BlastContact,
  device: PoolDevice,
  batch: BatchState,
): Promise<MessageVariationPlan | null> {
  const formatosForcados = campaign.mv_formatos?.length ? campaign.mv_formatos : null;
  const lead = leadFromContact(contact, formatosForcados?.includes(FORMATO_SAUDACAO_EVA) ?? false);
  if (!lead) return null;
  const defs = await segmentosVariadosDaEmpresa(client, campaign.empresa_id, batch);
  if (!defs) return null;
  const segmento = segmentoDoLead(lead, defs);
  const marca = marcaValida(campaign.mv_marca);
  try {
    const { data, error } = await client.rpc("eva_mv_contexto_envio", {
      p_empresa: campaign.empresa_id,
      p_device: device.id,
      p_audiencia: lead.mei ? "mei" : "b2b",
      p_segmento: segmento,
      p_produto: marca,
    });
    if (error || !data || typeof data !== "object") return null;
    const contexto = data as MessageVariationContext;
    if (contexto.ativo !== true || !Array.isArray(contexto.pecas)) return null;
    const composicao = comporMensagem({
      lead,
      agora: new Date(),
      seed: seedDoLead(campaign.id, contact.id),
      pecas: contexto.pecas,
      segmentos: contexto.segmentos ?? defs,
      chip: { id: device.id, fracao: Number(contexto.config?.sotaque_fracao ?? 0.7) },
      marca,
      estado: {
        usoHoje: contexto.usoHoje ?? {},
        volumeDia: Number(contexto.volumeDia ?? 0),
        recentesChip: contexto.recentesChip ?? [],
        recentesGeral: contexto.recentesGeral ?? [],
      },
      config: {
        tetoPct: Number(contexto.config?.teto_pct ?? 0.03),
        distanciaMinChip: Number(contexto.config?.distancia_chip ?? 6),
        distanciaMinGeral: Number(contexto.config?.distancia_geral ?? 3),
        maxChars: batch.policy.openingMaxChars,
        ...(formatosForcados?.length ? { formatosPermitidos: formatosForcados } : {}),
      },
    });
    return { lead, segmento, contexto, composicao: composicao.ok ? composicao : null };
  } catch {
    return null;
  }
}

async function registrarMensagemVariada(
  client: SupabaseClient,
  campaign: Campaign,
  contact: BlastContact,
  device: PoolDevice,
  plan: MessageVariationPlan,
  texto: string,
  telefone: string,
): Promise<boolean> {
  if (!plan.composicao) return false;
  const composicao = plan.composicao;
  try {
    const ddd = telefone.replace(/\D/g, "").replace(/^55/, "").slice(0, 2);
    const { error, data } = await client.rpc("eva_mv_registrar_composicao", {
      p_empresa: campaign.empresa_id,
      p_campaign: campaign.id,
      p_contact: contact.id,
      p_device: device.id,
      p_segmento: plan.segmento,
      p_ddd: ddd,
      p_registro: {
        ...composicao.registro,
        fatosUsados: composicao.fatosUsados,
        nomeUsado: composicao.nomeUsado,
        simhash: composicao.simhash,
      },
      p_peca_ids: composicao.pecaIds,
      p_simhash: composicao.simhash,
      p_texto_hash: await sha256Hex(texto),
    });
    return !error && Boolean(data);
  } catch {
    return false;
  }
}

// Memória curta por chip, para não repetir o mesmo texto em sequência (vale enquanto a instância viver).
const recentOpenings = new Map<string, string[]>();
const lastOpeningVariation = new Map<string, number>();

type SafetyPolicy = {
  enforce: boolean;
  lgpdBasis: string | null;
  openingMaxChars: number;
  checkEverySends: number;
};

const DEFAULT_SAFETY_POLICY: SafetyPolicy = {
  enforce: false,
  lgpdBasis: "legitimate_interest_b2b",
  openingMaxChars: OPENING_MAX_CHARS,
  checkEverySends: 10,
};

async function loadSafetyPolicy(client: SupabaseClient, campaignId: string): Promise<SafetyPolicy> {
  try {
    const { data, error } = await client.rpc("eva_blast_safety_policy", {
      p_campaign_id: campaignId,
    });
    if (error || !data || typeof data !== "object") return DEFAULT_SAFETY_POLICY;
    const policy = data as Partial<SafetyPolicy>;
    return {
      enforce: policy.enforce === true,
      lgpdBasis: typeof policy.lgpdBasis === "string" ? policy.lgpdBasis : null,
      openingMaxChars: Number(policy.openingMaxChars) || OPENING_MAX_CHARS,
      checkEverySends: Number(policy.checkEverySends) || 10,
    };
  } catch {
    return DEFAULT_SAFETY_POLICY;
  }
}

/**
 * Ritmo entre dois envios da campanha. Devolve quando o próximo contato pendente vence
 * (ms, época) ou null se não há próximo. Com N chips conectados a campanha anda N vezes
 * mais rápido; cada chip mantém o intervalo do dono.
 */
async function scheduleNextContact(
  client: SupabaseClient,
  campaignId: string,
  intervalSeconds: number,
  connectedChips = 1,
  pace: BatchPace = DEFAULT_BATCH_PACE,
): Promise<number | null> {
  const { data: next } = await client
    .from("blast_contacts")
    .select("id, next_attempt_at")
    .eq("campaign_id", campaignId)
    .eq("status", "pending")
    .order("next_attempt_at", { ascending: true, nullsFirst: true })
    .limit(1)
    .maybeSingle();
  if (!next) return null;
  const now = Date.now();
  // Ritmo = intervalo do dono ÷ chips (piso EVA_BLAST_MIN_PACE_SECONDS, padrão 5 s), ou o ritmo
  // da meta do dia quando ele for mais lento (espalha a meta pela janela de envio).
  // A variação humana existente só se aplica quando não há piso/meta mais restritivo.
  const targetSeconds = campaignPaceSeconds(
    intervalSeconds,
    connectedChips,
    pace.minPaceSeconds,
    pace.targetPace,
  );
  const delayMs =
    pace.targetPace === null ? humanizeDelayMs(targetSeconds * 1000) : targetSeconds * 1000;
  const minimumAt = now + delayMs;
  const existingAt = next.next_attempt_at ? new Date(next.next_attempt_at).getTime() : NaN;
  if (!Number.isFinite(existingAt) || existingAt < now) {
    await client
      .from("blast_contacts")
      .update({ next_attempt_at: new Date(minimumAt).toISOString() })
      .eq("id", next.id);
    return minimumAt;
  }
  return existingAt;
}

function unknownDeliveryNotice(count: number): string {
  return count === 1
    ? "1 envio sem confirmação do provedor. Ele não será repetido; confira o contato."
    : `${count} envios sem confirmação do provedor. Eles não serão repetidos; confira os contatos.`;
}

async function refreshCampaign(client: SupabaseClient, campaignId: string) {
  const [sent, errors, unresolved, pending] = await Promise.all([
    client
      .from("blast_contacts")
      .select("id", { count: "exact", head: true })
      .eq("campaign_id", campaignId)
      .in("status", ["sent", "replied"]),
    client
      .from("blast_contacts")
      .select("id", { count: "exact", head: true })
      .eq("campaign_id", campaignId)
      .eq("status", "error"),
    client
      .from("blast_contacts")
      .select("id", { count: "exact", head: true })
      .eq("campaign_id", campaignId)
      .eq("status", "delivery_unknown"),
    client
      .from("blast_contacts")
      .select("id", { count: "exact", head: true })
      .eq("campaign_id", campaignId)
      .in("status", ["pending", "processing"]),
  ]);

  const update: Record<string, unknown> = {
    sent_count: sent.count ?? 0,
    error_count: errors.count ?? 0,
  };
  // Envio sem confirmação (delivery_unknown) fica isolado no contato: ele nunca é reenviado e
  // aparece para revisão, mas a campanha NÃO pausa por causa dele (antes, um timeout do
  // provedor parava a campanha inteira até alguém revisar).
  const unknownCount = unresolved.count ?? 0;
  if (unknownCount > 0 && unknownDeliveryPausesCampaign()) {
    update.status = "paused";
    update.error_message = "Há envios sem confirmação que exigem revisão.";
  } else if ((pending.count ?? 0) === 0) {
    update.status = "completed";
    update.completed_at = new Date().toISOString();
    update.error_message = unknownCount > 0 ? unknownDeliveryNotice(unknownCount) : null;
  } else if (unknownCount > 0) {
    update.error_message = unknownDeliveryNotice(unknownCount);
  }
  await client.from("blast_campaigns").update(update).eq("id", campaignId);
}

const campaignProductCache = new Map<string, Promise<string | null>>();

/**
 * Produto da campanha (pipeline do agente). O SAIR vale por produto (decisão do dono, 29/10):
 * a supressão de outro produto não barra esta campanha. Erro ou sem produto = nulo, e aí
 * qualquer supressão barra (lado seguro).
 */
function campaignProductKey(client: SupabaseClient, campaign: Campaign): Promise<string | null> {
  let pending = campaignProductCache.get(campaign.agent_id);
  if (!pending) {
    pending = (async () => {
      const { data, error } = await client
        .from("agents")
        .select("crm_pipeline_id, pipelines:crm_pipeline_id(product_key)")
        .eq("id", campaign.agent_id)
        .maybeSingle();
      if (error) return null;
      const pipeline = (data as { pipelines?: unknown } | null)?.pipelines;
      const row = (Array.isArray(pipeline) ? pipeline[0] : pipeline) as {
        product_key?: string | null;
      } | null;
      const key = String(row?.product_key ?? "").trim();
      return /^[A-Za-z0-9_]{2,40}$/.test(key) ? key : null;
    })();
    campaignProductCache.set(campaign.agent_id, pending);
    pending.catch(() => campaignProductCache.delete(campaign.agent_id));
  }
  return pending;
}

async function isContactSuppressed(
  client: SupabaseClient,
  campaign: Campaign,
  contact: BlastContact,
  destination: string,
  productKey: string | null = null,
): Promise<boolean> {
  // Supressão sem produto (antiga ou de todos) barra sempre; a de outro produto, não.
  const productFilter = productKey ? `product_key.is.null,product_key.ilike.${productKey}` : null;
  const canonical = canonicalPhone(destination);
  // O mesmo número pode estar gravado só com dígitos ('phone') ou na forma canônica
  // ('phone_br'), e em mais de um lead: todos valem para o descadastro.
  const { data: identities, error: identityError } = await client
    .from("crm_lead_identities")
    .select("lead_id")
    .eq("empresa_id", campaign.empresa_id)
    .in("kind", ["phone", "phone_br"])
    .in("canonical_value", [...new Set([canonical, destination.replace(/\D/g, "")])])
    .limit(20);
  if (identityError) throw identityError;
  const leadIds = [
    ...new Set(
      [
        contact.lead_id,
        ...((identities ?? []) as Array<{ lead_id: string | null }>).map((row) => row.lead_id),
      ].filter((value): value is string => Boolean(value)),
    ),
  ];
  // `destination_hash` is a cached projection that legacy owners can still edit.
  // Suppression must be evaluated against the canonical destination that would
  // actually be handed to the provider, never that mutable cache.
  const destinationHash = await sha256Hex(canonical);
  let leadQuery = client
    .from("crm_contact_suppressions")
    .select("id")
    .eq("empresa_id", campaign.empresa_id)
    .eq("active", true)
    .in("channel", ["all", "whatsapp"])
    .in("lead_id", leadIds);
  let externalQuery = client
    .from("crm_contact_suppressions")
    .select("id")
    .eq("empresa_id", campaign.empresa_id)
    .eq("active", true)
    .in("channel", ["all", "whatsapp"]);
  if (productFilter) {
    leadQuery = leadQuery.or(productFilter);
    externalQuery = externalQuery.or(productFilter);
  }
  const [leadSuppression, externalSuppression] = await Promise.all([
    leadIds.length > 0 ? leadQuery.limit(1) : Promise.resolve({ data: [], error: null }),
    externalQuery
      .or(
        [
          contact.cnpj_digits && /^\d{14}$/.test(contact.cnpj_digits)
            ? `cnpj_digits.eq.${contact.cnpj_digits}`
            : null,
          `destination_hash.eq.${destinationHash}`,
        ]
          .filter(Boolean)
          .join(","),
      )
      .limit(1),
  ]);
  if (leadSuppression.error) throw leadSuppression.error;
  if (externalSuppression.error) throw externalSuppression.error;
  return (leadSuppression.data ?? []).length > 0 || (externalSuppression.data ?? []).length > 0;
}

async function releaseForRetry(
  client: SupabaseClient,
  campaign: Campaign,
  contact: BlastContact,
  workerId: string,
  outcome: string,
) {
  logEvent("blast_contact_released_for_retry", { campaign_id: campaign.id, outcome });
  await client
    .from("blast_contacts")
    .update({
      status: "pending",
      claimed_at: null,
      claim_token: null,
      next_attempt_at: new Date(Date.now() + 60_000).toISOString(),
    })
    .eq("id", contact.id)
    .eq("status", "processing")
    .eq("claim_token", workerId);
  return { campaign_id: campaign.id, processed: 0, outcome };
}

// Reputação do chip: de tempos em tempos (e a cada falha) o banco olha resposta, descadastro,
// denúncia e falha de envio do chip. Com a flag eva.disparo_seguro ligada ele tira o chip do
// disparo; desligada, só registra. Nunca atrapalha o envio: qualquer erro aqui é ignorado.
async function reviewChipReputation(
  client: SupabaseClient,
  device: PoolDevice,
  checkEverySends: number,
  force: boolean,
) {
  if (!force && device.sent_today % Math.max(1, checkEverySends) !== 0) return;
  try {
    const { data } = await client.rpc("eva_chip_reputation_check", { p_device_id: device.id });
    if (data && (data as { paused?: unknown }).paused === true) {
      device.status = "paused_reputation";
      logEvent("blast_device_paused_reputation", {
        device_id: device.id,
        reason: (data as { reason?: unknown }).reason,
      });
    }
  } catch {
    // Avaliação indisponível: o disparo segue com as regras de sempre.
  }
}

async function recordLgpd(
  client: SupabaseClient,
  campaignId: string,
  contactId: string,
  deviceId: string,
) {
  try {
    await client.rpc("eva_blast_lgpd_record", {
      p_campaign_id: campaignId,
      p_contact_id: contactId,
      p_device_id: deviceId,
    });
  } catch {
    // O registro LGPD não impede nem desfaz um envio já confirmado.
  }
}

/**
 * B2 (mensagens variadas): reserva cota do chip para as bolhas além da 1ª (a reserva do contato
 * já cobre a 1ª). Uma unidade por bolha na mesma contagem diária do chip (e da rampa, quando
 * ligada). Falhou qualquer uma: devolve false e o envio vai em texto único; a cota já reservada
 * fica contada (lado seguro: nunca passa do teto do chip).
 */
/**
 * Antes de cada bolha de uma abertura em várias bolhas: "digitando" de verdade e espera de
 * 2 a 5 s (sorteada pela seed, reprodutível). Devolve false se o presence falhar; aí o envio
 * mantém o delay de presença atual.
 */
async function typingPauseBeforeBubble(
  device: PoolDevice,
  phone: string,
  seed: string,
  deadline: number,
): Promise<boolean> {
  // Respeita o orçamento do lote: encurta a espera ou pula, nunca estoura o prazo.
  const folgaMs = deadline - Date.now() - 5_000;
  if (folgaMs <= 0) return false;
  const waitMs = Math.min(2_000 + Math.floor(criarRandom(`${seed}#typing`)() * 3_001), folgaMs);
  const uazapi = device.provider === "uazapi";
  if (uazapi) {
    try {
      await sendPresence(device, phone, waitMs);
    } catch {
      return false; // sem presence: mantém o envio com o delay atual
    }
  }
  // Fora do UAZAPI não há "digitando", mas a pausa entre bolhas continua.
  await new Promise((resolve) => setTimeout(resolve, waitMs));
  return uazapi;
}

async function reserveExtraBubbles(
  client: SupabaseClient,
  device: PoolDevice,
  extra: number,
): Promise<boolean> {
  for (let unit = 0; unit < extra; unit++) {
    const { data, error } = await client.rpc("eva_reserve_device_send_capacity", {
      p_device_id: device.id,
      p_daily_limit: Math.max(1, Math.trunc(device.daily_limit || 1)),
    });
    if (error || (data as { reserved?: unknown } | null)?.reserved !== true) return false;
  }
  return true;
}

function sleep(ms: number): Promise<void> {
  return new Promise((resolve) => setTimeout(resolve, ms));
}

/**
 * Processa a campanha até o prazo: vários contatos vencidos por chamada, respeitando o ritmo
 * entre envios. `deadline` (ms, época) é compartilhado entre as campanhas da mesma chamada.
 */
// ── Disparo oficial (contas BM via Messaging Million) ─────────────────────────────────────

type OfficialDispatch = NonNullable<BatchState["official"]>;

async function loadOfficialDispatch(
  client: SupabaseClient,
  campaignId: string,
): Promise<
  { ok: true; official: OfficialDispatch } | { ok: false; reason: string; message: string }
> {
  let messaging: MessagingMillionConfig | null = null;
  try {
    messaging = messagingMillionConfigFromEnv((name) => Deno.env.get(name));
  } catch {
    messaging = null;
  }
  if (!messaging) {
    return {
      ok: false,
      reason: "messaging_million_not_configured",
      message: "Messaging Million não configurado (endereço e chave).",
    };
  }
  const { data, error } = await client.rpc("eva_blast_official_config", {
    p_campaign_id: campaignId,
  });
  if (error) {
    return {
      ok: false,
      reason: "official_config_unavailable",
      message: "Não consegui ler a configuração do disparo oficial.",
    };
  }
  const read = readOfficialConfig(data);
  if (!read.ok) {
    return { ok: false, reason: read.problem, message: officialProblemMessage(read.problem) };
  }
  return { ok: true, official: { config: read.config, messaging } };
}

async function dispatchOfficialContact(input: {
  client: SupabaseClient;
  campaign: Campaign;
  contact: BlastContact;
  workerId: string;
  normalizedPhone: string;
  official: OfficialDispatch;
  releaseDispatchClaim: (
    outcome: string,
    delayMs?: number,
    refundAttempt?: boolean,
  ) => Promise<ContactStep>;
  pauseCampaign: (pauseCode: string, message: string) => Promise<boolean>;
}): Promise<ContactStep> {
  const { client, campaign, contact, workerId, official } = input;
  const finishContact = async (
    update: Record<string, unknown>,
    outcome: string,
  ): Promise<ContactStep> => {
    await client
      .from("blast_contacts")
      .update({ claimed_at: null, claim_token: null, next_attempt_at: null, ...update })
      .eq("id", contact.id)
      .eq("status", "processing")
      .eq("claim_token", workerId);
    return {
      result: { campaign_id: campaign.id, processed: 1, outcome },
      more: true,
      nextDueAt: Date.now(),
      refresh: true,
    };
  };

  const recipient = officialRecipient(input.normalizedPhone);
  if (!recipient) {
    return finishContact(
      { status: "error", error_message: "Número de WhatsApp inválido." },
      "invalid_destination",
    );
  }

  // Mesma meta diária do disparo por chip (flag eva.blast_meta_diaria).
  const target = await reserveDailyTarget(client, campaign.id);
  if (target.kind === "unavailable") return input.releaseDispatchClaim("daily_target_unavailable");
  if (target.kind === "reached") {
    await client
      .from("blast_campaigns")
      .update({ error_message: DAILY_TARGET_REACHED_MESSAGE })
      .eq("id", campaign.id)
      .eq("status", "running");
    return input.releaseDispatchClaim("daily_target_reached", ALL_DEVICES_EXHAUSTED_RETRY_MS, true);
  }
  let targetConsumed = false;
  try {
    const sender = pickOfficialSender(official.config.senders, contact.id);
    const template = buildOfficialTemplate(official.config, {
      name: contact.name,
      metadata: contact.metadata,
      firstName: primeiroNomeDoMetadata(contact.metadata ?? {}) ?? null,
    });
    const outcome = await enqueueOfficialMessages(official.messaging, {
      campaignId: officialCampaignKey(campaign.id),
      senderId: sender.phoneNumberId,
      template,
      expiresAt: officialExpiresAt(),
      recipients: [{ phone: recipient, consentReference: officialConsentReference(contact.id) }],
    });

    switch (outcome.kind) {
      case "queued": {
        // Está na fila do Messaging Million: conta na meta mesmo que a gravação abaixo falhe
        // (o contato volta depois de 10 min e a repetição devolve o mesmo id, sem reenviar).
        targetConsumed = true;
        const messageId = outcome.messageIds[0];
        const now = new Date().toISOString();
        const { error } = await client
          .from("blast_contacts")
          .update({
            status: "sent",
            sent_at: now,
            sent_device_id: sender.deviceId,
            provider_message_id: messageId,
            official_message_id: messageId,
            official_status: "queued",
            official_status_at: now,
            official_error: null,
            error_message: null,
            claimed_at: null,
            claim_token: null,
            next_attempt_at: null,
          })
          .eq("id", contact.id)
          .eq("status", "processing")
          .eq("claim_token", workerId);
        if (error) {
          logEvent("blast_official_persist_failed", {
            message:
              "A mensagem oficial entrou na fila do Messaging Million, mas não consegui gravar no contato.",
            code: "blast_official_persist_failed",
            campaign_id: campaign.id,
            contact_id: contact.id,
          });
          return stop({
            campaign_id: campaign.id,
            processed: 1,
            outcome: "official_persist_failed",
          });
        }
        await recordLgpd(client, campaign.id, contact.id, sender.deviceId);
        return {
          result: { campaign_id: campaign.id, processed: 1, outcome: "official_queued" },
          more: true,
          // O ritmo é do Messaging Million (velocidade do número e teto da BM).
          nextDueAt: Date.now(),
          refresh: true,
        };
      }
      case "rejected": {
        // Recusa na segunda tentativa pode ser conflito com uma entrega anterior (prazo de outro
        // dia): não dá para afirmar que não saiu.
        const ambiguous = contact.attempt_count > 1;
        logEvent("blast_official_rejected", {
          message: "O Messaging Million recusou a mensagem oficial do contato.",
          code: "blast_official_rejected",
          campaign_id: campaign.id,
          contact_id: contact.id,
          status: outcome.status,
          reason: outcome.code,
          ambiguous,
        });
        return finishContact(
          ambiguous
            ? {
                status: "delivery_unknown",
                official_status: "unknown",
                official_status_at: new Date().toISOString(),
                error_message: "Envio oficial sem confirmação; conferir no Messaging Million.",
              }
            : {
                status: "error",
                official_status: "failed",
                official_status_at: new Date().toISOString(),
                official_error: outcome.code.slice(0, 200),
                error_message: "O Messaging Million recusou a mensagem oficial.",
              },
          ambiguous ? "official_ambiguous" : "official_rejected",
        );
      }
      case "sender_not_ready":
      case "unauthorized": {
        const message =
          outcome.kind === "unauthorized"
            ? "O Messaging Million recusou a chave da Eva."
            : "Número oficial não cadastrado no Messaging Million ou BM sem token.";
        logEvent("blast_official_campaign_paused", {
          message: `Campanha oficial pausada: ${message}`,
          code:
            outcome.kind === "unauthorized"
              ? "blast_official_unauthorized"
              : "blast_official_sender_not_ready",
          campaign_id: campaign.id,
        });
        if (!(await input.pauseCampaign(PAUSE_CODE_OFFICIAL_CONFIG, message))) {
          return input.releaseDispatchClaim("pause_persistence_unavailable", 0, true);
        }
        return input.releaseDispatchClaim("official_not_ready", 0, true);
      }
      default:
        // "unavailable": rede, tempo esgotado ou erro 5xx.
        logEvent("blast_official_unavailable", {
          message: "O Messaging Million não respondeu; o contato volta para a fila.",
          code: "blast_official_unavailable",
          campaign_id: campaign.id,
          contact_id: contact.id,
          status: outcome.status,
        });
        // A entrega é idempotente: repetir depois é seguro. Não conta como tentativa.
        return input.releaseDispatchClaim("official_unavailable", OFFICIAL_RETRY_DELAY_MS, true);
    }
  } finally {
    if (target.kind === "reserved" && !targetConsumed) {
      await releaseDailyTarget(client, campaign.id, target.day);
    }
  }
}

/** Confere no Messaging Million os contatos oficiais sem confirmação há mais de 15 minutos. */
async function reconcileOfficialStatuses(
  client: SupabaseClient,
  campaignId: string,
  messaging: MessagingMillionConfig,
): Promise<number> {
  const { data, error } = await client
    .from("blast_contacts")
    .select("official_message_id")
    .eq("campaign_id", campaignId)
    .in("official_status", ["queued", "accepted"])
    .lt("official_status_at", new Date(Date.now() - OFFICIAL_RECONCILE_AFTER_MS).toISOString())
    .order("official_status_at", { ascending: true })
    .limit(OFFICIAL_RECONCILE_BATCH);
  if (error || !data?.length) return 0;
  const ids = data
    .map((row) => (row as { official_message_id?: string | null }).official_message_id)
    .filter((id): id is string => typeof id === "string");
  const statuses = await lookupOfficialMessages(messaging, ids);
  if (!statuses) return 0;
  let changed = 0;
  for (const message of statuses) {
    const status = officialStatusFromMessagingMillion(message.status);
    if (!status) continue;
    const { data: updated } = await client.rpc("eva_blast_official_record_status", {
      p_message_id: message.id,
      p_status: status,
      p_error: message.lastErrorCode,
    });
    changed += Number(updated ?? 0);
  }
  // Ainda na fila: renova a marca para não reconsultar o mesmo contato a cada chamada.
  const stillQueued = statuses
    .filter((message) => officialStatusFromMessagingMillion(message.status) === "queued")
    .map((message) => message.id);
  if (stillQueued.length > 0) {
    await client
      .from("blast_contacts")
      .update({ official_status_at: new Date().toISOString() })
      .in("official_message_id", stillQueued)
      .eq("official_status", "queued");
  }
  return changed;
}

async function processCampaign(
  client: SupabaseClient,
  campaign: Campaign,
  deadline: number = Date.now() + BLAST_BATCH_BUDGET_MS,
  maxContacts: number = BLAST_BATCH_MAX_CONTACTS,
  run: RunContext = newRunContext(),
) {
  // Approval is not a permanent capability.  Revalidate the owner's current
  // tenant membership immediately before claiming work, so a revoked member
  // cannot use an already-running campaign to reach the provider.
  if (!(await hasActiveCampaignMembership(client, campaign.empresa_id, campaign.user_id))) {
    await client
      .from("blast_campaigns")
      .update({
        status: "paused",
        error_message: "Associação da empresa revogada; envio bloqueado.",
      })
      .eq("id", campaign.id)
      .eq("status", "running");
    return { campaign_id: campaign.id, processed: 0, outcome: "membership_revoked" };
  }
  // Janela dura: nenhum disparo frio fora de 8h às 20h (Brasília), qualquer que seja a janela da
  // campanha. O banco também confere a janela da campanha ao reclamar o contato.
  if (!isInsideHardSendWindow()) {
    return { campaign_id: campaign.id, processed: 0, skipped: "outside_hard_window" };
  }
  const { data: lease } = await client.rpc("acquire_job_lease", {
    p_job_name: `blast:${campaign.id}`,
    p_lease_seconds: BLAST_CAMPAIGN_LEASE_SECONDS,
  });
  if (!lease) return { campaign_id: campaign.id, skipped: "leased" };

  const policy = await loadSafetyPolicy(client, campaign.id);
  const opening = openingTemplates(campaign);
  // Segmentos da campanha: abertura própria por segmento. Sem a tabela (migration ainda não
  // aplicada) ou sem segmentos, a lista fica vazia e vale a abertura do agente.
  const segmentOpenings = await loadSegmentOpenings(client, campaign.id);
  const lint = lintOpeningTemplates(
    [...opening.templates, ...allSegmentOpeningMessages(segmentOpenings)],
    {
      agentName: opening.agentName,
      companyName: opening.companyName,
      maxChars: policy.openingMaxChars,
    },
  );
  // Com a flag eva.disparo_seguro ligada, a campanha sem base legal ou com abertura longa ou sem
  // identificação para e avisa. Desligada, só registra o aviso (a identificação e o "responda SAIR"
  // são completados no envio de qualquer forma).
  if (policy.enforce && !policy.lgpdBasis) {
    await client
      .from("blast_campaigns")
      .update({
        status: "paused",
        pause_code: PAUSE_CODE_LGPD_BASIS,
        error_message: MESSAGE_LGPD_BASIS_MISSING,
      })
      .eq("id", campaign.id)
      .eq("status", "running");
    return { campaign_id: campaign.id, processed: 0, outcome: "lgpd_basis_missing" };
  }
  const isOfficial = campaign.channel === OFFICIAL_CHANNEL;
  let official: BatchState["official"] = null;
  if (isOfficial) {
    // Campanha oficial: o texto é o template aprovado pela Meta (não a abertura do agente).
    const loaded = await loadOfficialDispatch(client, campaign.id);
    if (!loaded.ok) {
      await client
        .from("blast_campaigns")
        .update({
          status: "paused",
          pause_code: PAUSE_CODE_OFFICIAL_CONFIG,
          error_message: loaded.message,
        })
        .eq("id", campaign.id)
        .eq("status", "running");
      logEvent("blast_official_campaign_paused", {
        message: "Campanha oficial pausada: a configuração do disparo oficial não está pronta.",
        code: "blast_official_config_not_ready",
        campaign_id: campaign.id,
        reason: loaded.reason,
      });
      await client
        .rpc("eva_release_job_lease", { p_job_name: `blast:${campaign.id}`, p_lease_id: lease })
        .then(undefined, () => undefined);
      return { campaign_id: campaign.id, processed: 0, outcome: "official_config_not_ready" };
    }
    official = loaded.official;
  }
  if (!isOfficial && !lint.ok && opening.templates.length > 0) {
    if (policy.enforce) {
      await client
        .from("blast_campaigns")
        .update({
          status: "paused",
          pause_code: PAUSE_CODE_MESSAGE_INVALID,
          error_message: MESSAGE_OPENING_INVALID,
        })
        .eq("id", campaign.id)
        .eq("status", "running");
      return { campaign_id: campaign.id, processed: 0, outcome: "opening_invalid" };
    }
    logEvent("blast_opening_lint_warning", { campaign_id: campaign.id, issues: lint.issues });
  }

  const batch: BatchState = {
    pool: null,
    connectedChips: 1,
    pace: { minPaceSeconds: run.config.minPaceSeconds, targetPace: null },
    run,
    policy,
    segmentosVariados: undefined,
    segmentOpenings,
    deadline,
    official,
  };
  let processed = 0;
  let last: Record<string, unknown> = { campaign_id: campaign.id, processed: 0 };
  let refresh = true;
  for (let index = 0; index < maxContacts; index++) {
    const step = await processNextContact(client, campaign, batch);
    processed += Number(step.result.processed ?? 0);
    last = step.result;
    refresh = step.refresh;
    if (!step.more) break;
    const wait = batchWaitMs(step.nextDueAt, Date.now(), deadline);
    if (wait === null) break;
    if (wait > 0) await sleep(wait);
  }
  if (official) {
    // O que o webhook da Meta ainda não confirmou: confere no Messaging Million (expirou, falhou).
    const reconciled = await reconcileOfficialStatuses(client, campaign.id, official.messaging);
    if (reconciled > 0) refresh = true;
  }
  if (refresh) await refreshCampaign(client, campaign.id);
  // Devolve o lease ao terminar: sem isso a chamada seguinte do agendador (a cada 15 s) achava
  // a campanha ainda "leased" e pulava. Sem a RPC (migration não aplicada) vence pelo tempo.
  await client
    .rpc("eva_release_job_lease", { p_job_name: `blast:${campaign.id}`, p_lease_id: lease })
    .then(undefined, () => undefined);
  return { ...last, campaign_id: campaign.id, processed };
}

// Estado compartilhado pelos contatos de um mesmo lote: o pool de chips é carregado uma vez
// por chamada (cada carga consulta credencial e status de todos os chips no provedor).
type BatchState = {
  pool: PoolDevice[] | null;
  connectedChips: number;
  policy: SafetyPolicy;
  pace: BatchPace;
  run: RunContext;
  segmentosVariados?: SegmentoDef[] | null;
  /** Aberturas próprias de cada segmento da campanha (blast_campaign_segments). */
  segmentOpenings: SegmentOpeningRow[];
  /** Prazo do lote (ms, época): limita a pausa de "digitando" entre bolhas. */
  deadline: number;
  /** Campanha oficial: template, números e acesso ao Messaging Million, lidos uma vez por lote. */
  official?: { config: OfficialConfig; messaging: MessagingMillionConfig } | null;
};

type BatchPace = { minPaceSeconds: number; targetPace: number | null };
const DEFAULT_BATCH_PACE: BatchPace = { minPaceSeconds: 5, targetPace: null };

// Resultado de um contato: o que devolver, se o lote pode seguir e quando vence o próximo.
type ContactStep = {
  result: Record<string, unknown>;
  more: boolean;
  nextDueAt: number | null;
  refresh: boolean;
};

const stop = (result: Record<string, unknown>, refresh = true): ContactStep => ({
  result,
  more: false,
  nextDueAt: null,
  refresh,
});

async function processNextContact(
  client: SupabaseClient,
  campaign: Campaign,
  batch: BatchState,
): Promise<ContactStep> {
  const workerId = crypto.randomUUID();
  const { data: claimed, error: claimError } = await client.rpc("claim_blast_contacts", {
    p_campaign_id: campaign.id,
    p_limit: 1,
    p_worker_id: workerId,
  });
  if (claimError) throw claimError;
  const contact = (claimed?.[0] ?? null) as BlastContact | null;
  if (!contact) {
    return stop({ campaign_id: campaign.id, processed: 0 });
  }

  const [{ data: campaignState }, { data: contactState }] = await Promise.all([
    client
      .from("blast_campaigns")
      .select("status, error_message")
      .eq("id", campaign.id)
      .maybeSingle(),
    client.from("blast_contacts").select("status, claim_token").eq("id", contact.id).maybeSingle(),
  ]);
  if (
    campaignState?.status !== "running" ||
    contactState?.status !== "processing" ||
    contactState.claim_token !== workerId
  ) {
    if (contactState?.status === "processing" && contactState.claim_token === workerId) {
      const cancellationPending = String(campaignState?.error_message ?? "").startsWith(
        "Cancelamento em andamento",
      );
      await client
        .from("blast_contacts")
        .update({
          status:
            campaignState?.status === "paused" && !cancellationPending ? "pending" : "cancelled",
          claimed_at: null,
          claim_token: null,
          next_attempt_at:
            campaignState?.status === "paused" && !cancellationPending
              ? new Date().toISOString()
              : null,
        })
        .eq("id", contact.id)
        .eq("status", "processing")
        .eq("claim_token", workerId);
    }
    return stop(
      { campaign_id: campaign.id, processed: 0, outcome: "campaign_state_changed" },
      false,
    );
  }

  const normalizedPhone = canonicalBrazilianWhatsAppPhone(contact.phone);
  if (!normalizedPhone) {
    await client
      .from("blast_contacts")
      .update({
        status: "error",
        error_message: "Número de WhatsApp inválido.",
        claimed_at: null,
        claim_token: null,
        next_attempt_at: null,
      })
      .eq("id", contact.id)
      .eq("status", "processing")
      .eq("claim_token", workerId);
    return {
      result: { campaign_id: campaign.id, processed: 1, outcome: "invalid_destination" },
      more: true,
      nextDueAt: Date.now(),
      refresh: true,
    };
  }
  // Repetição dentro da campanha: busca só pelo número (canônico ou só dígitos), em vez de
  // varrer os enviados da campanha. Em 130 mil contatos a varredura antiga lia 2.000 linhas
  // por mensagem e deixava de enxergar o que passasse disso.
  const phoneDigits = normalizedPhone.replace(/\D/g, "");
  // Produto da campanha: o SAIR de outro produto não barra esta campanha (decisão do dono).
  const campaignProduct = await campaignProductKey(client, campaign);
  const [{ data: duplicate }, { data: blacklisted, error: blacklistError }, suppressed] =
    await Promise.all([
      client
        .from("blast_contacts")
        .select("id, phone, sent_device_id")
        .eq("campaign_id", campaign.id)
        .in("status", ["sent", "replied"])
        .in("phone", [...new Set([normalizedPhone, phoneDigits, `+${phoneDigits}`])])
        .neq("id", contact.id)
        .limit(5),
      // Consulta pontual pelo número (antes: a blacklist inteira do dono a cada envio).
      readBlacklistMatches(client, { user_id: campaign.user_id }, normalizedPhone),
      isContactSuppressed(client, campaign, contact, normalizedPhone, campaignProduct),
    ]);

  // Sem ler a blacklist não dá para saber quem pediu para sair: o contato volta para a fila.
  if (blacklistError || !blacklisted) {
    return stop(
      await releaseForRetry(client, campaign, contact, workerId, "blacklist_unavailable"),
      false,
    );
  }

  // Descadastro por telefone/lead, preferência "não quero" e cliente cancelado (status único).
  // Por produto (SAIR de outro produto não barra esta campanha); sem a RPC nova ainda no banco
  // (Function antes da migration), cai na checagem de sempre, que barra qualquer supressão.
  let { data: contactBlocked, error: contactBlockedError } = await client.rpc(
    "eva_whatsapp_contact_blocked_for_product",
    { p_empresa_id: campaign.empresa_id, p_phone: normalizedPhone, p_product_key: campaignProduct },
  );
  if (contactBlockedError?.code === "PGRST202") {
    ({ data: contactBlocked, error: contactBlockedError } = await client.rpc(
      "eva_whatsapp_contact_blocked",
      { p_empresa_id: campaign.empresa_id, p_phone: normalizedPhone },
    ));
  }
  if (contactBlockedError) {
    return stop(
      await releaseForRetry(client, campaign, contact, workerId, "suppression_unavailable"),
      false,
    );
  }

  const skipContact = async (
    update: Record<string, unknown>,
    outcome: string,
  ): Promise<ContactStep> => {
    await client
      .from("blast_contacts")
      .update({ claimed_at: null, claim_token: null, next_attempt_at: null, ...update })
      .eq("id", contact.id)
      .eq("status", "processing")
      .eq("claim_token", workerId);
    const nextDueAt = await scheduleNextContact(
      client,
      campaign.id,
      campaign.interval_seconds,
      batch.connectedChips,
      batch.pace,
    );
    return {
      result: { campaign_id: campaign.id, processed: 1, outcome },
      more: true,
      nextDueAt,
      refresh: true,
    };
  };

  if (suppressed || contactBlocked !== false) {
    return skipContact(
      {
        status: "cancelled",
        error_message: "Contato bloqueado, descadastrado ou cliente cancelado.",
      },
      "suppressed",
    );
  }

  // Quem já é cliente (ativo, em cobrança, suspenso) ou cancelado não recebe disparo frio.
  const { data: clientGate, error: clientGateError } = await client.rpc(
    "eva_blast_contact_client_gate",
    { p_empresa_id: campaign.empresa_id, p_phone: normalizedPhone },
  );
  if (clientGateError || clientGate === "indisponivel") {
    return stop(
      await releaseForRetry(client, campaign, contact, workerId, "client_gate_unavailable"),
      false,
    );
  }
  if (clientGate === "cliente" || clientGate === "cancelado") {
    return skipContact(
      {
        status: "cancelled",
        error_message:
          clientGate === "cliente"
            ? "Contato já é cliente; fora do disparo frio."
            : "Cliente cancelado não recebe disparo.",
      },
      clientGate === "cliente" ? "active_client" : "cancelled_client",
    );
  }

  if ((blacklisted ?? []).some((row: any) => blacklistPhoneMatches(row.phone, normalizedPhone))) {
    return skipContact(
      { status: "error", error_message: "Número na blacklist.", sent_at: null },
      "blacklisted",
    );
  }

  const duplicateContact = (duplicate ?? []).find(
    (row: any) => canonicalPhone(row.phone ?? "") === normalizedPhone,
  );
  if (duplicateContact) {
    return skipContact(
      {
        status: "sent",
        sent_at: new Date().toISOString(),
        sent_device_id: duplicateContact.sent_device_id,
        error_message: null,
      },
      "deduplicated",
    );
  }

  const baseOpening = openingTemplates(campaign);
  // Contato de segmento com abertura própria usa a lista do segmento; senão, a do agente.
  const opening = {
    ...baseOpening,
    templates: pickOpeningTemplates(baseOpening.templates, batch.segmentOpenings, contact.segmento),
  };
  if (opening.templates.length === 0 && !batch.official) {
    await client
      .from("blast_contacts")
      .update({
        status: "error",
        error_message: "Agente sem mensagem de disparo configurada.",
        claimed_at: null,
        claim_token: null,
        next_attempt_at: null,
      })
      .eq("id", contact.id)
      .eq("status", "processing")
      .eq("claim_token", workerId);
    return stop({ campaign_id: campaign.id, processed: 1, outcome: "invalid_agent" });
  }

  // Solta o contato para a fila e encerra o lote. A espera padrão é a de indisponibilidade:
  // o contato nunca volta com next_attempt_at = agora (era isso que fazia o laço infinito).
  const releaseDispatchClaim = async (
    outcome: string,
    delayMs = AUTHORIZATION_RETRY_DELAY_MS,
    refundAttempt = false,
  ): Promise<ContactStep> => {
    await client
      .from("blast_contacts")
      .update({
        status: "pending",
        claimed_at: null,
        claim_token: null,
        // Esperar a meta do dia não é tentativa de entrega: devolve o que o claim somou.
        ...(refundAttempt ? { attempt_count: Math.max(0, contact.attempt_count - 1) } : {}),
        next_attempt_at: new Date(Date.now() + delayMs).toISOString(),
        error_message: null,
      })
      .eq("id", contact.id)
      .eq("status", "processing")
      .eq("claim_token", workerId);
    return stop({ campaign_id: campaign.id, processed: 0, outcome }, false);
  };

  // Segmento pausado depois de o contato ser reservado: devolve o contato e não envia. Se não der
  // para ler o estado do segmento, também não envia (falha fechada).
  if (contact.segmento) {
    const { data: segmentState, error: segmentError } = await client
      .from("blast_campaign_segments")
      .select("status")
      .eq("campaign_id", campaign.id)
      .eq("segmento", contact.segmento)
      .maybeSingle();
    if (segmentError) return releaseDispatchClaim("segment_state_unavailable");
    if (segmentState && (segmentState as { status?: string }).status !== "running") {
      return releaseDispatchClaim("segment_not_running");
    }
  }

  const pauseCampaign = async (pauseCode: string, message: string) => {
    const { error } = await client
      .from("blast_campaigns")
      .update({ status: "paused", pause_code: pauseCode, error_message: message })
      .eq("id", campaign.id);
    return !error;
  };

  const authorizeDispatch = async (): Promise<DispatchAuthorization | null> => {
    const { data, error } = await client.rpc("eva_campaign_dispatch_authorize", {
      p_campaign_kind: "whatsapp",
      p_campaign_id: campaign.id,
      p_delivery_id: contact.id,
      p_claim_token: workerId,
    });
    if (error) return null;
    return data as DispatchAuthorization;
  };

  // Teto de contato proativo por pessoa somando canais (flag eva.teto_contato_canais), depois
  // das barreiras do contato e antes de reservar chip e destino. No modo enforce o contato
  // volta para a fila quando o teto libera (não é tentativa de entrega); no sombra só marca.
  const frequencyRpc = (fn: string, args: Record<string, unknown>) => client.rpc(fn, args);
  const frequency = await checkContactFrequency(frequencyRpc, {
    empresaId: campaign.empresa_id,
    channel: "whatsapp",
    destination: normalizedPhone,
  });
  if (!frequency.allowed) {
    logEvent("blast_contact_frequency_deferred", {
      message: "Disparo adiado: a pessoa já atingiu o teto de contatos proativos.",
      code: "blast_contact_frequency_limited",
      campaign_id: campaign.id,
      contact_id: contact.id,
      reason: frequency.reason,
    });
    return releaseDispatchClaim(
      "contact_frequency_limited",
      contactFrequencyRetryMs(frequency),
      true,
    );
  }

  // Reject stale claims before consuming a finite destination reservation.
  const admission = await authorizeDispatch();
  if (!admission) {
    return releaseDispatchClaim("authorization_unavailable", AUTHORIZATION_RETRY_DELAY_MS);
  }
  if (!admission.allowed) {
    // Antes: contato de volta para "pending" com next_attempt_at = agora, reclamado a cada
    // tique para sempre, sem aviso. Agora: motivo de campanha pausa com mensagem; os outros
    // soltam o contato com espera.
    const plan = admissionDenialPlan(admission.reason);
    if (plan.action === "pause") {
      logEvent("blast_campaign_paused_not_authorized", {
        campaign_id: campaign.id,
        reason: admission.reason,
      });
      if (!(await pauseCampaign(plan.pauseCode, plan.message))) {
        return stop(
          { campaign_id: campaign.id, processed: 0, outcome: "pause_persistence_unavailable" },
          false,
        );
      }
      return releaseDispatchClaim("dispatch_not_authorized", 0);
    }
    return releaseDispatchClaim(plan.outcome, plan.delayMs);
  }

  // Campanha oficial: passou por todas as travas acima (opt-out, blacklist, cliente, teto de
  // contato, autorização). Não usa chip: entrega o contato ao Messaging Million.
  if (batch.official) {
    return dispatchOfficialContact({
      client,
      campaign,
      contact,
      workerId,
      normalizedPhone,
      official: batch.official,
      releaseDispatchClaim,
      pauseCampaign,
    });
  }

  if (!batch.pool) batch.pool = await loadPoolShared(client, campaign, batch.run);
  const pool = batch.pool;
  const connectedChips = eligibleDevices(pool, new Set()).length;
  batch.connectedChips = connectedChips;
  // Espera mínima por chip (aleatória, de 50% a 100% do intervalo do dono): ninguém dispara em
  // rajada quando o sorteio repete o mesmo chip.
  const { cooling, nextReadyInMs } = coolingChips(
    pool.map((poolDevice) => poolDevice.id),
    batch.run.lastSentAt,
    chipCooldownMs(campaign.interval_seconds),
    Date.now(),
  );
  // Com campanhas em paralelo o descanso por chip evita envios concorrentes no mesmo chip.
  const resting = chipRestEnabled(batch.run.config)
    ? coolingDevices(pool, batch.run.lastSentAt, campaign.interval_seconds)
    : { cooling: new Set<string>(), earliestReadyAt: null as number | null };
  const excludedDevices = new Set<string>([...cooling, ...resting.cooling]);
  // Todos os chips conectados estão no intervalo mínimo: o contato espera o primeiro voltar.
  const releaseForCooling = async (): Promise<ContactStep> => {
    const waitMs = Math.max(
      1_000,
      nextReadyInMs ?? Math.max(0, (resting.earliestReadyAt ?? Date.now()) - Date.now()),
    );
    await client
      .from("blast_contacts")
      .update({
        status: "pending",
        claimed_at: null,
        claim_token: null,
        // Esperar o chip não é tentativa de entrega: devolve o que o claim somou.
        attempt_count: Math.max(0, contact.attempt_count - 1),
        next_attempt_at: new Date(Date.now() + waitMs).toISOString(),
        error_message: null,
      })
      .eq("id", contact.id)
      .eq("status", "processing")
      .eq("claim_token", workerId);
    return {
      result: { campaign_id: campaign.id, processed: 0, outcome: "chips_cooling" },
      more: true,
      nextDueAt: Date.now() + waitMs,
      refresh: true,
    };
  };
  let device = drawDevice(pool, excludedDevices);
  if (
    !device &&
    (cooling.size > 0 || resting.earliestReadyAt !== null) &&
    drawDevice(pool, new Set())
  ) {
    return releaseForCooling();
  }
  if (!device) {
    await client
      .from("blast_contacts")
      .update({
        status: "pending",
        claimed_at: null,
        claim_token: null,
        next_attempt_at: new Date(Date.now() + 60_000).toISOString(),
        error_message: null,
      })
      .eq("id", contact.id)
      .eq("status", "processing")
      .eq("claim_token", workerId);
    // pause_code lets eva_blast_resume_after_device_recovery resume this
    // campaign on its own when a chip of the agent reports connected again.
    await client
      .from("blast_campaigns")
      .update({
        status: "paused",
        pause_code: PAUSE_CODE_NO_HEALTHY_DEVICE,
        error_message: PAUSE_MESSAGE_NO_HEALTHY_DEVICE,
      })
      .eq("id", campaign.id);
    return stop({ campaign_id: campaign.id, processed: 0, outcome: "no_healthy_device" }, false);
  }
  // Campanha com segmentos: contato importado sem confirmação de WhatsApp é checado agora, com o
  // chip sorteado (1 consulta por envio). Sem WhatsApp, nunca recebe; o próximo sai sem esperar.
  const { data: checkRow, error: checkReadError } = await client
    .from("blast_contacts")
    .select("whatsapp_check")
    .eq("id", contact.id)
    .maybeSingle();
  // Só a coluna inexistente (42703, Function antes da migration) deixa o contato seguir como
  // sempre. Qualquer outro erro de leitura devolve o contato e não envia.
  if (checkReadError && (checkReadError as { code?: string }).code !== "42703") {
    return releaseDispatchClaim("whatsapp_check_unavailable", AUTHORIZATION_RETRY_DELAY_MS);
  }
  const whatsappCheck = checkReadError
    ? null
    : ((checkRow as { whatsapp_check?: string | null } | null)?.whatsapp_check ?? null);
  if (shouldCheckWhatsAppOnSend(whatsappCheck)) {
    const checkResult = await checkWhatsAppOnSend(device, normalizedPhone);
    const { error: resultError } = await client.rpc("eva_blast_contact_whatsapp_result", {
      p_contact_id: contact.id,
      p_result: checkResult,
      p_claim_token: workerId,
    });
    if (resultError) {
      return releaseDispatchClaim("whatsapp_check_unavailable", AUTHORIZATION_RETRY_DELAY_MS);
    }
    const decision = whatsAppCheckDecision(checkResult);
    if (decision === "skip_missing") {
      return {
        result: { campaign_id: campaign.id, processed: 1, outcome: "whatsapp_missing" },
        more: true,
        nextDueAt: Date.now(),
        refresh: true,
      };
    }
    if (decision === "retry_later") {
      const nextDueAt = await scheduleNextContact(
        client,
        campaign.id,
        campaign.interval_seconds,
        batch.connectedChips,
        batch.pace,
      );
      return {
        result: { campaign_id: campaign.id, processed: 1, outcome: "whatsapp_check_failed" },
        more: true,
        nextDueAt,
        refresh: true,
      };
    }
  }
  // Marca o chip já no sorteio: outra campanha em paralelo não pega o mesmo chip enquanto as
  // reservas e o envio deste ainda estão em andamento.
  batch.run.lastSentAt.set(device.id, Date.now());

  const variacao = await prepararMensagemVariada(client, campaign, contact, device, batch);
  // Campanha forçada no formato 8: nunca cai no template do agente (longo e sem a regra de
  // dígitos). Sem composição, adia o contato e registra o motivo.
  const forcaFormato8 = campaign.mv_formatos?.includes(FORMATO_SAUDACAO_EVA) ?? false;
  if (forcaFormato8 && !variacao?.composicao) {
    logEvent("blast_format8_unavailable", {
      campaign_id: campaign.id,
      contact_id: contact.id,
      reason: variacao ? "composition_failed" : "variation_unavailable",
    });
    return releaseDispatchClaim("opening_format8_unavailable", FORMAT8_RETRY_DELAY_MS, true);
  }
  const segmentoAtivo = variacao?.contexto.segmentos?.find(
    (item) => item.slug === variacao.segmento,
  );
  if (variacao && segmentoAtivo) {
    const agora = new Date();
    const proximoEnvio = proximoHorarioDeSegmento(agora, segmentoAtivo.horarios ?? []);
    if (proximoEnvio.getTime() > agora.getTime() + 1_000) {
      const { error } = await client
        .from("blast_contacts")
        .update({
          status: "pending",
          claimed_at: null,
          claim_token: null,
          attempt_count: Math.max(0, contact.attempt_count - 1),
          next_attempt_at: proximoEnvio.toISOString(),
          error_message: null,
        })
        .eq("id", contact.id)
        .eq("status", "processing")
        .eq("claim_token", workerId);
      if (error)
        return stop(
          { campaign_id: campaign.id, processed: 0, outcome: "segment_schedule_unavailable" },
          false,
        );
      return stop(
        {
          campaign_id: campaign.id,
          processed: 0,
          outcome: "outside_segment_window",
          next_attempt_at: proximoEnvio.toISOString(),
        },
        false,
      );
    }
  }

  // Meta diária (flag eva.blast_meta_diaria): reserva 1 da meta ANTES do chip e depois da janela
  // do segmento (o contato fora da janela volta sem gastar a meta; o finally abaixo só cobre o
  // envio). Meta batida: o contato espera e a campanha segue running (continua no próximo dia/janela). A unidade
  // volta para a meta se o envio não chegar ao provedor ou o provedor recusar.
  const target = await reserveDailyTarget(client, campaign.id);
  if (target.kind === "unavailable") {
    return releaseDispatchClaim("daily_target_unavailable");
  }
  if (target.kind === "reached") {
    await client
      .from("blast_campaigns")
      .update({ error_message: DAILY_TARGET_REACHED_MESSAGE })
      .eq("id", campaign.id)
      .eq("status", "running");
    return releaseDispatchClaim("daily_target_reached", ALL_DEVICES_EXHAUSTED_RETRY_MS, true);
  }
  if (target.kind === "reserved") {
    // N campanhas da empresa em paralelo dividem a meta: cada uma anda N vezes mais devagar.
    const pace = targetPaceSeconds(target.remaining, target.windowSecondsLeft);
    batch.pace.targetPace =
      pace === null ? null : pace * (batch.run.campaignsByEmpresa.get(campaign.empresa_id) ?? 1);
  }
  let targetConsumed = false;

  let providerConfirmed = false;
  let confirmedMessageId: string | null = null;
  const sentBodies: string[] = [];
  const sentProviderMessageIds: Array<string | null> = [];
  let syncMessagesWritten = false;
  let syncConversationId: string | null = null;
  let persistedMessageCount = 0;
  let deviceAttemptKey = crypto.randomUUID();
  let deviceLeaseReserved = false;
  let deviceLeaseFinalized = false;
  let postSendAccounted = false;
  const finalizeDeviceLease = async (outcome: "confirmed" | "rejected" | "unknown") => {
    if (!deviceLeaseReserved || deviceLeaseFinalized) return;
    deviceLeaseFinalized = true;
    const { data, error } = await client.rpc("eva_finalize_authorized_whatsapp_device_dispatch", {
      p_attempt_key: deviceAttemptKey,
      p_outcome: outcome,
    });
    if (error || data?.finalized !== true) {
      // Keep the durable lease closed to inventory changes until reconciliation.
      logEvent("blast_device_lease_finalize_unavailable", {
        campaign_id: campaign.id,
        contact_id: contact.id,
        attempt_key: deviceAttemptKey,
        outcome,
      });
    }
  };
  try {
    // Reserve only after choosing a healthy device. The final authorization and
    // reservation share a DB transaction: a denial rolls back before transport.
    // A denial that concerns only the chosen chip (daily capacity exhausted,
    // not dispatchable, wrong product) excludes that chip and draws the next
    // one; the campaign no longer pauses because one chip is full.
    let dispatchAuthorization: { allowed?: unknown; reason?: unknown } | null = null;
    while (true) {
      deviceAttemptKey = crypto.randomUUID();
      const { data, error: reservationError } = await client.rpc(
        "eva_reserve_authorized_whatsapp_device_dispatch",
        {
          p_empresa_id: campaign.empresa_id,
          p_campaign_id: campaign.id,
          p_delivery_id: contact.id,
          p_claim_token: workerId,
          p_destination: normalizedPhone,
          p_attempt_key: deviceAttemptKey,
          p_device_id: device.id,
        },
      );
      if (reservationError) return releaseDispatchClaim("authorization_unavailable");
      dispatchAuthorization = (data ?? null) as { allowed?: unknown; reason?: unknown } | null;
      if (dispatchAuthorization?.allowed === true) break;
      if (!isDeviceScopedDenial(dispatchAuthorization?.reason)) break;
      excludedDevices.add(device.id);
      logEvent("blast_device_rotated", {
        campaign_id: campaign.id,
        device_id: device.id,
        reason: dispatchAuthorization?.reason,
      });
      const next = drawDevice(pool, excludedDevices);
      if (next) {
        device = next;
        batch.run.lastSentAt.set(device.id, Date.now());
        continue;
      }
      // Sobraram só chips no intervalo mínimo: espera o primeiro voltar em vez de dar o dia por perdido.
      if (
        (cooling.size > 0 || resting.cooling.size > 0) &&
        drawDevice(
          pool,
          new Set(
            [...excludedDevices].filter((id) => !cooling.has(id) && !resting.cooling.has(id)),
          ),
        ) !== null
      ) {
        return releaseForCooling();
      }
      // Every chip of the pool is out for today. Keep the campaign running and
      // the contact pending; the next claim happens when capacity returns.
      await client
        .from("blast_contacts")
        .update({
          status: "pending",
          claimed_at: null,
          claim_token: null,
          next_attempt_at: new Date(
            resting.earliestReadyAt ?? Date.now() + ALL_DEVICES_EXHAUSTED_RETRY_MS,
          ).toISOString(),
          error_message: null,
        })
        .eq("id", contact.id)
        .eq("status", "processing")
        .eq("claim_token", workerId);
      if (resting.earliestReadyAt === null) {
        await client
          .from("blast_campaigns")
          .update({ error_message: ALL_DEVICES_EXHAUSTED_MESSAGE })
          .eq("id", campaign.id);
      }
      return stop(
        { campaign_id: campaign.id, processed: 0, outcome: "all_devices_exhausted" },
        false,
      );
    }
    if (dispatchAuthorization?.allowed !== true) {
      // Tentativa anterior do contato ainda aberta/confirmada (a Edge morreu depois de reservar,
      // talvez depois do envio ao provedor). O lease já impede o reenvio; com a flag, o contato fica
      // "sem confirmação" como qualquer envio incerto, em vez de pausar a campanha inteira e
      // voltar para pending a cada retomada.
      if (previousDeliveryIsolated() && isPreviousDeliveryDenial(dispatchAuthorization?.reason)) {
        logEvent("blast_contact_previous_delivery_open", {
          campaign_id: campaign.id,
          contact_id: contact.id,
          reason: dispatchAuthorization?.reason,
        });
        const { error: unknownError } = await client
          .from("blast_contacts")
          .update({
            status: "delivery_unknown",
            error_message: PREVIOUS_DELIVERY_OPEN_MESSAGE,
            sent_at: null,
            claimed_at: null,
            claim_token: null,
            next_attempt_at: null,
          })
          .eq("id", contact.id)
          .eq("status", "processing")
          .eq("claim_token", workerId);
        if (unknownError) {
          return stop(
            { campaign_id: campaign.id, processed: 0, outcome: "claim_release_unavailable" },
            false,
          );
        }
        // refreshCampaign (refresh) conta o "sem confirmação" e pausa como no envio incerto,
        // conforme EVA_BLAST_UNKNOWN_DELIVERY_PAUSES.
        return stop({ campaign_id: campaign.id, processed: 0, outcome: "previous_delivery_open" });
      }
      if (isCampaignScopedDenial(dispatchAuthorization?.reason)) {
        // Reservation helpers also deny transient campaign/effect/queue gates.
        // Keep this unsent contact resumable; the paused campaign prevents retry
        // until its authorization or destination configuration is corrected.
        const { error: pauseError } = await client
          .from("blast_campaigns")
          .update({
            status: "paused",
            pause_code: "authorization",
            error_message: "Envio pausado; reserva ou autorização indisponível.",
          })
          .eq("id", campaign.id);
        if (pauseError) {
          return stop(
            { campaign_id: campaign.id, processed: 0, outcome: "pause_persistence_unavailable" },
            false,
          );
        }
        const { error: releaseError } = await client
          .from("blast_contacts")
          .update({
            status: "pending",
            error_message: "Envio pausado; reserva ou autorização indisponível.",
            claimed_at: null,
            claim_token: null,
            next_attempt_at: new Date().toISOString(),
          })
          .eq("id", contact.id)
          .eq("status", "processing")
          .eq("claim_token", workerId);
        if (releaseError) {
          return stop(
            { campaign_id: campaign.id, processed: 0, outcome: "claim_release_unavailable" },
            false,
          );
        }
        return stop(
          { campaign_id: campaign.id, processed: 0, outcome: "destination_blocked" },
          false,
        );
      }
      // Negativa por contato (dono sem C-level, número divergente, blacklist): espera
      // crescente e, no teto, erro no contato; a campanha segue.
      const plan = reservationDenialPlan(
        contact.attempt_count,
        MAX_DELIVERY_ATTEMPTS,
        backoffSeconds,
      );
      if (plan.action === "error") {
        logEvent("blast_contact_not_authorized_max_attempts", {
          campaign_id: campaign.id,
          contact_id: contact.id,
        });
        return skipContact(
          { status: "error", error_message: plan.message },
          "dispatch_not_authorized",
        );
      }
      return releaseDispatchClaim("dispatch_not_authorized", plan.delayMs);
    }
    deviceLeaseReserved = true;
    // A variação passa pela memória anti-repetição já usada pelo S5. Se falhar a
    // conformidade, repetir o texto recente ou registrar a auditoria, usa a abertura comum.
    let rendered: ReturnType<typeof renderOpening> = null;
    let bolhasVariadas: string[] | null = null;
    if (variacao?.composicao) {
      const candidata = renderOpening({
        templates: [variacao.composicao.texto],
        context: {
          agentName: opening.agentName,
          companyName: MARCAS[marcaValida(campaign.mv_marca)],
          contactName: contact.name,
          cidade: cidadeDoContato(contact.metadata),
          maxChars: batch.policy.openingMaxChars,
        },
        recentFingerprints: new Set(recentOpenings.get(device.id) ?? []),
        attempts: 1,
      });
      if (
        candidata &&
        // No formato 8 a bolha 2 é igual por desenho: a repetição não bloqueia.
        (forcaFormato8 || !candidata.repeated) &&
        candidata.issues.length === 0 &&
        candidata.text === variacao.composicao.texto &&
        (await registrarMensagemVariada(
          client,
          campaign,
          contact,
          device,
          variacao,
          candidata.text,
          normalizedPhone,
        ))
      ) {
        rendered = candidata;
        bolhasVariadas = variacao.composicao.bolhas;
      }
    }
    if (!rendered && forcaFormato8) {
      logEvent("blast_format8_unavailable", {
        campaign_id: campaign.id,
        contact_id: contact.id,
        reason: "opening_rejected",
      });
      await finalizeDeviceLease("rejected");
      return releaseDispatchClaim("opening_format8_unavailable", FORMAT8_RETRY_DELAY_MS, true);
    }
    if (!rendered) {
      rendered = renderOpening({
        templates: opening.templates,
        context: {
          agentName: opening.agentName,
          companyName: opening.companyName,
          contactName: contact.name,
          cidade: cidadeDoContato(contact.metadata),
          maxChars: batch.policy.openingMaxChars,
        },
        recentFingerprints: new Set(recentOpenings.get(device.id) ?? []),
        lastVariationIndex: lastOpeningVariation.get(device.id) ?? null,
      });
    }
    if (!rendered) throw new Error("opening_template_missing");
    if (rendered.issues.length > 0) {
      logEvent("blast_opening_issue", { campaign_id: campaign.id, issues: rendered.issues });
    }
    targetConsumed = true;
    // Remarca na hora do envio (o descanso conta a partir daqui). No teste de carga, marcando
    // só depois da resposta do provedor, até 4 envios simultâneos caíram no mesmo chip.
    batch.run.lastSentAt.set(device.id, Date.now());
    const bodies = bolhasVariadas?.length ? bolhasVariadas : [rendered.text];
    let sendBodies = bodies;
    // B2: cada bolha é uma mensagem de WhatsApp e conta na cota do chip. A reserva do contato
    // cobre a 1ª; as demais reservam cota antes do envio. Sem folga, vai o texto único.
    if (bodies.length > 1 && !(await reserveExtraBubbles(client, device, bodies.length - 1))) {
      logEvent("blast_bubbles_single_text", { campaign_id: campaign.id, device_id: device.id });
      sendBodies = [rendered.text];
    }
    const sendOptions = { presenceDelayMs: PRESENCE_DELAY_MS, requestTimeoutMs: 15_000 };
    let bubbleOptions = sendOptions;
    let result: Awaited<ReturnType<typeof sendText>> | null = null;
    for (let index = 0; index < sendBodies.length; index++) {
      try {
        result = await sendText(device, normalizedPhone, sendBodies[index], bubbleOptions);
      } catch (bubbleError) {
        // Sem confirmação (unknown) a bolha pode ter saído: não reenvia, para não duplicar.
        if (index === 0 || failureFrom(bubbleError).outcome === "unknown") throw bubbleError;
        // B1: uma bolha depois da 1ª falhou. O resto (que leva o "responda SAIR") vai uma vez
        // num texto único; se também falhar, o catch de "aceita pelo provedor" fecha o contato.
        const rest = sendBodies.slice(index).join("\n\n");
        try {
          result = await sendText(device, normalizedPhone, rest, sendOptions);
        } catch {
          logEvent("blast_bubble_remainder_failed", {
            campaign_id: campaign.id,
            contact_id: contact.id,
            sent_count: sentBodies.length,
          });
          throw bubbleError;
        }
        confirmedMessageId = result.messageId ?? null;
        sentBodies.push(rest);
        sentProviderMessageIds.push(result.messageId ?? null);
        break;
      }
      providerConfirmed = true;
      confirmedMessageId = result.messageId ?? null;
      sentBodies.push(sendBodies[index]);
      sentProviderMessageIds.push(result.messageId ?? null);
      // Antes da PRÓXIMA bolha: "digitando" de 2 a 5 s (encurtado pelo prazo do lote).
      if (index + 1 < sendBodies.length) {
        const typing = await typingPauseBeforeBubble(
          device,
          normalizedPhone,
          `${campaign.id}:${contact.id}:${index + 1}`,
          batch.deadline,
        );
        bubbleOptions = typing ? { ...sendOptions, presenceDelayMs: 0 } : sendOptions;
      }
    }
    if (!result) throw new Error("opening_template_missing");
    await finalizeDeviceLease("confirmed");
    await client.from("blast_delivery_attempts").insert({
      contact_id: contact.id,
      campaign_id: campaign.id,
      device_id: device.id,
      outcome: "confirmed",
      http_status: 200,
      provider_message_id: result.messageId ?? null,
    });
    if (
      !(await recordProactiveContact(frequencyRpc, {
        empresaId: campaign.empresa_id,
        channel: "whatsapp",
        destination: normalizedPhone,
        source: "blast",
        wouldBlock: frequency.wouldBlock,
      }))
    ) {
      logEvent("blast_contact_frequency_record_failed", {
        message: "Disparo enviado, mas não consegui registrar o contato no teto por pessoa.",
        code: "blast_contact_frequency_record_failed",
        campaign_id: campaign.id,
        contact_id: contact.id,
      });
    }

    const { data: existingConversation } = await client
      .from("conversations")
      .select("id")
      .eq("agent_id", campaign.agent_id)
      .eq("device_id", device.id)
      .eq("empresa_id", campaign.empresa_id)
      .eq("contact_number", normalizedPhone)
      .in("status", ["active", "paused"])
      .order("created_at", { ascending: false })
      .limit(1)
      .maybeSingle();

    let conversationId = existingConversation?.id ?? null;
    if (conversationId) {
      await client
        .from("conversations")
        .update({
          is_waiting_reply: true,
          status: "active",
          last_message_at: new Date().toISOString(),
          campaign_id: campaign.id,
          blast_contact_id: contact.id,
          ...(contact.name ? { contact_name: contact.name } : {}),
        })
        .eq("id", conversationId);
    } else {
      const { data: conversation, error: conversationError } = await client
        .from("conversations")
        .insert({
          agent_id: campaign.agent_id,
          device_id: device.id,
          empresa_id: campaign.empresa_id,
          instance_name: device.instance_name,
          contact_number: normalizedPhone,
          contact_name: contact.name || normalizedPhone,
          status: "active",
          is_waiting_reply: true,
          last_message_at: new Date().toISOString(),
          campaign_id: campaign.id,
          blast_contact_id: contact.id,
        })
        .select("id")
        .single();
      if (conversationError) throw conversationError;
      conversationId = conversation.id;
    }
    syncConversationId = conversationId;

    for (let index = 0; index < sentBodies.length; index++) {
      const { error: messageError } = await client.from("messages").insert({
        conversation_id: conversationId,
        role: "assistant",
        content: sentBodies[index],
        evolution_message_id: sentProviderMessageIds[index],
        campaign_id: campaign.id,
      });
      if (messageError) throw messageError;
      persistedMessageCount = index + 1;
    }
    syncMessagesWritten = true;
    await recordHealth(client, device.id, true, "connected");

    await client
      .from("blast_contacts")
      .update({
        status: "sent",
        sent_at: new Date().toISOString(),
        sent_device_id: device.id,
        provider_message_id: result.messageId ?? null,
        error_message: null,
        claimed_at: null,
        claim_token: null,
        next_attempt_at: null,
        metadata: {
          ...(contact.metadata ?? {}),
          message_variation_index: rendered.variationIndex,
          message_text_hash: rendered.fingerprint,
          message_repeated: rendered.repeated,
          ...(variacao?.composicao
            ? {
                message_variation_segment: variacao.segmento,
                message_variation_format: variacao.composicao.formato,
                message_variation_piece_ids: variacao.composicao.pecaIds,
                message_variation_seed: variacao.composicao.registro.seed,
              }
            : {}),
        },
      })
      .eq("id", contact.id)
      .eq("status", "processing")
      .eq("claim_token", workerId);
    device.sent_today += Math.max(1, sentBodies.length);
    batch.run.lastSentAt.set(device.id, Date.now());
    rememberOpening(recentOpenings, device.id, rendered.fingerprint);
    lastOpeningVariation.set(device.id, rendered.variationIndex);
    await recordLgpd(client, campaign.id, contact.id, device.id);
    postSendAccounted = true;
    await reviewChipReputation(client, device, batch.policy.checkEverySends, false);
  } catch (sendError) {
    if (providerConfirmed) {
      logEvent("blast_post_send_persistence_failed", {
        campaign_id: campaign.id,
        contact_id: contact.id,
        device_id: device.id,
        error_type: sendError instanceof Error ? sendError.name : typeof sendError,
      });
      // A1/B1: o provedor já aceitou. Fecha a reserva do chip, conta o que saiu, respeita o
      // intervalo do chip e grava o registro LGPD, como no caminho sem erro.
      await finalizeDeviceLease("confirmed");
      if (!postSendAccounted) {
        postSendAccounted = true;
        device.sent_today += Math.max(1, sentBodies.length);
        batch.run.lastSentAt.set(device.id, Date.now());
        await recordLgpd(client, campaign.id, contact.id, device.id);
      }
      if (!syncMessagesWritten && sentBodies.length > 0) {
        try {
          let conversationId = syncConversationId;
          if (!conversationId) {
            const { data: existingConversation } = await client
              .from("conversations")
              .select("id")
              .eq("agent_id", campaign.agent_id)
              .eq("device_id", device.id)
              .eq("empresa_id", campaign.empresa_id)
              .eq("contact_number", normalizedPhone)
              .in("status", ["active", "paused"])
              .order("created_at", { ascending: false })
              .limit(1)
              .maybeSingle();
            conversationId = existingConversation?.id ?? null;
          }
          if (!conversationId) {
            const { data: conversation, error: conversationError } = await client
              .from("conversations")
              .insert({
                agent_id: campaign.agent_id,
                device_id: device.id,
                empresa_id: campaign.empresa_id,
                instance_name: device.instance_name,
                contact_number: normalizedPhone,
                contact_name: contact.name || normalizedPhone,
                status: "active",
                is_waiting_reply: true,
                last_message_at: new Date().toISOString(),
                campaign_id: campaign.id,
                blast_contact_id: contact.id,
              })
              .select("id")
              .single();
            if (conversationError) throw conversationError;
            conversationId = conversation.id;
          }
          syncConversationId = conversationId;
          for (let index = persistedMessageCount; index < sentBodies.length; index++) {
            const { error: messageError } = await client.from("messages").insert({
              conversation_id: conversationId,
              role: "assistant",
              content: sentBodies[index],
              evolution_message_id: sentProviderMessageIds[index],
              campaign_id: campaign.id,
            });
            if (messageError) break;
            persistedMessageCount = index + 1;
          }
          syncMessagesWritten = persistedMessageCount === sentBodies.length;
        } catch {
          logEvent("blast_partial_message_sync_failed", {
            campaign_id: campaign.id,
            contact_id: contact.id,
            persisted_count: persistedMessageCount,
            sent_count: sentBodies.length,
          });
        }
      }
      await client
        .from("blast_contacts")
        .update({
          status: "sent",
          sent_at: new Date().toISOString(),
          sent_device_id: device.id,
          provider_message_id: confirmedMessageId,
          error_message: "Mensagem aceita; sincronização interna incompleta.",
          claimed_at: null,
          claim_token: null,
          next_attempt_at: null,
        })
        .eq("id", contact.id)
        .eq("status", "processing")
        .eq("claim_token", workerId);
      await scheduleNextContact(
        client,
        campaign.id,
        campaign.interval_seconds,
        connectedChips,
        batch.pace,
      );
      return stop({
        campaign_id: campaign.id,
        processed: 1,
        outcome: "confirmed_with_sync_error",
      });
    }

    const failure = failureFrom(sendError);
    // Recusa certa do provedor: a mensagem não saiu, a unidade da meta volta. Sem confirmação
    // (unknown) conta como enviada, para nunca passar da meta.
    if (failure.outcome === "rejected") targetConsumed = false;
    await finalizeDeviceLease(failure.outcome);
    const { data: latestContactState } = await client
      .from("blast_contacts")
      .select("metadata")
      .eq("id", contact.id)
      .eq("status", "processing")
      .eq("claim_token", workerId)
      .maybeSingle();
    const latestMetadata = (latestContactState?.metadata ?? contact.metadata ?? {}) as Record<
      string,
      unknown
    >;
    const cancellationRequested = latestMetadata.cancel_requested === true;
    await recordHealth(client, device.id, false, failure.category, failure);
    await client.from("blast_delivery_attempts").insert({
      contact_id: contact.id,
      campaign_id: campaign.id,
      device_id: device.id,
      outcome: failure.outcome,
      http_status: failure.status,
      provider_code: failure.code,
      error_category: failure.category,
      safe_message: failure.safeMessage,
    });
    await reviewChipReputation(client, device, batch.policy.checkEverySends, true);

    if (failure.outcome === "unknown") {
      await client
        .from("blast_contacts")
        .update({
          status: "delivery_unknown",
          error_message: failure.safeMessage,
          sent_at: null,
          sent_device_id: device.id,
          claimed_at: null,
          claim_token: null,
          next_attempt_at: null,
          metadata: latestMetadata,
        })
        .eq("id", contact.id)
        .eq("status", "processing")
        .eq("claim_token", workerId);
      // Isolado por contato e por chip: o contato fica "sem confirmação" e nunca é repetido;
      // o chip já teve a saúde gravada (circuito aberto) e sai do grupo nesta chamada; a
      // campanha segue com os outros contatos. Só um cancelamento em andamento espera aqui.
      device.circuit_open_until = new Date(Date.now() + UNKNOWN_DELIVERY_CIRCUIT_MS).toISOString();
      if (unknownDeliveryPausesCampaign()) {
        await client
          .from("blast_campaigns")
          .update({
            status: "paused",
            error_message: cancellationRequested
              ? "Cancelamento aguardando a confirmação de um envio já iniciado."
              : "Envio sem confirmação. Revise o contato antes de continuar.",
          })
          .eq("id", campaign.id);
      } else if (cancellationRequested) {
        await client
          .from("blast_campaigns")
          .update({
            status: "paused",
            error_message: "Cancelamento aguardando a confirmação de um envio já iniciado.",
          })
          .eq("id", campaign.id);
      }
    } else if (failure.category === "rate_limit" && contact.attempt_count < MAX_DELIVERY_ATTEMPTS) {
      await client
        .from("blast_contacts")
        .update({
          status: cancellationRequested ? "cancelled" : "pending",
          error_message: failure.safeMessage,
          sent_at: null,
          claimed_at: null,
          claim_token: null,
          next_attempt_at: cancellationRequested
            ? null
            : new Date(Date.now() + backoffSeconds(contact.attempt_count) * 1000).toISOString(),
          metadata: latestMetadata,
        })
        .eq("id", contact.id)
        .eq("status", "processing")
        .eq("claim_token", workerId);
    } else {
      await client
        .from("blast_contacts")
        .update({
          status: cancellationRequested ? "cancelled" : "error",
          error_message:
            failure.category === "rate_limit"
              ? "Limite de tentativas de envio atingido."
              : failure.safeMessage,
          sent_at: null,
          claimed_at: null,
          claim_token: null,
          next_attempt_at: null,
          metadata: latestMetadata,
        })
        .eq("id", contact.id)
        .eq("status", "processing")
        .eq("claim_token", workerId);
    }
    // Depois de uma falha do provedor o lote para: o próximo tique recarrega o pool com a
    // saúde atualizada (circuito aberto, chip desconectado).
    const failureNextDueAt = await scheduleNextContact(
      client,
      campaign.id,
      campaign.interval_seconds,
      connectedChips,
      batch.pace,
    );
    // Exceção: 429 de UM chip. O circuito dele já abriu por 5 min (recordHealth); aqui ele sai
    // também do grupo em memória e o lote segue com os outros chips, até
    // EVA_BLAST_MAX_RATE_LIMITS_PER_RUN 429 na mesma chamada (padrão 1 = para no primeiro,
    // como antes). Muitos 429 juntos = limite do servidor: aí para a chamada inteira.
    if (failure.category === "rate_limit") {
      batch.run.rateLimits += 1;
      device.circuit_open_until = new Date(Date.now() + RATE_LIMIT_CIRCUIT_MS).toISOString();
      if (
        batch.run.rateLimits < batch.run.config.maxRateLimitsPerRun &&
        eligibleDevices(pool, new Set()).length > 0
      ) {
        return {
          result: { campaign_id: campaign.id, processed: 1, outcome: "provider_rate_limited" },
          more: true,
          nextDueAt: failureNextDueAt,
          refresh: true,
        };
      }
    }
    return stop({ campaign_id: campaign.id, processed: 1, outcome: "provider_failure" });
  } finally {
    if (target.kind === "reserved" && !targetConsumed) {
      await releaseDailyTarget(client, campaign.id, target.day);
    }
  }

  const nextDueAt = await scheduleNextContact(
    client,
    campaign.id,
    campaign.interval_seconds,
    connectedChips,
    batch.pace,
  );
  return {
    result: { campaign_id: campaign.id, processed: 1, outcome: "sent" },
    more: true,
    nextDueAt,
    refresh: true,
  };
}

/**
 * Canal de cada campanha (UAZAPI ou oficial). Lido à parte: com a Edge publicada antes da
 * migration (coluna inexistente), toda campanha segue pela UAZAPI, como antes.
 */
async function attachCampaignChannels(client: SupabaseClient, campaigns: Campaign[]) {
  if (campaigns.length === 0) return;
  const { data, error } = await client
    .from("blast_campaigns")
    .select("id, channel")
    .in(
      "id",
      campaigns.map((campaign) => campaign.id),
    );
  if (error) {
    if ((error as { code?: string }).code === "42703") return;
    logEvent("blast_channel_unavailable", {
      message: "Não consegui ler o canal das campanhas; nenhuma campanha anda nesta chamada.",
      code: "blast_channel_unavailable",
    });
    // Falha fechada: sem saber o canal, nenhuma campanha oficial sai pelo chip por engano.
    campaigns.length = 0;
    return;
  }
  const channels = new Map(
    (data ?? []).map((row) => {
      const typed = row as { id: string; channel?: string | null };
      return [typed.id, typed.channel ?? "uazapi"] as const;
    }),
  );
  for (const campaign of campaigns) campaign.channel = channels.get(campaign.id) ?? "uazapi";
}

serve(async (request) => {
  const preflight = handlePreflight(request);
  if (preflight) return preflight;
  if (request.method !== "POST") {
    return jsonResponse(request, 405, { error: { code: "method_not_allowed" } });
  }

  try {
    await requireInternalOrServiceRoleRequest(request);
    if (
      Deno.env.get("OUTBOUND_MESSAGES_ENABLED") !== "true" &&
      request.headers.get("x-eva-outbound-enabled") !== "true"
    ) {
      return jsonResponse(request, 423, {
        error: { code: "outbound_disabled", message: "Envio externo desabilitado." },
      });
    }
    const input = await readValidatedJson(request, inputSchema);
    // Vazão por chamada configurável por secret (ver resolveBlastBatchConfig).
    const batchConfig = resolveBlastBatchConfig(Deno.env.toObject());
    const client = createServiceClient();

    // Chips cuja pausa por reputação acabou voltam ao disparo e retomam as campanhas paradas por
    // falta de chip. Falha aqui nunca derruba o ciclo de envio.
    try {
      await client.rpc("eva_chip_reputation_release_expired");
    } catch {
      // segue
    }

    let query = client
      .from("blast_campaigns")
      .select(
        "id, empresa_id, user_id, agent_id, status, interval_seconds, sent_count, error_count, mv_formatos, mv_marca, agents(id, user_id, agent_config(first_prospecting_message, prospecting_messages, agent_persona_name, company_name))",
      )
      .eq("status", "running")
      .order("started_at", { ascending: true })
      .limit(input.campaign_id ? 1 : MAX_RUNNING_CAMPAIGNS_SCANNED);
    if (input.campaign_id) query = query.eq("id", input.campaign_id);
    const { data, error } = await query;
    if (error) throw error;

    // Um só prazo para a chamada inteira: o agendador espera no mínimo 30 s pela resposta.
    const deadline = Date.now() + batchConfig.budgetMs;
    // Rodízio: a cada minuto a lista começa numa campanha diferente (antes, com mais de
    // EVA_BLAST_MAX_CAMPAIGNS_PER_RUN campanhas running, as mais novas nunca andavam).
    // Concorrência: EVA_BLAST_CAMPAIGN_CONCURRENCY campanhas ao mesmo tempo (padrão 1, em
    // série como antes). Cada campanha tem o próprio lease; o chip, a meta e o destino têm
    // reserva atômica no banco, então duas campanhas em paralelo não duplicam envio.
    const throughput = resolveBlastThroughputConfig(Deno.env.toObject());
    const run = newRunContext(throughput);
    const campaignRows = (data ?? []) as unknown as Campaign[];
    await attachCampaignChannels(client, campaignRows);
    const campaigns = rotateCampaigns(
      campaignRows,
      Math.floor(Date.now() / 60_000),
      batchConfig.maxCampaigns,
    );
    for (const campaign of campaigns) {
      run.campaignsByEmpresa.set(
        campaign.empresa_id,
        (run.campaignsByEmpresa.get(campaign.empresa_id) ?? 0) + 1,
      );
    }
    const results = (
      await mapWithConcurrency(campaigns, throughput.campaignConcurrency, async (campaign) => {
        if (Date.now() >= deadline) return null;
        return await processCampaign(client, campaign, deadline, batchConfig.maxContacts, run);
      })
    ).filter((result) => result !== null);

    return jsonResponse(request, 200, { ok: true, results });
  } catch (error) {
    logEvent("blast_processor_failed", {
      error_type: error instanceof Error ? error.name : typeof error,
    });
    return errorResponse(request, error);
  }
});
