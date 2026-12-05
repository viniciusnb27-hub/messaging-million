import { useEffect, useMemo, useState } from "react";
import { supabase } from "@/integrations/supabase/client";
import { Badge } from "@/components/ui/badge";
import { readCapturedLeadData, type CapturedLeadData } from "@/lib/eva/seller-sale";
import type { Lead } from "../types";
import { ErpIntegrationTab } from "./ErpIntegrationTab";
import { NativeSalePreparationSection } from "./NativeSalePreparationSection";
import { SellerProposalSection } from "./SellerProposalSection";
import { HandoffBriefPanel } from "./HandoffBriefPanel";
import { SemConversaAviso } from "./SemConversaAviso";
import { useEvaV11Runtime } from "@/hooks/useEvaV11Runtime";
import { hasEvaV11Flag } from "@/lib/eva/v11/runtime";
import { FLAG_VENDEDOR_NOVA_VENDA, clearPrefill, peekPrefill } from "@/lib/eva/vendedor-nova-venda";

/**
 * The seller's sale flow for one lead (owner decision 2026-10-16): assemble a proposal
 * that the customer accepts and pays in the patient portal. The seller never issues a
 * charge or sends a payment link. The direct checkout and the legacy ERP form stay
 * available only to administrators.
 */
export function SaleTab({
  lead,
  onChanged,
  showAdminTools,
}: {
  lead: Lead;
  onChanged: () => void;
  showAdminTools: boolean;
}) {
  const [captured, setCaptured] = useState<CapturedLeadData | null>(null);
  // Nova venda do vendedor (flag eva.vendedor_nova_venda): plano, vidas e documento vêm do
  // formulário; o CPF/CNPJ passa pela sessão do navegador (nunca pela URL) e é lido uma vez.
  const runtime = useEvaV11Runtime();
  const novaVendaOn = hasEvaV11Flag(runtime.data, FLAG_VENDEDOR_NOVA_VENDA);
  const prefill = useMemo(() => peekPrefill(lead.id), [lead.id]);
  useEffect(() => {
    clearPrefill(lead.id);
  }, [lead.id]);
  const semConversa = Boolean(prefill?.semConversa) || (novaVendaOn && !lead.conversation_id);
  const lives = captured?.lives ?? prefill?.lives ?? null;
  const kind =
    captured?.kind ?? (prefill ? (prefill.kind === "COMPANY" ? "company" : "person") : null);

  useEffect(() => {
    let active = true;
    setCaptured(null);
    if (!lead.conversation_id) return;
    void supabase
      .from("conversations")
      .select("lead_data")
      .eq("id", lead.conversation_id)
      .maybeSingle()
      .then(({ data }) => {
        if (active) setCaptured(readCapturedLeadData(data?.lead_data));
      });
    return () => {
      active = false;
    };
  }, [lead.conversation_id]);

  return (
    <section className="space-y-5">
      {captured && (captured.lives || captured.kind) ? (
        <div
          className="flex flex-wrap items-center gap-2 text-sm"
          aria-label="Dados coletados pela IA"
        >
          <span className="text-muted-foreground">A IA coletou:</span>
          {captured.kind ? (
            <Badge variant="outline">
              {captured.kind === "company" ? "Empresa" : "Pessoa física / MEI"}
            </Badge>
          ) : null}
          {captured.lives ? <Badge variant="outline">{captured.lives} vidas</Badge> : null}
          {captured.hasDocument ? <Badge variant="outline">documento informado</Badge> : null}
        </div>
      ) : null}
      {semConversa ? <SemConversaAviso /> : null}
      <HandoffBriefPanel key={`brief-${lead.id}`} empresaId={lead.empresa_id} leadId={lead.id} />
      <SellerProposalSection
        key={lead.id}
        empresaId={lead.empresa_id}
        leadId={lead.id}
        capturedLives={lives}
        capturedKind={kind}
        initialPlan={prefill?.plan}
        initialDocument={prefill?.document}
        initialCompanyName={prefill?.kind === "COMPANY" ? prefill.name : undefined}
        conversationId={lead.conversation_id}
        contactName={lead.contact_name}
      />
      {showAdminTools ? (
        <details className="rounded-lg border p-4">
          <summary className="cursor-pointer text-sm font-medium">
            Venda direta com checkout (só administração)
          </summary>
          <div className="mt-4">
            <NativeSalePreparationSection key={lead.id} lead={lead} onChanged={onChanged} />
          </div>
        </details>
      ) : null}
      {showAdminTools ? (
        <details className="rounded-lg border p-4">
          <summary className="cursor-pointer text-sm font-medium">
            Integração ERP (legado, só administração)
          </summary>
          <div className="mt-4">
            <ErpIntegrationTab lead={lead} onChanged={onChanged} />
          </div>
        </details>
      ) : null}
    </section>
  );
}
