import { describe, expect, it } from "vitest";
import {
  canConfirmCashReceipt,
  readCashReceiptBoard,
} from "../../src/lib/eva/finance/cash-receipts";

const pending = {
  id: "a",
  paymentId: "pay_1",
  amountCents: 3990,
  status: "PENDING",
  detectedAt: "2026-11-05T12:00:00Z",
};

describe("baixa em dinheiro em conferência", () => {
  it("resposta estranha vira quadro desligado", () => {
    expect(readCashReceiptBoard(null)).toEqual({ enabled: false, canConfirm: false, items: [] });
    expect(readCashReceiptBoard([])).toEqual({ enabled: false, canConfirm: false, items: [] });
  });

  it("deixa de fora item com status ou valor inválido", () => {
    const board = readCashReceiptBoard({
      enabled: true,
      canConfirm: true,
      items: [
        pending,
        { ...pending, id: "b", status: "PAGO" },
        { ...pending, id: "c", amountCents: 0 },
        { ...pending, id: "d", amountCents: "3990" },
      ],
    });
    expect(board.items.map((item) => item.id)).toEqual(["a"]);
    expect(board.items[0]).toMatchObject({ paymentDate: null, contractNumber: null });
  });

  it("só a Diretoria confirma, e só o que está em conferência", () => {
    const board = readCashReceiptBoard({
      enabled: true,
      canConfirm: true,
      items: [pending, { ...pending, id: "b", status: "CONFIRMED_PAID" }],
    });
    expect(canConfirmCashReceipt(board, board.items[0])).toBe(true);
    expect(canConfirmCashReceipt(board, board.items[1])).toBe(false);
    expect(canConfirmCashReceipt({ ...board, canConfirm: false }, board.items[0])).toBe(false);
  });
});
