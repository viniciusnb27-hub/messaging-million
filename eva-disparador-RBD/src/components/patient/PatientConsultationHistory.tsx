import { CalendarDays } from "lucide-react";
import {
  type PatientConsultationHistoryItem,
  usePatientConsultationHistory,
} from "@/lib/patient-consultation-history-client";

const STATUS: Record<PatientConsultationHistoryItem["status"], string> = {
  CONFIRMED: "Confirmada",
  REJECTED: "Não realizada",
  PENDING: "Em andamento",
};

/**
 * Data já passou: confirmada vira "Realizada" e a que nunca foi confirmada com a clínica
 * vira "Não confirmada"; "Em andamento" só para consulta futura (ou sem data).
 */
export function consultationHistoryStatus(
  item: Pick<PatientConsultationHistoryItem, "status" | "at">,
  now: number = Date.now(),
) {
  const at = item.at ? Date.parse(item.at) : Number.NaN;
  const past = !Number.isNaN(at) && at < now;
  if (past && item.status === "CONFIRMED") return "Realizada";
  if (past && item.status === "PENDING") return "Não confirmada";
  return STATUS[item.status];
}

function when(value: string | null) {
  if (!value) return "Data a confirmar";
  const date = new Date(value);
  if (Number.isNaN(date.getTime())) return "Data a confirmar";
  return new Intl.DateTimeFormat("pt-BR", {
    dateStyle: "short",
    timeStyle: "short",
    timeZone: "America/Sao_Paulo",
  }).format(date);
}

/**
 * Histórico de consultas do paciente e dos dependentes dele (flag
 * eva.portal_historico_consultas). Flag desligada, erro ou lista vazia: não mostra nada.
 */
export default function PatientConsultationHistory() {
  const history = usePatientConsultationHistory();
  const data = history.data;
  if (!data?.enabled || !data.items.length) return null;
  return (
    <section className="patient-card patient-list-card" aria-labelledby="patient-history-title">
      <div className="patient-list-header">
        <h2 id="patient-history-title">Histórico de consultas</h2>
      </div>
      <ul className="patient-list">
        {data.items.map((item) => (
          <li key={item.requestId} className="patient-list-row">
            <span className="patient-list-icon" aria-hidden="true">
              <CalendarDays />
            </span>
            <span>
              <strong>{item.specialty ?? "Consulta"}</strong>
              <span className="patient-muted">
                {item.who === "dependent" && item.firstName ? ` · ${item.firstName}` : ""}
              </span>
              <span className="patient-muted"> {when(item.at)}</span>
            </span>
            <span className="patient-muted">{consultationHistoryStatus(item)}</span>
          </li>
        ))}
      </ul>
    </section>
  );
}
