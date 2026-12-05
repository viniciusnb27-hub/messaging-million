import { useState } from "react";
import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { GlassCard, StatusBadge } from "@/components/eva/primitives";
import { Button } from "@/components/ui/button";
import { Label } from "@/components/ui/label";
import { Textarea } from "@/components/ui/textarea";
import { createRpcCaller } from "@/lib/eva/rpc";
import { formatDateBR, formatMoneyCents } from "@/lib/eva/v11/format";
import {
  canDecideRefund,
  canExecuteRefund,
  canResolveRefund,
  executeRefund,
  readRefundBoard,
  REFUND_STATUS_LABEL,
  refundableCents,
  type RefundablePayment,
  type RefundStatus,
} from "@/lib/eva/finance/refunds";

const rpc = createRpcCaller("eva_finance_refund_rpc_failed");

const TONE: Record<RefundStatus, "neutral" | "info" | "success" | "warning" | "danger"> = {
  REQUESTED: "warning",
  APPROVED: "info",
  REJECTED: "neutral",
  DISPATCHING: "info",
  REFUNDED: "success",
  FAILED: "danger",
  UNKNOWN: "warning",
};

/**
 * Estorno com aprovação (flag eva.finance_estorno). Com a flag desligada não aparece nada.
 * Quem pede não aprova: a aprovação é de supervisor ou da Diretoria (o banco confere).
 */
