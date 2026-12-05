import { useState } from "react";
import { useQuery } from "@tanstack/react-query";
import { CreditCard, ExternalLink, Hand, Headset, Link2, Sparkles } from "lucide-react";
import { toast } from "sonner";
import {
  AlertDialog,
  AlertDialogAction,
  AlertDialogCancel,
  AlertDialogContent,
  AlertDialogDescription,
  AlertDialogFooter,
  AlertDialogHeader,
  AlertDialogTitle,
} from "@/components/ui/alert-dialog";
import { Button } from "@/components/ui/button";
import { ScrollArea } from "@/components/ui/scroll-area";
import { Skeleton } from "@/components/ui/skeleton";
import {
  Sheet,
  SheetContent,
  SheetDescription,
  SheetHeader,
  SheetTitle,
} from "@/components/ui/sheet";
import { TemperatureDot } from "@/components/crm/CrmBoard";
import type { Lead } from "@/components/crm/types";
import {
  fetchLeadHistory,
  isOverdue,
  phaseInfo,
  sendLeadLink,
  takeOverLead,
  type LeadProfile,
  type LinkKind,
  type PhaseKey,
} from "@/lib/eva/funnel-phases";

const LINK_COPY: Record<LinkKind, { button: string; title: string; description: string }> = {
  pagamento: {
    button: "Mandar link de pagamento",
    title: "Pedir o envio do link de pagamento?",
    description:
      "O pedido fica registrado e a fila de mensagens envia o link pelo WhatsApp, só se o número estiver validado.",
  },
  portal: {
    button: "Mandar link do portal",
    title: "Pedir o envio do link do portal?",
    description:
      "O pedido fica registrado e a fila de mensagens envia o link do portal pelo WhatsApp, só se o número estiver validado.",
  },
};

const dateTime = new Intl.DateTimeFormat("pt-BR", {
  day: "2-digit",
  month: "2-digit",
  hour: "2-digit",
  minute: "2-digit",
});
const formatWhen = (value: string | null) => {
  const parsed = value ? new Date(value) : null;
  return parsed && !Number.isNaN(parsed.getTime()) ? dateTime.format(parsed) : "";
};

function Field({ label, value }: { label: string; value: string | null }) {
  if (!value) return null;
  return (
    <div>
      <dt className="text-xs text-muted-foreground">{label}</dt>
      <dd className="text-sm font-medium">{value}</dd>
    </div>
  );
}

