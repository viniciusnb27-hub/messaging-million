import { supabase } from "@/integrations/supabase/client";
import { evaRpc } from "@/integrations/supabase/rpc";

/**
 * Número oficial do WhatsApp (Cloud API da Meta, eva_whatsapp_oficial_20261026). Leitura e
 * escrita só pelas RPCs do banco e pela Edge whatsapp-cloud-templates; o token da Meta nunca
 * chega ao navegador. Disparo em massa pelo número oficial (finalidade "disparo", 05/12/2026):
 * sai pelo Messaging Million, com o token da BM do número (bmKey) guardado lá.
 */
export type OfficialPurpose = "atendimento" | "otp" | "cobranca" | "disparo";
export const OFFICIAL_PURPOSES: OfficialPurpose[] = ["atendimento", "otp", "cobranca", "disparo"];
export const OFFICIAL_PURPOSE_LABELS: Record<OfficialPurpose, string> = {
  atendimento: "Atendimento",
  otp: "Código de acesso (OTP)",
  cobranca: "Cobrança",
  disparo: "Disparo de campanha",
};

/** Mesmo formato do bm_key do Messaging Million (META_BM_TOKENS). */
export const BM_KEY_PATTERN = /^[a-z0-9][a-z0-9_-]{0,63}$/;

export type OfficialNumber = {
  deviceId: string;
  name: string;
  phoneNumberId: string;
  wabaId: string;
  displayPhoneNumber: string | null;
  purposes: OfficialPurpose[];
  qualityRating: string | null;
  messagingLimitTier: string | null;
  status: string | null;
  /** BM do número (nome do token no Messaging Million); null = sem disparo oficial. */
  bmKey?: string | null;
};

export type OfficialTemplate = {
  name: string;
  language: string;
  category: "MARKETING" | "UTILITY" | "AUTHENTICATION";
  status: string;
  rejectedReason: string | null;
  bodyPreview: string | null;
  variablesCount: number;
  syncedAt: string;
};

export type OfficialCosts = {
  since: string;
  currency: string;
  estimatedTotal: number;
  billableMessages: number;
  conversations: number;
  byCategory: Record<"marketing" | "utility" | "authentication" | "service", number>;
};

export type OfficialOverview = {
  empresaId: string;
  enabled: boolean;
  ownerCanManage: boolean;
  numbers: OfficialNumber[];
  templates: OfficialTemplate[];
  costs: OfficialCosts;
  prices: Record<string, { currency: string; unitPrice: number; source: string }>;
};

export const TEMPLATE_STATUS_LABELS: Record<string, string> = {
  APPROVED: "Aprovado",
  PENDING: "Em análise",
  REJECTED: "Recusado",
  PAUSED: "Pausado",
  DISABLED: "Desativado",
  IN_APPEAL: "Em recurso",
  PENDING_DELETION: "Excluindo",
  LIMIT_EXCEEDED: "Limite excedido",
  ARCHIVED: "Arquivado",
  FLAGGED: "Sinalizado",
  REINSTATED: "Reativado",
};

export const TEMPLATE_STATUS_TONE: Record<string, "neutral" | "warning" | "success" | "danger"> = {
  APPROVED: "success",
  REINSTATED: "success",
  PENDING: "warning",
  IN_APPEAL: "warning",
  FLAGGED: "warning",
  PAUSED: "warning",
  REJECTED: "danger",
  DISABLED: "danger",
  LIMIT_EXCEEDED: "danger",
};

export const TEMPLATE_CATEGORY_LABELS: Record<string, string> = {
  MARKETING: "Marketing",
  UTILITY: "Utilidade",
  AUTHENTICATION: "Autenticação",
};

const ERROR_MESSAGES: Array<[string, string]> = [
  ["Official WhatsApp access denied", "Sem acesso ao WhatsApp oficial desta empresa."],
  ["restricted to the active", "Só o dono, na Diretoria, altera o número oficial."],
  ["official_reason_required", "Escreva o motivo (fica no histórico)."],
  ["official_name_invalid", "Dê um nome ao número (até 120 letras)."],
  ["official_meta_ids_invalid", "Phone Number ID e WABA ID são só números (veja no Meta)."],
  ["official_purposes_invalid", "Escolha ao menos um uso: atendimento, OTP, cobrança ou disparo."],
  ["official_bm_key_invalid", "A BM usa só letras minúsculas, números, - e _ (até 64)."],
  ["official_number_already_registered", "Este número oficial já está cadastrado."],
  ["device_empresa_assignments_product_key_check", "Produto inválido."],
];

export function officialErrorMessage(error: unknown): string {
  const message = (error as { message?: string } | null)?.message ?? "";
  return (
    ERROR_MESSAGES.find(([needle]) => message.includes(needle))?.[1] ??
    "Não foi possível falar com o WhatsApp oficial."
  );
}