export function RefundsCard({ empresaId }: { empresaId: string }) {
  const queryClient = useQueryClient();
  const queryKey = ["eva-finance-refunds", empresaId];
  const board = useQuery({
    queryKey,
    retry: false,
    queryFn: async () =>
      readRefundBoard(await rpc("eva_finance_refund_list", { p_empresa_id: empresaId })),
  });
  const [selected, setSelected] = useState<RefundablePayment | null>(null);
  const [reason, setReason] = useState("");
  const [notice, setNotice] = useState<string | null>(null);
  const refresh = () => queryClient.invalidateQueries({ queryKey });

  const request = useMutation({
    mutationFn: (input: { paymentId: string; amountCents: number; reason: string }) =>
      rpc("eva_finance_refund_request", {
        p_empresa_id: empresaId,
        p_payment_id: input.paymentId,
        p_amount_cents: input.amountCents,
        p_reason: input.reason,
      }),
    onSuccess: () => {
      setSelected(null);
      setReason("");
      setNotice(
        "Pedido de estorno registrado. Falta a aprovação de um supervisor ou da Diretoria.",
      );
      void refresh();
    },
    onError: () => setNotice("Não foi possível registrar o pedido. Confira o motivo."),
  });
  const decide = useMutation({
    mutationFn: (input: { id: string; approve: boolean }) =>
      rpc("eva_finance_refund_decide", { p_request_id: input.id, p_approve: input.approve }),
    onSuccess: () => void refresh(),
    onError: () => setNotice("Não foi possível registrar a decisão. Tente novamente."),
  });
  const resolve = useMutation({
    mutationFn: (input: { id: string; outcome: "REFUNDED" | "FAILED" }) =>
      rpc("eva_finance_refund_resolve", {
        p_request_id: input.id,
        p_outcome: input.outcome,
        p_note: "Conferido no painel do Asaas",
      }),
    onSuccess: () => void refresh(),
    onError: () => setNotice("Não foi possível fechar o pedido. Tente novamente."),
  });
  const execute = useMutation({
    mutationFn: (id: string) => executeRefund(id),
    onSuccess: (result) => {
      setNotice(
        result.status === "REFUNDED"
          ? "Estorno feito no Asaas."
          : result.status === "APPROVED"
            ? "O estorno ainda não pode sair da Eva: o pagamento pelo Asaas não está liberado para esta empresa."
            : "Estorno enviado; o resultado está em conferência.",
      );
      void refresh();
    },
    onError: () => setNotice("Não foi possível executar o estorno agora. Tente novamente."),
  });

  const data = board.data;
  // Flag desligada, sem acesso ou erro de leitura: a tela fica como hoje.
  if (board.isError || !data?.enabled) return null;

  const submit = () => {
    if (!selected) return;
    if (reason.trim().length < 5) {
      setNotice("Escreva o motivo do estorno.");
      return;
    }
    request.mutate({
      paymentId: selected.paymentId,
      amountCents: selected.amountCents,
      reason: reason.trim(),
    });
  };

  return (
    <GlassCard className="p-5 md:p-6">
      <h2 className="text-lg font-semibold">Estornos</h2>
      <p className="text-sm text-muted-foreground">
        O financeiro pede, um supervisor ou a Diretoria aprova e só então o estorno sai pelo Asaas.
        Por enquanto só estorno do valor inteiro.
      </p>
      {notice ? (
        <p role="status" className="mt-3 text-sm">
          {notice}
        </p>
      ) : null}

      <h3 className="mt-5 text-sm font-semibold">Pedidos</h3>
      {data.items.length === 0 ? (
        <p className="mt-2 text-sm text-muted-foreground">Nenhum pedido de estorno.</p>
      ) : (
        <ul className="mt-2 divide-y divide-border/60">
          {data.items.map((item) => (
            <li key={item.id} className="flex flex-col gap-2 py-3 sm:flex-row sm:items-center">
              <div className="flex-1 text-sm">
                <p className="font-medium">
                  {formatMoneyCents(item.amountCents)}
                  {item.fullRefund ? " (total)" : " (parcial)"}
                  {item.contractNumber ? ` · contrato ${item.contractNumber}` : ""}
                </p>
                <p className="text-muted-foreground">
                  {formatDateBR(item.requestedAt)} · {item.reason}
                </p>
              </div>
              <StatusBadge tone={TONE[item.status]}>{REFUND_STATUS_LABEL[item.status]}</StatusBadge>
              {canDecideRefund(data, item) ? (
                <div className="flex gap-2">
                  <Button
                    size="sm"
                    disabled={decide.isPending}
                    onClick={() => decide.mutate({ id: item.id, approve: true })}
                  >
                    Aprovar
                  </Button>
                  <Button
                    size="sm"
                    variant="outline"
                    disabled={decide.isPending}
                    onClick={() => decide.mutate({ id: item.id, approve: false })}
                  >
                    Recusar
                  </Button>
                </div>
              ) : null}
              {canResolveRefund(data, item) ? (
                <div className="flex gap-2">
                  <Button
                    size="sm"
                    variant="outline"
                    disabled={resolve.isPending}
                    onClick={() => resolve.mutate({ id: item.id, outcome: "REFUNDED" })}
                  >
                    Conferi: foi estornado
                  </Button>
                  <Button
                    size="sm"
                    variant="outline"
                    disabled={resolve.isPending}
                    onClick={() => resolve.mutate({ id: item.id, outcome: "FAILED" })}
                  >
                    Conferi: não foi
                  </Button>
                </div>
              ) : null}
              {canExecuteRefund(data, item) ? (
                <Button
                  size="sm"
                  variant="outline"
                  disabled={execute.isPending}
                  onClick={() => execute.mutate(item.id)}
                >
                  {item.status === "UNKNOWN" ? "Conferir no Asaas" : "Executar estorno"}
                </Button>
              ) : null}
            </li>
          ))}
        </ul>
      )}

      {data.canRequest ? (
        <>
          <h3 className="mt-5 text-sm font-semibold">Pagamentos dos últimos 90 dias</h3>
          {data.refundable.length === 0 ? (
            <p className="mt-2 text-sm text-muted-foreground">Nenhum pagamento confirmado.</p>
          ) : (
            <ul className="mt-2 divide-y divide-border/60">
              {data.refundable.map((payment) => (
                <li
                  key={payment.paymentId}
                  className="flex flex-col gap-2 py-3 sm:flex-row sm:items-center"
                >
                  <p className="flex-1 text-sm">
                    {formatMoneyCents(payment.amountCents)} em {formatDateBR(payment.paidAt)}
                    {payment.contractNumber ? ` · contrato ${payment.contractNumber}` : ""}
                    {payment.refundedCents > 0
                      ? ` · já estornado ${formatMoneyCents(payment.refundedCents)}`
                      : ""}
                  </p>
                  <Button
                    size="sm"
                    variant="outline"
                    disabled={
                      payment.openRequest || refundableCents(payment) !== payment.amountCents
                    }
                    onClick={() => {
                      setSelected(payment);
                      setNotice(null);
                    }}
                  >
                    {payment.openRequest ? "Pedido em andamento" : "Pedir estorno"}
                  </Button>
                </li>
              ))}
            </ul>
          )}
          {selected ? (
            <div className="mt-4 grid gap-3 rounded-lg border border-border/60 p-4">
              <p className="text-sm">Valor do estorno: {formatMoneyCents(selected.amountCents)}</p>
              <div className="grid gap-1">
                <Label htmlFor="refund-reason">Motivo</Label>
                <Textarea
                  id="refund-reason"
                  maxLength={500}
                  value={reason}
                  onChange={(event) => setReason(event.target.value)}
                />
              </div>
              <div className="flex flex-wrap gap-2">
                <Button onClick={submit} disabled={request.isPending}>
                  Enviar para aprovação
                </Button>
                <Button variant="outline" onClick={() => setSelected(null)}>
                  Cancelar
                </Button>
              </div>
            </div>
          ) : null}
        </>
      ) : null}
    </GlassCard>
  );
}
