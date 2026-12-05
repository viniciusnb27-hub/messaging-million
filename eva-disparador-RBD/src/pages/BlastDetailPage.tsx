import { useCallback, useEffect, useRef, useState } from "react";
import { useParams, useNavigate } from "react-router-dom";
import { useQueryClient } from "@tanstack/react-query";
import { supabase } from "@/integrations/supabase/client";
import {
  AlertDialog,
  AlertDialogCancel,
  AlertDialogContent,
  AlertDialogDescription,
  AlertDialogFooter,
  AlertDialogHeader,
  AlertDialogTitle,
} from "@/components/ui/alert-dialog";
import { Button } from "@/components/ui/button";
import { Card, CardContent, CardHeader, CardTitle } from "@/components/ui/card";
import { Progress } from "@/components/ui/progress";
import {
  Table,
  TableBody,
  TableCell,
  TableHead,
  TableHeader,
  TableRow,
} from "@/components/ui/table";
import {
  Pause,
  StopCircle,
  Download,
  ArrowLeft,
  CheckCircle2,
  RotateCcw,
  XCircle,
  ShieldAlert,
  Users,
} from "lucide-react";
import { toast } from "sonner";
import { CAMPAIGN_STATUS_LABELS } from "@/lib/eva/campaign-status-labels";
import { describeRpcError } from "@/lib/eva/conversation-errors";
import type { RealtimePostgresChangesPayload } from "@supabase/supabase-js";
import { GlassCard, MetricCard, PageHeader } from "@/components/eva";
import { fetchAllPages, fetchInChunks } from "@/lib/blasts/paged-fetch";
import { summarizeCampaignMetrics, type CampaignMetricLead } from "@/lib/blasts/campaign-metrics";
import {
  readCampaignReceipts,
  type CampaignReceiptReadModel,
} from "@/lib/blasts/campaign-receipts";
import { CampaignLaunchPanel } from "@/components/eva/CampaignLaunchPanel";
import { CampaignLivePanel } from "@/components/eva/CampaignLivePanel";
import { campaignLaunchQueryKey, campaignLiveQueryKey } from "@/lib/eva/campaign-launch-client";

