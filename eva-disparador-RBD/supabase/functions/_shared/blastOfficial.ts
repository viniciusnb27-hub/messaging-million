// Disparo pelo WhatsApp oficial (contas BM): regras puras, sem banco e sem rede.
//
// O blast-processor confere o contato como sempre e, na campanha com channel = 'meta_official',
// usa estas funções para montar o template aprovado e escolher o número oficial antes de
// entregar ao Messaging Million.
import { z } from "https://esm.sh/zod@4.4.3";
import type { MessagingMillionTemplate } from "./providers/messaging-million.ts";

export const OFFICIAL_CHANNEL = "meta_official";

const variableSchema = z.union([
  z.object({ source: z.literal("fixed"), value: z.string().trim().min(1).max(60) }),
  z.object({
    source: z.enum(["primeiro_nome", "nome", "nome_fantasia", "razao_social", "cidade"]),
    fallback: z.string().trim().min(1).max(60),
  }),
]);

export type OfficialVariable = z.infer<typeof variableSchema>;

const configSchema = z.object({
  campaignId: z.string().uuid(),
  channel: z.string(),
  enabled: z.boolean(),
  variables: z.array(variableSchema).max(20),
  template: z
    .object({
      id: z.string().uuid(),
      wabaId: z.string(),
      name: z.string().regex(/^[a-z0-9_]{1,512}$/),
      language: z.string().min(2).max(15),
      category: z.string(),
      status: z.string(),
      variablesCount: z.number().int().min(0).max(100),
    })
    .nullable(),
  senders: z.array(
    z.object({
      deviceId: z.string().uuid(),
      phoneNumberId: z.string().regex(/^[0-9]{5,32}$/),
      wabaId: z.string(),
      bmKey: z.string(),
    }),
  ),
});

export type OfficialConfig = z.infer<typeof configSchema>;
export type OfficialSender = OfficialConfig["senders"][number];

export type OfficialConfigProblem =
  | "config_invalid"
  | "flag_disabled"
  | "template_missing"
  | "template_not_approved"
  | "variables_mismatch"
  | "no_senders";

/** Valida a resposta de eva_blast_official_config e diz por que a campanha não pode enviar. */
export function readOfficialConfig(
  raw: unknown,
): { ok: true; config: OfficialConfig } | { ok: false; problem: OfficialConfigProblem } {
  const parsed = configSchema.safeParse(raw);
  if (!parsed.success) return { ok: false, problem: "config_invalid" };
  const config = parsed.data;
  if (!config.enabled) return { ok: false, problem: "flag_disabled" };
  if (!config.template) return { ok: false, problem: "template_missing" };
  if (config.template.status !== "APPROVED") return { ok: false, problem: "template_not_approved" };
  if (config.variables.length !== config.template.variablesCount) {
    return { ok: false, problem: "variables_mismatch" };
  }
  if (config.senders.length === 0) return { ok: false, problem: "no_senders" };
  return { ok: true, config };
}

/** Mensagem em português para pausar a campanha. */
export function officialProblemMessage(problem: OfficialConfigProblem): string {
  switch (problem) {
    case "flag_disabled":
      return "Disparo pelo WhatsApp oficial desligado para esta empresa.";
    case "template_missing":
      return "Campanha oficial sem template aprovado escolhido.";
    case "template_not_approved":
      return "O template da campanha não está mais aprovado pela Meta.";
    case "variables_mismatch":
      return "As variáveis da campanha não batem com o template aprovado.";
    case "no_senders":
      return "Nenhum número oficial com a finalidade disparo e a BM informada para este template.";
    default:
      return "Configuração do disparo oficial inválida.";
  }
}

export type OfficialContactData = {
  name: string | null;
  metadata: Record<string, unknown> | null;
  /** Primeiro nome já calculado pelo processador (mesma regra do disparo da UAZAPI). */
  firstName: string | null;
};

function metadataValue(metadata: Record<string, unknown> | null, key: string): string | null {
  const value = metadata?.[key];
  return typeof value === "string" && value.trim() ? value.trim() : null;
}

/** Variável de template da Meta: sem quebra de linha, sem tab e sem 4 espaços seguidos. */
export function sanitizeTemplateText(value: string): string {
  return value
    .replace(/[\r\n\t]+/g, " ")
    .replace(/ {2,}/g, " ")
    .trim()
    .slice(0, 60);
}

export function resolveVariable(variable: OfficialVariable, contact: OfficialContactData): string {
  if (variable.source === "fixed") return sanitizeTemplateText(variable.value);
  let value: string | null = null;
  switch (variable.source) {
    case "primeiro_nome":
      value = contact.firstName ?? contact.name?.trim().split(/\s+/)[0] ?? null;
      break;
    case "nome":
      value = contact.name?.trim() || null;
      break;
    case "nome_fantasia":
    case "razao_social":
    case "cidade":
      value = metadataValue(contact.metadata, variable.source);
      break;
  }
  const cleaned = value ? sanitizeTemplateText(value) : "";
  return cleaned || sanitizeTemplateText(variable.fallback);
}

/** Corpo do template no formato da Cloud API (o que o Messaging Million envia à Meta). */
export function buildOfficialTemplate(
  config: OfficialConfig,
  contact: OfficialContactData,
): MessagingMillionTemplate {
  const template = config.template!;
  const parameters = config.variables.map((variable) => ({
    type: "text",
    text: resolveVariable(variable, contact),
  }));
  return {
    name: template.name,
    language: { code: template.language },
    ...(parameters.length > 0 ? { components: [{ type: "body", parameters }] } : {}),
  };
}

/**
 * Número oficial do contato: sempre o mesmo para o mesmo contato (repetir a entrega depois
 * de uma falha de rede cai no mesmo número e o Messaging Million reconhece a repetição).
 */
export function pickOfficialSender(senders: OfficialSender[], contactId: string): OfficialSender {
  let hash = 0;
  for (const char of contactId) hash = (hash * 31 + char.charCodeAt(0)) >>> 0;
  return senders[hash % senders.length];
}

/**
 * Prazo da mensagem: 20h do dia em Brasília (fim da janela dura). O que não sair até lá
 * expira no Messaging Million e nunca chega fora do horário. Brasília não tem horário de
 * verão desde 2019 (UTC-3 fixo).
 */
export function officialExpiresAt(now: Date = new Date()): string {
  const day = new Intl.DateTimeFormat("en-CA", {
    timeZone: "America/Sao_Paulo",
    year: "numeric",
    month: "2-digit",
    day: "2-digit",
  }).format(now);
  return new Date(`${day}T20:00:00-03:00`).toISOString();
}

/** Destinatário no formato E.164 com "+", a partir do número canônico da Eva. */
export function officialRecipient(canonicalPhone: string): string | null {
  const digits = canonicalPhone.replace(/\D/g, "");
  return /^[1-9][0-9]{7,14}$/.test(digits) ? `+${digits}` : null;
}

export function officialCampaignKey(campaignId: string): string {
  return `eva-blast:${campaignId}`;
}

export function officialConsentReference(contactId: string): string {
  return `eva-blast-contact:${contactId}`;
}
