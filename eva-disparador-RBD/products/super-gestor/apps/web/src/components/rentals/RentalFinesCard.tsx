import { DataTable } from "../DataTable";
import { StatusBadge } from "../StatusBadge";
import { Button, Card, EmptyState } from "../ui";
import { brl, dateBR, dateTimeBR, rentalFineStatusLabel } from "./rental-labels";
import type { RentalSwap, RentalTrafficFine } from "./rental-types";
import { useRentalAction } from "./use-rental-operation";

export function RentalFinesCard({
  agreementId,
  fines,
  swaps,
}: {
  agreementId: string;
  fines: RentalTrafficFine[];
  swaps: RentalSwap[];
}) {
  const mutation = useRentalAction(agreementId);

  function update(fine: RentalTrafficFine, status: "CONTESTED" | "CHARGED" | "CANCELLED") {
    const labels = {
      CONTESTED: "Multa marcada em recurso.",
      CHARGED: "Recurso indeferido: multa segue repassada.",
      CANCELLED: "Multa cancelada.",
    };
    mutation.mutate({
      action: "update-traffic-fine",
      payload: { fineId: fine.id, status, reason: labels[status] },
      success: labels[status],
    });
  }

  return (
    <Card
      title="Multas de trânsito"
      description="Autos de infração repassados ao motorista como cobrança avulsa."
    >
      {fines.length === 0 ? (
        <EmptyState
          title="Nenhuma multa registrada"
          description="Registre o auto de infração pelas ações do contrato."
        />
      ) : (
        <DataTable
          rows={fines}
          getKey={(row) => row.id}
          columns={[
            {
              key: "notice",
              header: "Auto de infração",
              render: (row) => <strong>{row.noticeNumber}</strong>,
            },
            { key: "date", header: "Data", render: (row) => dateTimeBR(row.infractionAt) },
            {
              key: "description",
              header: "Infração",
              render: (row) => (
                <span>
                  {row.description}
                  {row.location && <small className="rental-sub">{row.location}</small>}
                </span>
              ),
            },
            { key: "vehicle", header: "Veículo", render: (row) => row.vehicle },
            { key: "amount", header: "Valor", render: (row) => brl(row.amountCents) },
            {
              key: "charged",
              header: "Repassado",
              render: (row) => (
                <span>
                  {brl(row.chargedAmountCents)}
                  {row.dueDate && row.chargedAmountCents > 0n && (
                    <small className="rental-sub">vence {dateBR(row.dueDate)}</small>
                  )}
                </span>
              ),
            },
            {
              key: "status",
              header: "Situação",
              render: (row) => <StatusBadge status={rentalFineStatusLabel(row.status)} />,
            },
            {
              key: "actions",
              header: "",
              render: (row) =>
                row.status === "CANCELLED" ? null : (
                  <div className="inline-actions">
                    {row.status === "CONTESTED" ? (
                      row.installmentId && (
                        <Button size="sm" variant="ghost" onClick={() => update(row, "CHARGED")}>
                          Recurso indeferido
                        </Button>
                      )
                    ) : (
                      <Button size="sm" variant="ghost" onClick={() => update(row, "CONTESTED")}>
                        Em recurso
                      </Button>
                    )}
                    <Button size="sm" variant="ghost" onClick={() => update(row, "CANCELLED")}>
                      Cancelar
                    </Button>
                  </div>
                ),
            },
          ]}
        />
      )}

      {swaps.length > 0 && (
        <div className="rental-swaps">
          <h3>Trocas de veículo</h3>
          <ul>
            {swaps.map((swap) => (
              <li key={swap.id}>
                <strong>
                  {swap.fromVehicle} → {swap.toVehicle}
                </strong>{" "}
                em {dateTimeBR(swap.swappedAt)}: {swap.reason}
                {swap.newWeeklyAmountCents !== swap.previousWeeklyAmountCents &&
                  ` · semanal de ${brl(swap.previousWeeklyAmountCents)} para ${brl(swap.newWeeklyAmountCents)}`}
              </li>
            ))}
          </ul>
        </div>
      )}
    </Card>
  );
}