/** Painel lateral do funil inteligente: perfil completo, o que a Eva fez e por quê, e as ações. */
export function LeadFunnelPanel({
  lead,
  stageName,
  phase,
  profile,
  onClose,
  onOpenFull,
  onChanged,
}: {
  lead: Lead | null;
  stageName: string;
  phase: PhaseKey | null;
  profile: LeadProfile | undefined;
  onClose: () => void;
  onOpenFull: (lead: Lead) => void;
  onChanged: () => void;
}) {
  const [linkKind, setLinkKind] = useState<LinkKind | null>(null);
  const [busy, setBusy] = useState(false);
  const leadId = lead?.id ?? null;
  const history = useQuery({
    queryKey: ["crm-funnel-history", leadId],
    enabled: Boolean(leadId),
    staleTime: 15_000,
    retry: false,
    queryFn: () => fetchLeadHistory(leadId as string),
  });

  const takeOver = async () => {
    if (!lead) return;
    setBusy(true);
    try {
      await takeOverLead(lead.id);
      toast.success("Atendimento humano marcado. Você é o responsável por este lead.");
      onChanged();
    } catch {
      toast.error("Não foi possível assumir o atendimento. Tente de novo em instantes.");
    } finally {
      setBusy(false);
    }
  };

  const confirmLink = async () => {
    if (!lead || !linkKind) return;
    const kind = linkKind;
    setLinkKind(null);
    setBusy(true);
    try {
      await sendLeadLink(lead.id, kind);
      toast.success("Pedido de link registrado. O envio sai pela fila de mensagens.");
      onChanged();
    } catch {
      toast.error("Não foi possível registrar o pedido do link. Tente de novo em instantes.");
    } finally {
      setBusy(false);
    }
  };

  const info = phase ? phaseInfo(phase) : null;
  return (
    <>
      <Sheet open={Boolean(lead)} onOpenChange={(open) => !open && onClose()}>
        <SheetContent
          className="flex w-full flex-col p-0 sm:max-w-lg"
          data-testid="crm-painel-lead"
        >
          {lead ? (
            <>
              <SheetHeader className="border-b p-6 pr-12 text-left">
                <SheetTitle>{lead.contact_name}</SheetTitle>
                <SheetDescription>{lead.contact_number || "Sem telefone"}</SheetDescription>
                <div className="mt-2 flex flex-wrap items-center gap-2">
                  {info ? (
                    <span
                      className={`inline-flex items-center rounded-full border px-2.5 py-0.5 text-xs font-medium ${info.band}`}
                    >
                      {info.label}
                    </span>
                  ) : null}
                  <span className="text-xs text-muted-foreground">{stageName}</span>
                  <TemperatureDot temperature={profile?.temperature} />
                </div>
              </SheetHeader>
              <ScrollArea className="flex-1">
                <div className="space-y-6 p-6">
                  {profile?.withSeller ? (
                    <p
                      className="flex items-center gap-2 rounded-md bg-primary/10 px-3 py-2 text-sm font-medium text-primary"
                      data-testid="painel-atendimento-humano"
                    >
                      <Headset className="h-4 w-4 shrink-0" aria-hidden="true" />
                      {profile.humanAgent
                        ? `Atendimento humano: ${profile.humanAgent}`
                        : "Com vendedor"}
                    </p>
                  ) : null}

                  <section aria-label="Perfil">
                    <h3 className="mb-2 text-sm font-semibold">Perfil do contato</h3>
                    <dl className="grid grid-cols-2 gap-3">
                      <Field label="Intenção" value={profile?.intent ?? null} />
                      <Field label="Objeção" value={profile?.objection ?? null} />
                      <Field label="Plano sugerido" value={profile?.suggestedPlan ?? null} />
                      <Field label="Melhor horário" value={profile?.bestTime ?? null} />
                      <Field label="E-mail" value={lead.primary_email} />
                      <Field
                        label="Valor"
                        value={
                          lead.value === null
                            ? null
                            : lead.value.toLocaleString("pt-BR", {
                                style: "currency",
                                currency: "BRL",
                              })
                        }
                      />
                    </dl>
                    {profile?.nextAction ? (
                      <p className="mt-3 flex items-start gap-2 rounded-md border bg-muted/40 p-3 text-sm">
                        <Sparkles
                          className="mt-0.5 h-4 w-4 shrink-0 text-primary"
                          aria-hidden="true"
                        />
                        <span>
                          <span className="text-muted-foreground">Próxima ação da Eva: </span>
                          {profile.nextAction}
                        </span>
                      </p>
                    ) : null}
                    {isOverdue(profile) ? (
                      <p className="mt-2 text-xs text-destructive">
                        Este lead está parado além do prazo da etapa.
                      </p>
                    ) : null}
                  </section>

                  <section aria-label="Histórico da Eva">
                    <h3 className="mb-2 text-sm font-semibold">O que a Eva fez e por quê</h3>
                    {history.isLoading ? (
                      <div className="space-y-2" role="status" aria-label="Carregando histórico">
                        <Skeleton className="h-10 w-full" />
                        <Skeleton className="h-10 w-full" />
                      </div>
                    ) : history.isError ? (
                      <div className="rounded-md border border-dashed p-3 text-sm">
                        <p className="text-muted-foreground">
                          Não foi possível carregar o histórico agora.
                        </p>
                        <Button
                          size="sm"
                          variant="outline"
                          className="mt-2"
                          onClick={() => void history.refetch()}
                        >
                          Tentar novamente
                        </Button>
                      </div>
                    ) : (history.data ?? []).length === 0 ? (
                      <p className="rounded-md border border-dashed p-3 text-sm text-muted-foreground">
                        A Eva ainda não registrou ações para este lead.
                      </p>
                    ) : (
                      <ol className="space-y-2" data-testid="painel-historico">
                        {(history.data ?? []).map((event) => (
                          <li key={event.id} className="rounded-md border p-3 text-sm">
                            <div className="flex items-baseline justify-between gap-2">
                              <span className="font-medium">{event.action}</span>
                              <span className="shrink-0 text-xs text-muted-foreground">
                                {formatWhen(event.at)}
                              </span>
                            </div>
                            {event.reason ? (
                              <p className="mt-0.5 text-xs text-muted-foreground">
                                Por quê: {event.reason}
                              </p>
                            ) : null}
                          </li>
                        ))}
                      </ol>
                    )}
                  </section>
                </div>
              </ScrollArea>
              <div className="flex flex-col gap-2 border-t p-4">
                <Button
                  className="min-h-11"
                  onClick={() => void takeOver()}
                  disabled={busy || Boolean(profile?.withSeller)}
                  data-testid="painel-assumir"
                >
                  <Hand className="mr-2 h-4 w-4" aria-hidden="true" />
                  {profile?.withSeller ? "Já está em atendimento humano" : "Assumir atendimento"}
                </Button>
                <div className="grid gap-2 sm:grid-cols-2">
                  <Button
                    variant="outline"
                    className="min-h-11"
                    disabled={busy}
                    onClick={() => setLinkKind("pagamento")}
                    data-testid="painel-link-pagamento"
                  >
                    <CreditCard className="mr-2 h-4 w-4" aria-hidden="true" />
                    {LINK_COPY.pagamento.button}
                  </Button>
                  <Button
                    variant="outline"
                    className="min-h-11"
                    disabled={busy}
                    onClick={() => setLinkKind("portal")}
                    data-testid="painel-link-portal"
                  >
                    <Link2 className="mr-2 h-4 w-4" aria-hidden="true" />
                    {LINK_COPY.portal.button}
                  </Button>
                </div>
                <Button variant="ghost" className="min-h-11" onClick={() => onOpenFull(lead)}>
                  <ExternalLink className="mr-2 h-4 w-4" aria-hidden="true" />
                  Abrir ficha completa
                </Button>
              </div>
            </>
          ) : null}
        </SheetContent>
      </Sheet>

      <AlertDialog open={linkKind !== null} onOpenChange={(open) => !open && setLinkKind(null)}>
        <AlertDialogContent>
          <AlertDialogHeader>
            <AlertDialogTitle>{linkKind ? LINK_COPY[linkKind].title : ""}</AlertDialogTitle>
            <AlertDialogDescription>
              {linkKind ? LINK_COPY[linkKind].description : ""}
            </AlertDialogDescription>
          </AlertDialogHeader>
          <AlertDialogFooter>
            <AlertDialogCancel>Cancelar</AlertDialogCancel>
            <AlertDialogAction onClick={() => void confirmLink()}>Pedir envio</AlertDialogAction>
          </AlertDialogFooter>
        </AlertDialogContent>
      </AlertDialog>
    </>
  );
}
