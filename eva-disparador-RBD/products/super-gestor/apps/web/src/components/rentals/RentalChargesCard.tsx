import { useState } from "react";
import { toast } from "sonner";
import { useQueryClient } from "@tanstack/react-query";
import { DataTable } from "../DataTable";
import { StatusBadge } from "../StatusBadge";
import { Button, Card, EmptyState } from "../ui";
import { env } from "../../lib/env";
import { useTenantRuntime } from "../../config/TenantRuntime";
import { issueRentalCharge, simulateRentalPayment } from "./rental-api";
import { brl, dateBR, rentalChargeKindLabel, rentalInstallmentStatusLabel } from "./rental-labels";
import type { RentalCharge } from "./rental-types";
import { rentalErrorMessage, rentalOperationKey } from "./use-rental-operation";

type Filter = "OPEN" | "ALL" | "RENT" | "OTHERS";

const filters: { value: Filter; label: string }[] = [
  { value: "OPEN", label: "Em aberto" },
  { value: "RENT", label: "Aluguel" },
  { value: "OTHERS", label: "Avulsas" },
  { value: "ALL", label: "Todas" },
];

function isOpen(charge: RentalCharge): boolean {
  return (
    !["PAID", "CANCELLED", "RENEGOTIATED"].includes(charge.status) &&
    charge.paidAmountCents < charge.originalAmountCents
  );
}

export function RentalChargesCard({
  agreementId,
  charges,
}: {
  agreementId: string;
  charges: RentalCharge[];
}) {
  const [filter, setFilter] = useState<Filter>("OPEN");
  const [busy, setBusy] = useState<string | null>(null);
  const { tenant } = useTenantRuntime();
  const queryClient = useQueryClient();

  const rows = charges.filter((charge) => {
    if (filter === "OPEN") return isOpen(charge);
    if (filter === "RENT") return charge.kind === "RENT";
    if (filter === "OTHERS") return charge.kind !== "RENT";
    return true;
  });

  async function issue(charge: RentalCharge) {
    setBusy(charge.id);
    try {
      await issueRentalCharge(tenant.slug, agreementId, charge.id, "PIX");
      toast.success("Cobrança Pix emitida.");
      await queryClient.invalidateQueries({ queryKey: rentalOperationKey(agreementId) });
    } catch (error) {
      toast.error(rentalErrorMessage(error));
    } finally {
      setBusy(null);
    }
  }

  async function simulate(charge: RentalCharge) {
    try {
      simulateRentalPayment(agreementId, charge.id);
      toast.success("Pagamento simulado.");
      await queryClient.invalidateQueries({ queryKey: rentalOperationKey(agreementId) });
    } catch (error) {
      toast.error(rentalErrorMessage(error));
    }
  }

  return (
    <Card
      title="Cobranças"
      description="Aluguel semanal, caução, excedente de km, multas e cobranças avulsas do contrato."
      action={
        <div className="rental-filter" role="group" aria-label="Filtrar cobranças">
          {filters.map((item) => (
            <button
              key={item.value}
              type="button"
              className={filter === item.value ? "rental-chip rental-chip-active" : "rental-chip"}
              aria-pressed={filter === item.value}
              onClick={() => setFilter(item.value)}
            >
              {item.label}
            </button>
          ))}
        </div>
      }
    >
      {rows.length === 0 ? (
        <EmptyState
          title="Nenhuma cobrança neste filtro"
          description="Troque o filtro para ver as demais."
        />
      ) : (
        <DataTable
          rows={rows}
          getKey={(row) => row.id}
          columns={[
            {
              key: "kind",
              header: "Tipo",
              render: (row) => <StatusBadge status={rentalChargeKindLabel(row.kind)} />,
            },
            {
              key: "description",
              header: "Descrição",
              render: (row) => (
                <span>
                  {row.description}
                  {row.periodStart && (
                    <small className="rental-sub">
                      {dateBR(row.periodStart)} a {dateBR(row.periodEnd)}
                    </small>
                  )}
                </span>
              ),
            },
            { key: "due", header: "Vencimento", render: (row) => dateBR(row.dueDate) },
            { key: "amount", header: "Valor", render: (row) => brl(row.originalAmountCents) },
            {
              key: "updated",
              header: "Atualizado",
              render: (row) => (isOpen(row) ? brl(row.updatedAmountCents) : "—"),
            },
            { key: "paid", header: "Pago", render: (row) => brl(row.paidAmountCents) },
            {
              key: "status",
              header: "Situação",
              render: (row) => (
                <span>
                  <StatusBadge status={rentalInstallmentStatusLabel(row.status)} />
                  {row.daysLate > 0 && isOpen(row) && (
                    <small className="rental-sub rental-danger">
                      {row.daysLate} dia(s) de atraso
                    </small>
                  )}
                </span>
              ),
            },
            {
              key: "actions",
              header: "",
              render: (row) =>
                isOpen(row) ? (
                  <div className="inline-actions">
                    {row.hasInvoice ? (
                      <small className="muted-text">Cobrança emitida</small>
                    ) : (
                      <Button
                        size="sm"
                        variant="secondary"
                        disabled={busy === row.id || row.status === "PLANNED"}
                        onClick={() => void issue(row)}
                      >
                        Emitir Pix
                      </Button>
                    )}
                    {env.useMocks && (
                      <Button size="sm" variant="ghost" onClick={() => void simulate(row)}>
                        Simular pagamento
                      </Button>
                    )}
                  </div>
                ) : null,
            },
          ]}
        />
      )}
    </Card>
  );
}
