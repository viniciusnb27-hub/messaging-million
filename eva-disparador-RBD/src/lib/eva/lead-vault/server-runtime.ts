import { createHmac, randomUUID } from "node:crypto";
import type { LeadVaultFilters, LeadVaultReadContext } from "./types";
import type { LeadVaultGatewayOptions, LeadVaultGatewayProvider } from "./server-gateway";
import type { LeadVaultOperation } from "./http-client";

/** Wire contract shared with the private Lead Data API. Bump only with a
 * compatible server-side migration; browsers never receive this contract. */
export const LEAD_DATA_ADAPTER_SCHEMA_VERSION = 1 as const;
const MIN_S2S_SECRET_LENGTH = 32;
const MAX_NODE_RESPONSE_BYTES = 256_000;

const timeout = async (
  fetchImpl: typeof fetch,
  input: RequestInfo | URL,
  init: RequestInit,
  ms: number,
) => {
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), ms);
  try {
    return await fetchImpl(input, { ...init, signal: controller.signal });
  } finally {
    clearTimeout(timer);
  }
};
const envKey = (env: NodeJS.ProcessEnv) =>
  env.SUPABASE_PUBLISHABLE_KEY?.trim() ||
  env.SUPABASE_ANON_KEY?.trim() ||
  env.VITE_SUPABASE_PUBLISHABLE_KEY?.trim();
function nodeUrl(env: NodeJS.ProcessEnv) {
  const raw = env.LEAD_DATA_NODE_PRIVATE_URL?.trim();
  const allowedHosts = new Set(
    (env.LEAD_DATA_NODE_ALLOWED_HOSTS ?? "")
      .split(",")
      .map((value) => value.trim().toLowerCase())
      .filter(Boolean),
  );
  if (!raw) return null;
  try {
    const url = new URL(raw);
    if (
      url.username ||
      url.password ||
      url.hash ||
      url.search ||
      !["http:", "https:"].includes(url.protocol) ||
      !allowedHosts.has(url.hostname.toLowerCase())
    )
      return null;
    return url;
  } catch {
    return null;
  }
}

/**
 * Deliberately pure configuration gate. The route calls this before it tries
 * to resolve a user session, so an accidentally enabled source mode cannot
 * cause Supabase or Node network traffic with an incomplete deployment.
 */
export function isLeadDataNodeRuntimeConfigured(env: NodeJS.ProcessEnv = process.env) {
  return Boolean(
    nodeUrl(env) &&
    env.LEAD_DATA_S2S_KEY_ID?.trim() &&
    (env.LEAD_DATA_S2S_SECRET?.trim().length ?? 0) >= MIN_S2S_SECRET_LENGTH &&
    env.SUPABASE_URL?.trim() &&
    envKey(env),
  );
}

/**
 * Runtime selection is a second gate beyond credentials. It remains false
 * unless an operator intentionally sets the exact literal below; configuring
 * a private Node therefore cannot enable production traffic on its own.
 */
