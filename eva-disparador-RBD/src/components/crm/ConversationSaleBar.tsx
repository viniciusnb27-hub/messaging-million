import { useEffect, useState } from "react";
import { ArrowUpRight } from "lucide-react";
import { Link } from "react-router-dom";
import { supabase } from "@/integrations/supabase/client";
import { Badge } from "@/components/ui/badge";
import { Button } from "@/components/ui/button";
import { readCapturedLeadData, sellerSaleHref, type CapturedLeadData } from "@/lib/eva/seller-sale";

/**
 * Lead context on top of an Inbox conversation: what the AI captured and a one-click way
 * to the sale (quote, draft, PIX link). Both reads go through RLS; nothing renders when
 * the conversation has no CRM lead visible to the viewer.
 */
export function ConversationSaleBar({
  conversationId,
  transferred,
}: {
  conversationId: string;
  transferred: boolean;
}) {
  const [leadId, setLeadId] = useState<string | null>(null);
  const [captured, setCaptured] = useState<CapturedLeadData | null>(null);

  useEffect(() => {
    let active = true;
    setLeadId(null);
    setCaptured(null);
    void Promise.all([
      supabase
        .from("crm_leads")
        .select("id")
        .eq("conversation_id", conversationId)
        .eq("lifecycle_status", "active")
        .limit(1)
        .maybeSingle(),
      supabase.from("conversations").select("lead_data").eq("id", conversationId).maybeSingle(),
    ]).then(([leadResult, conversationResult]) => {
      if (!active) return;
      setLeadId((leadResult.data as { id?: string } | null)?.id ?? null);
      setCaptured(readCapturedLeadData(conversationResult.data?.lead_data));
    });
    return () => {
      active = false;
    };
  }, [conversationId]);

  if (!leadId) return null;

  return (
    <div
      aria-label="Contexto da venda"
      className="flex flex-wrap items-center justify-between gap-2 border-b bg-muted/30 px-3 py-2 text-xs md:px-4"
    >
      <div className="flex flex-wrap items-center gap-1.5">
        {transferred ? <Badge>Transferida pela IA</Badge> : null}
        {captured?.kind ? (
          <Badge variant="outline">
            {captured.kind === "company" ? "Empresa" : "Pessoa física / MEI"}
          </Badge>
        ) : null}
        {captured?.lives ? <Badge variant="outline">{captured.lives} vidas</Badge> : null}
        {!transferred && !captured?.kind && !captured?.lives ? (
          <span className="text-muted-foreground">Lead no CRM</span>
        ) : null}
      </div>
      <Button asChild size="sm" variant="outline" className="h-7">
        <Link to={sellerSaleHref(leadId)}>
          Abrir venda
          <ArrowUpRight className="ml-1 h-3 w-3" aria-hidden="true" />
        </Link>
      </Button>
    </div>
  );
}
