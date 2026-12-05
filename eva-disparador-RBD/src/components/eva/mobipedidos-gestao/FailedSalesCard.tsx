import { useState, type FormEvent } from "react";
import { useMutation, useQueryClient } from "@tanstack/react-query";
import { toast } from "sonner";
import { ResponsiveTable, type ResponsiveColumn } from "@/components/eva/ds";
import { GlassCard, StatusBadge } from "@/components/eva/primitives";
import {
  AlertDialog,
  AlertDialogCancel,
  AlertDialogContent,
  AlertDialogDescription,
  AlertDialogFooter,
  AlertDialogHeader,
  AlertDialogTitle,
} from "@/components/ui/alert-dialog";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { Textarea } from "@/components/ui/textarea";
import {
  isMobiPedidosForbidden,
  mobiPedidosActionMessage,
  reprocessMobiPedidosSale,
  useMobiPedidosFailedSales,
  type MobiPedidosFailedSale,
} from "@/lib/eva/mobipedidos-backoffice";
import { NO_DATA, relativeTime } from "./StoreFormat";

const ERROR_LABELS: Record<string, string> = {
  email_in_use: "E-mail já tem conta na EVA",
};

// A mesma regra de eva_mobipedidos_sale_reprocess: o botão só libera o que o banco aceita.
const EMAIL = /^[^@\s]+@[^@\s]+\.[^@\s]+$/;

function ReprocessDialog({ sale, onClose }: { sale: MobiPedidosFailedSale; onClose: () => void }) {
  const queryClient = useQueryClient();
  const [email, setEmail] = useState("");
  const [reason, setReason] = useState("");
  const cleanEmail = email.trim();
  const cleanReason = reason.trim();
  const valid =
    cleanEmail.length <= 320 &&
    EMAIL.test(cleanEmail) &&
    cleanReason.length >= 5 &&
    cleanReason.length <= 300;
  const mutation = useMutation({
    mutationFn: () =>
      reprocessMobiPedidosSale({ saleId: sale.sale_id, email: cleanEmail, reason: cleanReason }),
    onSuccess: async () => {
      toast.success("Venda devolvida à fila de criação da loja.");
      onClose();
    },
    // Também depois de recusa: a venda pode já ter saído da lista.
    onSettled: async () => {
      await queryClient.invalidateQueries({
        queryKey: ["mobipedidos-backoffice", "failed-sales"],
      });
    },
  });
  const submit = (event: FormEvent) => {
    event.preventDefault();
    mutation.mutate();
  };

  return (
    <AlertDialog open onOpenChange={(open) => !open && onClose()}>
      <AlertDialogContent>
        <form onSubmit={submit} className="space-y-4">
          <AlertDialogHeader>
            <AlertDialogTitle>
              Reprocessar a venda de {sale.store_name ?? NO_DATA}?
            </AlertDialogTitle>
            <AlertDialogDescription>
              A venda volta à fila de criação da loja com o e-mail novo e o cancelamento da
              assinatura é desfeito. O aviso de estorno desta venda é encerrado.
            </AlertDialogDescription>
          </AlertDialogHeader>
          <div className="space-y-1">
            <Label htmlFor="sale-email">E-mail corrigido</Label>
            <Input
              id="sale-email"
              type="email"
              autoComplete="off"
              maxLength={320}
              value={email}
              onChange={(event) => setEmail(event.target.value)}
            />
          </div>
          <div className="space-y-1">
            <Label htmlFor="sale-reason">Motivo (fica registrado)</Label>
            <Textarea
              id="sale-reason"
              maxLength={300}
              value={reason}
              onChange={(event) => setReason(event.target.value)}
            />
            <p className="text-xs text-muted-foreground">De 5 a 300 caracteres.</p>
          </div>
          {mutation.isError ? (
            <p role="alert" className="text-sm text-destructive">
              {mobiPedidosActionMessage(mutation.error)}
            </p>
          ) : null}
          <AlertDialogFooter>
            <AlertDialogCancel type="button">Voltar</AlertDialogCancel>
            <Button type="submit" disabled={!valid || mutation.isPending}>
              Confirmar reprocessamento
            </Button>
          </AlertDialogFooter>
        </form>
      </AlertDialogContent>
    </AlertDialog>
  );
}

/** Vendas pagas cuja loja não foi criada. Sem restaurante, por isso ficam fora da lista por loja. */
export function FailedSalesCard() {
  const query = useMobiPedidosFailedSales();
  const [target, setTarget] = useState<MobiPedidosFailedSale | null>(null);

  if (query.isLoading || isMobiPedidosForbidden(query.error)) return null;

  const columns: ResponsiveColumn<MobiPedidosFailedSale>[] = [
    {
      key: "store",
      header: "Venda",
      primary: true,
      cell: (row) => <span className="break-words">{row.store_name ?? NO_DATA}</span>,
    },
    { key: "plan", header: "Plano", cell: (row) => row.plan_code ?? NO_DATA },
    {
      key: "email",
      header: "E-mail da venda",
      cell: (row) => <span className="break-all">{row.email_hint ?? NO_DATA}</span>,
    },
    {
      key: "error",
      header: "Falha",
      cell: (row) => (row.error_code ? (ERROR_LABELS[row.error_code] ?? row.error_code) : NO_DATA),
    },
    { key: "attempts", header: "Tentativas", cell: (row) => row.attempts },
    { key: "since", header: "Desde", cell: (row) => relativeTime(row.failed_at) },
    {
      key: "action",
      header: "Ação",
      cell: (row) =>
        row.can_reprocess ? (
          <Button
            size="sm"
            aria-label={`Reprocessar a venda de ${row.store_name ?? NO_DATA}`}
            onClick={() => setTarget(row)}
          >
            Reprocessar
          </Button>
        ) : (
          <StatusBadge tone="neutral">Estorno humano e venda nova</StatusBadge>
        ),
    },
  ];

  return (
    <section aria-label="Vendas com falha" className="space-y-3">
      <h2 className="text-base font-semibold">Vendas com falha</h2>
      {query.isError || !query.data?.items ? (
        <GlassCard className="p-4 text-sm text-muted-foreground">
          Não foi possível ler as vendas com falha.
        </GlassCard>
      ) : (
        <ResponsiveTable
          caption="Vendas com falha do MobiPedidos"
          columns={columns}
          rows={query.data.items}
          getRowKey={(row) => row.sale_id}
          empty={
            <GlassCard className="p-4 text-sm text-muted-foreground">
              Nenhuma venda com falha.
            </GlassCard>
          }
        />
      )}
      {target ? (
        <ReprocessDialog key={target.sale_id} sale={target} onClose={() => setTarget(null)} />
      ) : null}
    </section>
  );
}
