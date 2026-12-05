import {
  AlertTriangle,
  BookOpenCheck,
  CircleDollarSign,
  ClipboardList,
  PauseCircle,
  Power,
  ShoppingBag,
  Store,
  Timer,
} from "lucide-react";
import { Link } from "react-router-dom";
import { GlassCard, PageHeader, StatusBadge } from "@/components/eva";
import {
  EmptyDataState,
  ErrorDataState,
  KpiCard,
  KpiGrid,
  LoadingState,
} from "@/components/eva/ds";
import { Button } from "@/components/ui/button";
import {
  isMobiPedidosForbidden,
  useMobiPedidosOverview,
  useMobiPedidosPendencies,
  type MobiPedidosOverview,
} from "@/lib/eva/mobipedidos-backoffice";

const brl = new Intl.NumberFormat("pt-BR", { style: "currency", currency: "BRL" });
const int = new Intl.NumberFormat("pt-BR");

export function formatMobiPedidosGmv(cents: number) {
  return brl.format(cents / 100);
}

const PLAN_LABEL: Record<string, string> = {
  FREE: "Free",
  COMPLETO: "Completo",
  IA: "IA",
};

export function mobiPedidosPlanLabel(code: string | null) {
  return code ? (PLAN_LABEL[code] ?? code) : "Sem plano";
}

export function formatMobiPedidosGeneratedAt(iso: string) {
  const date = new Date(iso);
  if (Number.isNaN(date.getTime())) return null;
  return date.toLocaleString("pt-BR", { dateStyle: "short", timeStyle: "short" });
}

function Numbers({ data }: { data: MobiPedidosOverview }) {
  const { stores, orders } = data;
  return (
    <>
      <KpiGrid>
        <KpiCard
          label="Lojas"
          value={int.format(stores.total)}
          icon={Store}
          helper="Lojas ativas ou pausadas, sem arquivadas"
        />
        <KpiCard
          label="Cardápio publicado"
          value={int.format(stores.menu_published)}
          icon={BookOpenCheck}
          tone="info"
        />
        <KpiCard
          label="Aceitando pedidos"
          value={int.format(stores.accepting_orders)}
          icon={Power}
          tone="success"
        />
        <KpiCard
          label="Não aceitando pedidos"
          value={int.format(stores.paused)}
          icon={PauseCircle}
          tone={stores.paused > 0 ? "warning" : "neutral"}
        />
      </KpiGrid>
      <KpiGrid>
        <KpiCard
          label="Paradas há 7 dias"
          value={int.format(stores.idle_7d)}
          icon={Timer}
          tone={stores.idle_7d > 0 ? "warning" : "neutral"}
          helper="Lojas com mais de 7 dias e sem pedido na semana"
        />
        <KpiCard label="Pedidos hoje" value={int.format(orders.today)} icon={ShoppingBag} />
        <KpiCard label="Pedidos no mês" value={int.format(orders.month)} icon={ClipboardList} />
        <KpiCard
          label="Vendido no mês"
          value={formatMobiPedidosGmv(data.gmv_month_cents)}
          icon={CircleDollarSign}
          tone="success"
          helper="Valor vendido pelas lojas, não é receita da Yatta."
        />
      </KpiGrid>
    </>
  );
}

function FreeLimitAlert({ data }: { data: MobiPedidosOverview }) {
  const { near, over, threshold_pct: threshold } = data.free_limit;
  if (near + over === 0) return null;
  return (
    <GlassCard className="eva-tone-warning flex flex-col gap-4 p-5 sm:flex-row sm:items-center">
      <AlertTriangle className="size-6 shrink-0" aria-hidden="true" />
      <div className="flex-1 space-y-1">
        <h2 className="text-base font-semibold">Plano Free no limite de pedidos</h2>
        <p className="text-sm">
          {over > 0 ? `${int.format(over)} loja(s) passaram do limite do mês. ` : ""}
          {near > 0
            ? `${int.format(near)} loja(s) usaram ${int.format(threshold)}% ou mais do limite. `
            : ""}
          São boas candidatas para oferecer o plano pago.
        </p>
      </div>
      <div className="flex flex-wrap gap-2">
        {over > 0 ? (
          <Button asChild size="sm" className="min-h-11">
            <Link to="/mobipedidos/lojas?filtro=free_over">Ver acima do limite</Link>
          </Button>
        ) : null}
        {near > 0 ? (
          <Button asChild size="sm" variant="outline" className="min-h-11">
            <Link to="/mobipedidos/lojas?filtro=free_near">Ver perto do limite</Link>
          </Button>
        ) : null}
      </div>
    </GlassCard>
  );
}

