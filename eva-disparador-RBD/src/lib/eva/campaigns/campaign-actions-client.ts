import { supabase } from "@/integrations/supabase/client";
import { evaRpc } from "@/integrations/supabase/rpc";
import type { CampaignKind, CampaignRow } from "./campaign-home";
import type { ParsedContact } from "./campaign-wizard";

/**
 * Leituras e ações da tela Campanhas. Tudo passa pelo banco (RLS e RPCs com as
 * travas de opt-out, supressão e limite por chip); o navegador nunca envia
 * mensagem. Iniciar continua sendo só eva_campaign_launch (campaign-launch-client).
 */

type RpcResult = { data: unknown; error: { message?: string; code?: string } | null };
/** O pedaço do construtor de consultas que esta tela usa (tabelas e colunas novas não estão nos tipos gerados). */
export interface LooseQuery extends PromiseLike<RpcResult> {
  select(columns: string): LooseQuery;
  eq(column: string, value: unknown): LooseQuery;
  is(column: string, value: null): LooseQuery;
  order(column: string, options: { ascending: boolean }): LooseQuery;
  limit(count: number): LooseQuery;
  insert(rows: unknown): LooseQuery;
  update(values: Record<string, unknown>): LooseQuery;
  single(): LooseQuery;
  maybeSingle(): LooseQuery;
}
type Loose = {
  rpc: (fn: string, args: Record<string, unknown>) => PromiseLike<RpcResult>;
  from: (table: string) => LooseQuery;
};
export const looseDb = supabase as unknown as Loose;

type BlastListRow = {
  id: string;
  name: string;
  status: string;
  scheduled_at: string | null;
  created_at: string;
  total_contacts: number | null;
  error_message: string | null;
  agents: { name: string | null } | null;
};
type EmailListRow = {
  id: string;
  name: string;
  status: string;
  scheduled_at: string | null;
  created_at: string;
};
type One<T> = T | T[] | null | undefined;
const one = <T>(value: One<T>): T | null =>
  Array.isArray(value) ? (value[0] ?? null) : (value ?? null);
type AgentRow = {
  id: string;
  name: string | null;
  pipelines: One<{ product_key: string | null; name: string | null }>;
  agent_config: One<{
    first_prospecting_message: string | null;
    prospecting_messages: unknown;
    agent_persona_name: string | null;
    company_name: string | null;
  }>;
  agent_devices: Array<{
    lifecycle: string;
    daily_limit: number | null;
    devices: One<{ id: string; name: string | null; status: string }>;
  }> | null;
};
const db = looseDb;

function fail(error: { message?: string; code?: string } | null): never {
  const err = new Error(error?.message ?? "unknown");
  (err as Error & { code?: string }).code = error?.code;
  throw err;
}

export type CampaignMetricRow = {
  campaign_id: string;
  sent: number | string | null;
  replies: number | string | null;
  closed_customers: number | string | null;
};

export type CampaignListItem = CampaignRow & { agentName: string | null };

const missingColumn = (error: { message?: string; code?: string } | null) =>
  Boolean(error && (error.code === "42703" || /archived_at/.test(error.message ?? "")));

/**
 * Campanhas da empresa não arquivadas e que não são de teste. Se o banco ainda não tiver a
 * coluna de arquivo (tela publicada antes da migration), lista sem o filtro.
 */
