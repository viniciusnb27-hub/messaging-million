import { Link } from "react-router-dom";
import {
  ErrorDataState,
  LoadingState,
  ResponsiveTable,
  type ResponsiveColumn,
} from "@/components/eva/ds";
import { EmptyState, GlassCard, PageHeader, StatusBadge } from "@/components/eva/primitives";
import {
  isMobiPedidosForbidden,
  useMobiPedidosHealth,
  useMobiPedidosStoresHealth,
  type MobiPedidosStoreHealth,
  type MobiPedidosStoreHealthLevel,
} from "@/lib/eva/mobipedidos-backoffice";
import { NO_DATA, ageLabel, formatDateTime, relativeTime, type Tone } from "./StoreFormat";
import { ordersLevel, provisioningLevel, queueLevel, type Level } from "./StoreHealthRules";

function Stat({ label, value }: { label: string; value: React.ReactNode }) {
  return (
    <div className="min-w-0">
      <p className="text-3xl font-semibold tracking-[-0.04em] text-foreground">{value}</p>
      <p className="text-xs text-muted-foreground">{label}</p>
    </div>
  );
}

function Panel({
  title,
  level,
  children,
  note,
}: {
  title: string;
  level: Level;
  children: React.ReactNode;
  note?: string;
}) {
  return (
    <GlassCard as="article" className="space-y-4 p-4 sm:p-5">
      <div className="flex flex-wrap items-center justify-between gap-2">
        <h2 className="text-base font-semibold text-foreground">{title}</h2>
        <StatusBadge tone={level.tone}>{level.label}</StatusBadge>
      </div>
      <div className="grid grid-cols-2 gap-4">{children}</div>
      {note ? <p className="text-xs text-muted-foreground">{note}</p> : null}
    </GlassCard>
  );
}

const STORE_LEVEL: Record<MobiPedidosStoreHealthLevel, { label: string; tone: Tone }> = {
  critical: { label: "Crítico", tone: "danger" },
  attention: { label: "Atenção", tone: "warning" },
  ok: { label: "Em dia", tone: "success" },
  no_data: { label: "Sem dado", tone: "neutral" },
};

export const STORE_REASON_LABELS: Record<string, string> = {
  provisioning_failed: "criação da conta falhou",
  provisioning_pending: "criação da conta pendente",
  billable_failed: "medição com falha",
  billable_pending: "medição parada há mais de 1 hora",
  payment_review: "pagamento Pix em revisão",
  delivery_failed: "chamada do motoboy falhou",
  cancel_rate: "20% ou mais de pedidos cancelados na semana",
  idle_7d: "sem pedido há 7 dias",
};

const storeColumns: ResponsiveColumn<MobiPedidosStoreHealth>[] = [
  {
    key: "name",
    header: "Loja",
    primary: true,
    cell: (row) => (
      <Link
        to={`/mobipedidos/lojas/${row.restaurant_id}`}
        className="break-words font-medium underline-offset-2 hover:underline"
      >
        {row.name}
      </Link>
    ),
  },
  {
    key: "level",
    header: "Situação",
    cell: (row) => (
      <StatusBadge tone={STORE_LEVEL[row.level].tone}>{STORE_LEVEL[row.level].label}</StatusBadge>
    ),
  },
  {
    key: "reasons",
    header: "Motivo",
    cell: (row) =>
      row.reasons.length === 0
        ? row.level === "no_data"
          ? "ainda sem pedidos para avaliar"
          : "nada a apontar"
        : row.reasons.map((reason) => STORE_REASON_LABELS[reason] ?? reason).join("; "),
  },
  { key: "orders", header: "Pedidos (7 dias)", cell: (row) => row.orders_7d },
  {
    key: "last",
    header: "Último pedido",
    cell: (row) => (row.last_order_at ? relativeTime(row.last_order_at) : "nenhum pedido"),
  },
];

function StoresHealth() {
  const query = useMobiPedidosStoresHealth();
  let body: React.ReactNode;
  if (query.isLoading) {
    body = <LoadingState rows={2} label="Carregando a saúde por loja" />;
  } else if (query.isError) {
    body = <ErrorDataState onRetry={() => void query.refetch()} />;
  } else {
    body = (
      <ResponsiveTable
        caption="Saúde por loja"
        columns={storeColumns}
        rows={query.data?.items ?? []}
        getRowKey={(row) => row.restaurant_id}
        empty={
          <EmptyState
            title="Nenhuma loja para avaliar"
            description="Sem lojas, não há saúde por loja. Loja sem pedido aparece como sem dado, não como em dia."
          />
        }
      />
    );
  }
  return (
    <section className="space-y-3" aria-label="Saúde por loja">
      <h2 className="text-lg font-semibold">Saúde por loja</h2>
      {body}
    </section>
  );
}

export default function HealthTab() {
  const query = useMobiPedidosHealth();

  let body: React.ReactNode;
  if (query.isLoading) {
    body = <LoadingState rows={3} label="Carregando saúde da integração" />;
  } else if (query.isError && isMobiPedidosForbidden(query.error)) {
    body = (
      <EmptyState title="Sem acesso" description="Você não tem acesso à gestão do MobiPedidos." />
    );
  } else if (query.isError) {
    body = <ErrorDataState onRetry={() => void query.refetch()} />;
  } else if (!query.data?.billable_queue) {
    body = (
      <EmptyState
        title="Sem dados de saúde"
        description="A integração ainda não devolveu informações. Tente de novo em instantes."
      />
    );
  } else {
    const { billable_queue: queue, provisioning, orders_24h: orders } = query.data;
    body = (
      <div className="grid gap-4 lg:grid-cols-3">
        <Panel
          title="Fila de faturáveis"
          level={queueLevel(queue.pending, queue.failed, queue.oldest_pending_at)}
          note="Atenção: pendente há mais de 30 min. Crítico: qualquer falha, 50 ou mais pendentes ou pendente há mais de 6 horas."
        >
          <Stat label="Pendentes" value={queue.pending} />
          <Stat label="Falhas" value={queue.failed} />
          <Stat
            label={`Mais antigo pendente (${formatDateTime(queue.oldest_pending_at)})`}
            value={queue.oldest_pending_at ? ageLabel(queue.oldest_pending_at) : NO_DATA}
          />
        </Panel>
        <Panel
          title="Provisionamento"
          level={provisioningLevel(provisioning.failed_24h, provisioning.pending)}
          note="Atenção: algum pendente. Crítico: qualquer falha em 24 horas ou 10 ou mais pendentes."
        >
          <Stat label="Falhas em 24 horas" value={provisioning.failed_24h} />
          <Stat label="Pendentes" value={provisioning.pending} />
        </Panel>
        <Panel
          title="Pedidos em 24 horas"
          level={ordersLevel(orders.created, orders.cancelled)}
          note="Atenção: 20% ou mais de cancelados, com pelo menos 10 pedidos criados."
        >
          <Stat label="Criados" value={orders.created} />
          <Stat label="Cancelados" value={orders.cancelled} />
        </Panel>
      </div>
    );
  }

  return (
    <div className="space-y-6">
      <PageHeader
        eyebrow="Gestão MobiPedidos"
        title="Saúde da integração"
        description={
          query.data?.generated_at
            ? `Atualizado em ${formatDateTime(query.data.generated_at)}.`
            : "Fila de faturáveis, provisionamento e pedidos das últimas 24 horas."
        }
      />
      {body}
      <StoresHealth />
    </div>
  );
}
