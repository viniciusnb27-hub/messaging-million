import { Link, useParams } from "react-router-dom";
import { ArrowLeft, ExternalLink, Users } from "lucide-react";
import { Bar, BarChart, CartesianGrid, XAxis, YAxis } from "recharts";
import { ErrorDataState, LoadingState } from "@/components/eva/ds";
import { EmptyState, GlassCard, PageHeader, StatusBadge } from "@/components/eva/primitives";
import { Button } from "@/components/ui/button";
import {
  ChartContainer,
  ChartTooltip,
  ChartTooltipContent,
  type ChartConfig,
} from "@/components/ui/chart";
import {
  MOBIPEDIDOS_NOT_FOUND,
  isMobiPedidosForbidden,
  mobiPedidosPublicUrl,
  useMobiPedidosStore,
  type MobiPedidosStoreDetail,
} from "@/lib/eva/mobipedidos-backoffice";
import { formatMoneyCents } from "@/lib/eva/v11/format";
import { StoreChannelsCard } from "./StoreChannelsCard";
import { StorePixGatewayCard } from "./StorePixGatewayCard";
import { UsageBar } from "./StoresTab";
import {
  NO_DATA,
  WEEKDAYS,
  formatDateTime,
  planLabel,
  planTone,
  provisionLabel,
  provisionTone,
} from "./StoreFormat";

const chartConfig = {
  orders: { label: "Pedidos", color: "var(--primary)" },
} satisfies ChartConfig;

const TEAM_LABELS: [keyof MobiPedidosStoreDetail["team"], string][] = [
  ["merchant_owner", "Donos"],
  ["merchant_admin", "Administradores"],
  ["manager", "Gerentes"],
  ["staff", "Atendentes"],
];

function Card({ title, children }: { title: string; children: React.ReactNode }) {
  return (
    <GlassCard as="article" className="space-y-3 p-4 sm:p-5">
      <h2 className="text-base font-semibold text-foreground">{title}</h2>
      {children}
    </GlassCard>
  );
}

function Row({ label, value }: { label: string; value: React.ReactNode }) {
  return (
    <div className="flex items-start justify-between gap-4 text-sm">
      <dt className="text-muted-foreground">{label}</dt>
      <dd className="min-w-0 break-words text-right font-medium text-foreground">{value}</dd>
    </div>
  );
}

function limitText(limits: Record<string, unknown> | undefined) {
  const entries = Object.entries(limits ?? {});
  if (entries.length === 0) return [];
  return entries.map(([key, value]) => ({
    key,
    value: value === null || value === undefined ? NO_DATA : String(value),
  }));
}

function dayLabel(day: string) {
  const [, month, date] = day.split("-");
  return month && date ? `${date}/${month}` : day;
}

