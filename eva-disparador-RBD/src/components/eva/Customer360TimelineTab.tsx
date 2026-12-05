import { GlassCard, StatusBadge } from "@/components/eva";
import { useEvaCustomerFicha360, type EvaFicha360Item } from "@/lib/eva/operating-core";

export const FICHA360_KIND_LABELS: Record<string, string> = {
  lead: "Lead",
  contract: "Contrato",
  installment: "Parcela",
  payment: "Pagamento",
  entitlement: "Direito de uso",
  appointment_request: "Pedido de consulta",
  appointment: "Consulta",
  conversation: "Conversa",
  event: "Evento",
};

export function ficha360KindLabel(kind: string) {
  return FICHA360_KIND_LABELS[kind] ?? kind;
}

/** Estados que a ficha traz do banco em inglês ou em caixa alta; desconhecido aparece como veio. */
export const FICHA360_STATUS_LABELS: Record<string, string> = {
  draft: "Rascunho",
  active: "Ativo",
  suspended: "Suspenso",
  cancelled: "Cancelado",
  canceled: "Cancelado",
  completed: "Concluído",
  pending: "Pendente",
  overdue: "Atrasada",
  partial: "Pago em parte",
  paid: "Paga",
  confirmed: "Confirmado",
  refunded: "Estornado",
  failed: "Falhou",
  scheduled: "Agendada",
  open: "Aberta",
  closed: "Encerrada",
  ACTIVE: "Ativo",
  EXPIRED: "Vencido",
  REVOKED: "Revogado",
  registrado: "Registrado",
};

export function ficha360StatusLabel(status?: string | null) {
  return status ? (FICHA360_STATUS_LABELS[status] ?? status) : "";
}

/** Eventos do livro de eventos têm código técnico; os conhecidos viram frase. */
export const FICHA360_EVENT_TITLES: Record<string, string> = {
  "status.changed": "Status do cliente mudou",
  "lead.owner_changed": "Dono do lead mudou",
  "courtesy.granted": "Cortesia concedida",
  "courtesy.revoked": "Cortesia encerrada",
};

export function ficha360ItemTitle(item: Pick<EvaFicha360Item, "kind" | "title">) {
  return item.kind === "event" ? (FICHA360_EVENT_TITLES[item.title] ?? item.title) : item.title;
}

function brl(cents?: number | null) {
  return typeof cents === "number"
    ? (cents / 100).toLocaleString("pt-BR", { style: "currency", currency: "BRL" })
    : null;
}

function when(value: string) {
  const parsed = new Date(value);
  return Number.isNaN(parsed.getTime()) ? value : parsed.toLocaleString("pt-BR");
}

function Row({ item }: { item: EvaFicha360Item }) {
  const amount = brl(item.amountCents);
  return (
    <div className="px-5 py-4">
      <div className="flex flex-wrap items-center justify-between gap-2">
        <div className="flex items-center gap-2">
          <StatusBadge tone="info">{ficha360KindLabel(item.kind)}</StatusBadge>
          <p className="text-sm font-medium">{ficha360ItemTitle(item)}</p>
        </div>
        <p className="text-xs text-muted-foreground">{when(item.at)}</p>
      </div>
      <p className="mt-1 text-xs text-muted-foreground">
        {[ficha360StatusLabel(item.status), amount, item.detail].filter(Boolean).join(" · ") || "—"}
      </p>
    </div>
  );
}

export function Customer360TimelineTab({
  empresaId,
  leadId,
  active,
}: {
  empresaId?: string | null;
  leadId?: string | null;
  active: boolean;
}) {
  const ficha = useEvaCustomerFicha360(empresaId, leadId, active);
  const summary = ficha.data?.summary ?? {};
  const cards: Array<[string, unknown]> = [
    ["Contratos ativos", summary.activeContracts],
    ["Parcelas atrasadas", summary.overdueInstallments],
    ["Conversas", summary.conversations],
    ["Chips usados", summary.chips],
  ];
  return (
    <div className="space-y-5">
      {ficha.error ? (
        <GlassCard className="p-5 text-sm text-destructive">
          {ficha.error instanceof Error ? ficha.error.message : "Falha ao carregar a ficha 360."}
        </GlassCard>
      ) : null}
      <div className="grid gap-3 sm:grid-cols-2 xl:grid-cols-4">
        {cards.map(([label, value]) => (
          <GlassCard key={label} className="p-4">
            <p className="text-xs text-muted-foreground">{label}</p>
            <p className="mt-1 text-xl font-semibold">{value == null ? "—" : String(value)}</p>
          </GlassCard>
        ))}
      </div>
      <GlassCard className="overflow-hidden p-0">
        <div className="divide-y divide-border/60">
          {ficha.isLoading ? (
            <div className="p-8 text-center text-sm text-muted-foreground">Carregando…</div>
          ) : ficha.data?.timeline?.length ? (
            ficha.data.timeline.map((item) => (
              <Row key={`${item.kind}:${item.refId ?? item.at}:${item.at}`} item={item} />
            ))
          ) : (
            <div className="p-8 text-center text-sm text-muted-foreground">
              Nada registrado para este cliente ainda.
            </div>
          )}
        </div>
      </GlassCard>
    </div>
  );
}
