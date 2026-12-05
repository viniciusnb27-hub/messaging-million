import { useState } from "react";
import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { Megaphone } from "lucide-react";
import { toast } from "sonner";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Skeleton } from "@/components/ui/skeleton";
import { GlassCard } from "@/components/eva";
import { useAuthStore } from "@/stores/authStore";
import { getSelectedEmpresaId } from "@/lib/empresa-selection";
import {
  channelLabel,
  fetchRoasReport,
  parseMoneyToCents,
  saveManualSpend,
  type RoasRow,
} from "@/lib/eva/roas";
import { businessDateOnly, businessDatePlusDays } from "@/lib/eva/business-date";
import { formatMoneyCents } from "@/lib/eva/v11/format";

const money = (cents: number | null) => (cents === null ? "—" : formatMoneyCents(cents));
const count = (value: number | null) => (value === null ? "—" : String(value));

function Cell({ label, value }: { label: string; value: string }) {
  return (
    <div className="min-w-0">
      <p className="text-[11px] text-muted-foreground">{label}</p>
      <p className="truncate text-sm font-semibold tabular-nums">{value}</p>
    </div>
  );
}

function RowCard({ row, title }: { row: RoasRow | RoasTotals; title: string }) {
  return (
    <li className="space-y-2 rounded-xl border border-border/60 px-3 py-2">
      <p className="truncate text-sm font-medium">{title}</p>
      <div className="grid grid-cols-3 gap-2 sm:grid-cols-6">
        <Cell label="Gasto" value={money(row.spendCents)} />
        <Cell label="Contatos" value={count(row.leads)} />
        <Cell label="Conversas" value={count(row.conversations)} />
        <Cell label="Degustações" value={count(row.trials)} />
        <Cell label="Cadastros" value={count(row.signups)} />
        <Cell label="Vendas" value={count(row.sales)} />
        <Cell label="Receita" value={money(row.revenueCents)} />
        <Cell label="CPL" value={money(row.cplCents)} />
        <Cell label="CAC" value={money(row.cacCents)} />
        <Cell label="ROAS" value={row.roas === null ? "—" : `${row.roas.toFixed(2)}x`} />
        <Cell label="LTV estimado" value={money(row.ltvEstimatedCents)} />
        <Cell label="Custo de IA" value={money(row.aiCostCents)} />
      </div>
    </li>
  );
}

type RoasTotals = Omit<RoasRow, "channel" | "campaignKey" | "campaignName" | "costCenter">;

export function ManualSpendForm({ empresaId, userId }: { empresaId: string; userId: string }) {
  const queryClient = useQueryClient();
  const [date, setDate] = useState(() => businessDateOnly());
  const [channel, setChannel] = useState("ANUNCIO_META");
  const [campaign, setCampaign] = useState("");
  const [costCenter, setCostCenter] = useState("");
  const [amount, setAmount] = useState("");
  const save = useMutation({
    mutationFn: async () => {
      const cents = parseMoneyToCents(amount);
      if (cents === null) throw new Error("Informe o valor em reais.");
      await saveManualSpend({
        empresaId,
        date,
        channel,
        campaignKey: campaign.trim(),
        costCenter: costCenter.trim(),
        amountCents: cents,
        userId,
      });
    },
    onSuccess: () => {
      toast.success("Gasto lançado.");
      setAmount("");
      void queryClient.invalidateQueries({ queryKey: ["eva-roas"] });
    },
    onError: (error) =>
      toast.error(error instanceof Error ? error.message : "Não foi possível lançar."),
  });
  return (
    <form
      className="grid grid-cols-2 gap-2 sm:grid-cols-6"
      onSubmit={(event) => {
        event.preventDefault();
        save.mutate();
      }}
    >
      <Input
        type="date"
        value={date}
        onChange={(e) => setDate(e.target.value)}
        aria-label="Dia"
        required
      />
      <select
        value={channel}
        onChange={(e) => setChannel(e.target.value)}
        aria-label="Canal"
        className="h-10 rounded-md border border-input bg-background px-2 text-sm"
      >
        <option value="ANUNCIO_META">Meta Ads</option>
        <option value="ANUNCIO_GOOGLE">Google Ads</option>
        <option value="OUTRO">Outro</option>
      </select>
      <Input
        value={campaign}
        onChange={(e) => setCampaign(e.target.value)}
        placeholder="Campanha"
        aria-label="Campanha"
      />
      <Input
        value={costCenter}
        onChange={(e) => setCostCenter(e.target.value)}
        placeholder="Centro de custo"
        aria-label="Centro de custo"
      />
      <Input
        value={amount}
        onChange={(e) => setAmount(e.target.value)}
        placeholder="Valor (R$)"
        inputMode="decimal"
        aria-label="Valor em reais"
        required
      />
      <Button type="submit" disabled={save.isPending} className="min-h-10">
        Lançar gasto
      </Button>
    </form>
  );
}

