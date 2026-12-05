import { useEffect, useState } from "react";
import { AlertTriangle, CheckCircle2, Clock3, Mail, Phone } from "lucide-react";
import { Badge } from "@/components/ui/badge";
import { getCrmLeadHistory } from "../data";
import { supabase } from "@/integrations/supabase/client";
import {
  CUSTOMER_TYPE_LABELS,
  isCustomerType,
  type CustomerType,
} from "@/lib/eva/chip-pool-client";
import { duplicateMatchLabel, visibleLeadIdentities } from "../identity-display";
import type { LeadAuditEvent, LeadDuplicateCandidate, LeadIdentity } from "../types";

const dateTime = new Intl.DateTimeFormat("pt-BR", {
  dateStyle: "short",
  timeStyle: "short",
});

const EVA_SIGNAL_LABEL: Record<string, string> = {
  WHATSAPP_RESPONDEU: "respondeu no WhatsApp",
  PORTAL_CADASTRADO: "cadastrou-se no portal",
  CONSULTA_GRATIS_USADA: "usou a consulta grátis",
  PLANO_ESCOLHIDO: "escolheu um plano",
};

function eventSummary(event: LeadAuditEvent) {
  if (event.action === "lead_created") return "Lead criado";
  if (event.action === "lead_claimed") return "Lead assumido por um vendedor";
  if (event.action === "lead_updated") {
    // Avanço automático (20261031170000): a Eva moveu pela etapa pelo sinal real do cliente.
    if (event.metadata.to_stage_id && event.metadata.ator === "Eva" && event.metadata.eva_sinal)
      return `Eva avançou a etapa (${EVA_SIGNAL_LABEL[String(event.metadata.eva_sinal)] ?? "sinal real"})`;
    if (event.metadata.to_stage_id) return "Etapa comercial atualizada";
    if (event.metadata.to_seller_id || event.metadata.from_seller_id)
      return "Responsável atualizado";
    if (event.metadata.to_lifecycle_status) return "Status do ciclo de vida atualizado";
    if (event.metadata.contact_number_changed || event.metadata.primary_email_changed)
      return "Dados de contato atualizados";
    return "Dados do lead atualizados";
  }
  return event.action.replaceAll("_", " ");
}

function IdentityBadge({ identity }: { identity: LeadIdentity }) {
  const Icon = identity.kind === "email" ? Mail : Phone;
  return (
    <div className="flex items-center justify-between gap-3 rounded-md border p-3">
      <div className="flex min-w-0 items-center gap-3">
        <Icon className="h-4 w-4 shrink-0 text-primary" />
        <div className="min-w-0">
          <p className="truncate text-sm font-medium">
            {identity.display_value || identity.canonical_value}
          </p>
          <p className="truncate text-xs text-muted-foreground">{identity.canonical_value}</p>
        </div>
      </div>
      <Badge variant={identity.verified_at ? "default" : "outline"}>
        {identity.verified_at ? "Verificado" : "Normalizado"}
      </Badge>
    </div>
  );
}

function DuplicateWarning({ duplicate }: { duplicate: LeadDuplicateCandidate }) {
  return (
    <div className="rounded-md border border-warning/40 bg-warning/10 p-3">
      <div className="flex items-start gap-2">
        <AlertTriangle className="mt-0.5 h-4 w-4 shrink-0 text-warning" />
        <div>
          <p className="text-sm font-medium">Possível duplicidade: {duplicate.contact_name}</p>
          <p className="mt-1 text-xs text-muted-foreground">
            Correspondência por {duplicateMatchLabel(duplicate.matched_on)}. A mesclagem não é
            automática para preservar conversas e histórico financeiro.
          </p>
        </div>
      </div>
    </div>
  );
}

