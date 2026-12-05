import { z } from "zod";
import { rawRpc } from "@/integrations/supabase/rpc";
import { SALE_AUDIT_STATES } from "@/lib/eva/vender/contract";

/** Estados do contrato mais `opted_out` (o cliente pediu para sair durante a auditoria). */
export const ONBOARDING_STATES = [...SALE_AUDIT_STATES, "opted_out"] as const;
export type OnboardingState = (typeof ONBOARDING_STATES)[number];

/**
 * Cliente fino do agente de auditoria de venda e onboarding (frente J do Trem V1 "Eva Vende").
 * Lê o read model `eva_vender_onboarding_status` e valida o retorno com Zod; o cockpit (frentes C e B)
 * só mostra o estado. A regra ("sem resposta", quem pode ver) é do servidor.
 */
export const RPC_ONBOARDING_STATUS = "eva_vender_onboarding_status";

const isoOrNull = z.string().nullable();

export const onboardingStatusSchema = z.object({
  /** Flag eva.vender_agente_onboarding da empresa. */
  enabled: z.boolean(),
  /** null = sem auditoria para este lead (ou flag desligada). */
  state: z.enum(ONBOARDING_STATES).nullable(),
  empresaId: z.string().uuid(),
  leadId: z.string().uuid(),
  confirmationId: z.string().uuid().nullable(),
  sentAt: isoOrNull,
  noReplyHours: z.number().int().positive(),
  noReplyDeadlineAt: isoOrNull,
  /** Parâmetro da empresa: o cockpit avisa também o supervisor quando for true. */
  notifySupervisor: z.boolean(),
  planChangeRequested: z.boolean(),
  /** O cliente negou a compra (sem dizer "não reconheço"); o estado também é not_recognized. */
  denied: z.boolean(),
  /** Alerta ativo no cockpit: não reconheço, negou ou pediu troca de plano. */
  alert: z.boolean(),
  /** Há cobrança criada para a venda: o cockpit pede a revisão antes de ela sair (a Eva não pausa). */
  existingCharge: z.boolean(),
  stepsCompleted: z
    .array(z.string().nullable())
    .transform((steps) => steps.filter((s): s is string => !!s)),
  startedAt: isoOrNull,
  completedAt: isoOrNull,
});
export type OnboardingStatus = z.infer<typeof onboardingStatusSchema>;

export type OnboardingTone = "neutral" | "warning" | "success" | "danger";

export const SALE_AUDIT_STATE_VIEW: Record<
  OnboardingState,
  { label: string; tone: OnboardingTone }
> = {
  waiting_confirmation: { label: "Aguardando o cliente confirmar a compra", tone: "warning" },
  confirmed: { label: "Compra confirmada pelo cliente", tone: "success" },
  denied: {
    label: "O cliente disse que não quer seguir. O supervisor vai conferir.",
    tone: "danger",
  },
  not_recognized: { label: "O cliente não reconhece a compra", tone: "danger" },
  no_reply: { label: "O cliente não respondeu à confirmação", tone: "danger" },
  onboarding: { label: "Primeiros passos em andamento", tone: "warning" },
  onboarding_done: { label: "Primeiros passos concluídos", tone: "success" },
  opted_out: { label: "O cliente pediu para não receber mensagens", tone: "danger" },
};

/** Texto do estado, ou null quando não há auditoria para mostrar. */
export const onboardingView = (status: OnboardingStatus) =>
  status.state ? SALE_AUDIT_STATE_VIEW[status.state] : null;

/** O vendedor (e o supervisor, se `notifySupervisor`) precisam agir. */
export const onboardingNeedsAttention = (status: OnboardingStatus): boolean =>
  status.alert || status.state === "no_reply";

export async function fetchOnboardingStatus(
  empresaId: string,
  leadId: string,
): Promise<OnboardingStatus> {
  const { data, error } = await rawRpc(RPC_ONBOARDING_STATUS, {
    p_empresa_id: empresaId,
    p_lead_id: leadId,
  });
  if (error) throw new Error(error.message ?? "Não foi possível ver o estado da auditoria.");
  const parsed = onboardingStatusSchema.safeParse(data);
  if (!parsed.success) throw new Error("Resposta inesperada do estado da auditoria da venda.");
  return parsed.data;
}