export function isLeadDataNodeRuntimeEnabled(env: NodeJS.ProcessEnv = process.env) {
  return (
    env.LEAD_DATA_SOURCE_MODE?.trim() === "NODE_PRIMARY" &&
    env.LEAD_DATA_NODE_READ_ONLY_ENABLED?.trim() === "true" &&
    isLeadDataNodeRuntimeConfigured(env)
  );
}
function validProviderData(operation: LeadVaultOperation, data: unknown) {
  if (operation === "sample") return Array.isArray(data) && data.length <= 100;
  if (!data || typeof data !== "object" || Array.isArray(data)) return false;
  const value = data as Record<string, unknown>;
  if (typeof value.observedAt !== "string" || !Number.isFinite(Date.parse(value.observedAt)))
    return false;
  if (!["FRESH", "STALE", "UNKNOWN", "SOURCE_UNAVAILABLE"].includes(String(value.freshness)))
    return false;
  if (operation === "overview") {
    return (
      value.dataMode === "NODE_PRIMARY" &&
      typeof value.sourceLabel === "string" &&
      [value.metrics, value.geography, value.markets, value.ifood, value.quality].every(
        Array.isArray,
      )
    );
  }
  return ["universe", "contactable", "eligible", "suppressed", "duplicates", "stale"].every(
    (key) =>
      typeof value[key] === "number" && Number.isFinite(value[key]) && Number(value[key]) >= 0,
  );
}
type NodePost = {
  env: NodeJS.ProcessEnv;
  fetchImpl: typeof fetch;
  ms: number;
  empresaId: string;
  tenantId: string;
  operation: string;
  filters: Record<string, unknown>;
  limit: number | null;
  cursor?: string | null;
  /** Campos extras da operação (importação e marcação da Base de Leads). */
  extra?: Record<string, unknown>;
};
/** One HMAC-signed, bounded call to the private node. Returns the unvalidated `data`. */
async function postToLeadDataNode(call: NodePost): Promise<unknown> {
  const { env, fetchImpl, ms } = call;
  const url = nodeUrl(env);
  const secret = env.LEAD_DATA_S2S_SECRET?.trim();
  const keyId = env.LEAD_DATA_S2S_KEY_ID?.trim();
  if (!url || !secret || secret.length < MIN_S2S_SECRET_LENGTH || !keyId)
    throw new Error("lead_data_node_not_configured");
  const body = JSON.stringify({
    schemaVersion: LEAD_DATA_ADAPTER_SCHEMA_VERSION,
    tenantId: call.tenantId,
    empresaId: call.empresaId,
    operation: call.operation,
    filters: call.filters,
    limit: call.limit,
    ...(call.cursor === undefined ? {} : { cursor: call.cursor }),
    ...(call.extra ?? {}),
    externalEffects: false,
  });
  const timestamp = String(Date.now());
  const nonce = randomUUID();
  const signature = createHmac("sha256", secret)
    .update(`${timestamp}.${nonce}.${body}`)
    .digest("hex");
  const response = await timeout(
    fetchImpl,
    new URL("/api/v1/query", url),
    {
      method: "POST",
      redirect: "error",
      headers: {
        "content-type": "application/json",
        "x-eva-key-id": keyId,
        "x-eva-timestamp": timestamp,
        "x-eva-nonce": nonce,
        "x-eva-signature": signature,
      },
      body,
    },
    ms,
  );
  const raw = await response.text();
  if (new TextEncoder().encode(raw).byteLength > MAX_NODE_RESPONSE_BYTES)
    throw new Error("lead_data_response_too_large");
  const payload = JSON.parse(raw) as { data?: unknown; externalEffects?: unknown };
  if (!response.ok || payload.externalEffects !== false || !("data" in payload))
    throw new Error("lead_data_invalid_response");
  return payload.data;
}

/** Second, independent gate for handing contacts (phones) to campaigns. */
export function isLeadDataCampaignAudienceEnabled(env: NodeJS.ProcessEnv = process.env) {
  return (
    env.LEAD_DATA_CAMPAIGN_AUDIENCE_ENABLED?.trim() === "true" && isLeadDataNodeRuntimeEnabled(env)
  );
}

export type LeadDataContactRow = {
  cnpj: string;
  name: string;
  phone: string;
  city: string;
  uf: string;
  cnae: string;
  /** Faixa da Base de Leads (P1 iFood com WhatsApp, P2 MEI com WhatsApp). */
  faixa?: string;
  fonte?: string;
  /** A fila só entrega quem tem WhatsApp confirmado; o servidor da Eva confere de novo. */
  whatsappConfirmed?: boolean;
  personType?: "mei" | "empresa";
  hasIfood?: boolean;
  /** Personalização: nome fantasia, porte (mei/me/epp/demais) e primeiro nome do sócio (só não-MEI, só letras). */
  nomeFantasia?: string | null;
  /** Razão social da Receita (a ficha.nome prefere a fantasia, então a razão vai à parte). */
  razaoSocial?: string | null;
  porte?: string | null;
  primeiroNome?: string | null;
  /** Nota de afinidade (0-100), prioridade (nota + bônus do segmento), segmento e praça do piloto. */
  affinity?: number;
  priority?: number;
  segment?: string;
  praca?: string;
};
export type LeadDataContactsPage = {
  rows: LeadDataContactRow[];
  nextCursor: string | null;
};
export const LEAD_DATA_CONTACTS_PAGE_MAX = 200;

function validContactsPage(data: unknown): data is LeadDataContactsPage {
  if (!data || typeof data !== "object" || Array.isArray(data)) return false;
  const value = data as Record<string, unknown>;
  if (!Array.isArray(value.rows) || value.rows.length > LEAD_DATA_CONTACTS_PAGE_MAX) return false;
  if (
    value.nextCursor !== null &&
    (typeof value.nextCursor !== "string" || value.nextCursor.length > 200)
  )
    return false;
  return value.rows.every((row) => {
    if (!row || typeof row !== "object") return false;
    const r = row as Record<string, unknown>;
    return ["cnpj", "name", "phone", "city", "uf", "cnae"].every(
      (key) => typeof r[key] === "string" && (r[key] as string).length <= 160,
    );
  });
}

