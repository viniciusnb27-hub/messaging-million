import { useQuery } from "@tanstack/react-query";
import { ErrorDataState, LoadingState, ResponsiveTable } from "@/components/eva/ds";
import { EmptyState, GlassCard } from "@/components/eva/primitives";
import { channelLabel } from "@/lib/eva/roas";
import { fetchStalledLeads, waitingText, type StalledLead } from "@/lib/eva/stalled-leads";

const DAYS = 7;

const COLUMNS = [
  {
    key: "channel",
    header: "Origem",
    primary: true,
    cell: (row: StalledLead) => channelLabel(row.channel),
  },
  { key: "campaign", header: "Campanha", cell: (row: StalledLead) => row.campaign ?? "—" },
  {
    key: "waiting",
    header: "Esperando há",
    cell: (row: StalledLead) => waitingText(row.minutesWaiting),
  },
  { key: "reason", header: "Motivo", cell: (row: StalledLead) => row.reasonLabel },
];

/** Contatos de anúncio ou site que ainda não receberam a primeira mensagem da Eva. */
export function StalledLeadsPanel({ empresaId }: { empresaId?: string }) {
  const query = useQuery({
    queryKey: ["acquisition-stalled-leads", empresaId],
    enabled: Boolean(empresaId),
    queryFn: () => {
      const to = new Date();
      return fetchStalledLeads(empresaId as string, new Date(to.getTime() - DAYS * 86_400_000), to);
    },
    refetchInterval: 60_000,
  });

  if (query.isLoading) return <LoadingState rows={2} label="Carregando contatos parados" />;
  if (query.isError) {
    return (
      <ErrorDataState
        compact
        message={query.error instanceof Error ? query.error.message : undefined}
        onRetry={() => void query.refetch()}
      />
    );
  }
  const rows = query.data ?? [];
  if (rows.length === 0) {
    return (
      <div data-testid="stalled-leads-empty">
        <EmptyState
          title="Nenhum contato parado"
          description={`Todos os contatos dos últimos ${DAYS} dias já receberam a primeira mensagem.`}
        />
      </div>
    );
  }
  return (
    <div data-testid="stalled-leads">
      <GlassCard className="space-y-3 p-4 sm:p-6">
        <div>
          <h2 className="text-lg font-semibold text-foreground">Contatos parados</h2>
          <p className="mt-1 text-sm text-muted-foreground">
            {rows.length} contato(s) de anúncio ou site sem a primeira mensagem, nos últimos {DAYS}{" "}
            dias.
          </p>
        </div>
        <ResponsiveTable
          caption="Contatos sem a primeira mensagem"
          columns={COLUMNS}
          rows={rows}
          getRowKey={(row) => row.touchId}
        />
      </GlassCard>
    </div>
  );
}
