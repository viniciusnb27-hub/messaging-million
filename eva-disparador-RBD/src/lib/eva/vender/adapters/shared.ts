import type {
  PaymentView,
  ProposalView,
  QuoteInput,
  QuoteResult,
  SaveProposalInput,
} from "../contract";

/** Tipos e textos compartilhados pelos adaptadores (sem importar os adaptadores). */

/** Forma de cobrança escolhida na tela (o contrato não tem o campo; o adaptador lê se vier). */
export type BillingChoice = "PIX" | "INVOICE";
export type QuoteInputWithBilling = QuoteInput & { billing?: BillingChoice };
/** `holderCpf`: CPF do responsável quando o cliente é empresa (o `document` fica com o CNPJ). */
export type SaveProposalInputExt = SaveProposalInput & {
  billing?: BillingChoice;
  holderCpf?: string;
};

/** O que o vendedor faz a seguir, em uma frase (texto didático; sem tutorial). */
export function nextStepText(status: ProposalView["status"], billing: ProposalView["billing"]) {
  switch (status) {
    case "DRAFT":
      return "Rascunho salvo. O cliente ainda não vê nada. Confira os dados e envie a proposta.";
    case "SENT":
      return "Proposta enviada. O cliente aceita e paga pelo link. Nada a fazer agora.";
    case "EXPIRED":
      return "A proposta venceu. Envie de novo para o cliente poder aceitar.";
    case "ACCEPTED":
      return billing === "INVOICE"
        ? "Cliente aceitou. A fatura mensal é emitida em seguida. Nada a fazer agora."
        : "Cliente aceitou. O plano ativa quando o PIX for pago. Nada a fazer agora.";
    case "CONFIRMED":
      return "Pago e ativo. Combine com o cliente o primeiro uso.";
    case "CANCELLED":
      return "Proposta cancelada. Monte uma nova se o cliente ainda quiser.";
  }
}

/** Andamento de pagamento mostrado ao vivo (enviada, aceita, paga). */
export function paymentOfProposal(proposal: ProposalView | null): PaymentView {
  if (!proposal || proposal.status === "DRAFT")
    return { state: "none", label: "Sem proposta enviada", tone: "neutral" };
  switch (proposal.status) {
    case "SENT":
      return {
        state: "waiting_acceptance",
        label: "Aguardando o aceite do cliente",
        tone: "warning",
      };
    case "EXPIRED":
      return { state: "overdue", label: "Proposta vencida: envie de novo", tone: "danger" };
    case "ACCEPTED":
      return proposal.billing === "INVOICE"
        ? { state: "waiting_payment", label: "Aceita: fatura mensal a emitir", tone: "warning" }
        : { state: "waiting_payment", label: "Aceita: aguardando o PIX", tone: "warning" };
    case "CONFIRMED":
      return { state: "paid", label: "Pago e ativo", tone: "success" };
    case "CANCELLED":
      return { state: "cancelled", label: "Proposta cancelada", tone: "neutral" };
  }
}

/** Texto do aviso ao cliente, sem nome de produto fixo. */
export function customerNotice(input: {
  productLabel: string;
  contactName: string | null;
  validUntil: string | null;
}) {
  const first = (input.contactName ?? "").trim().split(/\s+/)[0];
  const greeting = first ? `Oi, ${first}!` : "Oi!";
  const until = input.validUntil
    ? ` Ela vale até ${new Date(`${input.validUntil}T12:00:00`).toLocaleDateString("pt-BR")}.`
    : "";
  return `${greeting} Sua proposta do ${input.productLabel} foi enviada.${until} Qualquer dúvida, é só responder aqui.`;
}

/** Cotação do servidor; `prepaidAvailable` = o PIX pré-pago é aceito para esta empresa/vidas. */
export type QuoteResultExt = QuoteResult & { prepaidAvailable?: boolean };