export async function fetchCampaignList(empresaId: string): Promise<{
  items: CampaignListItem[];
  metrics: Map<string, CampaignMetricRow>;
}> {
  const blastColumns =
    "id, name, status, scheduled_at, created_at, total_contacts, error_message, agents(name)";
  const emailColumns = "id, name, status, scheduled_at, created_at";
  const blastQuery = (filtered: boolean) => {
    let query = db.from("blast_campaigns").select(blastColumns).eq("empresa_id", empresaId);
    if (filtered) query = query.is("archived_at", null).eq("is_test", false);
    return query.order("created_at", { ascending: false }).limit(200);
  };
  const emailQuery = (filtered: boolean) => {
    let query = db.from("email_campaigns").select(emailColumns).eq("empresa_id", empresaId);
    if (filtered) query = query.is("archived_at", null);
    return query.order("created_at", { ascending: false }).limit(50);
  };

  let [blasts, emails] = await Promise.all([blastQuery(true), emailQuery(true)]);
  if (missingColumn(blasts.error)) blasts = await blastQuery(false);
  if (missingColumn(emails.error)) emails = await emailQuery(false);
  if (blasts.error) fail(blasts.error);

  const items: CampaignListItem[] = [
    ...((blasts.data ?? []) as BlastListRow[]).map((row) => ({
      id: row.id,
      kind: "whatsapp" as const,
      name: row.name,
      status: String(row.status),
      scheduledAt: row.scheduled_at,
      createdAt: row.created_at,
      totalContacts: Number(row.total_contacts ?? 0),
      errorMessage: row.error_message,
      agentName: row.agents?.name ?? null,
    })),
    ...(emails.error ? [] : ((emails.data ?? []) as EmailListRow[])).map((row) => ({
      id: row.id,
      kind: "email" as const,
      name: row.name,
      status: String(row.status),
      scheduledAt: row.scheduled_at,
      createdAt: row.created_at,
      totalContacts: 0,
      agentName: null,
    })),
  ];

  const metrics = new Map<string, CampaignMetricRow>();
  const ids = items.filter((item) => item.kind === "whatsapp").map((item) => item.id);
  if (ids.length) {
    const { data, error } = await evaRpc("eva_blast_campaign_metrics", { p_campaign_ids: ids });
    if (!error)
      for (const row of (data ?? []) as CampaignMetricRow[]) metrics.set(row.campaign_id, row);
  }
  return { items, metrics };
}

export async function archiveCampaign(input: {
  campaignId: string;
  kind: CampaignKind;
  reason: string;
}): Promise<{ replayed: boolean }> {
  const { data, error } = await evaRpc("eva_campaign_archive", {
    p_campaign_id: input.campaignId,
    p_kind: input.kind,
    p_reason: input.reason.trim(),
  });
  if (error) fail(error);
  return { replayed: Boolean((data as { replayed?: boolean } | null)?.replayed) };
}

export async function setCampaignPace(input: {
  campaignId: string;
  intervalSeconds: number;
  windowStart: string;
  windowEnd: string;
  weekdays: number[];
  reason: string;
}): Promise<void> {
  const { error } = await evaRpc("eva_campaign_set_pace", {
    p_campaign_id: input.campaignId,
    p_interval_seconds: input.intervalSeconds,
    p_window_start: input.windowStart,
    p_window_end: input.windowEnd,
    p_weekdays: input.weekdays,
    p_reason: input.reason.trim(),
  });
  if (error) fail(error);
}

export type AudienceSummary = {
  total: number;
  pending: number;
  blocked: number;
  ready: number;
  sent: number;
  replied: number;
};

export async function fetchAudienceSummary(campaignId: string): Promise<AudienceSummary> {
  const { data, error } = await evaRpc("eva_campaign_audience_summary", {
    p_campaign_id: campaignId,
  });
  if (error) fail(error);
  return data as AudienceSummary;
}

export async function pauseCampaign(campaignId: string): Promise<void> {
  const { error } = await evaRpc("control_blast_campaign", {
    p_campaign_id: campaignId,
    p_action: "pause",
  });
  if (error) fail(error);
}

export type ProductAgent = {
  agentId: string;
  agentName: string;
  productKey: string | null;
  productName: string | null;
  personaName: string | null;
  companyName: string | null;
  messages: string[];
  chips: Array<{
    deviceId: string;
    name: string | null;
    connected: boolean;
    dailyLimit: number;
  }>;
};

