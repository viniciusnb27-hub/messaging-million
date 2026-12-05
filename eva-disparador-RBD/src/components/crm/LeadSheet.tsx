import { useEffect, useState } from "react";
import { Hand, Save } from "lucide-react";
import { supabase } from "@/integrations/supabase/client";
import { evaRpc } from "@/integrations/supabase/rpc";
import { Button } from "@/components/ui/button";
import { ScrollArea } from "@/components/ui/scroll-area";
import {
  Sheet,
  SheetContent,
  SheetDescription,
  SheetFooter,
  SheetHeader,
  SheetTitle,
} from "@/components/ui/sheet";
import { Tabs, TabsContent, TabsList, TabsTrigger } from "@/components/ui/tabs";
import { toast } from "sonner";
import { describeRpcError } from "@/lib/eva/conversation-errors";
import type { Lead, Stage } from "./types";
import { DetailsTab } from "./lead-tabs/DetailsTab";
import { ConversationTab } from "./lead-tabs/ConversationTab";
import { TasksTab } from "./lead-tabs/TasksTab";
import { SaleTab } from "./lead-tabs/SaleTab";
import { useUserRole } from "@/hooks/useUserRole";
import { HistoryTab } from "./lead-tabs/HistoryTab";
import { LsxConfirmedPhoneLine } from "@/components/eva/LsxConfirmedPhone";

type Props = {
  lead: Lead | null;
  stages: Stage[];
  onClose: () => void;
  onSaved: (lead: Lead) => void;
  /** Tab shown when a lead opens; "sale" for the seller deep link. */
  initialTab?: "details" | "sale";
};

export function LeadSheet({ lead, stages, onClose, onSaved, initialTab = "details" }: Props) {
  const { isAdmin, isCLevel } = useUserRole();
  const [draft, setDraft] = useState<Lead | null>(lead);
  const [saving, setSaving] = useState(false);
  const [claiming, setClaiming] = useState(false);
  const [tab, setTab] = useState<string>(initialTab);

  useEffect(() => {
    setDraft(lead);
  }, [lead]);
  // Reset the tab only for another lead: the refresh after preparing a sale must keep the
  // seller on the Venda tab with the checkout step mounted.
  const leadId = lead?.id;
  useEffect(() => {
    setTab(initialTab);
  }, [leadId, initialTab]);

  const save = async () => {
    if (!draft) return;
    setSaving(true);
    const { data, error } = await supabase
      .from("crm_leads")
      .update({
        contact_name: draft.contact_name.trim(),
        contact_number: draft.contact_number?.trim() || "",
        primary_email: draft.primary_email?.trim() || null,
        stage_id: draft.stage_id,
        lifecycle_status: draft.lifecycle_status,
        value: draft.value,
        notes: draft.notes,
      })
      .eq("id", draft.id)
      .select()
      .single();
    setSaving(false);
    if (error)
      return toast.error(
        describeRpcError(error, "Não foi possível salvar o lead. Tente de novo em instantes."),
      );
    toast.success("Lead atualizado");
    onSaved(data as Lead);
  };

  const refreshLead = async () => {
    if (!draft) return;
    const { data } = await supabase.from("crm_leads").select("*").eq("id", draft.id).single();
    if (data) {
      const refreshed = data as Lead;
      setDraft(refreshed);
      onSaved(refreshed);
    }
  };

  const claimLead = async () => {
    if (!draft) return;
    setClaiming(true);
    const { data, error } = await evaRpc("claim_crm_lead_from_queue", { p_lead_id: draft.id });
    setClaiming(false);
    if (error)
      return toast.error(
        describeRpcError(error, "Não foi possível retirar este lead da fila. Tente de novo."),
      );
    toast.success("Lead retirado da fila e atribuído a você.");
    onSaved(data as Lead);
    setDraft(data as Lead);
  };

  return (
    <Sheet open={Boolean(lead)} onOpenChange={(open) => !open && onClose()}>
      <SheetContent className="flex w-full flex-col p-0 sm:max-w-2xl">
        {draft && (
          <>
            <SheetHeader className="border-b p-6 pr-12 text-left">
              <div className="flex items-start justify-between gap-4">
                <div>
                  <SheetTitle>{draft.contact_name}</SheetTitle>
                  <SheetDescription>{draft.contact_number}</SheetDescription>
                  <LsxConfirmedPhoneLine leadId={draft.id} />
                </div>
                {draft.lead_queue_id && !draft.assigned_seller_id ? (
                  <Button size="sm" onClick={claimLead} disabled={claiming}>
                    <Hand className="mr-2 h-4 w-4" />
                    {claiming ? "Retirando..." : "Puxar lead"}
                  </Button>
                ) : null}
              </div>
            </SheetHeader>

            <Tabs
              value={tab}
              onValueChange={setTab}
              className="flex flex-1 flex-col overflow-hidden"
            >
              {/* Five tabs do not fit 375 px: scroll sideways instead of clipping "Venda". */}
              <div className="overflow-x-auto border-b bg-muted/30 px-4 py-2 sm:px-6">
                <TabsList className="w-max">
                  <TabsTrigger value="details">Detalhes</TabsTrigger>
                  <TabsTrigger value="conversation">Conversas</TabsTrigger>
                  <TabsTrigger value="tasks">Tarefas</TabsTrigger>
                  <TabsTrigger value="sale">Venda</TabsTrigger>
                  <TabsTrigger value="history">Histórico</TabsTrigger>
                </TabsList>
              </div>

              <ScrollArea className="flex-1">
                <div className="p-6">
                  <TabsContent value="details" className="mt-0">
                    <DetailsTab draft={draft} stages={stages} onChange={setDraft} />
                  </TabsContent>
                  <TabsContent value="conversation" className="mt-0">
                    <ConversationTab
                      leadId={draft.id}
                      conversationId={draft.conversation_id}
                      onReconciled={refreshLead}
                    />
                  </TabsContent>
                  <TabsContent value="tasks" className="mt-0">
                    <TasksTab leadId={draft.id} />
                  </TabsContent>
                  <TabsContent value="sale" className="mt-0">
                    <SaleTab
                      lead={draft}
                      onChanged={refreshLead}
                      showAdminTools={isAdmin || isCLevel}
                    />
                  </TabsContent>
                  <TabsContent value="history" className="mt-0">
                    <HistoryTab leadId={draft.id} refreshKey={draft.updated_at} />
                  </TabsContent>
                </div>
              </ScrollArea>
            </Tabs>

            {tab === "details" && (
              <SheetFooter className="border-t p-4">
                <Button onClick={save} disabled={saving || !draft.contact_name.trim()}>
                  <Save className="mr-2 h-4 w-4" />
                  {saving ? "Salvando..." : "Salvar alterações"}
                </Button>
              </SheetFooter>
            )}
          </>
        )}
      </SheetContent>
    </Sheet>
  );
}
