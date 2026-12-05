import { evaRpc } from "@/integrations/supabase/rpc";

/**
 * Status real do cliente no card do CRM (frente 44-A, migration 20261031170000).
 * A regra está no banco (`public.eva_crm_status_real`): primeiro o status único do cliente, sem ele
 * o sinal mais adiantado (WhatsApp, portal, consulta grátis, plano, PIX). A tela só mostra.
 */
export type CrmRealStatusKey =
  | "PAGO"
  | "CORTESIA"
  | "EM_ATRASO"
  | "SUSPENSO"
  | "CANCELADO"
  | "PIX_PENDENTE"
  | "PLANO_ESCOLHIDO"
  | "CONSULTA_GRATIS_LIBERADA"
  | "CONSULTA_GRATIS_USADA"
  | "PORTAL_CADASTRADO"
  | "WHATSAPP_RESPONDEU"
  | "MENSAGEM_ENVIADA";

export type CrmRealStatus = {
  key: CrmRealStatusKey;
  label: string;
  at: string | null;
  /** Etapa que os sinais indicam (a mesma regra do avanço automático). */
  stageHint: string | null;
};

export type CrmRealStatusTone = "success" | "warning" | "danger" | "info" | "muted";

const TONE: Record<CrmRealStatusKey, CrmRealStatusTone> = {
  PAGO: "success",
  CORTESIA: "success",
  EM_ATRASO: "warning",
  SUSPENSO: "danger",
  CANCELADO: "danger",
  PIX_PENDENTE: "warning",
  PLANO_ESCOLHIDO: "info",
  CONSULTA_GRATIS_LIBERADA: "info",
  CONSULTA_GRATIS_USADA: "info",
  PORTAL_CADASTRADO: "info",
  WHATSAPP_RESPONDEU: "info",
  MENSAGEM_ENVIADA: "muted",
};

export function realStatusTone(key: CrmRealStatusKey): CrmRealStatusTone {
  return TONE[key] ?? "muted";
}

const shortDate = new Intl.DateTimeFormat("pt-BR", {
  day: "2-digit",
  month: "2-digit",
  timeZone: "America/Sao_Paulo",
});

/** "28/10" — data do último evento, no fuso de São Paulo. */
export function realStatusDate(at: string | null) {
  if (!at) return null;
  const date = new Date(at);
  return Number.isNaN(date.getTime()) ? null : shortDate.format(date);
}

export function parseRealStatuses(raw: unknown) {
  const map = new Map<string, CrmRealStatus>();
  if (!Array.isArray(raw)) return map;
  for (const row of raw as Array<Record<string, unknown>>) {
    const leadId = typeof row?.lead_id === "string" ? row.lead_id : "";
    const key = typeof row?.chave === "string" ? (row.chave as CrmRealStatusKey) : null;
    if (!leadId || !key || !(key in TONE)) continue;
    map.set(leadId, {
      key,
      label: typeof row.rotulo === "string" && row.rotulo ? row.rotulo : key,
      at: typeof row.em === "string" ? row.em : null,
      stageHint: typeof row.etapa_sinal === "string" ? row.etapa_sinal : null,
    });
  }
  return map;
}

const isMissingFunction = (error: { code?: string; message?: string }) =>
  error.code === "PGRST202" || /could not find the function/i.test(error.message ?? "");

/** Sem a função publicada neste banco, nenhum selo (a tela fica como era). */
export async function fetchCrmRealStatuses(leadIds: string[]) {
  if (!leadIds.length) return new Map<string, CrmRealStatus>();
  const { data, error } = await evaRpc("eva_crm_status_real", {
    p_lead_ids: leadIds.slice(0, 1000),
  });
  if (error) {
    if (isMissingFunction(error)) return new Map<string, CrmRealStatus>();
    throw new Error("Não foi possível carregar o status real dos clientes.");
  }
  return parseRealStatuses(data);
}

/** Avanço automático (flag eva.crm_etapa_automatica): com a flag desligada não move nada. */
export async function reconcileAutomaticStages(empresaId: string) {
  const { data, error } = await evaRpc("eva_crm_etapa_automatica_reconciliar", {
    p_empresa: empresaId,
    p_limit: 500,
  });
  if (error) return 0;
  return Number((data as { movidos?: number } | null)?.movidos ?? 0);
}
