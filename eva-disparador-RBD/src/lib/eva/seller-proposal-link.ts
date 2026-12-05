import { evaRpc } from "@/integrations/supabase/rpc";
import { configuredPatientHost } from "@/lib/patient-host";

/**
 * Link da proposta profissional (F50-P, flag eva.proposta_profissional). A vendedora e a Eva
 * usam a mesma RPC (eva_sales_proposal_send): o banco emite o link, monta a mensagem e põe na
 * fila da faixa transacional do WhatsApp. Com a flag desligada, enabled = false e a tela segue
 * com o aviso antigo.
 */
export type ProposalLinkSend =
  | { enabled: false }
  | {
      enabled: true;
      ready: boolean;
      proposalId?: string;
      path?: string;
      messageTemplate?: string;
      deliveryStatus?: string;
      code?: string;
    };

export type ProposalLinkStatusValue =
  | "NONE"
  | "SENT"
  | "VIEWED"
  | "ACCEPTED"
  | "PAID"
  | "EXPIRED"
  | "SUPERSEDED"
  | "REVOKED";

export type ProposalLinkStatus =
  | { enabled: false }
  | {
      enabled: true;
      status: ProposalLinkStatusValue;
      proposalId?: string;
      sentAt?: string | null;
      viewedAt?: string | null;
      viewCount?: number;
      acceptedAt?: string | null;
      expiresAt?: string | null;
      deliveryStatus?: string | null;
      channel?: "SELLER" | "EVA";
      path?: string | null;
    };

export async function sendProposalLink(
  empresaId: string,
  proposalId: string,
): Promise<ProposalLinkSend> {
  const { data, error } = await evaRpc("eva_sales_proposal_send", {
    p_empresa_id: empresaId,
    p_input: { proposalId },
  });
  if (error) throw new Error(proposalLinkError(error.message));
  return (data ?? { enabled: false }) as ProposalLinkSend;
}

export async function fetchProposalLinkStatus(
  empresaId: string,
  leadId: string,
): Promise<ProposalLinkStatus> {
  const { data, error } = await evaRpc("eva_sales_proposal_link_status", {
    p_empresa_id: empresaId,
    p_lead_id: leadId,
  });
  if (error) throw new Error(proposalLinkError(error.message));
  return (data ?? { enabled: false }) as ProposalLinkStatus;
}

export async function revokeProposalLink(empresaId: string, proposalId: string): Promise<void> {
  const { error } = await evaRpc("eva_sales_proposal_link_revoke", {
    p_empresa_id: empresaId,
    p_proposal_id: proposalId,
  });
  if (error) throw new Error(proposalLinkError(error.message));
}

/** URL completa para "Copiar link" (o host do portal vem do servidor). */
export function proposalLinkUrl(path: string, host: string = configuredPatientHost()): string {
  return `https://${host}${path}`;
}

/** Mensagem do WhatsApp com o link no lugar de {{link}}. */
export function proposalMessageWithLink(template: string, url: string): string {
  return template.split("{{link}}").join(url);
}

export function proposalLinkStatusLabel(status: ProposalLinkStatusValue): {
  label: string;
  tone: "neutral" | "warning" | "success" | "danger";
} {
  switch (status) {
    case "SENT":
      return { label: "Enviada", tone: "warning" };
    case "VIEWED":
      return { label: "Vista pelo cliente", tone: "warning" };
    case "ACCEPTED":
      return { label: "Aceita: aguardando pagamento", tone: "success" };
    case "PAID":
      return { label: "Paga", tone: "success" };
    case "EXPIRED":
      return { label: "Vencida", tone: "danger" };
    case "SUPERSEDED":
      return { label: "Atualizada: envie de novo", tone: "neutral" };
    case "REVOKED":
      return { label: "Cancelada", tone: "danger" };
    default:
      return { label: "Sem link enviado", tone: "neutral" };
  }
}

export function proposalDeliveryLabel(status: string | null | undefined): string | null {
  switch (status) {
    case "PENDING":
    case "CLAIMED":
    case "DEFERRED":
      return "Mensagem no WhatsApp na fila de envio.";
    case "SENT":
      return "Mensagem enviada no WhatsApp.";
    case "IN_CHAT":
      return "Link enviado pela Eva na conversa.";
    case "REFUSED":
    case "FAILED":
      return "A mensagem não saiu pelo WhatsApp. Copie o link e mande ao cliente.";
    case "NOT_REQUESTED":
      return "Sem WhatsApp para avisar. Copie o link e mande ao cliente.";
    default:
      return null;
  }
}

function proposalLinkError(message: string | undefined): string {
  if (message?.includes("sales_proposal_not_sent"))
    return "A proposta precisa estar enviada e dentro da validade para gerar o link.";
  if (message?.includes("sales_proposal_price_mismatch"))
    return "O preço da tabela mudou. Altere a proposta e envie de novo.";
  if (message?.includes("not_allowed") || message?.includes("not_found"))
    return "Você não tem acesso a esta proposta.";
  return "Não foi possível gerar o link da proposta agora.";
}
