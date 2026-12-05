import { CARD_CLASS, SECONDARY_BTN } from "@/components/eva/vender/campo/helpers";
import { Link } from "react-router-dom";
import { Check, Circle } from "lucide-react";
import { Button } from "@/components/ui/button";
import { SALE_STAGE_LABELS, type SaleStage } from "@/lib/eva/vender/campo-client";
import { venderLeadHref } from "@/lib/eva/vender/contract";
import { cn } from "@/lib/utils";

/** Status ao vivo da última venda na porta: a Eva confirma sozinha com o cliente no WhatsApp. */
export function FieldSaleStatus({
  leadId,
  stage,
  loading,
  onDismiss,
}: {
  leadId: string;
  stage: SaleStage;
  loading: boolean;
  onDismiss: () => void;
}) {
  return (
    <section aria-labelledby="campo-status-venda" className="space-y-3 ">
      <h2 id="campo-status-venda" className="text-base font-semibold text-foreground">
        {stage === 0 ? "Venda registrada" : "Venda em andamento"}
      </h2>
      <p className="text-sm text-muted-foreground">
        {stage === 0
          ? "Falta enviar a proposta: é ela que a Eva confirma com o cliente."
          : "A Eva confirma a venda com o cliente no WhatsApp, e o cliente aceita e paga no próprio celular."}
      </p>
      {stage === 0 ? (
        <Button
          asChild
          className="min-h-12 w-full bg-eva-v-action text-eva-v-action-foreground hover:bg-eva-v-action/90"
        >
          <Link to={venderLeadHref(leadId, "venda")}>Enviar proposta</Link>
        </Button>
      ) : null}
      <ol className="space-y-1" aria-label="Andamento da venda" aria-busy={loading}>
        {SALE_STAGE_LABELS.map((label, index) => {
          const done = index < stage;
          const current = index === stage;
          return (
            <li
              key={label}
              aria-current={current ? "step" : undefined}
              className={cn(
                "flex min-h-8 items-center gap-2 text-sm",
                current ? "font-semibold text-foreground" : "text-muted-foreground",
              )}
            >
              {done || (current && stage === 3) ? (
                <Check className="size-4 text-success" aria-hidden="true" />
              ) : (
                <Circle
                  className={cn("size-4", current ? "text-eva-v-action" : "opacity-40")}
                  aria-hidden="true"
                />
              )}
              {label}
            </li>
          );
        })}
      </ol>
      <div className="grid gap-2 sm:grid-cols-2">
        <Button asChild variant="outline" className={SECONDARY_BTN}>
          <Link to={venderLeadHref(leadId, "venda")}>Abrir a venda</Link>
        </Button>
        <Button variant="ghost" className={SECONDARY_BTN} onClick={onDismiss}>
          Fechar
        </Button>
      </div>
    </section>
  );
}