/** One page of MEI contacts for a campaign. Server-only: phones never reach a browser. */
export async function fetchLeadDataContactsPage(input: {
  empresaId: string;
  filters: Record<string, unknown>;
  cursor: string | null;
  limit: number;
  env?: NodeJS.ProcessEnv;
  fetchImpl?: typeof fetch;
  timeoutMs?: number;
}): Promise<LeadDataContactsPage> {
  const data = await postToLeadDataNode({
    env: input.env ?? process.env,
    fetchImpl: input.fetchImpl ?? fetch,
    ms: Math.max(500, input.timeoutMs ?? 12_000),
    empresaId: input.empresaId,
    tenantId: input.empresaId,
    operation: "contacts",
    filters: input.filters,
    limit: Math.min(LEAD_DATA_CONTACTS_PAGE_MAX, Math.max(1, Math.trunc(input.limit))),
    cursor: input.cursor,
  });
  if (!validContactsPage(data)) throw new Error("lead_data_invalid_response");
  return data;
}

export function createLeadDataRuntime(
  options: { env?: NodeJS.ProcessEnv; fetchImpl?: typeof fetch; timeoutMs?: number } = {},
): Pick<LeadVaultGatewayOptions, "resolveContext" | "provider"> {
  const env = options.env ?? process.env;
  const fetchImpl = options.fetchImpl ?? fetch;
  const ms = Math.max(500, options.timeoutMs ?? 8_000);
  const resolveContext = async (
    request: Request,
    empresaId: string,
  ): Promise<LeadVaultReadContext | null> => {
    const authorization = request.headers.get("authorization")?.trim();
    const base = env.SUPABASE_URL?.trim().replace(/\/+$/, "");
    const key = envKey(env);
    if (!authorization?.startsWith("Bearer ") || !base || !key) return null;
    const headers = {
      apikey: key,
      Authorization: authorization,
      "content-type": "application/json",
    };
    try {
      const [userResponse, contextResponse] = await Promise.all([
        timeout(fetchImpl, `${base}/auth/v1/user`, { headers }, ms),
        timeout(
          fetchImpl,
          `${base}/rest/v1/rpc/eva_my_runtime_context`,
          { method: "POST", headers, body: JSON.stringify({ p_empresa_id: empresaId }) },
          ms,
        ),
      ]);
      const user = (await userResponse.json().catch(() => null)) as { id?: unknown } | null;
      const runtime = (await contextResponse.json().catch(() => null)) as Record<
        string,
        unknown
      > | null;
      const userId = typeof user?.id === "string" ? user.id : "";
      if (
        !userResponse.ok ||
        !contextResponse.ok ||
        !userId ||
        runtime?.userId !== userId ||
        runtime?.empresaId !== empresaId ||
        runtime?.ownerCLevel !== true
      )
        return null;
      return { tenantId: empresaId, empresaId, ownerCLevel: true };
    } catch {
      return null;
    }
  };
  const provider: LeadVaultGatewayProvider = async (
    operation: LeadVaultOperation,
    filters: LeadVaultFilters | undefined,
    limit: number | undefined,
    context: LeadVaultReadContext,
  ) => {
    const data = await postToLeadDataNode({
      env,
      fetchImpl,
      ms,
      empresaId: context.empresaId,
      tenantId: context.tenantId,
      operation,
      filters: filters ?? {},
      limit: limit ?? null,
    });
    if (!validProviderData(operation, data)) throw new Error("lead_data_invalid_response");
    return data;
  };
  return { resolveContext, provider };
}

/** Máximo de linhas por lote de importação da Base de Leads. */
export const LEAD_BASE_IMPORT_BATCH_MAX = 200;

