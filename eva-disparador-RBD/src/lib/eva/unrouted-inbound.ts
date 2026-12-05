// "Sem atendente" no Inbox: mensagens do WhatsApp que chegaram a um chip sem
// agente para responder (public.inbound_routing_conflicts, 20261023110700).

export type UnroutedInboundReason =
  | "routing_conflict"
  | "no_route_agent"
  | "missing_agent"
  | "inactive_agent";

export type UnroutedInboundRow = {
  id: string;
  device_id: string;
  contact_number: string;
  contact_name: string | null;
  content: string | null;
  media_type: string | null;
  reason: UnroutedInboundReason | string;
  created_at: string;
};

const REASON_TEXT: Record<UnroutedInboundReason, string> = {
  routing_conflict: "Mais de um agente poderia atender este chip.",
  no_route_agent:
    "O chip não tem agente receptivo ativo. Ligue o atendimento em Integrações → Atendimento pelo WhatsApp.",
  missing_agent: "O agente desta conversa não existe mais.",
  inactive_agent: "O agente que atenderia está inativo.",
};

export function formatUnroutedReason(reason: string): string {
  return REASON_TEXT[reason as UnroutedInboundReason] ?? "Sem agente para responder.";
}

/**
 * Quem vê o painel "Sem atendente" no Inbox. Todo mundo da operação, inclusive a vendedora da
 * franquia: o banco (RLS de inbound_routing_conflicts) decide o que cada um enxerga. A vendedora
 * só vê a mensagem do lead atribuído a ela, e só com a flag eva.sem_atendente_vendedora ligada na
 * empresa do chip (20261120600000). O cliente (portal) não vê o painel.
 */
export function mostraSemAtendente({ isClient }: { isClient: boolean }): boolean {
  return !isClient;
}
