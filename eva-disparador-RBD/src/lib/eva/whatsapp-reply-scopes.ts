import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { createRpcCaller } from "@/lib/eva/rpc";

// Tela do C-Level para o atendimento pelo WhatsApp: quem responde em cada chip,
// até quando a IA está autorizada a responder e quais números de campanha estão
// liberados. Tudo passa pelas RPCs auditadas de 20261023110600; nenhuma liga
// flag, provedor ou agendador.

const rpc = createRpcCaller("whatsapp_reply_scope_rpc_failed");

export type ReplyScopeAgent = {
  agentId: string;
  name: string;
  type: "receptive" | "prospecting" | string;
  status: string;
  lifecycle: string;
  productKey: string | null;
  productMatches: boolean;
};

export type ReceptiveScope = {
  scopeId: string;
  agentId: string;
  startsAt: string;
  expiresAt: string;
  scopePolicy: string;
  expired: boolean;
};

export type ReplyScopeDevice = {
  deviceId: string;
  name: string;
  status: string;
  productKey: string | null;
  agents: ReplyScopeAgent[];
  receptiveScope: ReceptiveScope | null;
};

export type ReplyScopeCampaign = {
  campaignId: string;
  name: string;
  status: string;
  createdAt: string;
  agentId: string | null;
  agentName: string | null;
  deviceId: string | null;
  contacts: number;
  sentContacts: number;
  allowlist: { valid: number; expiresAt: string | null };
  replyScope: {
    scopeId: string;
    expiresAt: string;
    usedAttempts: number;
    maxAttempts: number;
    approvedContacts: number;
    expired: boolean;
  } | null;
};

export type ReplyScopeAlert = {
  level: "critical" | "warning";
  code: string;
  message: string;
  deviceId?: string;
  campaignId?: string;
  scopeId?: string;
};

export type ReplyScopeOverview = {
  empresaId: string;
  generatedAt: string;
  effects: { agentReplyAllowed: boolean; whatsappMode: string; whatsappDispatchAllowed: boolean };
  devices: ReplyScopeDevice[];
  campaigns: ReplyScopeCampaign[];
  alerts: ReplyScopeAlert[];
};

const DAY_MS = 24 * 60 * 60 * 1000;

/** Prazos que a tela oferece, dentro dos limites do banco (366 dias / 7 dias). */
export const RECEPTIVE_SCOPE_DAYS = [30, 90, 180, 365] as const;
export const CAMPAIGN_SCOPE_DAYS = [1, 3, 7] as const;

/** Arredondado ao minuto: um duplo clique gera o mesmo prazo e a mesma chave. */
export function expiresInDays(days: number, now: Date = new Date()): string {
  const at = new Date(now.getTime() + days * DAY_MS);
  at.setUTCSeconds(0, 0);
  return at.toISOString();
}

/** A mesma ação repetida (duplo clique) reaproveita a chave e não duplica o comando. */
export function scopeIdempotencyKey(action: string, target: string, expiresAt: string): string {
  return `ui:${action}:${target}:${expiresAt}`.slice(0, 200);
}

/** Agente receptivo que pode atender o chip: ativo, ligado ao chip e do mesmo produto. */
export function receptiveCandidates(device: ReplyScopeDevice): ReplyScopeAgent[] {
  return device.agents.filter(
    (agent) => agent.type === "receptive" && agent.status === "active" && agent.productMatches,
  );
}

export function activeReceptiveAgent(device: ReplyScopeDevice): ReplyScopeAgent | null {
  return (
    device.agents.find(
      (agent) =>
        agent.type === "receptive" && agent.status === "active" && agent.lifecycle === "active",
    ) ?? null
  );
}