export type LeadBaseStatsGroup = {
  source: string;
  band: string;
  total: number;
  validated: number;
  valid: number;
  dispatched: number;
};
export type LeadBasePilot = {
  key: string;
  name: string;
  goal: number;
  minNote: number;
  active: boolean;
  pracas: Array<{
    key: string;
    name: string;
    segments: Array<{ key: string; name: string; members: number }>;
  }>;
};
export type LeadBaseChip = {
  id: string;
  label: string;
  state: string;
  ratePerMin: number;
  ceilingPerMin: number;
  pausedUntil: string | null;
  lastError: string | null;
  lastErrorAt: string | null;
  checkedToday: number;
  checkedTotal: number;
};
export type LeadBaseStats = {
  groups: LeadBaseStatsGroup[];
  chips: LeadBaseChip[];
  /** Momento da última atualização de uma ficha na Base. */
  lastUpdatedAt?: string | null;
  /** Data da base do iFood (marca "teve iFood", base antiga: só vale com CNPJ ativo na Receita). */
  ifoodBaseDate?: string | null;
  /** Quem saiu da lista: pediu para sair, baixa na Receita ou número sem WhatsApp. */
  exits?: Array<{ reason: string; count: number }>;
  /** Órgão público, partido e associação política: guardados no funil Público/Licitação, fora do disparo. */
  publicFunnel?: number;
  pilots?: LeadBasePilot[];
  job: { alive: boolean; lastBeatAt: string | null; ratePerMin: number; waitingToCheck: number };
  observedAt: string;
};
export type LeadBaseImportResult = {
  received: number;
  inserted: number;
  merged: number;
  rejected: Record<string, number>;
};

function validBaseStats(data: unknown): data is LeadBaseStats {
  if (!data || typeof data !== "object") return false;
  const v = data as Record<string, unknown>;
  return (
    Array.isArray(v.groups) &&
    v.groups.length <= 60 &&
    Array.isArray(v.chips) &&
    v.chips.length <= 40 &&
    !!v.job &&
    typeof v.job === "object"
  );
}
function validBaseImport(data: unknown): data is LeadBaseImportResult {
  if (!data || typeof data !== "object") return false;
  const v = data as Record<string, unknown>;
  return (
    ["received", "inserted", "merged"].every((k) => typeof v[k] === "number") &&
    !!v.rejected &&
    typeof v.rejected === "object"
  );
}

type BaseCall = {
  empresaId: string;
  env?: NodeJS.ProcessEnv;
  fetchImpl?: typeof fetch;
  timeoutMs?: number;
};
const baseCall = (
  input: BaseCall,
  operation: string,
  extra?: Record<string, unknown>,
  filters: Record<string, string> = {},
) =>
  postToLeadDataNode({
    env: input.env ?? process.env,
    fetchImpl: input.fetchImpl ?? fetch,
    ms: Math.max(500, input.timeoutMs ?? 12_000),
    empresaId: input.empresaId,
    tenantId: input.empresaId,
    operation,
    filters,
    limit: null,
    extra,
  });

export type LeadBaseRegionRow = {
  key: string;
  contacts: number;
  validated: number;
  valid: number;
  averageScore: number;
  dispatched: number;
};
export type LeadBaseRegionBy = "ddd" | "cidade" | "praca" | "segmento";
export type LeadBaseRegions = { product: string; by: LeadBaseRegionBy; rows: LeadBaseRegionRow[] };
export type LeadBaseSegment = {
  key: string;
  name: string;
  cnaes: string[];
  order: number;
  /** Horário de envio: "8-10,14-16", sempre entre 8h e 20h. */
  schedule: string;
  active: boolean;
  /** Bônus da posição na prioridade da fila (máximo - (ordem - 1) x passo). */
  bonus?: number;
};
export type LeadBaseBonus = { maximum: number; step: number };
export type LeadBaseSegments = {
  product: string;
  segments: LeadBaseSegment[];
  bonus: LeadBaseBonus;
  publicFunnelPrefixes: string[];
};
export type LeadBaseRule = { type: string; key: string; weight: number };
export type LeadBaseTarget = { type: "ddd" | "cidade"; uf: string; key: string };
export type LeadBaseProduct = {
  key: string;
  name: string;
  channel: string;
  active: boolean;
  version: number;
};
export type LeadBaseConfig = {
  product: string;
  products: LeadBaseProduct[];
  rules: LeadBaseRule[];
  targets: LeadBaseTarget[];
};

const isArr = (v: unknown, max: number) => Array.isArray(v) && v.length <= max;

/** Produto x DDD ou cidade: contatos, validados, nota média e disparados (cache de 5 min no Cofre). */
export async function fetchLeadBaseRegions(
  input: BaseCall & { product: string; by: LeadBaseRegionBy },
): Promise<LeadBaseRegions> {
  const data = (await baseCall(input, "base.regions", undefined, {
    product: input.product,
    by: input.by,
  })) as LeadBaseRegions | null;
  if (!data || !isArr(data.rows, 60)) throw new Error("lead_data_invalid_response");
  return data;
}

