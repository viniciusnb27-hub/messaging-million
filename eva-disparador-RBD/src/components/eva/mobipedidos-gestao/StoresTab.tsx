import { useEffect, useState } from "react";
import { Link, useSearchParams } from "react-router-dom";
import { ExternalLink, Search, Users } from "lucide-react";
import {
  ErrorDataState,
  LoadingState,
  ResponsiveTable,
  type ResponsiveColumn,
} from "@/components/eva/ds";
import { EmptyState, GlassCard, PageHeader, StatusBadge } from "@/components/eva/primitives";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import {
  fetchMobiPedidosStores,
  isMobiPedidosForbidden,
  mobiPedidosPublicUrl,
  useMobiPedidosStores,
  type MobiPedidosStoreRow,
  type MobiPedidosStoresFilter,
} from "@/lib/eva/mobipedidos-backoffice";
import {
  NO_DATA,
  formatDay,
  planLabel,
  planTone,
  provisionLabel,
  provisionTone,
  relativeTime,
  usageLevel,
  usagePercent,
} from "./StoreFormat";

const FILTERS: { value: MobiPedidosStoresFilter | ""; label: string }[] = [
  { value: "", label: "Todas" },
  { value: "paused", label: "Pausadas" },
  { value: "idle_7d", label: "Sem pedido há 7 dias" },
  { value: "no_menu", label: "Sem cardápio" },
  { value: "free_near", label: "Grátis perto do limite" },
  { value: "free_over", label: "Grátis acima do limite" },
];

function readFilter(value: string | null): MobiPedidosStoresFilter | null {
  const found = FILTERS.find((item) => item.value && item.value === value);
  return found ? (found.value as MobiPedidosStoresFilter) : null;
}

const BAR_TONE = {
  ok: "bg-primary",
  warn: "bg-warning",
  over: "bg-destructive",
  none: "bg-muted-foreground/30",
} as const;

export function UsageBar({
  used,
  limit,
  planCode,
}: {
  used: number;
  limit: number | null;
  planCode: string | null;
}) {
  const level = usageLevel(used, limit, planCode);
  return (
    <div className="min-w-0 space-y-1 whitespace-normal">
      <div
        className="h-2 w-full overflow-hidden rounded-full bg-muted"
        role="progressbar"
        aria-label="Uso do mês"
        aria-valuemin={0}
        aria-valuemax={limit ?? 0}
        aria-valuenow={used}
      >
        <div
          className={`h-full rounded-full ${BAR_TONE[level]}`}
          style={{ width: `${usagePercent(used, limit)}%` }}
        />
      </div>
      <p className="text-xs text-muted-foreground">
        {limit === null ? `${used} pedidos (sem limite)` : `${used} de ${limit} pedidos`}
        {level === "warn" ? " · perto do limite" : null}
        {level === "over" ? " · acima do limite" : null}
      </p>
    </div>
  );
}

function Actions({ row }: { row: MobiPedidosStoreRow }) {
  return (
    <div className="flex flex-wrap gap-2 whitespace-normal">
      <Button asChild size="sm" variant="outline" className="min-h-11">
        <Link to={`/mobipedidos/lojas/${row.restaurant_id}`}>Abrir detalhe</Link>
      </Button>
      <Button asChild size="sm" variant="ghost" className="min-h-11">
        <a href={mobiPedidosPublicUrl(row.slug)} target="_blank" rel="noreferrer">
          <ExternalLink className="size-4" aria-hidden="true" />
          Link público
        </a>
      </Button>
      {row.eva_customer_id ? (
        <Button asChild size="sm" variant="ghost" className="min-h-11">
          <Link to={`/crm/clientes/${row.eva_customer_id}`}>
            <Users className="size-4" aria-hidden="true" />
            Ver cliente no CRM
          </Link>
        </Button>
      ) : null}
    </div>
  );
}

const columns: ResponsiveColumn<MobiPedidosStoreRow>[] = [
  {
    key: "name",
    header: "Loja",
    primary: true,
    cell: (row) => <span className="break-words">{row.name}</span>,
  },
  {
    key: "plan",
    header: "Plano",
    cell: (row) => (
      <StatusBadge tone={planTone(row.plan_code)}>{planLabel(row.plan_code)}</StatusBadge>
    ),
  },
  {
    key: "usage",
    header: "Uso do mês",
    cell: (row) => (
      <UsageBar used={row.orders_month} limit={row.orders_limit} planCode={row.plan_code} />
    ),
    className: "min-w-[10rem]",
  },
  {
    key: "menu",
    header: "Cardápio",
    cell: (row) =>
      row.menu_version === null
        ? "sem cardápio"
        : `v${row.menu_version} · ${formatDay(row.menu_published_at)}`,
  },
  {
    key: "accepting",
    header: "Aceitando pedidos",
    cell: (row) => (
      <StatusBadge tone={row.accepting_orders ? "success" : "warning"}>
        {row.accepting_orders ? "Sim" : "Pausada"}
      </StatusBadge>
    ),
  },
  {
    key: "last",
    header: "Último pedido",
    cell: (row) => (row.last_order_at ? relativeTime(row.last_order_at) : "nenhum pedido"),
  },
  {
    key: "provision",
    header: "Provisionamento",
    cell: (row) =>
      row.provision_status ? (
        <StatusBadge tone={provisionTone(row.provision_status)}>
          {provisionLabel(row.provision_status)}
        </StatusBadge>
      ) : (
        NO_DATA
      ),
  },
  {
    key: "actions",
    header: "Ações",
    cell: (row) => <Actions row={row} />,
  },
];

