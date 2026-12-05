import { evaRpc, rawRpc } from "@/integrations/supabase/rpc";

/**
 * Grupo de chips da EVA (eva_grupo_de_chips_20261021): todo chip da empresa entra no grupo,
 * com etapa (aquecimento -> rampa -> ativo -> quarentena -> aposentado) e cota diária por tipo
 * de mensagem (OTP, respostas, disparo). Leitura e escrita só pelas RPCs do banco; o navegador
 * nunca manda mensagem.
 */
export type ChipPoolStage = "aquecimento" | "rampa" | "ativo" | "quarentena" | "aposentado";
export type ChipPoolKind = "otp" | "reply" | "blast";

export type ChipPoolSettings = {
  dailyLimit: number;
  rampDailyLimit: number;
  otpPct: number;
  replyMinPct: number;
  blastMaxPct: number;
  otpSpillHour: number;
  otpEnabled: boolean;
  replyEnabled: boolean;
  blastEnabled: boolean;
};

export type ChipPoolCapacity = {
  inPool: boolean;
  stage?: ChipPoolStage;
  limit?: number;
  connected?: boolean;
  used?: Record<ChipPoolKind | "total", number>;
  remaining?: Record<ChipPoolKind, number>;
};

export type ChipPoolChip = {
  deviceId: string;
  name: string | null;
  phoneNumber: string | null;
  status: string | null;
  capacity: ChipPoolCapacity;
};

export type ChipPoolOverview = {
  empresaId: string;
  enabled: boolean;
  ownerCanManage: boolean;
  settings: ChipPoolSettings;
  chips: ChipPoolChip[];
};

export const CHIP_POOL_STAGE_LABELS: Record<ChipPoolStage, string> = {
  aquecimento: "Aquecimento",
  rampa: "Rampa",
  ativo: "Ativo",
  quarentena: "Quarentena",
  aposentado: "Aposentado",
};

export const CHIP_POOL_STAGE_TONE: Record<
  ChipPoolStage,
  "neutral" | "warning" | "success" | "danger"
> = {
  aquecimento: "neutral",
  rampa: "warning",
  ativo: "success",
  quarentena: "danger",
  aposentado: "neutral",
};

/** Etapas para as quais o chip pode ir a partir da etapa atual (a mesma regra do banco). */
export function nextChipPoolStages(from: ChipPoolStage): ChipPoolStage[] {
  switch (from) {
    case "aquecimento":
      return ["rampa", "quarentena", "aposentado"];
    case "rampa":
      return ["ativo", "quarentena", "aposentado"];
    case "ativo":
      return ["rampa", "quarentena", "aposentado"];
    case "quarentena":
      return ["rampa", "ativo", "aposentado"];
    default:
      return [];
  }
}

/** Confere a divisão da cota antes de mandar para o banco. Devolve a mensagem do erro. */
export function validateChipPoolSettings(settings: ChipPoolSettings): string | null {
  const whole = [settings.dailyLimit, settings.rampDailyLimit, settings.otpSpillHour];
  if (whole.some((value) => !Number.isInteger(value))) return "Use números inteiros.";
  if (settings.dailyLimit < 1 || settings.rampDailyLimit < 1) {
    return "A cota diária precisa ser de pelo menos 1 mensagem.";
  }
  const pct = [settings.otpPct, settings.replyMinPct, settings.blastMaxPct];
  if (pct.some((value) => !Number.isInteger(value) || value < 0 || value > 100)) {
    return "As porcentagens vão de 0 a 100.";
  }
  if (settings.otpPct + settings.replyMinPct > 100) {
    return "OTP + piso de respostas passa de 100%.";
  }
  if (settings.otpPct + settings.blastMaxPct > 100) return "OTP + disparo passa de 100%.";
  if (settings.replyMinPct + settings.blastMaxPct > 100) {
    return "Piso de respostas + disparo passa de 100%.";
  }
  if (settings.otpSpillHour < 0 || settings.otpSpillHour > 24) return "A hora vai de 0 a 24.";
  return null;
}

