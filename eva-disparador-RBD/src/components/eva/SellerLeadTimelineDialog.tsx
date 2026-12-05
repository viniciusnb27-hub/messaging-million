import { useState } from "react";
import { History, Loader2 } from "lucide-react";
import { Button } from "@/components/ui/button";
import {
  Dialog,
  DialogContent,
  DialogDescription,
  DialogHeader,
  DialogTitle,
  DialogTrigger,
} from "@/components/ui/dialog";
import { StatusBadge } from "@/components/eva";
import { useEvaV11ReadModel } from "@/lib/eva/v11/api";
import { formatMoneyValue } from "@/lib/eva/v11/format";
import type {
  EvaSellerActionQueueItem,
  EvaSellerLeadTimeline,
  EvaSellerLeadTimelineEvent,
} from "@/lib/eva/v11/read-models";

type SellerLeadTimelineDialogProps = {
  empresaId: string;
  item: EvaSellerActionQueueItem;
};

export function SellerLeadTimelineDialog({ empresaId, item }: SellerLeadTimelineDialogProps) {
  const [open, setOpen] = useState(false);
  const timeline = useEvaV11ReadModel<EvaSellerLeadTimeline>({
    name: "eva_seller_lead_timeline",
    args: { p_empresa_id: empresaId, p_lead_id: item.leadId, p_limit: 30 },
    enabled: open,
    staleTime: 5_000,
    queryOptions: { retry: false },
  });

  return (
    <Dialog open={open} onOpenChange={setOpen}>
      <DialogTrigger asChild>
        <Button size="sm" variant="ghost">
          <History className="mr-2 h-4 w-4" />
          Histórico
        </Button>
      </DialogTrigger>
      <DialogContent className="max-h-[85vh] overflow-y-auto sm:max-w-2xl">
        <DialogHeader>
          <DialogTitle>Histórico de {item.contactName}</DialogTitle>
          <DialogDescription>
            Linha do tempo auditável do lead canônico do CRM. Esta visualização não altera a
            oportunidade.
          </DialogDescription>
        </DialogHeader>

        {timeline.isLoading ? (
          <div className="flex items-center gap-3 rounded-lg border p-4 text-sm text-muted-foreground">
            <Loader2 className="h-4 w-4 animate-spin" />
            Carregando eventos auditados…
          </div>
        ) : timeline.isError ? (
          <div className="rounded-lg border border-destructive/30 bg-destructive/5 p-4 text-sm text-destructive">
            {timeline.error instanceof Error
              ? timeline.error.message
              : "Não foi possível carregar o histórico."}
          </div>
        ) : !timeline.data || timeline.data.items.length === 0 ? (
          <div className="rounded-lg border p-4 text-sm text-muted-foreground">
            Nenhum evento auditado foi encontrado para esta oportunidade.
          </div>
        ) : (
          <div className="space-y-3">
            {timeline.data.items.map((event) => (
              <TimelineEventCard key={event.id} event={event} />
            ))}
          </div>
        )}
      </DialogContent>
    </Dialog>
  );
}

function TimelineEventCard({ event }: { event: EvaSellerLeadTimelineEvent }) {
  const view = describeEvent(event);

  return (
    <div className="rounded-xl border bg-card/60 p-4">
      <div className="flex flex-wrap items-start justify-between gap-2">
        <div>
          <p className="font-medium text-foreground">{view.title}</p>
          {view.description ? (
            <p className="mt-1 text-sm leading-5 text-muted-foreground">{view.description}</p>
          ) : null}
        </div>
        <StatusBadge tone={event.source === "eva_v11" ? "info" : "neutral"}>
          {event.source === "eva_v11" ? "EVA V11" : "CRM"}
        </StatusBadge>
      </div>
      <p className="mt-3 text-xs text-muted-foreground">{formatEventDate(event.createdAt)}</p>
    </div>
  );
}

function describeEvent(event: EvaSellerLeadTimelineEvent) {
  const metadata = event.metadata ?? {};

  if (event.action === "lead_next_action_updated") {
    const nextAction =
      readString(metadata.next_action_at) ?? readString(metadata.to_next_action_at);
    return {
      title: nextAction ? "Próxima ação atualizada" : "Follow-up concluído",
      description: nextAction ? `Novo compromisso: ${formatEventDate(nextAction)}` : undefined,
    };
  }

  if (event.action === "lead_created") {
    return { title: "Oportunidade criada", description: "Lead incluído no CRM." };
  }

  if (event.action === "lead_updated") {
    const fromStage = readString(metadata.from_stage_id);
    const toStage = readString(metadata.to_stage_id);
    if (fromStage || toStage) {
      return {
        title: "Etapa comercial alterada",
        description: "A oportunidade foi movida dentro do pipeline canônico.",
      };
    }

    if ("from_value" in metadata || "to_value" in metadata) {
      const fromValue = readNumber(metadata.from_value);
      const toValue = readNumber(metadata.to_value);
      return {
        title: "Valor da oportunidade atualizado",
        description: `${formatNullableValue(fromValue)} → ${formatNullableValue(toValue)}`,
      };
    }

    if ("from_seller_id" in metadata || "to_seller_id" in metadata) {
      return { title: "Responsável alterado", description: "Mudança registrada pelo CRM." };
    }

    if ("from_lifecycle_status" in metadata || "to_lifecycle_status" in metadata) {
      return { title: "Status do lead alterado", description: "Mudança registrada pelo CRM." };
    }

    return { title: "Oportunidade atualizada", description: "Alteração registrada pelo CRM." };
  }

  return {
    title: humanizeAction(event.action),
    description: "Evento registrado na trilha de auditoria do lead.",
  };
}

function readString(value: unknown) {
  return typeof value === "string" && value.length > 0 ? value : null;
}

function readNumber(value: unknown) {
  if (typeof value === "number" && Number.isFinite(value)) return value;
  if (typeof value === "string" && value.trim()) {
    const parsed = Number(value);
    return Number.isFinite(parsed) ? parsed : null;
  }
  return null;
}

function formatNullableValue(value: number | null) {
  return value === null ? "sem valor" : formatMoneyValue(value);
}

function humanizeAction(action: string) {
  return action
    .replace(/^lead_/, "")
    .replaceAll("_", " ")
    .replace(/^./, (letter) => letter.toUpperCase());
}

function formatEventDate(value: string) {
  const date = new Date(value);
  if (!Number.isFinite(date.getTime())) return "Data indisponível";
  return date.toLocaleString("pt-BR", { dateStyle: "short", timeStyle: "short" });
}
