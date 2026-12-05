import { supabase } from "@/integrations/supabase/client";

/**
 * Estorno com aprovação (20261031236100, flag eva.finance_estorno). A regra fica no banco
 * (quem pede, quem aprova, valor máximo); aqui só a leitura defensiva e os textos da tela.
 */
export type RefundStatus =
  | "REQUESTED"
  | "APPROVED"
  | "REJECTED"
  | "DISPATCHING"
  | "REFUNDED"
  | "FAILED"
  | "UNKNOWN";

export type RefundItem = {
  id: string;
  contractNumber: string | null;
  paymentAmountCents: number;
  amountCents: number;
  fullRefund: boolean;
  reason: string;
  status: RefundStatus;
  requestedAt: string;
  requestedByMe: boolean;
  decisionNote: string | null;
};

export type RefundablePayment = {
  paymentId: string;
  contractNumber: string | null;
  paidAt: string;
  amountCents: number;
  refundedCents: number;
  openRequest: boolean;
};

export type RefundBoard = {
  enabled: boolean;
  canRequest: boolean;
  canDecide: boolean;
  items: RefundItem[];
  refundable: RefundablePayment[];
};

const STATUSES: readonly RefundStatus[] = [
  "REQUESTED",
  "APPROVED",
  "REJECTED",
  "DISPATCHING",
  "REFUNDED",
  "FAILED",
  "UNKNOWN",
];

export const REFUND_STATUS_LABEL: Record<RefundStatus, string> = {
  REQUESTED: "Aguardando aprovação",
  APPROVED: "Aprovado, falta executar",
  REJECTED: "Recusado",
  DISPATCHING: "Enviando ao Asaas",
  REFUNDED: "Estornado",
  FAILED: "Não foi feito",
  UNKNOWN: "Em conferência",
};

function record(value: unknown): Record<string, unknown> | null {
  return value && typeof value === "object" && !Array.isArray(value)
    ? (value as Record<string, unknown>)
    : null;
}

function cents(value: unknown): number {
  return typeof value === "number" && Number.isSafeInteger(value) && value >= 0 ? value : 0;
}

function text(value: unknown): string | null {
  return typeof value === "string" && value.length <= 500 ? value : null;
}

/** Lê a resposta de eva_finance_refund_list; qualquer campo estranho vira o valor seguro. */
export function readRefundBoard(value: unknown): RefundBoard {
  const board = record(value);
  if (!board)
    return { enabled: false, canRequest: false, canDecide: false, items: [], refundable: [] };
  const items = Array.isArray(board.items) ? board.items : [];
  const refundable = Array.isArray(board.refundable) ? board.refundable : [];
  return {
    enabled: board.enabled === true,
    canRequest: board.canRequest === true,
    canDecide: board.canDecide === true,
    items: items.flatMap((raw) => {
      const item = record(raw);
      const status = item?.status;
      if (
        !item ||
        typeof item.id !== "string" ||
        typeof status !== "string" ||
        !STATUSES.includes(status as RefundStatus) ||
        typeof item.requestedAt !== "string"
      )
        return [];
      return [
        {
          id: item.id,
          contractNumber: text(item.contractNumber),
          paymentAmountCents: cents(item.paymentAmountCents),
          amountCents: cents(item.amountCents),
          fullRefund: item.fullRefund === true,
          reason: text(item.reason) ?? "",
          status: status as RefundStatus,
          requestedAt: item.requestedAt,
          requestedByMe: item.requestedByMe === true,
          decisionNote: text(item.decisionNote),
        },
      ];
    }),
    refundable: refundable.flatMap((raw) => {
      const payment = record(raw);
      if (!payment || typeof payment.paymentId !== "string" || typeof payment.paidAt !== "string")
        return [];
      return [
        {
          paymentId: payment.paymentId,
          contractNumber: text(payment.contractNumber),
          paidAt: payment.paidAt,
          amountCents: cents(payment.amountCents),
          refundedCents: cents(payment.refundedCents),
          openRequest: payment.openRequest === true,
        },
      ];
    }),
  };
}

/** Quanto ainda pode ser estornado de um pagamento. */
export function refundableCents(payment: RefundablePayment): number {
  return Math.max(0, payment.amountCents - payment.refundedCents);
}

/** Quem pediu não aprova; só supervisor ou Diretoria decidem pedido aguardando. */
export function canDecideRefund(board: RefundBoard, item: RefundItem): boolean {
  return board.canDecide && item.status === "REQUESTED" && !item.requestedByMe;
}

export function canExecuteRefund(board: RefundBoard, item: RefundItem): boolean {
  return board.canRequest && (item.status === "APPROVED" || item.status === "UNKNOWN");
}

/** Incerto: o aprovador confere no painel do Asaas e fecha o pedido (eva_finance_refund_resolve). */
export function canResolveRefund(board: RefundBoard, item: RefundItem): boolean {
  return board.canDecide && item.status === "UNKNOWN" && !item.requestedByMe;
}

/** Executa no Asaas pela Edge (só com a permissão de efeito já existente). */
export async function executeRefund(requestId: string): Promise<{ status: string }> {
  const { data, error } = await supabase.functions.invoke("eva-finance-refund", {
    body: { request_id: requestId },
  });
  if (error) throw new Error("finance_refund_execute_failed");
  const result = record(data);
  return { status: typeof result?.status === "string" ? result.status : "UNKNOWN" };
}