export function HistoryTab({ leadId, refreshKey }: { leadId: string; refreshKey: string }) {
  const [timeline, setTimeline] = useState<LeadAuditEvent[]>([]);
  const [identities, setIdentities] = useState<LeadIdentity[]>([]);
  const [duplicates, setDuplicates] = useState<LeadDuplicateCandidate[]>([]);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState("");
  // Tipo de cliente marcado pela EVA (flag eva.chips_agente_por_tipo). Sem a tabela ou sem
  // marca, nada aparece.
  const [customerType, setCustomerType] = useState<CustomerType | null>(null);

  useEffect(() => {
    let cancelled = false;
    setCustomerType(null);
    void (
      supabase as unknown as {
        from: (table: string) => {
          select: (columns: string) => {
            eq: (
              column: string,
              value: string,
            ) => {
              maybeSingle: () => Promise<{
                data: { customer_type?: unknown } | null;
                error: unknown;
              }>;
            };
          };
        };
      }
    )
      .from("crm_lead_customer_types")
      .select("customer_type")
      .eq("lead_id", leadId)
      .maybeSingle()
      .then(({ data, error: readError }) => {
        if (cancelled || readError) return;
        setCustomerType(isCustomerType(data?.customer_type) ? data.customer_type : null);
      });
    return () => {
      cancelled = true;
    };
  }, [leadId, refreshKey]);

  useEffect(() => {
    let cancelled = false;
    setLoading(true);
    setError("");

    getCrmLeadHistory(leadId)
      .then((history) => {
        if (cancelled) return;
        setTimeline(history.timeline);
        setIdentities(visibleLeadIdentities(history.identities));
        setDuplicates(history.duplicates);
      })
      .catch((reason: unknown) => {
        if (!cancelled)
          setError(reason instanceof Error ? reason.message : "Falha ao carregar histórico");
      })
      .finally(() => {
        if (!cancelled) setLoading(false);
      });

    return () => {
      cancelled = true;
    };
  }, [leadId, refreshKey]);

  if (loading) {
    return <p className="text-sm text-muted-foreground">Carregando histórico...</p>;
  }

  if (error) {
    return <p className="text-sm text-destructive">{error}</p>;
  }

  return (
    <div className="space-y-6">
      <section className="space-y-3">
        <div>
          <h3 className="font-semibold">Contato consolidado</h3>
          <p className="text-sm text-muted-foreground">
            Telefones e e-mails normalizados dentro da empresa atual.
          </p>
        </div>
        {customerType ? (
          <Badge variant="secondary">Tipo de cliente: {CUSTOMER_TYPE_LABELS[customerType]}</Badge>
        ) : null}
        {identities.length ? (
          identities.map((identity) => <IdentityBadge key={identity.id} identity={identity} />)
        ) : (
          <div className="flex items-center gap-2 rounded-md border border-dashed p-3 text-sm text-muted-foreground">
            <CheckCircle2 className="h-4 w-4" />A normalização será registrada na próxima
            atualização do contato.
          </div>
        )}
        {duplicates.map((duplicate) => (
          <DuplicateWarning key={duplicate.lead_id} duplicate={duplicate} />
        ))}
      </section>

      <section className="space-y-3">
        <div>
          <h3 className="font-semibold">Timeline de auditoria</h3>
          <p className="text-sm text-muted-foreground">
            Alterações relevantes registradas sem expor dados de autenticação.
          </p>
        </div>
        {timeline.length ? (
          <ol className="space-y-3">
            {timeline.map((event) => (
              <li key={event.id} className="flex gap-3 rounded-md border p-3">
                <Clock3 className="mt-0.5 h-4 w-4 shrink-0 text-primary" />
                <div className="min-w-0">
                  <p className="text-sm font-medium">{eventSummary(event)}</p>
                  <p className="mt-1 text-xs text-muted-foreground">
                    {dateTime.format(new Date(event.created_at))} · {event.source}
                  </p>
                </div>
              </li>
            ))}
          </ol>
        ) : (
          <p className="rounded-md border border-dashed p-3 text-sm text-muted-foreground">
            Ainda não existem eventos auditáveis para este lead.
          </p>
        )}
      </section>
    </div>
  );
}
