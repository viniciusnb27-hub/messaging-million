import { useEffect, useState } from "react";
import { Link, useSearchParams } from "react-router-dom";
import { toast } from "sonner";
import {
  AlertTriangle,
  CircleDollarSign,
  Clock,
  Copy,
  Percent,
  Receipt,
  RotateCcw,
  Wallet,
} from "lucide-react";
import {
  ErrorDataState,
  KpiCard,
  KpiGrid,
  LoadingState,
  ResponsiveTable,
  type ResponsiveColumn,
} from "@/components/eva/ds";
import { EmptyState, GlassCard, PageHeader, StatusBadge } from "@/components/eva/primitives";
import { Button } from "@/components/ui/button";
import { useEvaV11Runtime } from "@/hooks/useEvaV11Runtime";
import {
  createMobiPedidosSaleLink,
  fetchMobiPedidosSubscriptions,
  isMobiPedidosForbidden,
  mobiPedidosSaleLinkUrl,
  useMobiPedidosSales,
  useMobiPedidosSubscriptions,
  type MobiPedidosPaidPlanCode,
  type MobiPedidosSaleLink,
  type MobiPedidosSaleRow,
  type MobiPedidosSaleStatus,
  type MobiPedidosSubscriptionRow,
  type MobiPedidosSubscriptionStatus,
} from "@/lib/eva/mobipedidos-backoffice";
import { formatMoneyCents } from "@/lib/eva/v11/format";
import { NO_DATA, formatDateTime, formatDay, planLabel, type Tone } from "./StoreFormat";

const STATUS_LABEL: Record<MobiPedidosSubscriptionStatus, string> = {
  ACTIVE: "Ativa",
  AWAITING_PAYMENT: "Aguardando pagamento",
  GRACE: "Em carência",
  OVERDUE: "Vencida",
  CANCEL_PENDING: "Cancelamento pendente",
  CANCELLED: "Cancelada",
  FAILED: "Falhou",
};

const STATUS_TONE: Record<MobiPedidosSubscriptionStatus, Tone> = {
  ACTIVE: "success",
  AWAITING_PAYMENT: "info",
  GRACE: "warning",
  OVERDUE: "danger",
  CANCEL_PENDING: "warning",
  CANCELLED: "neutral",
  FAILED: "danger",
};

const SALE_LABEL: Record<MobiPedidosSaleStatus, string> = {
  OPEN: "Aberto",
  ACCEPTED: "Aceito",
  PAID: "Pago",
  PROVISIONED: "Loja liberada",
  FAILED: "Falhou",
  EXPIRED: "Expirado",
  CANCELLED: "Cancelado",
};

const SALE_TONE: Record<MobiPedidosSaleStatus, Tone> = {
  OPEN: "info",
  ACCEPTED: "info",
  PAID: "success",
  PROVISIONED: "success",
  FAILED: "danger",
  EXPIRED: "neutral",
  CANCELLED: "neutral",
};

const STATUS_OPTIONS = Object.keys(STATUS_LABEL) as MobiPedidosSubscriptionStatus[];

function readStatus(value: string | null): MobiPedidosSubscriptionStatus | null {
  return STATUS_OPTIONS.find((item) => item === value) ?? null;
}

const int = new Intl.NumberFormat("pt-BR");

/** Pontos-base (bps) em percentual: 250 vira "2,50%". */
function formatBps(bps: number) {
  const pct = (bps / 100).toLocaleString("pt-BR", {
    minimumFractionDigits: 2,
    maximumFractionDigits: 2,
  });
  return `${pct}%`;
}