export function RoasPanel() {
  const { user } = useAuthStore();
  const empresaId = user ? getSelectedEmpresaId(user.id) : null;
  const [days, setDays] = useState(30);
  const end = businessDateOnly();
  const start = businessDatePlusDays(-(days - 1));
  const query = useQuery({
    queryKey: ["eva-roas", empresaId, start, end],
    enabled: Boolean(empresaId),
    staleTime: 60_000,
    queryFn: () => fetchRoasReport(empresaId as string, start, end),
  });

  return (
    <GlassCard className="space-y-3 p-4">
      <div className="flex flex-wrap items-center justify-between gap-2">
        <h2 className="flex items-center gap-2 text-sm font-semibold">
          <Megaphone className="size-4 text-primary" aria-hidden="true" />
          Retorno por canal e campanha
        </h2>
        <div className="flex gap-1" role="group" aria-label="Período">
          {[7, 30, 90].map((value) => (
            <Button
              key={value}
              size="sm"
              variant={days === value ? "default" : "outline"}
              onClick={() => setDays(value)}
              className="min-h-9"
            >
              {value} dias
            </Button>
          ))}
        </div>
      </div>
      {query.isLoading ? (
        <Skeleton className="h-32 w-full" />
      ) : query.isError ? (
        <p className="text-sm text-muted-foreground">
          Sem acesso ao retorno por campanha para este perfil, ou o relatório ainda não está
          publicado.
        </p>
      ) : (
        <ul className="space-y-2">
          {query.data && query.data.rows.length > 0 ? (
            <>
              <RowCard row={query.data.totals} title="Total do período" />
              {query.data.rows.map((row) => (
                <RowCard
                  key={`${row.channel}|${row.campaignKey}|${row.costCenter}`}
                  row={row}
                  title={[
                    channelLabel(row.channel),
                    row.campaignName || row.campaignKey || "sem campanha",
                    row.costCenter || "sem centro de custo",
                  ].join(" · ")}
                />
              ))}
            </>
          ) : (
            <li className="text-sm text-muted-foreground">
              Nenhum lead nem gasto neste período. Lance o gasto abaixo ou ligue a importação do
              Meta e do Google.
            </li>
          )}
        </ul>
      )}
      <p className="text-xs text-muted-foreground">
        ROAS = receita ÷ gasto. CAC inclui o custo de IA. LTV estimado = mensalidade média × meses
        de fidelidade. Custo de chip ainda não entra. Degustação aparece quando a frente dela
        estiver publicada.
      </p>
      {empresaId && user ? (
        <details className="rounded-xl border border-border/60 p-3">
          <summary className="min-h-9 cursor-pointer text-sm font-medium">
            Lançar gasto manual
          </summary>
          <div className="pt-2">
            <ManualSpendForm empresaId={empresaId} userId={user.id} />
          </div>
        </details>
      ) : null}
    </GlassCard>
  );
}