export default function BlastDetailPage() {
  const { id } = useParams();
  const navigate = useNavigate();
  const queryClient = useQueryClient();
  const [campaign, setCampaign] = useState<any>(null);
  const [contacts, setContacts] = useState<any[]>([]);
  const [contactsCampaignId, setContactsCampaignId] = useState<string | null>(null);
  const [contactsError, setContactsError] = useState<string | null>(null);
  const [linkedLeads, setLinkedLeads] = useState<CampaignMetricLead[]>([]);
  const [loading, setLoading] = useState(true);
  const [resolvingContactId, setResolvingContactId] = useState<string | null>(null);
  const [receipts, setReceipts] = useState<CampaignReceiptReadModel | null>(null);
  const [receiptsError, setReceiptsError] = useState(false);
  const [receiptsLoading, setReceiptsLoading] = useState(false);
  const [receiptsQueried, setReceiptsQueried] = useState(false);
  const [cancelling, setCancelling] = useState(false);
  const [confirmAction, setConfirmAction] = useState<
    { kind: "cancel_campaign" } | { kind: "retry_contact"; contactId: string } | null
  >(null);
  const receiptEpoch = useRef(0);
  const campaignLoadEpoch = useRef(0);
  const receiptInFlight = useRef(false);
  const receiptRefreshQueued = useRef(false);
  const receiptRefreshRef = useRef<() => Promise<void>>(async () => {});
  const receiptTargetKey =
    contactsCampaignId === id
      ? contacts
          .map((contact: any) => String(contact.id))
          .sort()
          .join(",")
      : "";

  useEffect(() => {
    if (!id) return;
    const loadEpoch = campaignLoadEpoch.current + 1;
    campaignLoadEpoch.current = loadEpoch;
    setLoading(true);
    setContactsCampaignId(null);

    const fetch = async () => {
      const { data: camp } = await supabase
        .from("blast_campaigns")
        .select("*, agents(name)")
        .eq("id", id)
        .single();
      if (loadEpoch !== campaignLoadEpoch.current) return;
      setCampaign(camp);

      const { data: conts, error: contactsQueryError } = await fetchAllPages((from, to) =>
        supabase
          .from("blast_contacts")
          .select(
            "*, devices!blast_contacts_sent_device_id_fkey(name, phone_number, instance_name)",
          )
          .eq("campaign_id", id)
          .order("sent_at", { ascending: false })
          .order("id")
          .range(from, to),
      );
      if (loadEpoch !== campaignLoadEpoch.current) return;
      if (contactsQueryError) {
        setContactsError("Não foi possível carregar os contatos da campanha. Tente novamente.");
        setContacts([]);
      } else {
        setContactsError(null);
        setContacts(conts ?? []);
      }
      setContactsCampaignId(id);
      const leadIds = [
        ...new Set((conts ?? []).map((contact: any) => contact.lead_id).filter(Boolean)),
      ];
      if (leadIds.length > 0) {
        const { data: leads } = await fetchInChunks(leadIds as string[], (chunk) =>
          supabase.from("crm_leads").select("id, lifecycle_status").in("id", chunk),
        );
        if (loadEpoch !== campaignLoadEpoch.current) return;
        setLinkedLeads((leads ?? []) as CampaignMetricLead[]);
      } else {
        if (loadEpoch !== campaignLoadEpoch.current) return;
        setLinkedLeads([]);
      }
      if (loadEpoch !== campaignLoadEpoch.current) return;
      setLoading(false);
    };
    fetch();

    // Realtime for campaign updates
    const campChannel = supabase
      .channel(`campaign-${id}`)
      .on(
        "postgres_changes",
        {
          event: "UPDATE",
          schema: "public",
          table: "blast_campaigns",
          filter: `id=eq.${id}`,
        },
        (payload: RealtimePostgresChangesPayload<any>) => {
          setCampaign((prev: any) => (prev ? { ...prev, ...payload.new } : payload.new));
        },
      )
      .subscribe();

    // Realtime for contact updates
    const contChannel = supabase
      .channel(`contacts-${id}`)
      .on(
        "postgres_changes",
        {
          event: "UPDATE",
          schema: "public",
          table: "blast_contacts",
          filter: `campaign_id=eq.${id}`,
        },
        (payload: RealtimePostgresChangesPayload<any>) => {
          setContacts((prev) =>
            prev.map((c) => (c.id === payload.new.id ? { ...c, ...payload.new } : c)),
          );
        },
      )
      .subscribe();

    return () => {
      supabase.removeChannel(campChannel);
      supabase.removeChannel(contChannel);
    };
  }, [id]);

  const refreshReceipts = useCallback(async () => {
    if (!id || !receiptTargetKey || document.visibilityState !== "visible") return;
    if (receiptInFlight.current) {
      receiptRefreshQueued.current = true;
      return;
    }
    const epoch = receiptEpoch.current;
    const targetIds = receiptTargetKey.split(",");
    receiptInFlight.current = true;
    setReceiptsLoading(true);
    setReceiptsQueried(true);
    try {
      const model = await readCampaignReceipts(id, targetIds);
      if (model && epoch === receiptEpoch.current) {
        setReceipts(model);
        setReceiptsError(false);
      }
    } catch {
      if (epoch === receiptEpoch.current) setReceiptsError(true);
    } finally {
      receiptInFlight.current = false;
      if (epoch === receiptEpoch.current) setReceiptsLoading(false);
      if (receiptRefreshQueued.current) {
        receiptRefreshQueued.current = false;
        void receiptRefreshRef.current();
      }
    }
  }, [id, receiptTargetKey]);

  receiptRefreshRef.current = refreshReceipts;

  useEffect(() => {
    receiptEpoch.current += 1;
    receiptRefreshQueued.current = false;
    setReceipts(null);
    setReceiptsError(false);
    setReceiptsQueried(false);
    setReceiptsLoading(false);
    if (!id || loading || !receiptTargetKey) return;
    void refreshReceipts();
    const timer = window.setInterval(() => void refreshReceipts(), 15_000);
    return () => {
      window.clearInterval(timer);
      receiptRefreshQueued.current = false;
      receiptEpoch.current += 1;
    };
  }, [id, loading, receiptTargetKey, refreshReceipts]);

  // Status mudou (disparo, pausa automática, fim): recarrega aprovação e painel ao vivo.
  const campaignStatus = campaign?.status ?? null;
  const campaignPauseCode = campaign?.pause_code ?? null;
  useEffect(() => {
    if (!id || !campaignStatus) return;
    void queryClient.invalidateQueries({ queryKey: campaignLaunchQueryKey(id) });
    void queryClient.invalidateQueries({ queryKey: campaignLiveQueryKey(id) });
  }, [id, campaignStatus, campaignPauseCode, queryClient]);

  const pauseCampaign = async () => {
    if (!id) return;
    const { error } = await supabase.rpc("control_blast_campaign", {
      p_campaign_id: id,
      p_action: "pause",
    });
    if (error) {
      toast.error(describeRpcError(error, "Não foi possível pausar a campanha."));
      return;
    }
    toast.success("Campanha pausada");
  };

  const cancelCampaign = async () => {
    if (!id || cancelling) return;
    setCancelling(true);
    const { error } = await supabase.rpc("control_blast_campaign", {
      p_campaign_id: id,
      p_action: "cancel",
    });
    setCancelling(false);
    if (error) {
      toast.error(describeRpcError(error, "Não foi possível cancelar a campanha."));
      return;
    }
    toast.success("Cancelamento solicitado. Envios já iniciados serão finalizados com segurança.");
  };

  const resolveContact = async (
    contactId: string,
    resolution: "mark_sent" | "retry" | "cancel",
  ) => {
    if (resolvingContactId !== null) return;
    setResolvingContactId(contactId);
    const { error } = await supabase.functions.invoke("resolve-blast-contact", {
      body: { contact_id: contactId, resolution },
    });
    setResolvingContactId(null);
    if (error) {
      toast.error(describeRpcError(error, "Não foi possível atualizar o contato."));
      return;
    }
    toast.success(
      resolution === "mark_sent"
        ? "Contato confirmado como enviado."
        : resolution === "retry"
          ? "Contato liberado para nova tentativa."
          : "Contato cancelado.",
    );
  };

  const exportCSV = () => {
    const headers = ["Nome", "Telefone", "Número de envio", "Status", "Erro", "Enviado em"];
    const rows = contacts.map((c) => [
      c.name || "",
      c.phone,
      c.devices?.phone_number || c.devices?.name || "",
      c.status,
      c.error_message || "",
      c.sent_at ? new Date(c.sent_at).toLocaleString("pt-BR") : "",
    ]);
    const csv = [headers, ...rows].map((r) => r.join(",")).join("\n");
    const blob = new Blob([csv], { type: "text/csv" });
    const url = URL.createObjectURL(blob);
    const a = document.createElement("a");
    a.href = url;
    a.download = `campanha-${id}.csv`;
    a.click();
    URL.revokeObjectURL(url);
  };

  if (loading || !campaign) {
    return (
      <div className="flex justify-center py-12">
        <div className="h-8 w-8 animate-spin rounded-full border-4 border-primary border-t-transparent" />
      </div>
    );
  }

  // Delivery and commercial outcome are intentionally distinct: a closed
  // customer comes only from the CRM-linked lead in a `won` state.
  const metrics = summarizeCampaignMetrics(campaign.total_contacts, contacts, linkedLeads);
  const sentCount = metrics.sent;
  const errorCount = contacts.filter((c: any) => c.status === "error").length;
  const pendingCount = contacts.filter((c: any) =>
    ["pending", "processing"].includes(c.status),
  ).length;
  const unknownCount = contacts.filter((c: any) => c.status === "delivery_unknown").length;
  const cancellationPending = String(campaign.error_message ?? "").startsWith(
    "Cancelamento em andamento",
  );
  const totalContacts = metrics.total;
  const progress = metrics.progress;
  const contactStatusColors: Record<string, string> = {
    pending: "text-muted-foreground",
    sent: "text-primary",
    error: "text-destructive",
    replied: "text-info",
    processing: "text-accent",
    delivery_unknown: "text-warning",
    cancelled: "text-muted-foreground",
  };

  const contactStatusLabels: Record<string, string> = {
    pending: "Pendente",
    processing: "Processando",
    sent: "Enviado",
    error: "Erro",
    replied: "Respondido",
    delivery_unknown: "Sem confirmação",
    cancelled: "Cancelado",
  };

  return (
    <div className="space-y-6">
      <PageHeader
        eyebrow="Operação da campanha"
        title={campaign.name}
        description={`Agente responsável: ${campaign.agents?.name || "Agente não informado"}`}
        meta={[
          {
            label: "Status",
            value: cancellationPending
              ? "cancelando"
              : (CAMPAIGN_STATUS_LABELS[campaign.status] ?? campaign.status),
            tone:
              campaign.status === "completed"
                ? "success"
                : campaign.status === "error"
                  ? "danger"
                  : "info",
          },
          ...(campaign.scheduled_at && campaign.status === "pending"
            ? [
                {
                  label: "Agendada",
                  value: `${new Date(campaign.scheduled_at).toLocaleString("pt-BR", {
                    timeZone: "America/Sao_Paulo",
                    day: "2-digit",
                    month: "2-digit",
                    hour: "2-digit",
                    minute: "2-digit",
                  })} (Brasília)`,
                  tone: "neutral" as const,
                },
              ]
            : []),
        ]}
        actions={
          <>
            <Button variant="ghost" onClick={() => navigate("/blasts")}>
              <ArrowLeft className="mr-1 h-4 w-4" />
              Campanhas
            </Button>
            {/* Iniciar e continuar passam pela checagem pré-disparo (painel abaixo). */}
            {campaign.status === "running" && (
              <Button variant="outline" onClick={pauseCampaign}>
                <Pause className="mr-1 h-4 w-4" />
                Pausar
              </Button>
            )}
            {["running", "paused"].includes(campaign.status) && !cancellationPending && (
              <Button
                variant="destructive"
                disabled={cancelling}
                onClick={() => setConfirmAction({ kind: "cancel_campaign" })}
              >
                <StopCircle className="mr-1 h-4 w-4" />
                Cancelar
              </Button>
            )}
            <Button variant="outline" onClick={exportCSV}>
              <Download className="mr-1 h-4 w-4" />
              Exportar CSV
            </Button>
          </>
        }
      />

      {campaign.error_message && (
        <p className="rounded-lg border border-destructive/30 bg-destructive/10 px-4 py-3 text-sm text-destructive">
          {campaign.error_message}
        </p>
      )}

      {unknownCount > 0 && (
        <div className="flex items-start gap-3 rounded-lg border border-warning/35 bg-warning/10 px-4 py-3 text-sm text-warning">
          <ShieldAlert className="mt-0.5 h-4 w-4 shrink-0" />
          <div>
            <p className="font-semibold">Há {unknownCount} envio(s) sem confirmação.</p>
            <p className="mt-1 text-xs opacity-90">
              Para evitar mensagens duplicadas, confirme o resultado ou autorize uma nova tentativa.
            </p>
          </div>
        </div>
      )}

      {["pending", "paused"].includes(campaign.status) && !cancellationPending && id ? (
        <CampaignLaunchPanel campaignId={id} />
      ) : null}

      {(campaign.started_at || ["running", "paused", "completed"].includes(campaign.status)) &&
      id ? (
        <CampaignLivePanel campaignId={id} />
      ) : null}

      {/* Progress */}
      <GlassCard className="p-5">
        <div>
          <Progress value={progress} className="h-3 mb-2" />
          <p className="text-sm text-muted-foreground">
            {contactsError
              ? "Detalhamento indisponível até a consulta ser recuperada."
              : `${sentCount} de ${totalContacts} enviados · ${metrics.remaining} restantes`}
          </p>
        </div>
      </GlassCard>

      {/* Stats */}
      <div className="grid grid-cols-2 gap-4 lg:grid-cols-6">
        {[
          { label: "Total", value: totalContacts, icon: Users, tone: "neutral" as const },
          {
            label: "Enviados",
            value: contactsError ? "—" : sentCount,
            icon: CheckCircle2,
            tone: "success" as const,
          },
          {
            label: "Erros",
            value: contactsError ? "—" : errorCount,
            icon: XCircle,
            tone: "danger" as const,
          },
          {
            label: "Pendentes",
            value: contactsError ? "—" : pendingCount,
            icon: RotateCcw,
            tone: "info" as const,
          },
          {
            label: "Respostas",
            value: contactsError ? "—" : metrics.replies,
            icon: Users,
            tone: "info" as const,
          },
          {
            label: "Fechados (CRM)",
            value: contactsError ? "—" : metrics.closedCustomers,
            icon: CheckCircle2,
            tone: "success" as const,
          },
          {
            label: "Sem confirmação",
            value: contactsError ? "—" : unknownCount,
            icon: ShieldAlert,
            tone: "warning" as const,
          },
        ].map((s) => (
          <MetricCard key={s.label} label={s.label} value={s.value} icon={s.icon} tone={s.tone} />
        ))}
      </div>

      {/* Contacts table */}
      <Card className="rounded-[1.5rem] border-border bg-foreground/[0.04] shadow-[0_20px_80px_rgba(0,0,0,0.24)] backdrop-blur-2xl">
        <CardHeader>
          <div className="flex items-center justify-between gap-3">
            <div>
              <CardTitle className="text-base">Contatos</CardTitle>
              <p className="mt-1 text-xs text-muted-foreground">
                Comprovantes dos contatos exibidos
              </p>
            </div>
            <Button
              variant="outline"
              size="sm"
              onClick={() => void refreshReceipts()}
              disabled={receiptsLoading}
            >
              <RotateCcw className="mr-1 h-3.5 w-3.5" />
              Atualizar comprovantes
            </Button>
          </div>
        </CardHeader>
        <CardContent>
          <div className="mb-4 rounded-lg border border-border bg-foreground/[0.02] p-3 text-xs">
            {receiptsError ? (
              <span className="text-destructive">
                Comprovantes indisponíveis no momento (N-D), não equivalem a zero.
              </span>
            ) : receipts ? (
              <span>
                Entrega observada: {receipts.unique_delivered_messages} mensagens distintas ·
                leitura observada: {receipts.unique_read_messages} mensagens distintas
              </span>
            ) : receiptsLoading || !receiptsQueried ? (
              <span className="text-muted-foreground">
                {receiptsLoading ? "Carregando comprovantes…" : "Não consultado"}
              </span>
            ) : (
              <span className="text-muted-foreground">Sem comprovante observado</span>
            )}
            <span className="ml-2 text-muted-foreground">
              Os horários são observações da EVA, não o horário real do provedor.
            </span>
          </div>
          {contactsError ? (
            <div
              role="alert"
              className="mb-3 rounded-md border border-destructive/40 p-3 text-sm text-destructive"
            >
              {contactsError}
              <Button
                variant="link"
                className="ml-2 h-auto p-0"
                onClick={() => window.location.reload()}
              >
                Tentar novamente
              </Button>
            </div>
          ) : null}
          <div className="border rounded-lg overflow-hidden max-h-96 overflow-y-auto">
            <Table>
              <TableHeader>
                <TableRow>
                  <TableHead>Nome</TableHead>
                  <TableHead>Telefone</TableHead>
                  <TableHead>Número de envio</TableHead>
                  <TableHead>Status</TableHead>
                  <TableHead>Tentativas</TableHead>
                  <TableHead>Erro</TableHead>
                  <TableHead>Enviado em</TableHead>
                  <TableHead>Comprovante observado</TableHead>
                  <TableHead className="text-right">Ações</TableHead>
                </TableRow>
              </TableHeader>
              <TableBody>
                {contacts.map((c: any) => (
                  <TableRow key={c.id}>
                    <TableCell className="text-sm">{c.name || "-"}</TableCell>
                    <TableCell className="text-sm font-mono">{c.phone}</TableCell>
                    <TableCell className="text-xs">
                      {c.devices?.phone_number || c.devices?.name || "-"}
                    </TableCell>
                    <TableCell>
                      <span
                        className={`text-sm font-medium ${contactStatusColors[c.status] || ""}`}
                      >
                        {contactStatusLabels[c.status] || c.status}
                      </span>
                    </TableCell>
                    <TableCell className="text-xs">{c.attempt_count ?? 0}</TableCell>
                    <TableCell className="text-xs text-destructive max-w-32 truncate">
                      {c.error_message || "-"}
                    </TableCell>
                    <TableCell className="text-xs">
                      {c.sent_at
                        ? new Date(c.sent_at).toLocaleString("pt-BR")
                        : c.last_attempt_at
                          ? `Tentativa em ${new Date(c.last_attempt_at).toLocaleString("pt-BR")}`
                          : "-"}
                    </TableCell>
                    <TableCell className="text-xs">
                      {(() => {
                        const receipt = receipts?.contacts.find(
                          (item) => item.contact_id === String(c.id),
                        );
                        if (receiptsError) return "Indisponível (N-D)";
                        if (!receiptsQueried || receiptsLoading)
                          return receiptsLoading ? "Carregando…" : "Não consultado";
                        if (!receipt) return "Sem comprovante observado";
                        if (receipt.read_observed_at)
                          return `Leitura observada em ${new Date(receipt.read_observed_at).toLocaleString("pt-BR")}`;
                        if (receipt.delivered_observed_at)
                          return `Entrega observada em ${new Date(receipt.delivered_observed_at).toLocaleString("pt-BR")}`;
                        return "Sem comprovante observado";
                      })()}
                    </TableCell>
                    <TableCell>
                      {c.status === "delivery_unknown" ? (
                        <div className="flex justify-end gap-1">
                          <Button
                            size="icon"
                            variant="ghost"
                            disabled={resolvingContactId === c.id}
                            onClick={() => resolveContact(c.id, "mark_sent")}
                            title="Confirmar como enviado"
                          >
                            <CheckCircle2 className="h-4 w-4 text-success" />
                          </Button>
                          {c.metadata?.cancel_requested !== true && (
                            <Button
                              size="icon"
                              variant="ghost"
                              disabled={resolvingContactId !== null}
                              onClick={() =>
                                setConfirmAction({ kind: "retry_contact", contactId: c.id })
                              }
                              title="Tentar novamente"
                            >
                              <RotateCcw className="h-4 w-4 text-primary" />
                            </Button>
                          )}
                          <Button
                            size="icon"
                            variant="ghost"
                            disabled={resolvingContactId === c.id}
                            onClick={() => resolveContact(c.id, "cancel")}
                            title="Cancelar contato"
                          >
                            <XCircle className="h-4 w-4 text-destructive" />
                          </Button>
                        </div>
                      ) : null}
                    </TableCell>
                  </TableRow>
                ))}
              </TableBody>
            </Table>
          </div>
        </CardContent>
      </Card>

      <AlertDialog
        open={confirmAction !== null}
        onOpenChange={(open) => (open ? null : setConfirmAction(null))}
      >
        <AlertDialogContent>
          <AlertDialogHeader>
            <AlertDialogTitle>
              {confirmAction?.kind === "cancel_campaign"
                ? "Cancelar a campanha?"
                : "Tentar este contato de novo?"}
            </AlertDialogTitle>
            <AlertDialogDescription>
              {confirmAction?.kind === "cancel_campaign"
                ? "Os contatos que ainda não receberam deixam de ser enviados. Envios já iniciados são finalizados com segurança. Não dá para desfazer."
                : "A mensagem pode já ter chegado ao contato. Reenviar pode duplicar a mensagem. Confira antes de continuar."}
            </AlertDialogDescription>
          </AlertDialogHeader>
          <AlertDialogFooter>
            <AlertDialogCancel>Voltar</AlertDialogCancel>
            <Button
              variant={confirmAction?.kind === "cancel_campaign" ? "destructive" : "default"}
              onClick={() => {
                const action = confirmAction;
                setConfirmAction(null);
                if (action?.kind === "cancel_campaign") void cancelCampaign();
                else if (action) void resolveContact(action.contactId, "retry");
              }}
            >
              {confirmAction?.kind === "cancel_campaign" ? "Cancelar campanha" : "Tentar de novo"}
            </Button>
          </AlertDialogFooter>
        </AlertDialogContent>
      </AlertDialog>
    </div>
  );
}
