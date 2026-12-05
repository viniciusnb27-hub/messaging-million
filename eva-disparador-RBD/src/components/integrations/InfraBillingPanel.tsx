import { useState } from "react";
import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { GlassCard, StatusBadge } from "@/components/eva";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { formatDateTime } from "@/lib/eva/ads-integrations";
import {
  fetchInfraBillingStatus,
  infraErrorText,
  infraMonthLabel,
  INFRA_SUPPLIER_NAME,
  setInfraDueDay,
  type InfraSupplier,
} from "@/lib/eva/infra-billing";
import { payableStatusLabel } from "@/lib/eva/lsx-supplier";
import { formatMoneyCents } from "@/lib/eva/v11/format";
import { Line } from "./IntegrationSettingsPanels";

const queryKey = (empresaId: string) => ["eva-infra-billing", empresaId] as const;

const formatOriginal = (cents: number, currency: string) =>
  new Intl.NumberFormat("pt-BR", { style: "currency", currency }).format(cents / 100);

function SupplierCard({ empresaId, supplier }: { empresaId: string; supplier: InfraSupplier }) {
  const client = useQueryClient();
  const [dueDay, setDueDay] = useState(String(supplier.dueDay));
  const save = useMutation({
    mutationFn: () =>
      setInfraDueDay({ empresaId, supplierKey: supplier.supplierKey, dueDay: Number(dueDay) }),
    onSuccess: () => client.invalidateQueries({ queryKey: queryKey(empresaId) }),
  });
  const latest = supplier.latest;
  const dayValid = Number.isInteger(Number(dueDay)) && Number(dueDay) >= 1 && Number(dueDay) <= 28;
  return (
    <GlassCard
      className="min-w-0 space-y-3 p-5"
      as="section"
      data-testid={`infra-${supplier.supplierKey}`}
    >
      <div className="flex items-start justify-between gap-3">
        <h3 className="text-base font-semibold">{INFRA_SUPPLIER_NAME[supplier.supplierKey]}</h3>
        {supplier.lastError ? (
          <StatusBadge tone="danger">Com falha</StatusBadge>
        ) : latest ? (
          <StatusBadge tone="success">Lido</StatusBadge>
        ) : (
          <StatusBadge tone="neutral">Sem leitura</StatusBadge>
        )}
      </div>
      <div>
        <Line
          label="Último valor lido"
          value={
            latest
              ? `${formatMoneyCents(latest.amountCents)} (${infraMonthLabel(latest.competenceMonth)})`
              : "Nenhum ainda"
          }
        />
        {latest && latest.currency !== "BRL" ? (
          <Line
            label="Valor original"
            value={`${formatOriginal(latest.originalCents, latest.currency)} · câmbio ${latest.fxRate?.toFixed(4) ?? "—"}`}
          />
        ) : null}
        {latest ? (
          <Line label="Vence em" value={latest.dueDate.split("-").reverse().join("/")} />
        ) : null}
        {latest ? (
          <Line label="Contas a pagar" value={payableStatusLabel(latest.payableStatus)} />
        ) : null}
        <Line label="Última leitura" value={formatDateTime(supplier.lastSuccessAt, "Nunca")} />
        {supplier.lastError ? (
          <Line label="Última falha" value={infraErrorText(supplier.lastError)} />
        ) : null}
      </div>
      <form
        className="flex flex-wrap items-end gap-2"
        onSubmit={(event) => {
          event.preventDefault();
          if (dayValid) save.mutate();
        }}
      >
        <label className="text-sm text-muted-foreground">
          Dia do vencimento (mês seguinte)
          <Input
            className="mt-1 min-h-11 w-28"
            inputMode="numeric"
            value={dueDay}
            onChange={(event) => setDueDay(event.target.value)}
            aria-invalid={!dayValid}
          />
        </label>
        <Button
          type="submit"
          variant="outline"
          className="min-h-11"
          disabled={!dayValid || save.isPending}
        >
          {save.isPending ? "Salvando…" : "Salvar dia"}
        </Button>
      </form>
      {save.isError ? (
        <p role="alert" className="text-sm text-destructive">
          {save.error instanceof Error ? save.error.message : "Não foi possível salvar."}
        </p>
      ) : null}
    </GlassCard>
  );
}

/** Contas de GitHub, Supabase e Contabo: último valor lido, última leitura e dia do vencimento. */
export function InfraBillingPanel({ empresaId }: { empresaId: string }) {
  const query = useQuery({
    queryKey: queryKey(empresaId),
    retry: false,
    staleTime: 30_000,
    queryFn: () => fetchInfraBillingStatus(empresaId),
  });
  if (query.isLoading) return null;
  if (query.isError || !query.data) {
    return (
      <p role="alert" className="text-sm text-destructive" data-testid="infra-billing-error">
        {query.error instanceof Error ? query.error.message : "Não foi possível ler agora."}
      </p>
    );
  }
  return (
    <section
      className="space-y-3"
      aria-label="Contas de infraestrutura"
      data-testid="infra-billing-panel"
    >
      <div className="flex flex-wrap items-center justify-between gap-2">
        <div>
          <h2 className="text-lg font-semibold">Contas de infraestrutura</h2>
          <p className="text-sm text-muted-foreground">
            GitHub, Supabase e Contabo entram em contas a pagar, lidos uma vez por dia.
          </p>
        </div>
        <StatusBadge tone={query.data.enabled ? "success" : "neutral"}>
          {query.data.enabled ? "Leitura ligada" : "Leitura desligada"}
        </StatusBadge>
      </div>
      <div className="grid gap-4 md:grid-cols-3">
        {query.data.suppliers.map((supplier) => (
          <SupplierCard key={supplier.supplierKey} empresaId={empresaId} supplier={supplier} />
        ))}
      </div>
    </section>
  );
}
