import { cn } from "@/lib/utils";
import { CARD_CLASS } from "@/components/eva/vender/campo/helpers";
import { Link } from "react-router-dom";
import { formatCents } from "@/lib/eva/vender/campo-client";
import {
  VENDER_PRODUCT_LABEL,
  venderLeadHref,
  type FieldSalesToday,
  type VenderProductCode,
} from "@/lib/eva/vender/contract";

function productLabel(code: string | null): string | null {
  return code && code in VENDER_PRODUCT_LABEL
    ? VENDER_PRODUCT_LABEL[code as VenderProductCode]
    : null;
}

/** Rodapé "Minhas vendas de hoje" com a comissão prevista (cálculo do servidor). */
export function FieldSalesFooter({ sales }: { sales: FieldSalesToday }) {
  return (
    <section aria-labelledby="campo-vendas" className={cn("space-y-3", CARD_CLASS)}>
      <h2 id="campo-vendas" className="text-base font-semibold text-foreground">
        Minhas vendas de hoje
      </h2>
      {sales.items.length === 0 ? (
        <p className="text-sm text-muted-foreground">
          Nenhuma venda ainda hoje. A primeira aparece aqui assim que você enviar a proposta.
        </p>
      ) : (
        <ul className="divide-y divide-eva-v-border">
          {sales.items.map((item) => (
            <li key={item.leadId}>
              <Link
                to={venderLeadHref(item.leadId, "venda")}
                className="flex min-h-11 items-center justify-between gap-3 py-2 text-sm"
              >
                <span className="min-w-0">
                  <span className="block truncate font-medium text-foreground">
                    {item.contactName}
                  </span>
                  <span className="block text-xs text-muted-foreground">
                    {productLabel(item.productCode) ?? "Produto"}
                  </span>
                </span>
                <span className="shrink-0 font-medium text-foreground">
                  {formatCents(item.monthlyCents)}
                </span>
              </Link>
            </li>
          ))}
        </ul>
      )}
      {sales.commissionForecastCents !== null ? (
        <p className="flex items-baseline justify-between border-t border-eva-v-border pt-3 text-sm">
          <span className="text-muted-foreground">Comissão prevista</span>
          <span className="text-2xl font-semibold tabular-nums text-foreground">
            {formatCents(sales.commissionForecastCents)}
          </span>
        </p>
      ) : null}
    </section>
  );
}