function rpcError(error: unknown): Error {
  const message = (error as { message?: string } | null)?.message ?? "";
  if (
    message.includes("Chip pool access denied") ||
    message.includes("Chip router access denied") ||
    message.includes("Customer type agents access denied")
  ) {
    return new Error("Você não tem acesso ao grupo de chips desta empresa.");
  }
  if (/restricted to the active \S+ owner/.test(message)) {
    return new Error("Só o dono (Diretoria no EVA Flow) altera o grupo de chips.");
  }
  if (message.includes("chip_pool_stage_transition_invalid")) {
    return new Error("Essa troca de etapa não é permitida.");
  }
  if (message.includes("chip_pool_stage_retired")) {
    return new Error("Chip aposentado não volta a trabalhar.");
  }
  if (message.includes("sales_chip_pool_sync_disabled")) {
    return new Error(
      "Chips compartilhados entre os agentes de venda estão desligados nesta empresa.",
    );
  }
  if (message.includes("whatsapp_scope_admin_c_level_required")) {
    return new Error("Só a Diretoria autoriza as respostas.");
  }
  if (message.includes("whatsapp_campaign_reply_no_eligible_device")) {
    return new Error(
      "Nenhum chip da campanha pode receber a autorização (conectado, da empresa, até 1.000 contatos).",
    );
  }
  if (message.includes("whatsapp_campaign_reply_effect_disabled")) {
    return new Error("A resposta da IA pelo WhatsApp está desligada nesta empresa.");
  }
  if (
    message.includes("whatsapp_campaign_reply_invalid") ||
    message.includes("sales_chip_pool_sync_invalid_request")
  ) {
    return new Error("Pedido inválido: confira prazo (até 7 dias), tentativas e motivo.");
  }
  if (message.includes("chip_pool_reason_required")) {
    return new Error("Escreva o motivo (fica no histórico).");
  }
  if (message.includes("chip_router_agent_invalid")) {
    return new Error("Escolha um agente receptivo ativo desta empresa.");
  }
  if (message.includes("chip_router_continuity_message_invalid")) {
    return new Error("A mensagem de continuidade precisa ter de 1 a 500 caracteres.");
  }
  if (message.includes("customer_type_agent_invalid")) {
    return new Error("Cada tipo precisa de um agente receptivo ativo desta empresa.");
  }
  if (
    message.includes("chip_router_reason_required") ||
    message.includes("customer_type_reason_required")
  ) {
    return new Error("Escreva o motivo (fica no histórico).");
  }
  return new Error(message || "Não foi possível falar com o grupo de chips.");
}

export async function fetchChipPoolOverview(empresaId: string): Promise<ChipPoolOverview> {
  const { data, error } = await evaRpc("eva_chip_pool_overview", {
    p_empresa_id: empresaId,
  });
  if (error) throw rpcError(error);
  return data as ChipPoolOverview;
}

export async function configureChipPool(
  empresaId: string,
  settings: Partial<ChipPoolSettings>,
  reason: string,
): Promise<ChipPoolOverview> {
  const { data, error } = await evaRpc("eva_chip_pool_configure", {
    p_empresa_id: empresaId,
    p_settings: settings,
    p_reason: reason,
  });
  if (error) throw rpcError(error);
  return data as ChipPoolOverview;
}

export async function setChipPoolStage(input: {
  empresaId: string;
  deviceId: string;
  stage: ChipPoolStage;
  dailyLimitOverride: number | null;
  reason: string;
}) {
  const { data, error } = await evaRpc("eva_chip_pool_set_stage", {
    p_empresa_id: input.empresaId,
    p_device_id: input.deviceId,
    p_stage: input.stage,
    p_daily_limit_override: input.dailyLimitOverride,
    p_reason: input.reason,
  });
  if (error) throw rpcError(error);
  return data as ChipPoolCapacity;
}

/** Roteador de chips (eva_roteador_de_chips_20261021): agente da EVA e mensagem de continuidade. */
export type ChipRouterAgent = { id: string; name: string; type: string | null };
export type ChipRouterOverview = {
  empresaId: string;
  enabled: boolean;
  ownerCanManage: boolean;
  defaultAgentId: string | null;
  continuityMessage: string;
  agents: ChipRouterAgent[];
};

export async function fetchChipRouterOverview(empresaId: string): Promise<ChipRouterOverview> {
  const { data, error } = await evaRpc("eva_chip_router_overview", {
    p_empresa_id: empresaId,
  });
  if (error) throw rpcError(error);
  return data as ChipRouterOverview;
}

export async function configureChipRouter(input: {
  empresaId: string;
  defaultAgentId: string | null;
  continuityMessage: string;
  reason: string;
}): Promise<ChipRouterOverview> {
  const { data, error } = await evaRpc("eva_chip_router_configure", {
    p_empresa_id: input.empresaId,
    p_default_agent_id: input.defaultAgentId,
    p_continuity_message: input.continuityMessage,
    p_reason: input.reason,
  });
  if (error) throw rpcError(error);
  return data as ChipRouterOverview;
}