const columns: ResponsiveColumn<MobiPedidosSubscriptionRow>[] = [
  {
    key: "store",
    header: "Loja",
    primary: true,
    cell: (row) =>
      row.restaurant_id ? (
        <Link
          to={`/mobipedidos/lojas/${row.restaurant_id}`}
          className="break-words font-medium text-primary underline-offset-4 hover:underline"
        >
          {row.store_name ?? "Loja sem nome"}
        </Link>
      ) : (
        <span className="break-words">{row.store_name ?? "Loja ainda não criada"}</span>
      ),
  },
  { key: "plan", header: "Plano", cell: (row) => planLabel(row.plan_code) },
  { key: "amount", header: "Valor mensal", cell: (row) => formatMoneyCents(row.amount_cents) },
  {
    key: "status",
    header: "Situação",
    cell: (row) => (
      <StatusBadge tone={STATUS_TONE[row.status]}>{STATUS_LABEL[row.status]}</StatusBadge>
    ),
  },
  { key: "due", header: "Próximo vencimento", cell: (row) => formatDay(row.next_due_date) },
  { key: "paid", header: "Último pago", cell: (row) => formatDay(row.last_paid_due_date) },
  {
    key: "overdue",
    header: "Dias de atraso",
    cell: (row) =>
      row.overdue_days && row.overdue_days > 0 ? int.format(row.overdue_days) : NO_DATA,
  },
];

const saleColumns: ResponsiveColumn<MobiPedidosSaleRow>[] = [
  {
    key: "store",
    header: "Loja",
    primary: true,
    cell: (row) =>
      row.restaurantId ? (
        <Link
          to={`/mobipedidos/lojas/${row.restaurantId}`}
          className="break-words font-medium text-primary underline-offset-4 hover:underline"
        >
          {row.storeName ?? "Loja sem nome"}
        </Link>
      ) : (
        "Aguardando o cliente"
      ),
  },
  { key: "plan", header: "Plano", cell: (row) => planLabel(row.planCode) },
  {
    key: "status",
    header: "Situação",
    cell: (row) => <StatusBadge tone={SALE_TONE[row.status]}>{SALE_LABEL[row.status]}</StatusBadge>,
  },
  { key: "created", header: "Criado em", cell: (row) => formatDateTime(row.createdAt) },
  { key: "valid", header: "Vale até", cell: (row) => formatDateTime(row.validUntil) },
];

function SaleLinkCard({ empresaId }: { empresaId: string | undefined }) {
  const sales = useMobiPedidosSales(empresaId);
  const [plan, setPlan] = useState<MobiPedidosPaidPlanCode>("COMPLETO");
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const [link, setLink] = useState<MobiPedidosSaleLink | null>(null);

  async function create() {
    if (!empresaId) return;
    setBusy(true);
    setError(null);
    try {
      setLink(await createMobiPedidosSaleLink({ planCode: plan, empresaId }));
      void sales.refetch();
    } catch (cause) {
      setLink(null);
      setError(
        isMobiPedidosForbidden(cause)
          ? "Você não tem permissão para gerar links de venda."
          : "Não foi possível gerar o link. Tente de novo.",
      );
    } finally {
      setBusy(false);
    }
  }

  async function copy() {
    if (!link) return;
    try {
      await navigator.clipboard.writeText(mobiPedidosSaleLinkUrl(link.token));
      toast.success("Link copiado. Envie ao cliente.");
    } catch {
      toast.error("Não foi possível copiar o link.");
    }
  }

  return (
    <GlassCard className="space-y-4 p-4 sm:p-5">
      <div>
        <h2 className="text-base font-semibold text-foreground">Link de venda</h2>
        <p className="text-sm text-muted-foreground">
          Gere um link para o cliente contratar o MobiPedidos pelo plano escolhido.
        </p>
      </div>
      <div className="flex flex-wrap items-end gap-3">
        <label className="grid gap-1.5 text-xs font-medium text-muted-foreground">
          Plano
          <select
            value={plan}
            onChange={(event) => setPlan(event.target.value as MobiPedidosPaidPlanCode)}
            className="h-11 rounded-md border border-input bg-background px-3 text-sm text-foreground"
          >
            <option value="COMPLETO">Completo</option>
            <option value="IA">Com IA</option>
          </select>
        </label>
        <Button className="min-h-11" disabled={busy || !empresaId} onClick={() => void create()}>
          {busy ? "Gerando…" : "Gerar link"}
        </Button>
      </div>
      {!empresaId ? (
        <p className="text-sm text-muted-foreground">
          Selecione uma empresa para gerar links de venda.
        </p>
      ) : null}
      {error ? (
        <p role="alert" className="text-sm text-destructive">
          {error}
        </p>
      ) : null}
      {link ? (
        <div className="space-y-2 rounded-xl border border-border/70 bg-muted/40 p-3">
          <p className="break-all font-mono text-sm text-foreground">
            {mobiPedidosSaleLinkUrl(link.token)}
          </p>
          <div className="flex flex-wrap items-center gap-3">
            <Button size="sm" variant="outline" className="min-h-11" onClick={() => void copy()}>
              <Copy className="size-4" aria-hidden="true" />
              Copiar link
            </Button>
            <p className="text-xs text-muted-foreground">
              Vale até {formatDateTime(link.validUntil)}.
            </p>
          </div>
          <p role="status" className="text-xs font-medium text-foreground">
            Copie agora: este link não será mostrado de novo.
          </p>
        </div>
      ) : null}
      <div className="space-y-2">
        <h3 className="text-sm font-semibold text-foreground">Vendas recentes</h3>
        {sales.isLoading ? (
          <LoadingState rows={2} label="Carregando vendas" />
        ) : sales.isError ? (
          <ErrorDataState onRetry={() => void sales.refetch()} />
        ) : (
          <ResponsiveTable
            caption="Links de venda gerados"
            columns={saleColumns}
            rows={sales.data ?? []}
            getRowKey={(row) => row.saleKey}
            empty={
              <EmptyState
                title="Nenhum link gerado ainda"
                description="Escolha o plano e gere o primeiro link de venda."
              />
            }
          />
        )}
      </div>
    </GlassCard>
  );
}