// An empty or partial answer (RPC not deployed yet, or a failing read) must never break the screen.
export function normalizeOverview(data: unknown): OfficialOverview {
  const raw = (data ?? {}) as Partial<OfficialOverview>;
  const costs = (raw.costs ?? {}) as Partial<OfficialCosts>;
  const byCategory = (costs.byCategory ?? {}) as Partial<OfficialCosts["byCategory"]>;
  const amount = (value: unknown) =>
    typeof value === "number" && Number.isFinite(value) ? value : 0;
  return {
    empresaId: typeof raw.empresaId === "string" ? raw.empresaId : "",
    enabled: raw.enabled === true,
    ownerCanManage: raw.ownerCanManage === true,
    numbers: Array.isArray(raw.numbers) ? raw.numbers : [],
    templates: Array.isArray(raw.templates) ? raw.templates : [],
    costs: {
      since: typeof costs.since === "string" ? costs.since : "",
      currency: typeof costs.currency === "string" && costs.currency ? costs.currency : "BRL",
      estimatedTotal: amount(costs.estimatedTotal),
      billableMessages: amount(costs.billableMessages),
      conversations: amount(costs.conversations),
      byCategory: {
        marketing: amount(byCategory.marketing),
        utility: amount(byCategory.utility),
        authentication: amount(byCategory.authentication),
        service: amount(byCategory.service),
      },
    },
    prices: raw.prices && typeof raw.prices === "object" ? raw.prices : {},
  };
}

export async function fetchOfficialOverview(empresaId: string): Promise<OfficialOverview> {
  const { data, error } = await evaRpc("eva_whatsapp_official_overview", {
    p_empresa_id: empresaId,
  });
  if (error) throw new Error(officialErrorMessage(error));
  return normalizeOverview(data);
}

export async function registerOfficialNumber(input: {
  empresaId: string;
  name: string;
  phoneNumberId: string;
  wabaId: string;
  displayPhoneNumber: string;
  purposes: OfficialPurpose[];
  productKey: string | null;
  reason: string;
}): Promise<OfficialOverview> {
  const { data, error } = await evaRpc("eva_whatsapp_official_register", {
    p_empresa_id: input.empresaId,
    p_name: input.name,
    p_phone_number_id: input.phoneNumberId.trim(),
    p_waba_id: input.wabaId.trim(),
    p_display_phone_number: input.displayPhoneNumber,
    p_purposes: input.purposes,
    p_product_key: input.productKey,
    p_reason: input.reason,
  });
  if (error) throw new Error(officialErrorMessage(error));
  return normalizeOverview(data);
}

export async function setOfficialPurposes(input: {
  deviceId: string;
  purposes: OfficialPurpose[];
  reason: string;
}): Promise<OfficialOverview> {
  const { data, error } = await evaRpc("eva_whatsapp_official_set_purposes", {
    p_device_id: input.deviceId,
    p_purposes: input.purposes,
    p_reason: input.reason,
  });
  if (error) throw new Error(officialErrorMessage(error));
  return normalizeOverview(data);
}

export async function setOfficialBm(input: {
  deviceId: string;
  bmKey: string | null;
  reason: string;
}): Promise<OfficialOverview> {
  const bmKey = input.bmKey?.trim().toLowerCase() || null;
  if (bmKey && !BM_KEY_PATTERN.test(bmKey)) {
    throw new Error("A BM usa só letras minúsculas, números, - e _ (até 64).");
  }
  const { data, error } = await evaRpc("eva_whatsapp_official_set_bm", {
    p_device_id: input.deviceId,
    p_bm_key: bmKey,
    p_reason: input.reason,
  });
  if (error) throw new Error(officialErrorMessage(error));
  return normalizeOverview(data);
}

export async function syncOfficialTemplates(empresaId: string): Promise<number> {
  const { data, error } = (await supabase.functions.invoke("whatsapp-cloud-templates", {
    body: { empresa_id: empresaId },
  })) as {
    data: { synced?: number } | null;
    error: { message?: string; context?: Response } | null;
  };
  if (error) {
    const payload = error.context?.json ? await error.context.json().catch(() => null) : null;
    const code = (payload as { error?: { code?: string }; code?: string } | null)?.error?.code;
    if (code === "official_whatsapp_disabled") throw new Error("WhatsApp oficial desligado.");
    if (code === "official_whatsapp_not_configured") {
      throw new Error("Falta criar o segredo WHATSAPP_CLOUD_ACCESS_TOKEN.");
    }
    throw new Error("Não foi possível ler os templates da Meta.");
  }
  return Number(data?.synced ?? 0);
}

export function formatCost(value: number, currency: string): string {
  return new Intl.NumberFormat("pt-BR", {
    style: "currency",
    currency: currency || "USD",
    minimumFractionDigits: 2,
    maximumFractionDigits: 4,
  }).format(Number.isFinite(value) ? value : 0);
}
