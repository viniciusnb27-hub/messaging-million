import { useState } from "react";
import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { GlassCard, StatusBadge } from "@/components/eva/primitives";
import { Button } from "@/components/ui/button";
import { Label } from "@/components/ui/label";
import { Textarea } from "@/components/ui/textarea";
import { createRpcCaller } from "@/lib/eva/rpc";
import { formatDateBR, formatMoneyCents } from "@/lib/eva/v11/format";
import {
  CASH_RECEIPT_STATUS_LABEL,
  canConfirmCashReceipt,
  readCashReceiptBoard,
  type CashReceiptItem,
  type CashReceiptStatus,
} from "@/lib/eva/finance/cash-receipts";

const rpc = createRpcCaller("eva_finance_cash_receipt_rpc_failed");

const TONE: Record<CashReceiptStatus, "neutral" | "success" | "warning"> = {
  PENDING: "warning",
  CONFIRMED_PAID: "success",
  UNDONE: "neutral",
};

/**
 * Baixa em dinheiro (flag eva.asaas_baixa_dinheiro). Com a flag desligada não aparece nada.
 * O que foi marcado no painel do Asaas espera aqui: só a Diretoria confirma (o banco confere).
 */
export function CashReceiptsCard({ empresaId }: { empresaId: string }) {
  const queryClient = useQueryClient();
  const queryKey = ["eva-finance-cash-receipts", empresaId];
  const board = useQuery({
    queryKey,
    retry: false,
    queryFn: async () =>
      readCashReceiptBoard(await rpc("eva_finance_cash_receipt_list", { p_empresa_id: empresaId })),
  });
  const [selected, setSelected] = useState<CashReceiptItem | null>(null);
  const [note, setNote] = useState("");
  const [notice, setNotice] = useState<string | null>(null);

  const confirm = useMutation({
    mutationFn: (input: { id: string; note: string }) =>
      rpc<{ status?: string }>("eva_finance_cash_receipt_confirm", {
        p_review_id: input.id,
        p_outcome: "PAID",
        p_note: input.note,
      }),
    onSuccess: (result) => {
      setSelected(null);
      setNote("");
      setNotice(
        result?.status === "UNDONE"
          ? "Esta baixa foi desfeita no Asaas. Nada foi lançado."
          : "Confirmado. A baixa entra no financeiro na próxima rodada da caixa do Asaas.",
      );
      void queryClient.invalidateQueries({ queryKey });
    },
    onError: () =>
      setNotice("Não foi possível confirmar. Confira se a cobrança é da Eva e tente novamente."),
  });

  const data = board.data;
  // Flag desligada, sem acesso ou erro de leitura: a tela fica como hoje.
  if (board.isError || !data?.enabled) return null;

  const submit = () => {
    if (!selected) return;
    if (note.trim().length < 5) {
      setNotice("Escreva como o dinheiro foi conferido.");
      return;
    }
    confirm.mutate({ id: selected.id, note: note.trim() });
  };

  return (
    <GlassCard className="p-5 md:p-6">
      <h2 className="text-lg font-semibold">Baixas em dinheiro</h2>
      <p className="text-sm text-muted-foreground">
        Marcada no painel do Asaas, a baixa em dinheiro não libera acesso nem conta como receita até
        a Diretoria confirmar.
      </p>
      {notice ? (
        <p role="status" className="mt-3 text-sm">
          {notice}
        </p>
      ) : null}
      {data.items.length === 0 ? (
        <p className="mt-3 text-sm text-muted-foreground">Nenhuma baixa em dinheiro.</p>
      ) : (
        <ul className="mt-3 divide-y divide-border/60">
          {data.items.map((item) => (
            <li key={item.id} className="flex flex-col gap-2 py-3 sm:flex-row sm:items-center">
              <div className="flex-1 text-sm">
                <p className="font-medium">
                  {formatMoneyCents(item.amountCents)}
                  {item.contractNumber ? ` · contrato ${item.contractNumber}` : ""}
                </p>
                <p className="text-muted-foreground">
                  {item.paymentDate
                    ? `Baixa de ${formatDateBR(item.paymentDate)}`
                    : `Vista em ${formatDateBR(item.detectedAt)}`}
                  {item.holdReason ? " · retida na caixa do Asaas" : ""}
                </p>
              </div>
              <StatusBadge tone={TONE[item.status]}>
                {CASH_RECEIPT_STATUS_LABEL[item.status]}
              </StatusBadge>
              {canConfirmCashReceipt(data, item) ? (
                <Button
                  size="sm"
                  variant="outline"
                  onClick={() => {
                    setSelected(item);
                    setNotice(null);
                  }}
                >
                  Confirmar como pago
                </Button>
              ) : null}
            </li>
          ))}
        </ul>
      )}
      {selected ? (
        <div className="mt-4 grid gap-3 rounded-lg border border-border/60 p-4">
          <p className="text-sm">
            Confirmar {formatMoneyCents(selected.amountCents)} como pago libera o direito clínico e
            lança a receita.
          </p>
          <div className="grid gap-1">
            <Label htmlFor="cash-receipt-note">Como o dinheiro foi conferido</Label>
            <Textarea
              id="cash-receipt-note"
              maxLength={500}
              value={note}
              onChange={(event) => setNote(event.target.value)}
            />
          </div>
          <div className="flex flex-wrap gap-2">
            <Button onClick={submit} disabled={confirm.isPending}>
              Confirmar
            </Button>
            <Button variant="outline" onClick={() => setSelected(null)}>
              Cancelar
            </Button>
          </div>
        </div>
      ) : null}
    </GlassCard>
  );
}