export default function SubscriptionsTab() {
  const [params, setParams] = useSearchParams();
  const status = readStatus(params.get("status"));
  const [extra, setExtra] = useState<MobiPedidosSubscriptionRow[]>([]);
  const [cursor, setCursor] = useState<string | null>(null);
  const [loadingMore, setLoadingMore] = useState(false);
  const [moreError, setMoreError] = useState(false);
  const runtime = useEvaV11Runtime();
  const empresaId = runtime.data?.empresaId ?? undefined;

  const query = useMobiPedidosSubscriptions({ status });

  useEffect(() => {
    setExtra([]);
    setCursor(null);
    setMoreError(false);
  }, [status]);

  function setStatus(value: string) {
    const merged = new URLSearchParams(params);
    if (value) merged.set("status", value);
    else merged.delete("status");
    setParams(merged, { replace: true });
  }

  const nextCursor = cursor ?? query.data?.next_cursor ?? null;
  const rows = [...(query.data?.items ?? []), ...extra];

  async function loadMore() {
    if (!nextCursor) return;
    setLoadingMore(true);
    setMoreError(false);
    try {
      const page = await fetchMobiPedidosSubscriptions({ status, cursor: nextCursor });
      setExtra((current) => [...current, ...page.items]);
      setCursor(page.next_cursor ?? "");
    } catch {
      setMoreError(true);
    } finally {
      setLoadingMore(false);
    }
  }

  const data = query.data;
  const forbidden = query.isError && isMobiPedidosForbidden(query.error);

  let summary: React.ReactNode;
  if (query.isLoading) {
    summary = <LoadingState rows={3} label="Carregando assinaturas" />;
  } else if (forbidden) {
    summary = (
      <EmptyState title="Sem acesso" description="Você não tem acesso à gestão do MobiPedidos." />
    );
  } else if (query.isError) {
    summary = <ErrorDataState onRetry={() => void query.refetch()} />;
  } else if (!data?.mrr) {
    summary = (
      <EmptyState
        title="Sem dados de assinaturas"
        description="A integração ainda não devolveu informações. Tente de novo em instantes."
      />
    );
  } else {
    const { mrr, month, delinquency } = data;
    const noSubscriptions = mrr.active_subscriptions === 0 && rows.length === 0 && !status;
    summary = (
      <>
        <KpiGrid>
          <KpiCard
            label="MRR contratado"
            value={formatMoneyCents(mrr.contracted_cents)}
            icon={CircleDollarSign}
            tone="success"
          />
          <KpiCard
            label="Assinaturas ativas"
            value={int.format(mrr.active_subscriptions)}
            icon={Receipt}
          />
          <KpiCard
            label="Recebido no mês"
            value={formatMoneyCents(month.received_cents)}
            icon={Wallet}
            tone="success"
            helper={`Previsto ${formatMoneyCents(month.expected_cents)}`}
          />
          <KpiCard
            label="Vencido no mês"
            value={formatMoneyCents(month.overdue_cents)}
            icon={AlertTriangle}
            tone={month.overdue_cents > 0 ? "danger" : "neutral"}
          />
        </KpiGrid>
        <KpiGrid>
          <KpiCard
            label="Estornado no mês"
            value={formatMoneyCents(month.refunded_cents)}
            icon={RotateCcw}
            tone={month.refunded_cents > 0 ? "warning" : "neutral"}
          />
          <KpiCard
            label="Taxa de inadimplência"
            value={formatBps(delinquency.rate_bps)}
            icon={Percent}
            tone={delinquency.rate_bps > 0 ? "warning" : "neutral"}
            helper={`${int.format(delinquency.overdue_subscriptions)} vencida(s) · ${formatMoneyCents(delinquency.overdue_cents)}`}
          />
          <KpiCard
            label="Em carência"
            value={int.format(delinquency.in_grace)}
            icon={Clock}
            tone={delinquency.in_grace > 0 ? "warning" : "neutral"}
          />
        </KpiGrid>
        <GlassCard className="space-y-3 p-4 sm:p-5">
          <h2 className="text-base font-semibold text-foreground">Por plano</h2>
          {mrr.by_plan.length === 0 ? (
            <p className="text-sm text-muted-foreground">Nenhuma assinatura ativa por plano.</p>
          ) : (
            <ul className="grid gap-2 sm:grid-cols-2">
              {mrr.by_plan.map((item) => (
                <li
                  key={item.plan_code}
                  className="flex items-center justify-between gap-3 rounded-xl border border-border/70 p-3 text-sm"
                >
                  <span className="font-medium">{planLabel(item.plan_code)}</span>
                  <span className="text-muted-foreground">
                    {int.format(item.subscriptions)}{" "}
                    {item.subscriptions === 1 ? "assinatura" : "assinaturas"} ·{" "}
                    {formatMoneyCents(item.mrr_cents)}
                  </span>
                </li>
              ))}
            </ul>
          )}
        </GlassCard>
        <GlassCard className="space-y-4 p-4 sm:p-5">
          <div className="flex flex-wrap items-end justify-between gap-3">
            <h2 className="text-base font-semibold text-foreground">Assinaturas</h2>
            <label className="grid gap-1.5 text-xs font-medium text-muted-foreground">
              Situação
              <select
                value={status ?? ""}
                onChange={(event) => setStatus(event.target.value)}
                className="h-11 rounded-md border border-input bg-background px-3 text-sm text-foreground"
              >
                <option value="">Todas</option>
                {STATUS_OPTIONS.map((item) => (
                  <option key={item} value={item}>
                    {STATUS_LABEL[item]}
                  </option>
                ))}
              </select>
            </label>
          </div>
          <ResponsiveTable
            caption="Assinaturas do MobiPedidos"
            columns={columns}
            rows={rows}
            getRowKey={(row) => row.subscription_key}
            empty={
              <EmptyState
                title={status ? "Nenhuma assinatura nessa situação" : "Nenhuma assinatura ainda"}
                description={
                  noSubscriptions
                    ? "Gere um link de venda abaixo para fechar a primeira assinatura."
                    : "Mude a situação para ver outras assinaturas."
                }
              />
            }
          />
          {moreError ? (
            <p role="alert" className="text-sm text-destructive">
              Não consegui carregar mais assinaturas. Tente de novo.
            </p>
          ) : null}
          {nextCursor ? (
            <div className="flex justify-center">
              <Button
                variant="outline"
                className="min-h-11"
                disabled={loadingMore}
                onClick={() => void loadMore()}
              >
                {loadingMore ? "Carregando…" : "Carregar mais"}
              </Button>
            </div>
          ) : null}
        </GlassCard>
      </>
    );
  }

  return (
    <div className="space-y-6">
      <PageHeader
        eyebrow="Gestão MobiPedidos"
        title="Assinaturas"
        description={
          data?.generated_at
            ? `Receita da Yatta. Não inclui GMV das lojas. Atualizado em ${formatDateTime(data.generated_at)}.`
            : "Receita da Yatta. Não inclui GMV das lojas."
        }
      />
      {summary}
      {forbidden ? null : <SaleLinkCard empresaId={empresaId} />}
    </div>
  );
}
