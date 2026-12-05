import { useEffect, useId, useState } from "react";
import { Check } from "lucide-react";
import { Skeleton } from "@/components/ui/skeleton";
import { cn } from "@/lib/utils";
import { listSellableProducts, type SellableProduct } from "@/lib/eva/vender/product-adapter";
import type { ProductPickerProps, VenderProductCode } from "@/lib/eva/vender/contract";

const DOT_CLASS: Record<VenderProductCode, string> = {
  MOBIMEDICAL: "bg-eva-v-product-mobimedical",
  MOBIPEDIDOS: "bg-eva-v-product-mobipedidos",
  FREEMOBI: "bg-eva-v-product-freemobi",
};

/** Produto como chips com a cor do produto; o indisponível fica desabilitado e diz o motivo. */
export function ProductPicker({
  empresaId,
  value,
  onChange,
  allowed,
  disabled,
}: ProductPickerProps) {
  const labelId = useId();
  const [products, setProducts] = useState<SellableProduct[] | null>(null);

  useEffect(() => {
    let cancelled = false;
    setProducts(null);
    void listSellableProducts(empresaId).then((list) => {
      if (!cancelled) setProducts(list);
    });
    return () => {
      cancelled = true;
    };
  }, [empresaId]);

  if (!products) {
    return (
      <div className="flex flex-wrap gap-2" role="status" aria-label="Carregando produtos">
        <Skeleton className="h-11 w-36 rounded-full" />
        <Skeleton className="h-11 w-36 rounded-full" />
        <Skeleton className="h-11 w-36 rounded-full" />
      </div>
    );
  }

  const visible = allowed ? products.filter((item) => allowed.includes(item.code)) : products;

  return (
    <div className="grid gap-2">
      <span id={labelId} className="text-sm font-medium">
        Produto
      </span>
      <div role="radiogroup" aria-labelledby={labelId} className="flex flex-wrap gap-2">
        {visible.map((item) => {
          const blocked = !item.availability.available;
          const selected = value === item.code;
          return (
            <button
              key={item.code}
              type="button"
              role="radio"
              aria-checked={selected}
              disabled={disabled || blocked}
              onClick={() => onChange(item.code)}
              className={cn(
                "flex min-h-11 flex-col items-start justify-center rounded-full border border-eva-v-border px-3 py-1.5 text-left transition-colors focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-eva-v-action focus-visible:ring-offset-2 focus-visible:ring-offset-eva-v-surface disabled:cursor-not-allowed disabled:opacity-50 motion-reduce:transition-none",
                selected && "border-eva-v-action bg-eva-v-action-soft",
              )}
            >
              <span className="flex items-center gap-2 text-[13px] font-medium">
                <span
                  aria-hidden="true"
                  className={cn("size-2 rounded-full", DOT_CLASS[item.code])}
                />
                {item.label}
                {selected ? <Check className="size-4" aria-hidden="true" /> : null}
              </span>
              {!item.availability.available ? (
                <span className="text-xs text-muted-foreground" title={item.availability.message}>
                  {item.availability.message}
                </span>
              ) : null}
            </button>
          );
        })}
      </div>
    </div>
  );
}
