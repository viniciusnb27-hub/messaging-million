import { useEffect, useState } from "react";
import { Badge } from "@/components/ui/badge";
import {
  describeCaptured,
  describePayment,
  fetchHandoffBriefs,
  roleLabel,
  type HandoffBrief,
} from "@/lib/eva/seller-handoff-client";

const toneClass: Record<string, string> = {
  neutral: "bg-muted text-muted-foreground",
  warning: "bg-warning/15 text-warning",
  success: "bg-success/15 text-success",
  danger: "bg-destructive/15 text-destructive",
};

/**
 * "O que a IA já sabe" + "Pagamento": the seller's brief for one lead, read
 * through eva_seller_handoff_briefs (own leads only, documents masked).
 */
export function HandoffBriefPanel({ empresaId, leadId }: { empresaId: string; leadId: string }) {
  const [brief, setBrief] = useState<HandoffBrief | null>(null);
  const [error, setError] = useState<string | null>(null);

  useEffect(() => {
    let active = true;
    setBrief(null);
    setError(null);
    fetchHandoffBriefs(empresaId, [leadId])
      .then((map) => {
        if (active) setBrief(map.get(leadId) ?? null);
      })
      .catch((caught: unknown) => {
        if (active) setError(caught instanceof Error ? caught.message : "Ficha indisponível.");
      });
    return () => {
      active = false;
    };
  }, [empresaId, leadId]);

  if (error || !brief) return null;
  const captured = describeCaptured(brief.captured);
  const payment = describePayment(brief);

  return (
    <div
      className="space-y-3 rounded-lg border border-border/60 bg-muted/10 p-4 text-sm"
      aria-label="Ficha do handoff"
    >
      <div className="flex flex-wrap items-center gap-2">
        <span className="font-medium text-foreground">Pagamento:</span>
        <Badge className={toneClass[payment.tone]}>{payment.label}</Badge>
        {brief.proposal?.monthlyAmountCents ? (
          <span className="text-muted-foreground">
            {(brief.proposal.monthlyAmountCents / 100).toLocaleString("pt-BR", {
              style: "currency",
              currency: "BRL",
            })}
            /mês
            {brief.proposal.billingMode === "POSTPAID" ? " (fatura mensal)" : " (PIX)"}
          </span>
        ) : null}
      </div>
      {captured.length > 0 ? (
        <div className="flex flex-wrap items-center gap-2">
          <span className="text-muted-foreground">O que a IA já sabe:</span>
          {captured.map((part) => (
            <Badge key={part} variant="outline">
              {part}
            </Badge>
          ))}
        </div>
      ) : null}
      {brief.lastMessages.length > 0 ? (
        <details>
          <summary className="cursor-pointer text-muted-foreground">
            Últimas mensagens da conversa ({brief.lastMessages.length})
          </summary>
          <ul className="mt-2 space-y-1">
            {brief.lastMessages.map((message, index) => (
              <li key={`${message.at}-${index}`} className="text-muted-foreground">
                <span className="font-medium text-foreground">{roleLabel(message.role)}:</span>{" "}
                {message.text}
              </li>
            ))}
          </ul>
        </details>
      ) : null}
    </div>
  );
}