export default function StoresTab() {
  const [params, setParams] = useSearchParams();
  const urlQuery = params.get("q") ?? "";
  const filter = readFilter(params.get("filtro"));
  const [text, setText] = useState(urlQuery);
  const [extra, setExtra] = useState<MobiPedidosStoreRow[]>([]);
  const [cursor, setCursor] = useState<string | null>(null);
  const [loadingMore, setLoadingMore] = useState(false);
  const [moreError, setMoreError] = useState(false);

  const query = useMobiPedidosStores({ search: urlQuery || null, filter });

  useEffect(() => {
    setExtra([]);
    setCursor(null);
    setMoreError(false);
  }, [urlQuery, filter]);

  function update(next: { q?: string; filtro?: string }) {
    const merged = new URLSearchParams(params);
    for (const [key, value] of Object.entries(next)) {
      if (value) merged.set(key, value);
      else merged.delete(key);
    }
    setParams(merged, { replace: true });
  }

  const nextCursor = cursor ?? query.data?.next_cursor ?? null;
  const rows = [...(query.data?.items ?? []), ...extra];

  async function loadMore() {
    if (!nextCursor) return;
    setLoadingMore(true);
    setMoreError(false);
    try {
      const page = await fetchMobiPedidosStores({
        search: urlQuery || null,
        filter,
        cursor: nextCursor,
      });
      setExtra((current) => [...current, ...page.items]);
      setCursor(page.next_cursor ?? "");
    } catch {
      setMoreError(true);
    } finally {
      setLoadingMore(false);
    }
  }

  const forbidden = query.isError && isMobiPedidosForbidden(query.error);

  return (
    <div className="space-y-6">
      <PageHeader
        eyebrow="Gestão MobiPedidos"
        title="Lojas"
        description="Restaurantes do MobiPedidos, plano, uso do mês e situação do cardápio. Só leitura; o faturamento dos restaurantes não é receita da Yatta."
      />
      <GlassCard className="p-4">
        <form
          className="grid gap-3 md:grid-cols-[1fr_16rem_auto]"
          role="search"
          onSubmit={(event) => {
            event.preventDefault();
            update({ q: text.trim() });
          }}
        >
          <label className="grid gap-1.5 text-xs font-medium text-muted-foreground">
            Buscar loja
            <Input
              value={text}
              onChange={(event) => setText(event.target.value)}
              placeholder="Nome ou endereço do cardápio"
              className="h-11 text-sm text-foreground"
            />
          </label>
          <label className="grid gap-1.5 text-xs font-medium text-muted-foreground">
            Filtro
            <select
              value={filter ?? ""}
              onChange={(event) => update({ filtro: event.target.value })}
              className="h-11 w-full rounded-md border border-input bg-background px-3 text-sm text-foreground"
            >
              {FILTERS.map((item) => (
                <option key={item.value} value={item.value}>
                  {item.label}
                </option>
              ))}
            </select>
          </label>
          <Button type="submit" className="min-h-11 self-end">
            <Search className="size-4" aria-hidden="true" />
            Buscar
          </Button>
        </form>
      </GlassCard>

      {query.isLoading ? (
        <LoadingState rows={3} label="Carregando lojas" />
      ) : forbidden ? (
        <EmptyState title="Sem acesso" description="Você não tem acesso à gestão do MobiPedidos." />
      ) : query.isError ? (
        <ErrorDataState onRetry={() => void query.refetch()} />
      ) : (
        <>
          <ResponsiveTable
            caption="Lojas do MobiPedidos"
            columns={columns}
            rows={rows}
            getRowKey={(row) => row.restaurant_id}
            empty={
              <EmptyState
                title="Nenhuma loja encontrada"
                description="Mude a busca ou limpe o filtro para ver outras lojas."
              />
            }
          />
          {moreError ? (
            <p role="alert" className="text-sm text-destructive">
              Não consegui carregar mais lojas. Tente de novo.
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
        </>
      )}
    </div>
  );
}
