import { evaRpc } from "@/integrations/supabase/rpc";
import type { Json } from "@/integrations/supabase/types";

/**
 * Canal oficial da campanha (contas BM da Meta via Messaging Million, 05/12/2026). A tela só
 * escolhe template, variáveis e números; quem confere e grava é a RPC eva_blast_official_configure.
 */

export type OfficialVariableSource =
  | "primeiro_nome"
  | "nome"
  | "nome_fantasia"
  | "razao_social"
  | "cidade"
  | "fixed";

export type OfficialVariable =
  | { source: "fixed"; value: string }
  | { source: Exclude<OfficialVariableSource, "fixed">; fallback: string };

export const OFFICIAL_VARIABLE_LABELS: Record<OfficialVariableSource, string> = {
  primeiro_nome: "Primeiro nome",
  nome: "Nome completo",
  nome_fantasia: "Nome fantasia",
  razao_social: "Razão social",
  cidade: "Cidade",
  fixed: "Texto fixo",
};

export const OFFICIAL_VARIABLE_SOURCES = Object.keys(
  OFFICIAL_VARIABLE_LABELS,
) as OfficialVariableSource[];

export type OfficialTemplateOption = {
  id: string;
  name: string;
  language: string;
  category: string;
  wabaId: string;
  bodyPreview: string | null;
  variablesCount: number;
};

export type OfficialNumberOption = {
  deviceId: string;
  name: string;
  wabaId: string;
  displayPhoneNumber: string | null;
  bmKey: string | null;
  qualityRating: string | null;
  messagingLimitTier: string | null;
};

export type OfficialOptions = {
  campaignId: string;
  channel: "uazapi" | "meta_official";
  enabled: boolean;
  canManage: boolean;
  templateId: string | null;
  variables: OfficialVariable[];
  deviceIds: string[] | null;
  templates: OfficialTemplateOption[];
  numbers: OfficialNumberOption[];
};

const ERROR_MESSAGES: Array<[string, string]> = [
  ["Official dispatch access denied", "Sem acesso ao disparo oficial desta empresa."],
  ["restricted to the active", "Só o dono, na Diretoria, muda o canal da campanha."],
  ["official_reason_required", "Escreva o motivo (fica no histórico)."],
  ["campaign_must_be_stopped", "Pause a campanha antes de mudar o canal."],
  ["official_template_not_approved", "Escolha um template aprovado pela Meta."],
  ["official_variables_invalid", "Preencha todas as variáveis do template."],
  ["official_numbers_invalid", "Algum número escolhido não serve para este template."],
  ["official_numbers_missing", "Nenhum número de disparo com BM na conta deste template."],
];

export function officialDispatchErrorMessage(error: unknown): string {
  const message = (error as { message?: string } | null)?.message ?? "";
  return (
    ERROR_MESSAGES.find(([needle]) => message.includes(needle))?.[1] ??
    "Não foi possível salvar o canal oficial."
  );
}

function isVariable(value: unknown): value is OfficialVariable {
  if (!value || typeof value !== "object") return false;
  const row = value as Record<string, unknown>;
  if (row.source === "fixed") return typeof row.value === "string";
  return (
    typeof row.source === "string" &&
    OFFICIAL_VARIABLE_SOURCES.includes(row.source as OfficialVariableSource) &&
    typeof row.fallback === "string"
  );
}

/** Resposta vazia ou parcial (RPC ainda não publicada) nunca derruba a tela. */
export function normalizeOfficialOptions(data: unknown): OfficialOptions {
  const raw = (data ?? {}) as Record<string, unknown>;
  return {
    campaignId: typeof raw.campaignId === "string" ? raw.campaignId : "",
    channel: raw.channel === "meta_official" ? "meta_official" : "uazapi",
    enabled: raw.enabled === true,
    canManage: raw.canManage === true,
    templateId: typeof raw.templateId === "string" ? raw.templateId : null,
    variables: Array.isArray(raw.variables) ? raw.variables.filter(isVariable) : [],
    deviceIds: Array.isArray(raw.deviceIds)
      ? raw.deviceIds.filter((id): id is string => typeof id === "string")
      : null,
    templates: Array.isArray(raw.templates) ? (raw.templates as OfficialTemplateOption[]) : [],
    numbers: Array.isArray(raw.numbers) ? (raw.numbers as OfficialNumberOption[]) : [],
  };
}

/** Variáveis do template: completa ou corta a lista para o número de {{n}} do template. */
export function fitVariables(current: OfficialVariable[], count: number): OfficialVariable[] {
  const next = current.slice(0, count);
  while (next.length < count) {
    next.push(
      next.length === 0
        ? { source: "primeiro_nome", fallback: "tudo bem" }
        : { source: "fixed", value: "" },
    );
  }
  return next;
}

/** O que falta para salvar; null quando está pronto. */
export function officialConfigProblem(input: {
  template: OfficialTemplateOption | null;
  variables: OfficialVariable[];
  numbers: OfficialNumberOption[];
  selectedDeviceIds: string[];
}): string | null {
  if (!input.template) return "Escolha um template aprovado.";
  if (input.variables.length !== input.template.variablesCount) {
    return "Preencha todas as variáveis do template.";
  }
  for (const variable of input.variables) {
    const text = variable.source === "fixed" ? variable.value : variable.fallback;
    if (!text.trim())
      return "Toda variável precisa de um texto (fixo ou para quando faltar o dado).";
    if (text.trim().length > 60) return "Cada variável aceita até 60 caracteres.";
  }
  const usable = input.numbers.filter(
    (number) => number.wabaId === input.template!.wabaId && number.bmKey,
  );
  if (usable.length === 0) return "Nenhum número de disparo com BM na conta deste template.";
  if (input.selectedDeviceIds.some((id) => !usable.some((number) => number.deviceId === id))) {
    return "Algum número escolhido não serve para este template.";
  }
  return null;
}

export async function fetchOfficialOptions(campaignId: string): Promise<OfficialOptions> {
  const { data, error } = await evaRpc("eva_blast_official_options", {
    p_campaign_id: campaignId,
  });
  if (error) throw new Error(officialDispatchErrorMessage(error));
  return normalizeOfficialOptions(data);
}

export async function configureOfficialChannel(input: {
  campaignId: string;
  templateId: string | null;
  variables: OfficialVariable[];
  deviceIds: string[];
  reason: string;
}): Promise<OfficialOptions> {
  const variables = input.variables.map((variable) =>
    variable.source === "fixed"
      ? { source: "fixed", value: variable.value.trim() }
      : { source: variable.source, fallback: variable.fallback.trim() },
  );
  const { data, error } = await evaRpc("eva_blast_official_configure", {
    p_campaign_id: input.campaignId,
    p_template_id: input.templateId,
    p_variables: variables as unknown as Json,
    p_device_ids: input.deviceIds.length > 0 ? input.deviceIds : null,
    p_reason: input.reason.trim(),
  });
  if (error) throw new Error(officialDispatchErrorMessage(error));
  return normalizeOfficialOptions(data);
}
