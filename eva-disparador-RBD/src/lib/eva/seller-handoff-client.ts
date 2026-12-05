import { configuredPatientHost } from "@/lib/patient-host";
import { evaRpc } from "@/integrations/supabase/rpc";

/**
 * Ergonomia do handoff B2B (RPC eva_seller_handoff_briefs): what the AI already
 * knows about a lead handed to the seller, the last lines of the conversation,
 * the open proposal and whether it was paid. Read-only, own leads only.
 */
export type HandoffCaptured = {
  vidas: string | null;
  tipoCliente: string | null;
  nome: string | null;
  email: string | null;
  cpfMasked: string | null;
  cnpjMasked: string | null;
  empresa: string | null;
};

export type HandoffMessage = { role: "user" | "assistant" | "system"; text: string; at: string };

export type HandoffProposal = {
  proposalId: string;
  status: "DRAFT" | "SENT" | "EXPIRED" | "ACCEPTED" | "CONFIRMED";
  validUntil: string | null;
  monthlyAmountCents: number;
  billingMode: "PREPAID" | "POSTPAID";
  lives: number;
};

export type HandoffPayment = {
  contractStatus: "draft" | "active" | "suspended" | "cancelled" | "completed";
  firstInstallmentStatus: "pending" | "overdue" | "paid" | "cancelled" | "refunded" | null;
  firstInstallmentDueDate: string | null;
  paidInstallments: number;
};

export type HandoffBrief = {
  leadId: string;
  contactName: string;
  conversationId: string | null;
  transferredAt: string;
  captured: HandoffCaptured;
  lastMessages: HandoffMessage[];
  lastCustomerMessage: string | null;
  proposal: HandoffProposal | null;
  payment: HandoffPayment | null;
};

export async function fetchHandoffBriefs(
  empresaId: string,
  leadIds: string[],
): Promise<Map<string, HandoffBrief>> {
  const result = new Map<string, HandoffBrief>();
  if (leadIds.length === 0) return result;
  const { data, error } = await evaRpc("eva_seller_handoff_briefs", {
    p_empresa_id: empresaId,
    p_lead_ids: leadIds.slice(0, 20),
  });
  if (error) throw new Error(error.message ?? "Ficha do handoff indisponível.");
  for (const brief of (Array.isArray(data) ? data : []) as HandoffBrief[]) {
    if (brief?.leadId) result.set(brief.leadId, brief);
  }
  return result;
}

/** "Empresa · 12 vidas · CNPJ informado", in the seller's words. */
export function describeCaptured(captured: HandoffCaptured | null | undefined): string[] {
  if (!captured) return [];
  const parts: string[] = [];
  const type = (captured.tipoCliente ?? "").toLowerCase();
  if (/empresa|pj|cnpj/.test(type)) parts.push("Empresa");
  else if (/pf|pessoa|mei|fisica|física/.test(type)) parts.push("Pessoa física / MEI");
  const lives = Number.parseInt(captured.vidas ?? "", 10);
  if (Number.isFinite(lives) && lives > 0) parts.push(`${lives} vida${lives === 1 ? "" : "s"}`);
  if (captured.empresa) parts.push(captured.empresa);
  if (captured.cnpjMasked) parts.push(`CNPJ ${captured.cnpjMasked}`);
  else if (captured.cpfMasked) parts.push(`CPF ${captured.cpfMasked}`);
  if (captured.email) parts.push(captured.email);
  return parts;
}

/** One line about money, so the seller does not need the Inbox or Finance. */
export function describePayment(brief: Pick<HandoffBrief, "proposal" | "payment">): {
  label: string;
  tone: "neutral" | "warning" | "success" | "danger";
} {
  const { proposal, payment } = brief;
  if (!proposal) return { label: "Sem proposta ainda", tone: "neutral" };
  if (proposal.status === "DRAFT")
    return { label: "Proposta em rascunho (não enviada)", tone: "neutral" };
  if (proposal.status === "SENT")
    return { label: "Proposta enviada: aguardando o cliente aceitar no portal", tone: "warning" };
  if (proposal.status === "EXPIRED")
    return { label: "Proposta venceu (7 dias): reenvie", tone: "danger" };
  if (payment?.firstInstallmentStatus === "paid" || (payment?.paidInstallments ?? 0) > 0) {
    return { label: "Pago: contrato ativo", tone: "success" };
  }
  if (payment?.contractStatus === "cancelled")
    return { label: "Contrato cancelado", tone: "danger" };
  if (payment?.firstInstallmentStatus === "overdue")
    return { label: "Aceita, primeira cobrança vencida", tone: "danger" };
  if (proposal.status === "CONFIRMED")
    return { label: "Confirmada (faturamento aceito)", tone: "success" };
  return {
    label:
      proposal.billingMode === "POSTPAID"
        ? "Aceita: fatura mensal a emitir"
        : "Aceita: aguardando o PIX",
    tone: "warning",
  };
}

/** The WhatsApp line the seller sends when a proposal goes out (same governed path as the Inbox). */
export function proposalSentMessage(
  contactName: string | null | undefined,
  validUntil: string | null,
  productLabel = "MobiMedical",
): string {
  const first = (contactName ?? "").trim().split(/\s+/)[0];
  const greeting = first ? `Oi, ${first}!` : "Oi!";
  const until = validUntil
    ? ` Ela vale até ${new Date(`${validUntil}T12:00:00`).toLocaleDateString("pt-BR")}.`
    : "";
  return `${greeting} Sua proposta ${productLabel === "MobiMedical" ? "da" : "do"} ${productLabel} já está no portal: ${configuredPatientHost()} → entre com seu CPF → Financeiro.${until} Qualquer dúvida, é só responder aqui.`;
}

export function roleLabel(role: HandoffMessage["role"]): string {
  return role === "user" ? "Cliente" : role === "assistant" ? "IA" : "Sistema";
}
