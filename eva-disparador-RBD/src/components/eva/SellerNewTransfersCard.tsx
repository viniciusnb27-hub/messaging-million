import { useQuery } from "@tanstack/react-query";
import { ArrowUpRight, BellRing, MessageCircleMore } from "lucide-react";
import { Link } from "react-router-dom";
import { GlassCard, StatusBadge } from "@/components/eva";
import { Button } from "@/components/ui/button";
import { supabase } from "@/integrations/supabase/client";
import { sellerSaleHref } from "@/lib/eva/seller-sale";
import { getSelectedEmpresaId } from "@/lib/empresa-selection";
import {
  describeCaptured,
  describePayment,
  fetchHandoffBriefs,
  type HandoffBrief,
} from "@/lib/eva/seller-handoff-client";

export type SellerNewTransfer = {
  id: string;
  contact_name: string;
  contact_number: string | null;
  conversation_id: string | null;
  updated_at: string;
};

/**
 * Leads the AI handed to this seller inside Eva (create_crm_lead_for_transfer, 5+ vidas)
 * that still have no next action. Read under RLS: a seller only sees own leads.
 */
export function SellerNewTransfersCard({ sellerUserId }: { sellerUserId: string }) {
  const transfers = useQuery({
    queryKey: ["seller-new-transfers", sellerUserId],
    refetchInterval: 30_000,
    queryFn: async () => {
      const { data, error } = await supabase
        .from("crm_leads")
        .select("id,contact_name,contact_number,conversation_id,updated_at")
        .eq("assigned_seller_id", sellerUserId)
        .eq("lifecycle_status", "active")
        .eq("routing_source", "campaign_qualified_reply")
        .is("next_action_at", null)
        .order("updated_at", { ascending: false })
        .limit(10);
      if (error) throw new Error("transfers_unavailable");
      return (data ?? []) as SellerNewTransfer[];
    },
  });

  const items = transfers.data ?? [];
  const empresaId = getSelectedEmpresaId(sellerUserId);
  // What the AI already knows and whether the proposal was paid, so the seller
  // does not have to open the Inbox or Finance first.
  const briefs = useQuery({
    queryKey: ["seller-handoff-briefs", empresaId, items.map((item) => item.id).join(",")],
    enabled: Boolean(empresaId) && items.length > 0,
    refetchInterval: 30_000,
    queryFn: () =>
      fetchHandoffBriefs(
        empresaId as string,
        items.map((item) => item.id),
      ),
  });
  const briefOf = (id: string): HandoffBrief | undefined => briefs.data?.get(id);
  if (transfers.isLoading || transfers.isError || items.length === 0) return null;

  return (
    <GlassCard className="space-y-4 border-primary/40 p-5 sm:p-6">
      <div className="flex flex-wrap items-center justify-between gap-3">
        <div className="flex items-center gap-2">
          <BellRing className="h-5 w-5 text-primary" aria-hidden="true" />
          <h2 className="text-lg font-semibold text-foreground">
            Novos leads transferidos pela IA
          </h2>
        </div>
        <StatusBadge tone="warning">{items.length} aguardando você</StatusBadge>
      </div>
      <p className="text-sm text-muted-foreground">
        A IA já conversou e passou o cliente para você no mesmo WhatsApp. Responda pela conversa e
        monte a proposta em "Abrir venda": mande o link de pagamento pelo card do lead (ou o cliente
        paga pelo portal). O lead sai daqui quando você marcar a próxima ação.
      </p>
      <div className="grid gap-2">
        {items.map((item) => (
          <div
            key={item.id}
            className="eva-chip-surface flex flex-col gap-3 rounded-[1rem] p-4 sm:flex-row sm:items-center sm:justify-between"
          >
            <div className="min-w-0">
              <p className="truncate font-semibold text-foreground">{item.contact_name}</p>
              {briefOf(item.id) ? (
                <p className="text-xs text-muted-foreground">
                  {[
                    ...describeCaptured(briefOf(item.id)?.captured),
                    describePayment(briefOf(item.id) as HandoffBrief).label,
                  ].join(" · ")}
                </p>
              ) : null}
              {briefOf(item.id)?.lastCustomerMessage ? (
                <p className="truncate text-xs italic text-muted-foreground">
                  "{briefOf(item.id)?.lastCustomerMessage}"
                </p>
              ) : null}
              <p className="text-xs text-muted-foreground">
                {item.contact_number ? `${item.contact_number} · ` : ""}transferido em{" "}
                {new Date(item.updated_at).toLocaleString("pt-BR", {
                  dateStyle: "short",
                  timeStyle: "short",
                })}
              </p>
            </div>
            <div className="flex flex-wrap gap-2">
              {item.conversation_id ? (
                <Button asChild size="sm">
                  <Link to={`/inbox/${item.conversation_id}`}>
                    <MessageCircleMore className="mr-2 h-4 w-4" />
                    Abrir conversa
                  </Link>
                </Button>
              ) : null}
              <Button asChild size="sm" variant="outline">
                <Link to={sellerSaleHref(item.id)}>
                  Abrir venda
                  <ArrowUpRight className="ml-2 h-4 w-4" />
                </Link>
              </Button>
            </div>
          </div>
        ))}
      </div>
    </GlassCard>
  );
}
