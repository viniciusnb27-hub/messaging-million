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
  useMobiPedidosOnboarding,
  type MobiPedidosOnboardingItem,
  type MobiPedidosOnboardingStep,
} from "@/lib/eva/mobipedidos-backoffice";
import { formatDateTime, formatDay } from "./StoreFormat";

export const ONBOARDING_STEPS: { key: MobiPedidosOnboardingStep; label: string; next: string }[] = [
  { key: "provisioned", label: "Conta criada", next: "Criar a conta da loja pela EVA" },
  { key: "menu_published", label: "Cardápio publicado", next: "Publicar o cardápio" },
  { key: "hours", label: "Horário", next: "Cadastrar o horário de funcionamento" },
  { key: "zone", label: "Zona de entrega", next: "Cadastrar uma zona de entrega" },
  { key: "accepting", label: "Aceitando pedidos", next: "Abrir a loja para pedidos" },
  { key: "first_order", label: "1º pedido", next: "Aguardar o primeiro pedido real" },
  { key: "first_paid_order", label: "1º pedido pago", next: "Aguardar o primeiro pedido pago" },
];

const NEXT_BY_STEP = Object.fromEntries(ONBOARDING_STEPS.map((step) => [step.key, step.next]));

function Progress({ item }: { item: MobiPedidosOnboardingItem }) {
  const pct = item.total > 0 ? Math.round((item.done / item.total) * 100) : 0;
  return (
    <div className="min-w-[8rem] space-y-1">
      <div className="h-2 overflow-hidden rounded-full bg-muted" aria-hidden="true">
        <div className="h-full rounded-full bg-primary" style={{ width: `${pct}%` }} />
      </div>
      <p className="text-xs text-muted-foreground">
        {item.done} de {item.total} etapas
      </p>
    </div>
  );
}

const columns: ResponsiveColumn<MobiPedidosOnboardingItem>[] = [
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
  { key: "progress", header: "Progresso", cell: (row) => <Progress item={row} /> },
  {
    key: "ready",
    header: "Loja pronta",
    cell: (row) => (
      <StatusBadge tone={row.ready ? "success" : "warning"}>
        {row.ready ? "Pronta" : "Faltam etapas"}
      </StatusBadge>
    ),
  },
  {
    key: "next",
    header: "Próximo passo",
    cell: (row) => (row.next_step ? NEXT_BY_STEP[row.next_step] : "Implantação completa"),
  },
  { key: "created", header: "Criada em", cell: (row) => formatDay(row.created_at) },
];

export default function OnboardingTab() {
  const query = useMobiPedidosOnboarding();

  let body: React.ReactNode;
  if (query.isLoading) {
    body = <LoadingState rows={3} label="Carregando a implantação" />;
  } else if (query.isError && isMobiPedidosForbidden(query.error)) {
    body = (
      <EmptyState title="Sem acesso" description="Você não tem acesso à gestão do MobiPedidos." />
    );
  } else if (query.isError) {
    body = <ErrorDataState onRetry={() => void query.refetch()} />;
  } else if (!query.data?.summary) {
    body = (
      <EmptyState title="Sem dados de implantação" description="Tente de novo em instantes." />
    );
  } else {
    const { summary } = query.data;
    const items = query.data.items ?? [];
    body = (
      <>
        <GlassCard className="space-y-3 p-4 sm:p-5">
          <h2 className="text-base font-semibold">Funil de implantação</h2>
          <p className="text-sm text-muted-foreground">
            {summary.stores === 0
              ? "Ainda não há lojas. Quando a primeira for criada pela EVA, o funil aparece aqui."
              : `${summary.ready} de ${summary.stores} loja(s) prontas para vender.`}
          </p>
          <ul className="grid gap-3 sm:grid-cols-2 lg:grid-cols-4">
            {ONBOARDING_STEPS.map((step) => (
              <li key={step.key} className="rounded-xl border border-border/70 p-3">
                <p className="text-2xl font-semibold tracking-[-0.04em]">
                  {summary[step.key]}
                  <span className="text-sm font-normal text-muted-foreground">
                    {" "}
                    / {summary.stores}
                  </span>
                </p>
                <p className="text-xs text-muted-foreground">{step.label}</p>
              </li>
            ))}
          </ul>
          <p className="text-xs text-muted-foreground">
            O primeiro acesso do lojista ainda não entra: não há fonte desse dado.
          </p>
        </GlassCard>
        <ResponsiveTable
          caption="Implantação por loja"
          columns={columns}
          rows={items}
          getRowKey={(row) => row.restaurant_id}
          empty={
            <EmptyState
              title="Nenhuma loja para implantar"
              description="As lojas aparecem aqui assim que a EVA criar a primeira."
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
        title="Implantação"
        description={
          query.data?.generated_at
            ? `Atualizado em ${formatDateTime(query.data.generated_at)}. As lojas menos avançadas vêm primeiro.`
            : "Em que etapa está cada loja, da conta criada ao primeiro pedido pago."
        }
        actions={<StatusBadge tone="info">Somente leitura</StatusBadge>}
      />
      {body}
    </div>
  );
}
