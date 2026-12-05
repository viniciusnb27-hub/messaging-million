import { Check } from "lucide-react";
import { useId } from "react";
import { cn } from "@/lib/utils";
import { formatCents } from "@/lib/eva/seller-sale";
import type { PlanPickerProps } from "@/lib/eva/vender/contract";

/** Plano em chips. O valor de referência vem do servidor; o cobrado é o da cotação. */
export function PlanPicker({ plans, value, onChange, disabled }: PlanPickerProps) {
  const labelId = useId();
  return (
    <div className="grid gap-2">
      <span id={labelId} className="text-sm font-medium">
        Plano
      </span>
      <div role="radiogroup" aria-labelledby={labelId} className="grid gap-2 sm:grid-cols-3">
        {plans.map((plan) => {
          const selected = value === plan.planCode;
          return (
            <button
              key={plan.planCode}
              type="button"
              role="radio"
              aria-checked={selected}
              disabled={disabled}
              onClick={() => onChange(plan.planCode)}
              className={cn(
                "flex min-h-14 items-center justify-between gap-3 rounded-[0.9rem] border border-eva-v-border p-3 text-left transition-colors focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-eva-v-action focus-visible:ring-offset-2 focus-visible:ring-offset-eva-v-surface disabled:opacity-50 motion-reduce:transition-none",
                selected && "border-eva-v-action bg-eva-v-action-soft",
              )}
            >
              <span className="grid">
                <span className="flex items-center gap-1 text-sm font-semibold">
                  {selected ? <Check className="size-4" aria-hidden="true" /> : null}
                  {plan.label}
                </span>
                <span className="text-xs text-muted-foreground">{plan.detail}</span>
              </span>
              <span className="text-sm font-semibold tabular-nums">
                {plan.referenceMonthlyCents === null
                  ? "Valor na cotação"
                  : `${formatCents(plan.referenceMonthlyCents)}/mês`}
              </span>
            </button>
          );
        })}
      </div>
    </div>
  );
}