/** Pesos de afinidade e alvos da fila diária de um produto. */
export async function fetchLeadBaseConfig(
  input: BaseCall & { product: string },
): Promise<LeadBaseConfig> {
  const data = (await baseCall(input, "base.config", undefined, {
    product: input.product,
  })) as LeadBaseConfig | null;
  if (!data || !isArr(data.rules, 200) || !isArr(data.targets, 50) || !isArr(data.products, 20))
    throw new Error("lead_data_invalid_response");
  return data;
}

/** Grava os pesos e os alvos de um produto (o Cofre valida cada regra de novo). */
export async function saveLeadBaseConfig(
  input: BaseCall & { product: string; rules: LeadBaseRule[]; targets: LeadBaseTarget[] },
): Promise<{ saved: boolean; rules: number; targets: number }> {
  const data = (await baseCall(
    input,
    "base.config_save",
    { rules: input.rules, targets: input.targets },
    { product: input.product },
  )) as { saved?: unknown; rules?: unknown; targets?: unknown } | null;
  if (!data || data.saved !== true) throw new Error("lead_data_invalid_response");
  return { saved: true, rules: Number(data.rules) || 0, targets: Number(data.targets) || 0 };
}

/** Painel da Base de Leads: por fonte e faixa, ritmo e saúde dos chips de checagem. Sem telefone. */
export async function fetchLeadBaseStats(input: BaseCall): Promise<LeadBaseStats> {
  const data = await baseCall(input, "base.stats");
  if (!validBaseStats(data)) throw new Error("lead_data_invalid_response");
  return data;
}

/** Um lote de planilha já mapeada (até 200 linhas). Só servidor: o telefone não volta ao navegador. */
export async function importLeadBaseRows(
  input: BaseCall & { rows: Array<Record<string, unknown>>; lote: string },
): Promise<LeadBaseImportResult> {
  if (input.rows.length > LEAD_BASE_IMPORT_BATCH_MAX) throw new Error("lead_base_batch_too_large");
  const data = await baseCall(input, "base.import", { rows: input.rows, lote: input.lote });
  if (!validBaseImport(data)) throw new Error("lead_data_invalid_response");
  return data;
}

/** Marca como entregues a uma campanha: o mesmo contato não volta à fila por 90 dias. */
export async function markLeadBaseOffered(
  input: BaseCall & { phones: string[] },
): Promise<{ marked: number }> {
  const data = (await baseCall(input, "base.offered", { phones: input.phones })) as {
    marked?: unknown;
  } | null;
  return { marked: typeof data?.marked === "number" ? data.marked : 0 };
}

/** Quem resolve a empresa e confere Diretoria para a Base de Leads (mesma regra do Lead Vault). */
export function resolveLeadBaseContext(
  request: Request,
  empresaId: string,
  options: { env?: NodeJS.ProcessEnv; fetchImpl?: typeof fetch } = {},
) {
  return createLeadDataRuntime(options).resolveContext!(request, empresaId);
}

/** Segmentos do produto (tabela editável do dono) e o bônus da posição na prioridade da fila. */
export async function fetchLeadBaseSegments(
  input: BaseCall & { product: string },
): Promise<LeadBaseSegments> {
  const data = (await baseCall(input, "base.segments", undefined, {
    product: input.product,
  })) as LeadBaseSegments | null;
  if (!data || !isArr(data.segments, 30) || !data.bonus || !isArr(data.publicFunnelPrefixes, 50))
    throw new Error("lead_data_invalid_response");
  return data;
}

/** Grava os segmentos (nome, CNAEs, ordem, horário) e o bônus da posição (o Cofre valida de novo). */
export async function saveLeadBaseSegments(
  input: BaseCall & { product: string; segments: LeadBaseSegment[]; bonus: LeadBaseBonus },
): Promise<{ saved: boolean; segments: number }> {
  const data = (await baseCall(
    input,
    "base.segments_save",
    { segments: input.segments, bonus: input.bonus },
    { product: input.product },
  )) as { saved?: unknown; segments?: unknown } | null;
  if (!data || data.saved !== true) throw new Error("lead_data_invalid_response");
  return { saved: true, segments: Number(data.segments) || 0 };
}
