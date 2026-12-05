import { useCallback, useEffect, useRef, useState } from "react";
import { AlertTriangle, CheckCircle2, Clock } from "lucide-react";
import { Button } from "@/components/ui/button";
import { cn } from "@/lib/utils";
import { getAdapter } from "@/lib/eva/vender/product-adapter";
import type { ProposalView } from "@/lib/eva/vender/contract";

export const PAYMENT_POLL_MS = 15_000;

/**
 * Andamento ao vivo: enviada, aceita, paga. Consulta leve a cada 15 s enquanto a aba está
 * visível e a proposta ainda pode mudar; para sozinha quando fica paga ou cancelada.
 */
export function PaymentLive({
  empresaId,
  proposal,
  onUpdate,
  intervalMs = PAYMENT_POLL_MS,
}: {
  empresaId: string;
  proposal: ProposalView | null;
  onUpdate: (proposals: ProposalView[]) => void;
  intervalMs?: number;
}) {
  const onUpdateRef = useRef(onUpdate);
  onUpdateRef.current = onUpdate;
  const live =
    proposal !== null && proposal.status !== "CONFIRMED" && proposal.status !== "CANCELLED";
  const leadId = proposal?.leadId;
  const productCode = proposal?.productCode;
  const [lastOkAt, setLastOkAt] = useState(() => new Date());
  const [offline, setOffline] = useState(false);

  const refresh = useCallback(() => {
    if (!leadId || !productCode) return;
    getAdapter(productCode)
      .listProposals(empresaId, leadId)
      .then((list) => {
        setLastOkAt(new Date());
        setOffline(false);
        onUpdateRef.current(list);
      })
      .catch(() => {
        // Falha de rede não derruba a tela: avisa, mostra a última hora boa e tenta no próximo ciclo.
        setOffline(true);
      });
  }, [empresaId, leadId, productCode]);

  useEffect(() => {
    if (!live || !leadId || !productCode) return;
    const timer = setInterval(() => {
      if (typeof document !== "undefined" && document.hidden) return;
      refresh();
    }, intervalMs);
    return () => clearInterval(timer);
  }, [live, leadId, productCode, intervalMs, refresh]);

  if (!proposal) return null;
  const payment = getAdapter(proposal.productCode).paymentOf(proposal);
  const Icon =
    payment.tone === "success" ? CheckCircle2 : payment.tone === "danger" ? AlertTriangle : Clock;
  const pulsing = payment.state === "waiting_payment";
  const hhmm = lastOkAt.toLocaleTimeString("pt-BR", { hour: "2-digit", minute: "2-digit" });
  return (
    <div className="space-y-1">
      <p
        role="status"
        aria-live="polite"
        className={cn(
          "inline-flex min-h-7 w-fit items-center gap-2 rounded-full px-3 py-1 text-[13px] font-medium",
          `eva-tone-${payment.tone}`,
        )}
      >
        {pulsing ? (
          <span
            aria-hidden="true"
            className="size-2 rounded-full bg-eva-v-action motion-safe:animate-pulse"
          />
        ) : null}
        <Icon className="size-4" aria-hidden="true" />
        {payment.label}
        {pulsing ? <span className="text-xs motion-safe:hidden">atualiza sozinho</span> : null}
      </p>
      {offline && live ? (
        <p role="status" className="flex flex-wrap items-center gap-2 text-xs text-foreground">
          Sem sinal. Última atualização às {hhmm}
          <Button type="button" size="sm" variant="outline" className="min-h-11" onClick={refresh}>
            Atualizar
          </Button>
        </p>
      ) : null}
    </div>
  );
}