function Plans({ data }: { data: MobiPedidosOverview }) {
  const plans = data.plans ?? [];
  const total = plans.reduce((sum, plan) => sum + plan.stores, 0);
  return (
    <GlassCard className="space-y-4 p-5 sm:p-6">
      <h2 className="text-lg font-semibold">Lojas por plano</h2>
      {plans.length === 0 ? (
        <p className="text-sm text-muted-foreground">Nenhuma loja com plano ainda.</p>
      ) : (
        <ul className="space-y-3">
          {plans.map((plan) => {
            const pct = total > 0 ? Math.round((plan.stores / total) * 100) : 0;
            return (
              <li key={plan.plan_code ?? "sem-plano"} className="space-y-1.5">
                <div className="flex items-center justify-between gap-3 text-sm">
                  <span className="font-medium">{mobiPedidosPlanLabel(plan.plan_code)}</span>
                  <span className="text-muted-foreground">
                    {int.format(plan.stores)} {plan.stores === 1 ? "loja" : "lojas"} ({pct}%)
                  </span>
                </div>
                <div className="h-2 overflow-hidden rounded-full bg-muted" aria-hidden="true">
                  <div className="h-full rounded-full bg-primary" style={{ width: `${pct}%` }} />
                </div>
              </li>
            );
          })}
        </ul>
      )}
    </GlassCard>
  );
}

function EmptyStart() {
  return (
    <GlassCard className="space-y-3 p-5 sm:p-6">
      <h2 className="text-lg font-semibold">Ainda não há lojas</h2>
      <ol className="list-decimal space-y-1 pl-5 text-sm text-muted-foreground">
        <li>Venda o MobiPedidos a um cliente pelo CRM.</li>
        <li>A EVA cria a conta da loja; ela aparece em Implantação.</li>
        <li>Acompanhe o cardápio, o horário e o primeiro pedido até a loja ficar pronta.</li>
      </ol>
      <Button asChild size="sm" variant="outline" className="min-h-11">
        <Link to="/mobipedidos/implantacao">Abrir Implantação</Link>
      </Button>
    </GlassCard>
  );
}

function NeedsAttention() {
  const { data } = useMobiPedidosPendencies();
  if (!data) return null;
  const { critical, warning, info } = data.counts;
  const total = critical + warning + info;
  return (
    <GlassCard
      className={`flex flex-col gap-3 p-5 sm:flex-row sm:items-center ${critical > 0 ? "eva-tone-danger" : ""}`}
    >
      <div className="flex-1 space-y-1">
        <h2 className="text-base font-semibold">Hoje precisa de atenção</h2>
        <p className="text-sm text-muted-foreground">
          {total === 0
            ? "Nenhuma pendência registrada."
            : `${int.format(critical)} crítica(s), ${int.format(warning)} de atenção e ${int.format(info)} aviso(s).`}
        </p>
      </div>
      <Button asChild size="sm" variant="outline" className="min-h-11">
        <Link to="/mobipedidos/pendencias">Ver pendências</Link>
      </Button>
    </GlassCard>
  );
}

export default function MobiPedidosGestaoV11Page() {
  const overview = useMobiPedidosOverview();
  const { data, error, isLoading, refetch } = overview;
  const generatedAt = data ? formatMobiPedidosGeneratedAt(data.generated_at) : null;

  let body;
  if (isLoading) {
    body = <LoadingState rows={8} label="Carregando a visão geral do MobiPedidos" />;
  } else if (isMobiPedidosForbidden(error)) {
    body = (
      <EmptyDataState
        title="Sem acesso"
        description="Você não tem acesso à gestão do MobiPedidos."
      />
    );
  } else if (error) {
    body = (
      <ErrorDataState
        title="Não foi possível carregar o MobiPedidos"
        onRetry={() => void refetch()}
      />
    );
  } else if (!data?.stores) {
    body = (
      <EmptyDataState
        title="Sem dados do MobiPedidos"
        description="A visão geral não devolveu informações. Tente de novo em instantes."
      />
    );
  } else {
    body = (
      <>
        <NeedsAttention />
        {data.stores.total === 0 ? <EmptyStart /> : null}
        <FreeLimitAlert data={data} />
        <Numbers data={data} />
        <Plans data={data} />
      </>
    );
  }

  return (
    <div className="space-y-6">
      <PageHeader
        eyebrow="MobiPedidos"
        title="Gestão MobiPedidos"
        description="Como andam as lojas de cardápio digital: quem está vendendo, quem parou e quem precisa de atenção."
        meta={generatedAt ? [{ label: "Atualizado em", value: generatedAt }] : undefined}
        actions={<StatusBadge tone="info">Somente leitura</StatusBadge>}
      />
      {body}
    </div>
  );
}
