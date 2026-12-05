import { useQuery } from "@tanstack/react-query";
import { GlassCard } from "@/components/eva";
import { Skeleton } from "@/components/ui/skeleton";
import { fetchRoasReport, groupRoasByChannel, type ChannelReturn } from "@/lib/eva/roas";
import { formatMoneyCents } from "@/lib/eva/v11/format";

const money = (cents: number | null) => (cents === null ? "—" : formatMoneyCents(cents));

function Metric({ label, value }: { label: string; value: string }) {
  return (
    <div className="min-w-0">
      <p className="text-[11px] text-muted-foreground md:hidden">{label}</p>
      <p className="truncate text-sm font-semibold tabular-nums md:text-right">{value}</p>
    </div>
  );
}

const ROW_GRID =
  "md:grid md:grid-cols-[minmax(0,1.6fr)_repeat(4,minmax(0,1fr))] md:items-center md:gap-4";

function ChannelRow({ channel }: { channel: ChannelReturn }) {
  const { totals } = channel;
  return (
    <li className={`space-y-2 px-4 py-3 md:space-y-0 ${ROW_GRID}`} data-testid="canal-linha">
      <p className="truncate text-sm font-medium">{channel.label}</p>
      <div className="grid grid-cols-2 gap-3 md:contents">
        <Metric label="Receita" value={money(totals.revenueCents)} />
        <Metric label="Clientes" value={String(totals.sales)} />
        <Metric label="CAC" value={money(totals.cacCents)} />
        <Metric
          label="ROAS"
          value={totals.roas === null ? "—" : `${totals.roas.toFixed(2).replace(".", ",")}x`}
        />
      </div>
    </li>
  );
}

/**
 * Retorno por canal: receita, clientes, CAC e ROAS do mês, da mesma fonte da Aquisição
 * (eva_roas_report). Canal sem movimento não mostra número: fica numa linha só, no fim.
 */
export function ChannelReturnPanel({
  empresaId,
  start,
  end,
}: {
  empresaId: string | null;
  start: string;
  end: string;
}) {
  const query = useQuery({
    queryKey: ["eva-roas", "canais", empresaId, start, end],
    enabled: Boolean(empresaId),
    staleTime: 60_000,
    queryFn: () => fetchRoasReport(empresaId as string, start, end),
  });

  const channels = query.data?.rows ? groupRoasByChannel(query.data.rows) : [];
  const active = channels.filter((channel) => channel.hasActivity);
  const idle = channels.filter((channel) => !channel.hasActivity);

  return (
    <section aria-labelledby="bi-canais" className="space-y-3">
      <div>
        <h2 id="bi-canais" className="text-lg font-semibold">
          Retorno por canal
        </h2>
        <p className="text-sm text-muted-foreground">
          De onde vêm os clientes e quanto cada canal devolve no mês.
        </p>
      </div>
      <GlassCard className="overflow-hidden p-0">
        {query.isLoading ? (
          <Skeleton className="m-4 h-32" />
        ) : query.isError ? (
          <p className="px-4 py-8 text-center text-sm text-muted-foreground">
            Não foi possível carregar o retorno por canal agora. Tente de novo em instantes.
          </p>
        ) : active.length === 0 ? (
          <p className="px-4 py-8 text-center text-sm text-muted-foreground">
            Ainda não há contatos nem gasto por canal neste mês. Os números aparecem assim que
            chegar o primeiro contato ou o primeiro gasto com anúncio.
          </p>
        ) : (
          <>
            <div
              className={`hidden border-b border-border/70 px-4 py-3 text-xs font-medium text-muted-foreground ${ROW_GRID}`}
              aria-hidden="true"
            >
              <span>Canal</span>
              <span className="text-right">Receita</span>
              <span className="text-right">Clientes</span>
              <span className="text-right">CAC</span>
              <span className="text-right">ROAS</span>
            </div>
            <ul className="divide-y divide-border/60">
              {active.map((channel) => (
                <ChannelRow key={channel.code} channel={channel} />
              ))}
            </ul>
            {idle.length ? (
              <p className="border-t border-border/60 px-4 py-3 text-xs text-muted-foreground">
                Sem movimento no mês: {idle.map((channel) => channel.label).join(", ")}.
              </p>
            ) : null}
          </>
        )}
      </GlassCard>
      <p className="text-xs text-muted-foreground">
        Cliente é quem já pagou. CAC é o custo para conquistar um cliente. ROAS é a receita para
        cada R$ 1 gasto em anúncio, por isso só aparece nos canais com anúncio pago.
      </p>
    </section>
  );
}
