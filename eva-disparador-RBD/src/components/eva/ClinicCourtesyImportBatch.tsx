import { useState } from "react";
import { useQuery } from "@tanstack/react-query";
import { GlassCard, StatusBadge } from "@/components/eva/primitives";
import { ClinicCourtesyToggle } from "@/components/eva/ClinicCourtesyToggle";
import {
  courtesyIsOn,
  courtesyStatusText,
  fetchClinicCourtesyImported,
  lsxStatusText,
} from "@/lib/eva/clinic-courtesy";

// Batch action of the Diretoria (20261026200100): turns the courtesy on for every patient
// imported from LSX at once (those already on keep their date and are re-sent to LSX).
// Turning off stays one patient at a time, in the client card or the list.

export function ClinicCourtesyImportBatch({
  empresaId,
  onChanged,
}: {
  empresaId: string;
  onChanged?: () => void;
}) {
  const [notice, setNotice] = useState("");
  const imported = useQuery({
    queryKey: ["eva-clinic-courtesy-imported", empresaId],
    enabled: Boolean(empresaId),
    staleTime: 15_000,
    retry: false,
    queryFn: async () => {
      try {
        return await fetchClinicCourtesyImported(empresaId);
      } catch {
        return null;
      }
    },
  });
  const rows = imported.data;
  if (!rows || rows.length === 0) return null;
  const on = rows.filter((row) => courtesyIsOn(row.courtesy)).length;

  return (
    <GlassCard className="p-4 sm:p-5">
      <div className="flex flex-wrap items-start justify-between gap-3">
        <div className="min-w-0">
          <h2 className="font-semibold">Cortesia dos importados da LSX</h2>
          <p className="mt-1 text-xs text-muted-foreground">
            {rows.length} paciente(s) · {on} com cortesia · {rows.length - on} sem cortesia. Só a
            Diretoria altera; desativar é um paciente por vez.
          </p>
        </div>
        <ClinicCourtesyToggle
          empresaId={empresaId}
          clientIds={rows.map((row) => row.clientId).slice(0, 100)}
          enable
          label={`Cortesia: ativar para os ${rows.length} importados`}
          subject={`Os ${rows.length} pacientes importados da LSX`}
          onDone={(summary) => {
            setNotice(summary);
            void imported.refetch();
            onChanged?.();
          }}
        />
      </div>
      {notice ? (
        <p role="status" className="mt-3 text-sm text-muted-foreground">
          {notice}
        </p>
      ) : null}
      <details className="mt-3">
        <summary className="cursor-pointer text-sm text-muted-foreground">Ver pacientes</summary>
        <ul className="mt-2 divide-y divide-border/60 text-sm">
          {rows.map((row) => (
            <li key={row.clientId} className="flex flex-wrap items-center gap-2 py-2">
              <span className="min-w-0 flex-1 truncate">{row.name}</span>
              <StatusBadge tone={courtesyIsOn(row.courtesy) ? "info" : "neutral"}>
                {courtesyStatusText(row.courtesy)}
              </StatusBadge>
              {lsxStatusText(row.lsx) ? (
                <span className="text-xs text-muted-foreground">{lsxStatusText(row.lsx)}</span>
              ) : null}
            </li>
          ))}
        </ul>
      </details>
    </GlassCard>
  );
}