/** Os produtos que têm atendente de prospecção ativo, com mensagem e números. */
export async function fetchProductAgents(empresaId: string): Promise<ProductAgent[]> {
  const { data, error } = await db
    .from("agents")
    .select(
      "id, name, status, pipelines:crm_pipeline_id(product_key, name), agent_config(first_prospecting_message, prospecting_messages, agent_persona_name, company_name), agent_devices(lifecycle, daily_limit, devices(id, name, status))",
    )
    .eq("type", "prospecting")
    .eq("status", "active")
    .eq("empresa_id", empresaId);
  if (error) fail(error);
  return ((data ?? []) as AgentRow[]).map((agent) => {
    const pipeline = one(agent.pipelines);
    const config = one(agent.agent_config);
    const list = Array.isArray(config?.prospecting_messages)
      ? (config.prospecting_messages as unknown[]).filter(
          (message): message is string => typeof message === "string" && message.trim() !== "",
        )
      : [];
    const messages = list.length
      ? list
      : config?.first_prospecting_message
        ? [String(config.first_prospecting_message)]
        : [];
    const chips = (agent.agent_devices ?? [])
      .filter((binding) => binding.lifecycle === "active")
      .map((binding) => {
        const device = one(binding.devices);
        return device
          ? {
              deviceId: String(device.id),
              name: device.name ?? null,
              connected: device.status === "connected",
              dailyLimit: Number(binding.daily_limit ?? 200) || 200,
            }
          : null;
      })
      .filter(Boolean) as ProductAgent["chips"];
    return {
      agentId: String(agent.id),
      agentName: String(agent.name ?? "Atendente"),
      productKey: pipeline?.product_key ?? null,
      productName: pipeline?.name ?? null,
      personaName: config?.agent_persona_name ?? null,
      companyName: config?.company_name ?? null,
      messages,
      chips,
    };
  });
}

/** Salva as variações da mensagem no atendente (valem para as próximas campanhas dele). */
export async function saveAgentMessages(agentId: string, messages: string[]): Promise<void> {
  const { data, error } = await db
    .from("agent_config")
    .update({ prospecting_messages: messages, first_prospecting_message: messages[0] ?? null })
    .eq("agent_id", agentId)
    .select("agent_id");
  if (error) fail(error);
  assertAgentConfigSaved(data);
}

export const AGENT_CONFIG_NOT_SAVED_MESSAGE =
  "Não foi salvo: seu usuário não pode editar este atendente. Peça ao criador do atendente ou a um admin da empresa.";

/**
 * O UPDATE barrado pelo RLS não dá erro: altera 0 linhas. Sem esta checagem a
 * tela mostraria "salvo" com a mensagem antiga ainda valendo no disparo.
 */
export function assertAgentConfigSaved(rows: unknown): void {
  if (!Array.isArray(rows) || rows.length === 0) {
    const err = new Error(AGENT_CONFIG_NOT_SAVED_MESSAGE);
    (err as Error & { code?: string }).code = "agent_config_not_saved";
    throw err;
  }
}

/**
 * Cria a campanha em rascunho com a lista enviada. Não inicia nada: o início é
 * só pelo eva_campaign_launch, que refaz as travas no banco.
 */
export async function createDraftCampaign(input: {
  userId: string;
  empresaId: string;
  agentId: string;
  name: string;
  productKey: string | null;
  contacts: ParsedContact[];
  intervalSeconds: number;
  windowStart: string;
  windowEnd: string;
  weekdays: number[];
  scheduledAt: string | null;
  deviceId: string | null;
}): Promise<string> {
  const { data: created, error } = await db
    .from("blast_campaigns")
    .insert({
      agent_id: input.agentId,
      user_id: input.userId,
      empresa_id: input.empresaId,
      name: input.name.trim(),
      total_contacts: input.contacts.length,
      batch_size: 10,
      interval_seconds: input.intervalSeconds,
      send_window_start: input.windowStart,
      send_window_end: input.windowEnd,
      send_weekdays: input.weekdays,
      send_timezone: "America/Sao_Paulo",
      device_id: input.deviceId,
      source_type: "upload",
      ...(input.scheduledAt ? { scheduled_at: input.scheduledAt } : {}),
    })
    .select("id")
    .single();
  const campaign = created as { id: string } | null;
  if (error || !campaign) fail(error);
  const rows = input.contacts.map((contact) => ({
    campaign_id: campaign.id,
    phone: contact.formatted,
    name: contact.name || null,
    custom_vars: contact.customVars ?? null,
    source_system: "manual_campaign_upload",
  }));
  for (let index = 0; index < rows.length; index += 500) {
    const { error: contactsError } = await db
      .from("blast_contacts")
      .insert(rows.slice(index, index + 500));
    if (contactsError) {
      // A lista não entrou inteira: o rascunho sai da tela (arquivado, nada apagado).
      await archiveCampaign({
        campaignId: campaign.id,
        kind: "whatsapp",
        reason: "Lista não foi salva por inteiro no assistente",
      }).catch(() => undefined);
      fail(contactsError);
    }
  }
  return String(campaign.id);
}