/** Agente por tipo de cliente (eva_agente_por_tipo_de_cliente_20261021). */
export type CustomerType = "novo" | "cadastrado" | "cliente_ativo" | "ex_cliente";
export const CUSTOMER_TYPES: CustomerType[] = ["novo", "cadastrado", "cliente_ativo", "ex_cliente"];
export const CUSTOMER_TYPE_LABELS: Record<CustomerType, string> = {
  novo: "Cliente novo",
  cadastrado: "Cadastrado sem compra",
  cliente_ativo: "Cliente ativo (venda continuada e suporte)",
  ex_cliente: "Ex-cliente",
};

export type CustomerTypeAgentsOverview = {
  empresaId: string;
  enabled: boolean;
  ownerCanManage: boolean;
  agents: Partial<Record<CustomerType, string>>;
  counts: Partial<Record<CustomerType, number>>;
};

export function isCustomerType(value: unknown): value is CustomerType {
  return typeof value === "string" && (CUSTOMER_TYPES as string[]).includes(value);
}

/** O que mudou entre o salvo e o formulário: agente novo, ou null para tirar o agente. */
export function customerTypeAgentsPatch(
  saved: Partial<Record<CustomerType, string>>,
  form: Partial<Record<CustomerType, string>>,
): Partial<Record<CustomerType, string | null>> {
  const patch: Partial<Record<CustomerType, string | null>> = {};
  for (const type of CUSTOMER_TYPES) {
    const before = saved[type] ?? null;
    const after = form[type] ?? null;
    if (before !== after) patch[type] = after;
  }
  return patch;
}

export async function fetchCustomerTypeAgents(
  empresaId: string,
): Promise<CustomerTypeAgentsOverview> {
  const { data, error } = await evaRpc("eva_customer_type_agents_overview", {
    p_empresa_id: empresaId,
  });
  if (error) throw rpcError(error);
  return data as CustomerTypeAgentsOverview;
}

export async function configureCustomerTypeAgents(
  empresaId: string,
  agents: Partial<Record<CustomerType, string | null>>,
  reason: string,
): Promise<CustomerTypeAgentsOverview> {
  const { data, error } = await evaRpc("eva_customer_type_agents_configure", {
    p_empresa_id: empresaId,
    p_agents: agents,
    p_reason: reason,
  });
  if (error) throw rpcError(error);
  return data as CustomerTypeAgentsOverview;
}

/**
 * Chips compartilhados entre os agentes de venda (eva_chips_venda_compartilhados_20261118).
 * Liga os chips ativos do grupo da empresa a todos os agentes de venda. Só C-Level; com a flag
 * desligada o banco recusa. Só acrescenta vínculos.
 */
export type SalesChipPoolSyncResult = {
  commandId: string;
  agents: string[];
  chips: string[];
  skippedChips: { deviceId: string; reason: "otp" | "receptive_only" }[];
  added: { agentId: string; deviceId: string }[];
  addedCount: number;
  replayed: boolean;
};

export async function syncSalesChipPool(input: {
  empresaId: string;
  reason: string;
  idempotencyKey?: string;
}): Promise<SalesChipPoolSyncResult> {
  const { data, error } = await rawRpc("eva_sales_chip_pool_sync", {
    p_empresa_id: input.empresaId,
    p_idempotency_key: input.idempotencyKey ?? crypto.randomUUID(),
    p_reason: input.reason,
  });
  if (error) throw rpcError(error);
  return data as SalesChipPoolSyncResult;
}

/** Autoriza a IA a responder a campanha em todos os chips dela, de uma vez (Diretoria). */
export type CampaignReplyAllChipsResult = {
  commandId: string;
  campaignId: string;
  agentId: string;
  scopes: { deviceId: string; scopeId: string; approvedContacts: number }[];
  skippedDevices: { deviceId: string; reason: string; contacts?: number }[];
  expiresAt: string;
  maxAttempts: number;
  replayed: boolean;
};

export async function authorizeCampaignReplyAllChips(input: {
  empresaId: string;
  campaignId: string;
  expiresAt: string;
  maxAttempts: number;
  reason: string;
  idempotencyKey?: string;
}): Promise<CampaignReplyAllChipsResult> {
  const { data, error } = await rawRpc("eva_whatsapp_campaign_reply_authorize_all_devices", {
    p_empresa_id: input.empresaId,
    p_campaign_id: input.campaignId,
    p_expires_at: input.expiresAt,
    p_max_attempts: input.maxAttempts,
    p_idempotency_key: input.idempotencyKey ?? crypto.randomUUID(),
    p_reason: input.reason,
  });
  if (error) throw rpcError(error);
  return data as CampaignReplyAllChipsResult;
}