const ERROR_TEXT: ReadonlyArray<[string, string]> = [
  ["c_level_required", "Só o dono do EVA Flow pode autorizar respostas do WhatsApp."],
  ["reply_effect_disabled", "A resposta da IA no WhatsApp está desligada para esta empresa."],
  ["effect_disabled", "A resposta da IA no WhatsApp está desligada para esta empresa."],
  ["binding_conflict", "Outro agente receptivo já atende este chip. Desligue-o antes."],
  ["active_receptive_agent_required", "O agente escolhido não é receptivo ou não está ativo."],
  ["device_not_eligible", "O chip precisa estar conectado (UAZAPI) e ligado a esta empresa."],
  [
    "existing_scope_requires_review",
    "Já existe um escopo vivo para este chip. Use Renovar em vez de Ativar.",
  ],
  ["invalid_expiration", "Prazo fora do limite permitido."],
  ["renew_invalid_expiration", "O novo prazo precisa ser depois do prazo atual."],
  ["contact_count_out_of_range", "A campanha precisa ter de 1 a 1000 contatos com número válido."],
  ["campaign_not_eligible", "Esta campanha não está no estado certo para esta autorização."],
  ["agent_not_eligible", "O agente da campanha precisa ser de prospecção e estar ativo."],
  ["scope_exhausted", "Este escopo já usou todas as respostas. Autorize de novo."],
  ["use_receptive_activation", "Escopo antigo: use Ativar atendimento para criar o contínuo."],
  ["idempotency_conflict", "Esta ação já foi registrada com outros dados. Recarregue a tela."],
];

export function explainReplyScopeError(error: unknown): string {
  const message = error instanceof Error ? error.message : String(error ?? "");
  for (const [code, text] of ERROR_TEXT) if (message.includes(code)) return text;
  return "Não foi possível concluir a ação. Nada foi alterado.";
}

const overviewKey = (empresaId: string | null | undefined) =>
  ["eva", "whatsapp-reply-scopes", empresaId ?? "none"] as const;

export function useWhatsAppReplyScopeOverview(empresaId: string | null | undefined) {
  return useQuery({
    queryKey: overviewKey(empresaId),
    enabled: Boolean(empresaId),
    queryFn: () =>
      rpc<ReplyScopeOverview>("eva_whatsapp_reply_scope_overview", { p_empresa_id: empresaId }),
  });
}

type ActionInput =
  | {
      kind: "receptive_activate";
      agentId: string;
      deviceId: string;
      expiresAt: string;
      reason: string;
    }
  | { kind: "scope_renew"; scopeId: string; expiresAt: string; reason: string }
  | {
      kind: "campaign_reply";
      campaignId: string;
      expiresAt: string;
      maxAttempts: number;
      reason: string;
    }
  | {
      kind: "campaign_allowlist";
      campaignId: string;
      expiresAt: string;
      maxAttempts: number;
      reason: string;
    };

export function replyScopeRpcCall(empresaId: string, input: ActionInput) {
  switch (input.kind) {
    case "receptive_activate":
      return {
        name: "eva_whatsapp_receptive_scope_activate" as const,
        args: {
          p_empresa_id: empresaId,
          p_agent_id: input.agentId,
          p_device_id: input.deviceId,
          p_expires_at: input.expiresAt,
          p_idempotency_key: scopeIdempotencyKey(
            "receptive",
            `${input.deviceId}:${input.agentId}`,
            input.expiresAt,
          ),
          p_reason: input.reason,
        },
      };
    case "scope_renew":
      return {
        name: "eva_whatsapp_reply_scope_renew" as const,
        args: {
          p_empresa_id: empresaId,
          p_scope_id: input.scopeId,
          p_expires_at: input.expiresAt,
          p_idempotency_key: scopeIdempotencyKey("renew", input.scopeId, input.expiresAt),
          p_reason: input.reason,
        },
      };
    case "campaign_reply":
    case "campaign_allowlist":
      return {
        name:
          input.kind === "campaign_reply"
            ? ("eva_whatsapp_campaign_reply_authorize" as const)
            : ("eva_whatsapp_campaign_allowlist_authorize" as const),
        args: {
          p_empresa_id: empresaId,
          p_campaign_id: input.campaignId,
          p_expires_at: input.expiresAt,
          p_max_attempts: input.maxAttempts,
          p_idempotency_key: scopeIdempotencyKey(input.kind, input.campaignId, input.expiresAt),
          p_reason: input.reason,
        },
      };
  }
}

export function useWhatsAppReplyScopeAction(empresaId: string | null | undefined) {
  const queryClient = useQueryClient();
  return useMutation({
    mutationFn: async (input: ActionInput) => {
      if (!empresaId) throw new Error("whatsapp_reply_scope_empresa_required");
      const call = replyScopeRpcCall(empresaId, input);
      return rpc<Record<string, unknown>>(call.name, call.args);
    },
    onSettled: () => queryClient.invalidateQueries({ queryKey: overviewKey(empresaId) }),
  });
}
