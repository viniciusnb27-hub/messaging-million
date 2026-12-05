import { isValidElement, useState } from "react";
import { useQuery } from "@tanstack/react-query";
import { useParams } from "react-router-dom";
import { Clock3, Link2, UserRound } from "lucide-react";
import { GlassCard, StatusBadge } from "@/components/eva";
import { ClinicCourtesyCard } from "@/components/eva/ClinicCourtesyCard";
import { ClinicEmergencyStaffCancelCard } from "@/components/eva/ClinicEmergencyStaffCancelCard";
import { hasEvaV11Capability } from "@/lib/eva/v11/runtime";
import { PatientAccessLinkCard } from "@/components/eva/PatientAccessLinkCard";
import { LeadDuplicatesCard } from "@/components/eva/LeadDuplicatesCard";
import { ClinicLsxProfileMirrorCard } from "@/components/eva/ClinicLsxProfileMirrorCard";
import { LsxConfirmedPhoneCard } from "@/components/eva/LsxConfirmedPhone";
import { Customer360TimelineTab } from "@/components/eva/Customer360TimelineTab";
import { NextBestActionPanel } from "@/components/eva/crm-intelligence/NextBestActionPanel";
import { useEvaNextBestActions } from "@/hooks/useEvaCrmIntelligence";
import { Tabs, TabsContent, TabsList, TabsTrigger } from "@/components/ui/tabs";
import { useEvaV11Runtime } from "@/hooks/useEvaV11Runtime";
import { ClientStatusBadge } from "@/components/eva/ds/ClientStatusBadge";
import { fetchClientStatuses } from "@/lib/eva/lead-ownership";
import { useEvaCustomer360 } from "@/lib/eva/operating-core";
import { BlacklistBadge } from "@/components/eva/BlacklistBadge";

function text(value: unknown) {
  return typeof value === "string" && value.trim() ? value : "—";
}

function date(value: unknown) {
  if (typeof value !== "string") return "—";
  const parsed = new Date(value);
  return Number.isNaN(parsed.getTime()) ? value : parsed.toLocaleString("pt-BR");
}

