/**
 * Baixa em dinheiro em conferência (20261107110000, flag eva.asaas_baixa_dinheiro). A regra fica no
 * banco: só a Diretoria confirma, e sem confirmação não há receita nem direito clínico. Aqui só a
 * leitura defensiva e os textos da tela.
 */
export type CashReceiptStatus = "PENDING" | "CONFIRMED_PAID" | "UNDONE";

export type CashReceiptItem = {
  id: string;
  paymentId: string;
  amountCents: number;
  paymentDate: string | null;
  status: CashReceiptStatus;
  detectedAt: string;
  contractNumber: string | null;
  holdReason: string | null;
};

export type CashReceiptBoard = {
  enabled: boolean;
  canConfirm: boolean;
  items: CashReceiptItem[];
};

export const CASH_RECEIPT_STATUS_LABEL: Record<CashReceiptStatus, string> = {
  PENDING: "Em conferência",
  CONFIRMED_PAID: "Confirmado como pago",
  UNDONE: "Desfeito no Asaas",
};

const STATUSES = Object.keys(CASH_RECEIPT_STATUS_LABEL);

function record(value: unknown): Record<string, unknown> | null {
  return value && typeof value === "object" && !Array.isArray(value)
    ? (value as Record<string, unknown>)
    : null;
}

function text(value: unknown): string | null {
  return typeof value === "string" && value.length <= 500 ? value : null;
}

/** Lê a resposta de eva_finance_cash_receipt_list; item estranho fica de fora. */
export function readCashReceiptBoard(value: unknown): CashReceiptBoard {
  const board = record(value);
  if (!board) return { enabled: false, canConfirm: false, items: [] };
  const items = Array.isArray(board.items) ? board.items : [];
  return {
    enabled: board.enabled === true,
    canConfirm: board.canConfirm === true,
    items: items.flatMap((raw) => {
      const item = record(raw);
      if (
        !item ||
        typeof item.id !== "string" ||
        typeof item.paymentId !== "string" ||
        typeof item.status !== "string" ||
        !STATUSES.includes(item.status) ||
        typeof item.detectedAt !== "string" ||
        typeof item.amountCents !== "number" ||
        !Number.isSafeInteger(item.amountCents) ||
        item.amountCents <= 0
      ) {
        return [];
      }
      return [
        {
          id: item.id,
          paymentId: item.paymentId,
          amountCents: item.amountCents,
          paymentDate: text(item.paymentDate),
          status: item.status as CashReceiptStatus,
          detectedAt: item.detectedAt,
          contractNumber: text(item.contractNumber),
          holdReason: text(item.holdReason),
        },
      ];
    }),
  };
}

export function canConfirmCashReceipt(board: CashReceiptBoard, item: CashReceiptItem): boolean {
  return board.canConfirm && item.status === "PENDING";
}
