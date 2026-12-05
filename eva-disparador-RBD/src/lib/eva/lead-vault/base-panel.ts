import { AFFINITY_PRODUCTS } from "./affinity-products";
import {
  fetchLeadBaseConfig,
  fetchLeadBaseRegions,
  fetchLeadBaseSegments,
  fetchLeadBaseStats,
  saveLeadBaseConfig,
  saveLeadBaseSegments,
  importLeadBaseRows,
  isLeadDataNodeRuntimeEnabled,
  LEAD_BASE_IMPORT_BATCH_MAX,
  resolveLeadBaseContext,
  type LeadBaseConfig,
  type LeadBaseBonus,
  type LeadBaseImportResult,
  type LeadBaseRegionBy,
  type LeadBaseRule,
  type LeadBaseSegment,
  type LeadBaseSegments,
  type LeadBaseStats,
  type LeadBaseTarget,
} from "./server-runtime";

/**
 * Base de Leads (cartão em Integrações): painel por fonte e faixa, e importador de planilha.
 * Só servidor. Só Diretoria (mesma conferência do Lead Vault: dono C-Level da empresa).
 * O navegador nunca recebe telefone: o painel traz contagens e o importador devolve contagens.
 * Nenhum LLM.
 */

const uuid = /^[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;

export class BasePanelError extends Error {
  constructor(
    readonly code: string,
    readonly status: number,
  ) {
    super(code);
  }
}

export type BaseFunnelRow = {
  origin: string;
  band: string;
  dispatched: number;
  replied: number;
  bought: number;
};
export type BasePanelData = {
  enabled: boolean;
  stats: LeadBaseStats | null;
  funnel: BaseFunnelRow[];
};

export type BaseImportRequest = {
  empresaId: string;
  lote: string;
  rows: Array<Record<string, unknown>>;
};

const IMPORT_KEYS = ["telefone", "cnpj", "nome", "cidade", "uf", "cnae", "ifood", "mei", "optout"];

export function parseBaseEmpresa(value: unknown): string | null {
  const v = value as Record<string, unknown> | null;
  return v && typeof v.empresaId === "string" && uuid.test(v.empresaId) ? v.empresaId : null;
}

/** Só as colunas conhecidas, texto curto: o que vier a mais do navegador é descartado. */
export function parseBaseImportRequest(value: unknown): BaseImportRequest | null {
  const empresaId = parseBaseEmpresa(value);
  const v = value as Record<string, unknown>;
  if (!empresaId || !Array.isArray(v.rows)) return null;
  if (v.rows.length < 1 || v.rows.length > LEAD_BASE_IMPORT_BATCH_MAX) return null;
  const rows: Array<Record<string, unknown>> = [];
  for (const raw of v.rows) {
    if (!raw || typeof raw !== "object" || Array.isArray(raw)) return null;
    const row: Record<string, unknown> = {};
    for (const key of IMPORT_KEYS) {
      const item = (raw as Record<string, unknown>)[key];
      if (item == null || item === "") continue;
      if (typeof item !== "string" && typeof item !== "number" && typeof item !== "boolean")
        return null;
      row[key] = String(item).slice(0, 160);
    }
    rows.push(row);
  }
  const lote = typeof v.lote === "string" ? v.lote.trim().slice(0, 80) : "";
  return { empresaId, lote: lote || "planilha", rows };
}

async function requireDirectorate(
  request: Request,
  empresaId: string,
  env: NodeJS.ProcessEnv,
  fetchImpl?: typeof fetch,
) {
  if (!isLeadDataNodeRuntimeEnabled(env)) throw new BasePanelError("not_enabled", 503);
  const context = await resolveLeadBaseContext(request, empresaId, { env, fetchImpl });
  if (!context) throw new BasePanelError("forbidden", 403);
}

/** Painel: estado do Cofre mais o funil que só a Eva sabe (responderam, compraram). */
export async function loadBasePanel(
  request: Request,
  empresaId: string,
  deps: { env?: NodeJS.ProcessEnv; fetchImpl?: typeof fetch } = {},
): Promise<BasePanelData> {
  const env = deps.env ?? process.env;
  const fetchImpl = deps.fetchImpl ?? fetch;
  if (!isLeadDataNodeRuntimeEnabled(env)) return { enabled: false, stats: null, funnel: [] };
  await requireDirectorate(request, empresaId, env, fetchImpl);
  let stats: LeadBaseStats;
  try {
    stats = await fetchLeadBaseStats({ empresaId, env, fetchImpl });
  } catch {
    throw new BasePanelError("lead_data_unavailable", 503);
  }
  return { enabled: true, stats, funnel: await loadFunnel(request, empresaId, env, fetchImpl) };
}

async function loadFunnel(
  request: Request,
  empresaId: string,
  env: NodeJS.ProcessEnv,
  fetchImpl: typeof fetch,
): Promise<BaseFunnelRow[]> {
  const authorization = request.headers.get("authorization")?.trim() ?? "";
  const base = env.SUPABASE_URL?.trim().replace(/\/+$/, "");
  const key =
    env.SUPABASE_PUBLISHABLE_KEY?.trim() ||
    env.SUPABASE_ANON_KEY?.trim() ||
    env.VITE_SUPABASE_PUBLISHABLE_KEY?.trim();
  if (!authorization.startsWith("Bearer ") || !base || !key) return [];
  try {
    const response = await fetchImpl(`${base}/rest/v1/rpc/eva_base_leads_funnel`, {
      method: "POST",
      headers: { apikey: key, Authorization: authorization, "content-type": "application/json" },
      body: JSON.stringify({ p_empresa_id: empresaId }),
    });
    if (!response.ok) return [];
    const body = (await response.json().catch(() => null)) as unknown;
    if (!Array.isArray(body)) return [];
    return body.slice(0, 60).map((row: Record<string, unknown>) => ({
      origin: String(row.origin ?? ""),
      band: String(row.band ?? ""),
      dispatched: Number(row.dispatched) || 0,
      replied: Number(row.replied) || 0,
      bought: Number(row.bought) || 0,
    }));
  } catch {
    return [];
  }
}

/** Um lote de planilha (até 200 linhas) já mapeada pelo navegador. */
export async function importBaseBatch(
  request: Request,
  input: BaseImportRequest,
  deps: { env?: NodeJS.ProcessEnv; fetchImpl?: typeof fetch } = {},
): Promise<LeadBaseImportResult> {
  const env = deps.env ?? process.env;
  await requireDirectorate(request, input.empresaId, env, deps.fetchImpl);
  try {
    return await importLeadBaseRows({
      empresaId: input.empresaId,
      rows: input.rows,
      lote: input.lote,
      env,
      fetchImpl: deps.fetchImpl,
      timeoutMs: 20_000,
    });
  } catch {
    throw new BasePanelError("lead_data_unavailable", 503);
  }
}

// ------------------------------------------------------------------ afinidade, alvos e regiões

export type BaseRegionRow = {
  key: string;
  contacts: number;
  validated: number;
  valid: number;
  averageScore: number;
  dispatched: number;
  replied: number;
  bought: number;
};

const REGION_BY: LeadBaseRegionBy[] = ["ddd", "cidade", "praca", "segmento"];

function parseProduct(value: unknown): string | null {
  const key = typeof value === "string" ? value.trim().toLowerCase() : "";
  return AFFINITY_PRODUCTS.includes(key) ? key : null;
}

export function parseBaseRegionsRequest(
  value: unknown,
): { empresaId: string; product: string; by: LeadBaseRegionBy } | null {
  const empresaId = parseBaseEmpresa(value);
  const v = value as Record<string, unknown>;
  const product = parseProduct(v?.product);
  const by = REGION_BY.find((item) => item === v?.by) ?? null;
  return empresaId && product && by ? { empresaId, product, by } : null;
}

export function parseBaseConfigRequest(
  value: unknown,
): { empresaId: string; product: string } | null {
  const empresaId = parseBaseEmpresa(value);
  const product = parseProduct((value as Record<string, unknown>)?.product);
  return empresaId && product ? { empresaId, product } : null;
}

export function parseBaseSaveConfigRequest(value: unknown): {
  empresaId: string;
  product: string;
  rules: LeadBaseRule[];
  targets: LeadBaseTarget[];
} | null {
  const base = parseBaseConfigRequest(value);
  const v = value as Record<string, unknown>;
  if (!base || !Array.isArray(v.rules) || v.rules.length > 200) return null;
  if (!Array.isArray(v.targets) || v.targets.length > 50) return null;
  const rules: LeadBaseRule[] = [];
  for (const raw of v.rules as Array<Record<string, unknown>>) {
    const weight = Number(raw?.weight);
    if (typeof raw?.type !== "string" || typeof raw?.key !== "string" || !Number.isInteger(weight))
      return null;
    rules.push({ type: raw.type, key: raw.key.slice(0, 20), weight });
  }
  const targets: LeadBaseTarget[] = [];
  for (const raw of v.targets as Array<Record<string, unknown>>) {
    if ((raw?.type !== "ddd" && raw?.type !== "cidade") || typeof raw?.key !== "string")
      return null;
    targets.push({
      type: raw.type,
      uf: typeof raw.uf === "string" ? raw.uf.slice(0, 2) : "",
      key: raw.key.slice(0, 80),
    });
  }
  return { ...base, rules, targets };
}

/** Produto x DDD ou cidade, com o que só a Eva sabe (responderam e compraram). */
export async function loadBaseRegions(
  request: Request,
  input: { empresaId: string; product: string; by: LeadBaseRegionBy },
  deps: { env?: NodeJS.ProcessEnv; fetchImpl?: typeof fetch } = {},
): Promise<{ product: string; by: LeadBaseRegionBy; rows: BaseRegionRow[] }> {
  const env = deps.env ?? process.env;
  const fetchImpl = deps.fetchImpl ?? fetch;
  await requireDirectorate(request, input.empresaId, env, fetchImpl);
  let regions;
  try {
    regions = await fetchLeadBaseRegions({ ...input, env, fetchImpl });
  } catch {
    throw new BasePanelError("lead_data_unavailable", 503);
  }
  const funnel = await loadRegionFunnel(request, input, env, fetchImpl);
  return {
    product: input.product,
    by: input.by,
    rows: regions.rows.map((row) => {
      const eva = funnel.get(row.key);
      return { ...row, replied: eva?.replied ?? 0, bought: eva?.bought ?? 0 };
    }),
  };
}

async function loadRegionFunnel(
  request: Request,
  input: { empresaId: string; product: string; by: LeadBaseRegionBy },
  env: NodeJS.ProcessEnv,
  fetchImpl: typeof fetch,
): Promise<Map<string, { dispatched: number; replied: number; bought: number }>> {
  const out = new Map<string, { dispatched: number; replied: number; bought: number }>();
  const authorization = request.headers.get("authorization")?.trim() ?? "";
  const base = env.SUPABASE_URL?.trim().replace(/\/+$/, "");
  const key =
    env.SUPABASE_PUBLISHABLE_KEY?.trim() ||
    env.SUPABASE_ANON_KEY?.trim() ||
    env.VITE_SUPABASE_PUBLISHABLE_KEY?.trim();
  if (!authorization.startsWith("Bearer ") || !base || !key) return out;
  try {
    const response = await fetchImpl(`${base}/rest/v1/rpc/eva_base_leads_funnel_region`, {
      method: "POST",
      headers: { apikey: key, Authorization: authorization, "content-type": "application/json" },
      body: JSON.stringify({
        p_empresa_id: input.empresaId,
        p_product: input.product,
        p_by: input.by,
      }),
    });
    if (!response.ok) return out;
    const body = (await response.json().catch(() => null)) as unknown;
    if (!Array.isArray(body)) return out;
    for (const row of body.slice(0, 60) as Array<Record<string, unknown>>) {
      out.set(String(row.region ?? ""), {
        dispatched: Number(row.dispatched) || 0,
        replied: Number(row.replied) || 0,
        bought: Number(row.bought) || 0,
      });
    }
  } catch {
    return out;
  }
  return out;
}

export async function loadBaseConfig(
  request: Request,
  input: { empresaId: string; product: string },
  deps: { env?: NodeJS.ProcessEnv; fetchImpl?: typeof fetch } = {},
): Promise<LeadBaseConfig> {
  const env = deps.env ?? process.env;
  await requireDirectorate(request, input.empresaId, env, deps.fetchImpl);
  try {
    return await fetchLeadBaseConfig({ ...input, env, fetchImpl: deps.fetchImpl });
  } catch {
    throw new BasePanelError("lead_data_unavailable", 503);
  }
}

export async function saveBaseConfig(
  request: Request,
  input: { empresaId: string; product: string; rules: LeadBaseRule[]; targets: LeadBaseTarget[] },
  deps: { env?: NodeJS.ProcessEnv; fetchImpl?: typeof fetch } = {},
): Promise<{ saved: boolean; rules: number; targets: number }> {
  const env = deps.env ?? process.env;
  await requireDirectorate(request, input.empresaId, env, deps.fetchImpl);
  try {
    return await saveLeadBaseConfig({ ...input, env, fetchImpl: deps.fetchImpl });
  } catch (error) {
    // O Cofre recusa regra ou alvo fora do padrão: a tela mostra a mensagem de dados inválidos.
    if (error instanceof Error && /invalid_(rules|targets)|invalid_request/.test(error.message))
      throw new BasePanelError("invalid_request", 400);
    throw new BasePanelError("lead_data_unavailable", 503);
  }
}

// ------------------------------------------------------------------ segmentos (tabela editável do dono)

export function parseBaseSegmentsRequest(value: unknown) {
  return parseBaseConfigRequest(value);
}

/** Segmentos e bônus vindos da tela; o Cofre valida cada um de novo (nome, CNAE, ordem e horário). */
export function parseBaseSaveSegmentsRequest(value: unknown): {
  empresaId: string;
  product: string;
  segments: LeadBaseSegment[];
  bonus: LeadBaseBonus;
} | null {
  const base = parseBaseConfigRequest(value);
  const v = value as Record<string, unknown>;
  if (!base || !Array.isArray(v.segments) || v.segments.length < 1 || v.segments.length > 30)
    return null;
  const bonus = v.bonus as Record<string, unknown> | null;
  const maximum = Number(bonus?.maximum);
  const step = Number(bonus?.step);
  if (!Number.isInteger(maximum) || !Number.isInteger(step)) return null;
  const segments: LeadBaseSegment[] = [];
  for (const raw of v.segments as Array<Record<string, unknown>>) {
    const order = Number(raw?.order);
    if (
      typeof raw?.key !== "string" ||
      typeof raw?.name !== "string" ||
      typeof raw?.schedule !== "string" ||
      !Array.isArray(raw?.cnaes) ||
      raw.cnaes.length > 30 ||
      !Number.isInteger(order)
    )
      return null;
    segments.push({
      key: raw.key.slice(0, 40),
      name: raw.name.slice(0, 60),
      cnaes: raw.cnaes.map((c) => String(c).slice(0, 12)),
      order,
      schedule: raw.schedule.slice(0, 40),
      active: raw.active !== false,
    });
  }
  return { ...base, segments, bonus: { maximum, step } };
}

export async function loadBaseSegments(
  request: Request,
  input: { empresaId: string; product: string },
  deps: { env?: NodeJS.ProcessEnv; fetchImpl?: typeof fetch } = {},
): Promise<LeadBaseSegments> {
  const env = deps.env ?? process.env;
  await requireDirectorate(request, input.empresaId, env, deps.fetchImpl);
  try {
    return await fetchLeadBaseSegments({ ...input, env, fetchImpl: deps.fetchImpl });
  } catch {
    throw new BasePanelError("lead_data_unavailable", 503);
  }
}

export async function saveBaseSegments(
  request: Request,
  input: { empresaId: string; product: string; segments: LeadBaseSegment[]; bonus: LeadBaseBonus },
  deps: { env?: NodeJS.ProcessEnv; fetchImpl?: typeof fetch } = {},
): Promise<{ saved: boolean; segments: number }> {
  const env = deps.env ?? process.env;
  await requireDirectorate(request, input.empresaId, env, deps.fetchImpl);
  try {
    return await saveLeadBaseSegments({ ...input, env, fetchImpl: deps.fetchImpl });
  } catch {
    throw new BasePanelError("lead_data_unavailable", 503);
  }
}
