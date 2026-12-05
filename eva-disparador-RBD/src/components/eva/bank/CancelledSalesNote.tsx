import type { BankAccount } from "@/lib/eva/bank";
import { formatDateBR, formatMoneyCents } from "@/lib/eva/v11/format";

/** Saldo negativo do vendedor e a venda de cada comissão cancelada. Sem negativo, não aparece. */
export function CancelledSalesNote({ account }: { account: BankAccount }) {
  if (account.negativeBalanceCents >= 0) return null;
  return (
    <div role="note" className="rounded-lg border border-border/60 bg-muted/40 p-3 text-sm">
      <p>
        Saldo:{" "}
        <strong className="text-destructive">
          {formatMoneyCents(account.negativeBalanceCents)}
        </strong>
      </p>
      <p className="text-muted-foreground">
        Você recebeu comissões de vendas que foram canceladas. Esse valor será descontado das suas
        próximas comissões.
      </p>
      <ul className="mt-2 divide-y divide-border/60">
        {account.cancellations.map((item) => (
          <li key={item.id} className="flex items-start justify-between gap-4 py-2">
            <div className="min-w-0">
              <p className="font-medium">{item.saleLabel}</p>
              <p className="text-muted-foreground">
                {formatDateBR(item.createdAt)}
                {item.reason ? ` · ${item.reason}` : ""}
                {item.awaitingPayout ? " · Aguardando o resultado do pagamento" : ""}
              </p>
            </div>
            <span className="font-medium text-destructive">
              {formatMoneyCents(item.amountCents)}
            </span>
          </li>
        ))}
      </ul>
    </div>
  );
}