export default function StoreDetailPage() {
  const { restaurantId } = useParams<{ restaurantId: string }>();
  const query = useMobiPedidosStore(restaurantId);
  const back = (
    <Button asChild variant="ghost" size="sm" className="min-h-11">
      <Link to="/mobipedidos/lojas">
        <ArrowLeft className="size-4" aria-hidden="true" />
        Voltar para as lojas
      </Link>
    </Button>
  );

  if (query.isLoading) return <LoadingState rows={3} label="Carregando loja" />;
  if (query.isError && isMobiPedidosForbidden(query.error)) {
    return (
      <EmptyState title="Sem acesso" description="Você não tem acesso à gestão do MobiPedidos." />
    );
  }
  if (
    query.isError &&
    query.error instanceof Error &&
    query.error.message.includes(MOBIPEDIDOS_NOT_FOUND)
  ) {
    return (
      <EmptyState
        title="Loja não encontrada"
        description="Essa loja não existe ou foi removida. Volte para a lista e escolha outra."
        action={back}
      />
    );
  }
  if (query.isError || !query.data) {
    return <ErrorDataState onRetry={() => void query.refetch()} />;
  }

  const { store, entitlement } = query.data;
  const team = query.data.team ?? {};
  const hours = query.data.hours ?? [];
  const zones = query.data.zones ?? [];
  const provisioning = query.data.provisioning ?? [];
  const days = (query.data.orders_by_day ?? []).map((item) => ({
    ...item,
    label: dayLabel(item.day),
  }));
  const billable = query.data.billable_month;
  const limits = limitText(entitlement?.limits);

  return (
    <div className="space-y-6">
      {back}
      <PageHeader
        eyebrow="Gestão MobiPedidos"
        title={store.name}
        description={`Criada em ${formatDateTime(store.created_at)}. Só leitura.`}
        meta={[
          { label: "Plano", value: planLabel(store.plan_code), tone: planTone(store.plan_code) },
          {
            label: "Situação",
            value: store.accepting_orders ? "Aceitando pedidos" : "Pausada",
            tone: store.accepting_orders ? "success" : "warning",
          },
        ]}
        actions={
          <div className="flex flex-wrap gap-2">
            <Button asChild variant="outline" className="min-h-11">
              <a href={mobiPedidosPublicUrl(store.slug)} target="_blank" rel="noreferrer">
                <ExternalLink className="size-4" aria-hidden="true" />
                Link público
              </a>
            </Button>
            {store.eva_customer_id ? (
              <Button asChild variant="outline" className="min-h-11">
                <Link to={`/crm/clientes/${store.eva_customer_id}`}>
                  <Users className="size-4" aria-hidden="true" />
                  Ver cliente no CRM
                </Link>
              </Button>
            ) : null}
          </div>
        }
      />

      <div className="grid gap-4 md:grid-cols-2">
        <Card title="Plano e limites">
          <dl className="space-y-2">
            <Row label="Plano" value={planLabel(entitlement?.plan_code ?? store.plan_code)} />
            <Row
              label="Situação"
              value={entitlement ? (entitlement.active ? "Ativo" : "Inativo") : NO_DATA}
            />
            {limits.map((item) => (
              <Row key={item.key} label={item.key} value={item.value} />
            ))}
            <Row label="Atualizado em" value={formatDateTime(entitlement?.updated_at)} />
          </dl>
        </Card>

        <Card title="Uso do mês">
          <UsageBar
            used={store.orders_month}
            limit={store.orders_limit}
            planCode={store.plan_code}
          />
          <dl className="space-y-2">
            <Row
              label="Cardápio publicado"
              value={
                store.menu_version === null
                  ? "sem cardápio"
                  : `v${store.menu_version} em ${formatDateTime(store.menu_published_at)}`
              }
            />
            <Row label="Último pedido" value={formatDateTime(store.last_order_at)} />
          </dl>
        </Card>

        <Card title="Pedidos faturáveis do mês">
          <dl className="space-y-2">
            <Row label="Faturáveis" value={billable ? billable.billable : NO_DATA} />
            <Row label="Estornados" value={billable ? billable.reversed : NO_DATA} />
          </dl>
        </Card>

        <Card title="Equipe por papel">
          <dl className="space-y-2">
            {TEAM_LABELS.map(([key, label]) => (
              <Row key={key} label={label} value={team[key] ?? NO_DATA} />
            ))}
          </dl>
        </Card>
      </div>

      <Card title="Pedidos por dia (últimos 30 dias)">
        {days.length === 0 ? (
          <p className="text-sm text-muted-foreground">Nenhum pedido no período.</p>
        ) : (
          <>
            <ChartContainer config={chartConfig} className="h-[14rem] w-full">
              <BarChart data={days} margin={{ top: 8, right: 8, left: -16, bottom: 0 }}>
                <CartesianGrid vertical={false} strokeDasharray="3 3" />
                <XAxis
                  dataKey="label"
                  tickLine={false}
                  axisLine={false}
                  interval="preserveStartEnd"
                />
                <YAxis tickLine={false} axisLine={false} allowDecimals={false} width={40} />
                <ChartTooltip content={<ChartTooltipContent />} />
                <Bar dataKey="orders" fill="var(--color-orders)" radius={[4, 4, 0, 0]} />
              </BarChart>
            </ChartContainer>
            <p className="text-xs text-muted-foreground">
              Valor vendido pelo restaurante nos 30 dias:{" "}
              {formatMoneyCents(days.reduce((sum, item) => sum + item.gmv_cents, 0))}. Não é receita
              da Yatta.
            </p>
          </>
        )}
      </Card>

      <div className="grid gap-4 md:grid-cols-2">
        <Card title="Horários de atendimento">
          {hours.length === 0 ? (
            <p className="text-sm text-muted-foreground">Nenhum horário cadastrado.</p>
          ) : (
            <dl className="space-y-2">
              {hours.map((item, index) => (
                <Row
                  key={`${item.weekday}-${index}`}
                  label={WEEKDAYS[item.weekday] ?? NO_DATA}
                  value={`${item.opens} às ${item.closes}`}
                />
              ))}
            </dl>
          )}
        </Card>

        <Card title="Zonas de entrega">
          {zones.length === 0 ? (
            <p className="text-sm text-muted-foreground">Nenhuma zona cadastrada.</p>
          ) : (
            <ul className="space-y-3">
              {zones.map((zone, index) => (
                <li key={`${zone.name}-${index}`} className="text-sm">
                  <p className="font-medium text-foreground">{zone.name}</p>
                  <p className="text-muted-foreground">
                    Taxa {formatMoneyCents(zone.fee_cents)} · pedido mínimo{" "}
                    {formatMoneyCents(zone.min_order_cents)} · prazo{" "}
                    {zone.eta_minutes === null ? NO_DATA : `${zone.eta_minutes} min`}
                  </p>
                </li>
              ))}
            </ul>
          )}
        </Card>
      </div>

      {restaurantId ? <StoreChannelsCard restaurantId={restaurantId} /> : null}

      {restaurantId ? <StorePixGatewayCard restaurantId={restaurantId} /> : null}

      <Card title="Linha do tempo do provisionamento">
        {provisioning.length === 0 ? (
          <p className="text-sm text-muted-foreground">Nenhum registro de provisionamento.</p>
        ) : (
          <ol className="space-y-3">
            {provisioning.map((item, index) => (
              <li key={`${item.at}-${index}`} className="flex flex-col gap-1 text-sm">
                <div className="flex flex-wrap items-center gap-2">
                  <StatusBadge tone={provisionTone(item.status)}>
                    {provisionLabel(item.status)}
                  </StatusBadge>
                  <span className="text-muted-foreground">{formatDateTime(item.at)}</span>
                </div>
                {item.detail ? (
                  <p className="break-words text-muted-foreground">{item.detail}</p>
                ) : null}
              </li>
            ))}
          </ol>
        )}
      </Card>
    </div>
  );
}