export default function Customer360V11Page() {
  const { id } = useParams();
  const [tab, setTab] = useState("resumo");
  const runtime = useEvaV11Runtime();
  const customer = useEvaCustomer360(runtime.data?.empresaId, id);
  const nextBestActions = useEvaNextBestActions(runtime.data?.empresaId, id);
  // Status único do cliente (eva_client_status), o mesmo da lista de Clientes.
  const clientStatus = useQuery({
    queryKey: ["eva-client-status", runtime.data?.empresaId, id],
    enabled: Boolean(runtime.data?.empresaId && id),
    staleTime: 15_000,
    retry: false,
    queryFn: () => fetchClientStatuses(runtime.data?.empresaId as string, [id as string]),
  });
  const data = customer.data;
  const profile = data?.customer ?? {};

  return (
    <div className="space-y-6">
      <div>
        <h1 className="text-2xl font-semibold tracking-tight">Visão 360 do cliente</h1>
        <p className="mt-1 text-sm text-muted-foreground">
          Dados do cliente, outros contatos, relacionamentos e histórico na EVA.
        </p>
      </div>

      {customer.error ? (
        <GlassCard className="p-5 text-sm text-destructive">
          {customer.error instanceof Error
            ? customer.error.message
            : "Falha ao carregar Customer360."}
        </GlassCard>
      ) : null}

      <Tabs value={tab} onValueChange={setTab} className="space-y-6">
        <TabsList>
          <TabsTrigger value="resumo">Resumo</TabsTrigger>
          <TabsTrigger value="linha-do-tempo">Linha do tempo</TabsTrigger>
        </TabsList>
        <TabsContent value="linha-do-tempo">
          <Customer360TimelineTab
            empresaId={runtime.data?.empresaId}
            leadId={id}
            active={tab === "linha-do-tempo"}
          />
        </TabsContent>
        <TabsContent value="resumo" className="space-y-6">
          {runtime.data?.empresaId && id ? (
            <ClinicEmergencyStaffCancelCard
              empresaId={runtime.data.empresaId}
              clientId={id}
              enabled={hasEvaV11Capability(runtime.data, "clinic.pa.cancel")}
            />
          ) : null}
          {runtime.data?.empresaId && id ? (
            <ClinicCourtesyCard empresaId={runtime.data.empresaId} clientId={id} />
          ) : null}
          {runtime.data?.empresaId && id && runtime.data.ownerCLevel === true ? (
            <PatientAccessLinkCard empresaId={runtime.data.empresaId} clientId={id} />
          ) : null}
          <LeadDuplicatesCard empresaId={runtime.data?.empresaId} leadId={id} />
          {runtime.data?.empresaId && id ? (
            <ClinicLsxProfileMirrorCard empresaId={runtime.data.empresaId} clientId={id} />
          ) : null}
          <LsxConfirmedPhoneCard leadId={id} />

          <div className="grid gap-5 xl:grid-cols-[minmax(0,0.8fr)_minmax(0,1.2fr)]">
            <div className="space-y-5">
              <GlassCard className="p-5">
                <div className="flex items-center gap-2">
                  <UserRound className="size-5 text-primary" />
                  <h2 className="font-semibold">Cliente</h2>
                </div>
                <dl className="mt-4 space-y-3 text-sm">
                  {[
                    ["Nome", profile.name ?? profile.full_name],
                    ["Email", profile.email],
                    ["Telefone", profile.phone ?? profile.whatsapp],
                    [
                      "Status",
                      <span
                        key="status"
                        className="inline-flex flex-wrap items-center justify-end gap-2"
                      >
                        <ClientStatusBadge status={clientStatus.data?.byClient.get(id ?? "")} />
                        <BlacklistBadge phone={profile.phone ?? profile.whatsapp} />
                      </span>,
                    ],
                    ["Origem", profile.source ?? profile.origin],
                  ].map(([label, value]) => (
                    <div
                      key={String(label)}
                      className="flex items-start justify-between gap-4 border-b border-border/50 pb-2 last:border-0"
                    >
                      <dt className="text-muted-foreground">{String(label)}</dt>
                      <dd className="max-w-[65%] text-right font-medium">
                        {isValidElement(value) ? value : text(value)}
                      </dd>
                    </div>
                  ))}
                </dl>
              </GlassCard>

              <GlassCard className="p-5">
                <div className="flex items-center gap-2">
                  <Link2 className="size-4 text-primary" />
                  <h2 className="font-semibold">Outros contatos deste cliente</h2>
                </div>
                <div className="mt-3 space-y-2">
                  {data?.aliases?.length ? (
                    data.aliases.map((alias, index) => (
                      <div
                        key={String(alias.id ?? index)}
                        className="rounded-xl border border-border/70 p-3"
                      >
                        <div className="flex items-center justify-between gap-2">
                          <p className="text-sm font-medium">{text(alias.alias_type)}</p>
                          <StatusBadge tone="info">{text(alias.confidence)}</StatusBadge>
                        </div>
                        <p className="mt-1 text-xs text-muted-foreground">
                          {text(alias.display_hint)} · {text(alias.source)}
                        </p>
                      </div>
                    ))
                  ) : (
                    <p className="text-sm text-muted-foreground">
                      Nenhum outro contato registrado.
                    </p>
                  )}
                </div>
              </GlassCard>
            </div>

            <GlassCard className="overflow-hidden p-0">
              <div className="flex items-center gap-2 border-b border-border/70 px-5 py-4">
                <Clock3 className="size-4 text-primary" />
                <h2 className="font-semibold">Linha do tempo</h2>
              </div>
              <div className="divide-y divide-border/60">
                {data?.timeline?.length ? (
                  data.timeline.map((event) => (
                    <div key={event.id} className="px-5 py-4">
                      <div className="flex flex-wrap items-center justify-between gap-2">
                        <p className="text-sm font-medium">{event.event_type}</p>
                        <p className="text-xs text-muted-foreground">{date(event.occurred_at)}</p>
                      </div>
                      <p className="mt-1 text-xs text-muted-foreground">
                        {event.reason_code ?? "sem motivo"} · {event.aggregate_type}
                      </p>
                    </div>
                  ))
                ) : (
                  <div className="p-8 text-center text-sm text-muted-foreground">
                    Nenhum evento registrado para este cliente ainda.
                  </div>
                )}
              </div>
            </GlassCard>
          </div>

          <GlassCard className="p-5">
            <h2 className="font-semibold">Relacionamentos operacionais</h2>
            <div className="mt-3 grid gap-3 md:grid-cols-2 xl:grid-cols-3">
              {data?.relatedRecords?.length ? (
                data.relatedRecords.map((record) => (
                  <div key={record.id} className="rounded-xl border border-border/70 p-3">
                    <div className="flex items-center justify-between gap-2">
                      <p className="text-sm font-medium">{record.title}</p>
                      <StatusBadge tone="info">{record.status}</StatusBadge>
                    </div>
                    <p className="mt-1 text-xs text-muted-foreground">{record.record_type}</p>
                  </div>
                ))
              ) : (
                <p className="text-sm text-muted-foreground">
                  Nenhum registro operacional relacionado ainda.
                </p>
              )}
            </div>
          </GlassCard>

          <GlassCard className="p-5">
            <NextBestActionPanel data={nextBestActions.data} />
          </GlassCard>
        </TabsContent>
      </Tabs>
    </div>
  );
}
