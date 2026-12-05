import { useState } from "react";
import { useQuery } from "@tanstack/react-query";
import { GlassCard } from "@/components/eva";
import { Skeleton } from "@/components/ui/skeleton";
import { Tabs, TabsList, TabsTrigger } from "@/components/ui/tabs";
import {
  Table,
  TableBody,
  TableCell,
  TableHead,
  TableHeader,
  TableRow,
} from "@/components/ui/table";
import { ADS_PERIODS, adsPeriodRange, type AdsPeriodKey } from "@/lib/eva/ads-panel";
import {
  fetchFunilCampanhaReport,
  funnelCount,
  funnelMoney,
  SEM_MEDICAO,
  type FunilCampanhaTotals,
} from "@/lib/eva/funil-campanha";

const COLUMNS: ReadonlyArray<{
  key: keyof FunilCampanhaTotals;
  label: string;
  format: (value: number | null) => string;
}> = [
  { key: "spendCents", label: "Gasto", format: funnelMoney },
  { key: "visits", label: "Visitas", format: funnelCount },
  { key: "linkClicks", label: "Cliques no anúncio", format: funnelCount },
  { key: "whatsappClicks", label: "Cliques no WhatsApp", format: funnelCount },
  { key: "leads", label: "Leads", format: funnelCount },
  { key: "pixGenerated", label: "PIX gerado", format: funnelCount },
  { key: "paid", label: "Pagos", format: funnelCount },
  { key: "cacCents", label: "CAC", format: funnelMoney },
];

function Cell({
  column,
  metrics,
}: {
  column: (typeof COLUMNS)[number];
  metrics: FunilCampanhaTotals;
}) {
  const text = column.format(metrics[column.key]);
  return (
    <TableCell
      className={`text-right tabular-nums ${text === SEM_MEDICAO ? "text-xs text-muted-foreground" : ""}`}
    >
      {text}
    </TableCell>
  );
}

/**
 * Funil por campanha, do gasto ao pago. Só leitura e sem dado pessoal. Aparece apenas com a
 * flag eva.funil_campanha ligada; desligada (ou sem permissão), não mostra nada.
 */
export function FunilCampanhaPanel({ empresaId }: { empresaId: string | undefined }) {
  const [period, setPeriod] = useState<AdsPeriodKey>("30d");
  const range = adsPeriodRange(period);
  const report = useQuery({
    queryKey: ["funil-campanha", empresaId, range.start, range.end],
    enabled: Boolean(empresaId),
    staleTime: 60_000,
    retry: false,
    queryFn: () => fetchFunilCampanhaReport(empresaId as string, range.start, range.end),
  });

  if (!empresaId) return null;
  if (report.isLoading) return <Skeleton className="h-40 w-full" />;
  if (report.error) {
    return (
      <GlassCard className="p-4">
        <p role="alert" className="text-sm text-destructive">
          {report.error instanceof Error ? report.error.message : "Não foi possível carregar."}
        </p>
      </GlassCard>
    );
  }
  const data = report.data;
  if (!data || !data.enabled) return null;

  return (
    <div data-testid="funil-campanha">
      <GlassCard className="space-y-3 p-4">
        <div className="flex flex-wrap items-center justify-between gap-2">
          <div>
            <h2 className="text-base font-semibold">Funil por campanha</h2>
            <p className="text-xs text-muted-foreground">
              Do gasto ao pago. CAC = gasto da campanha ÷ pagantes (sem custo de IA). Onde não há
              medição aparece &quot;{SEM_MEDICAO}&quot;, nunca um número inventado.
            </p>
          </div>
          <Tabs value={period} onValueChange={(value) => setPeriod(value as AdsPeriodKey)}>
            <TabsList aria-label="Período do funil">
              {ADS_PERIODS.map((item) => (
                <TabsTrigger key={item.key} value={item.key} className="min-h-9">
                  {item.label}
                </TabsTrigger>
              ))}
            </TabsList>
          </Tabs>
        </div>
        {!data.measured.site ? (
          <p className="text-xs text-muted-foreground" role="status">
            O site não registrou visitas neste período: visitas e cliques no WhatsApp ficam &quot;
            {SEM_MEDICAO}&quot;.
          </p>
        ) : null}
        <div className="overflow-x-auto">
          <Table>
            <TableHeader>
              <TableRow>
                <TableHead>Campanha</TableHead>
                {COLUMNS.map((column) => (
                  <TableHead key={column.key} className="text-right">
                    {column.label}
                  </TableHead>
                ))}
              </TableRow>
            </TableHeader>
            <TableBody>
              {data.rows.length === 0 ? (
                <TableRow>
                  <TableCell colSpan={COLUMNS.length + 1} className="text-sm text-muted-foreground">
                    Nenhuma campanha com gasto, visita ou lead neste período.
                  </TableCell>
                </TableRow>
              ) : (
                data.rows.map((row) => (
                  <TableRow key={row.id}>
                    <TableCell className="font-medium">{row.name}</TableCell>
                    {COLUMNS.map((column) => (
                      <Cell key={column.key} column={column} metrics={row} />
                    ))}
                  </TableRow>
                ))
              )}
              <TableRow className="bg-muted/40 font-semibold">
                <TableCell>Total</TableCell>
                {COLUMNS.map((column) => (
                  <Cell key={column.key} column={column} metrics={data.totals} />
                ))}
              </TableRow>
            </TableBody>
          </Table>
        </div>
      </GlassCard>
    </div>
  );
}
