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
  useMobiPedidosPendencies,
  type MobiPedidosPendency,
  type MobiPedidosPendencyKind,
  type MobiPedidosPendencySeverity,
} from "@/lib/eva/mobipedidos-backoffice";
import { FailedSalesCard } from "./FailedSalesCard";
import { formatDateTime, relativeTime, type Tone } from "./StoreFormat";

export const PENDENCY_LABELS: Record<MobiPedidosPendencyKind, string> = {
  provisioning_failed: "Criação da conta falhou",
  provisioning_pending: "Criação da conta pendente",
  billable_failed: "Medição de pedidos com falha",
  payment_review: "Pagamento Pix em revisão",
  payment_dispute: "Contestação de pagamento aberta",
  refund_failed: "Estorno com falha",
  delivery_needs_merchant: "Entrega Freemobi pede ação do lojista",
  delivery_request_failed: "Chamada do motoboy falhou",
  free_over: "Plano Free acima do limite",
  free_near: "Plano Free perto do limite",
  no_menu: "Sem cardápio publicado há mais de 3 dias",
};

const SEVERITY: Record<MobiPedidosPendencySeverity, { label: string; tone: Tone }> = {
  critical: { label: "Crítico", tone: "danger" },
  warning: { label: "Atenção", tone: "warning" },
  info: { label: "Aviso", tone: "info" },
};

const columns: ResponsiveColumn<MobiPedidosPendency>[] = [
  {
    key: "what",
    header: "Pendência",
    primary: true,
    cell: (row) => <span className="break-words">{PENDENCY_LABELS[row.kind] ?? row.kind}</span>,
  },
  {
    key: "severity",
    header: "Gravidade",
    cell: (row) => (
      <StatusBadge tone={SEVERITY[row.severity].tone}>{SEVERITY[row.severity].label}</StatusBadge>
    ),
  },
  {
    key: "store",
    header: "Loja",
    cell: (row) => (
      <Link
        to={`/mobipedidos/lojas/${row.restaurant_id}`}
        className="break-words underline-offset-2 hover:underline"
      >
        {row.name}
      </Link>
    ),
  },
  { key: "count", header: "Quantidade", cell: (row) => row.count },
  {
    key: "since",
    header: "Desde",
    cell: (row) => (row.since ? relativeTime(row.since) : "sem dado"),
  },
];

export default function PendenciesTab() {
  const query = useMobiPedidosPendencies();

  let body: React.ReactNode;
  if (query.isLoading) {
    body = <LoadingState rows={3} label="Carregando as pendências" />;
  } else if (query.isError && isMobiPedidosForbidden(query.error)) {
    body = (
      <EmptyState title="Sem acesso" description="Você não tem acesso à gestão do MobiPedidos." />
    );
  } else if (query.isError) {
    body = <ErrorDataState onRetry={() => void query.refetch()} />;
  } else if (!query.data?.counts) {
    body = <EmptyState title="Sem dados de pendências" description="Tente de novo em instantes." />;
  } else {
    const { counts } = query.data;
    const items = query.data.items ?? [];
    body = (
      <>
        <GlassCard className="grid grid-cols-3 gap-4 p-4 sm:p-5">
          {(["critical", "warning", "info"] as const).map((severity) => (
            <div key={severity} className="min-w-0">
              <p className="text-3xl font-semibold tracking-[-0.04em]">{counts[severity]}</p>
              <p className="text-xs text-muted-foreground">{SEVERITY[severity].label}</p>
            </div>
          ))}
        </GlassCard>
        <ResponsiveTable
          caption="Pendências do MobiPedidos"
          columns={columns}
          rows={items}
          getRowKey={(row) => `${row.kind}:${row.restaurant_id}`}
          empty={
            <EmptyState
              title="Nada pendente"
              description="Nenhuma loja com falha, revisão ou limite. Esta lista olha só o que o sistema registra."
            />
          }
        />
      </>
    );
  }

  return (
    <div className="space-y-6">
      <PageHeader
        eyebrow="Gestão MobiPedidos"
        title="Pendências"
        description={
          query.data?.generated_at
            ? `Atualizado em ${formatDateTime(query.data.generated_at)}. Do mais grave e antigo para o mais leve.`
            : "O que a Yatta precisa olhar hoje, por loja."
        }
      />
      {body}
      <FailedSalesCard />
    </div>
  );
}
