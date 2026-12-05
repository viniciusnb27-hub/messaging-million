import { useState } from "react";
import {
  usePatientPlanChangeCancel,
  usePatientPlanChangeContext,
  usePatientPlanChangeRequest,
} from "@/lib/patient-plan-client";
import { PATIENT_PLAN_OPTIONS, type PatientPlanCode } from "@/lib/patient-plan-selection";

// "YYYY-MM-DD" is a calendar day; new Date() would read it as UTC midnight.
function calendarDay(value: string) {
  const match = /^(\d{4})-(\d{2})-(\d{2})$/.exec(value);
  return match ? `${match[3]}/${match[2]}/${match[1]}` : value;
}

function money(cents: number) {
  return new Intl.NumberFormat("pt-BR", { style: "currency", currency: "BRL" }).format(cents / 100);
}

function planLabel(code: PatientPlanCode) {
  return PATIENT_PLAN_OPTIONS.find((option) => option.planCode === code)?.label ?? code;
}

const REASONS: Record<string, string> = {
  FIDELITY_DOWNGRADE: "Disponível depois dos 12 meses de fidelidade.",
  DEPENDENTS_EXCEED:
    "Este plano tem menos vagas: fale com a equipe para remover dependentes antes.",
  PAYMENT_REQUIRED: "Disponível depois do pagamento do plano.",
};

const ERRORS: Record<string, string> = {
  patient_plan_change_fidelity_downgrade:
    "Um plano menor só pode ser escolhido depois dos 12 meses de fidelidade.",
  patient_plan_change_dependents_exceed:
    "O novo plano tem menos vagas. Fale com a equipe para remover dependentes antes de mudar.",
  patient_plan_change_disabled: "A mudança de plano ainda não está disponível pelo portal.",
};

/**
 * Plan change at the next cycle. While the owner keeps it off (flag), the
 * portal keeps the old instruction to talk to the team.
 */
export default function PatientPlanChangeSection({ contractId }: { contractId: string }) {
  const context = usePatientPlanChangeContext(contractId);
  const request = usePatientPlanChangeRequest(contractId);
  const cancel = usePatientPlanChangeCancel(contractId);
  const [message, setMessage] = useState<string | null>(null);
  const data = context.data;
  if (!data || !data.enabled)
    return (
      <p className="patient-muted">
        Para mudar de plano ou incluir mais vidas, fale com a equipe MobiMedical.
      </p>
    );
  const choose = async (planCode: PatientPlanCode) => {
    try {
      setMessage(null);
      await request.mutateAsync(planCode);
      setMessage("Pedido registrado. O novo plano começa no próximo ciclo.");
    } catch (error) {
      setMessage(
        ERRORS[error instanceof Error ? error.message : ""] ??
          "Não foi possível registrar a mudança agora. Tente de novo em alguns minutos.",
      );
    }
  };
  const undo = async () => {
    try {
      setMessage(null);
      await cancel.mutateAsync();
      setMessage("Mudança cancelada. Seu plano continua o mesmo.");
    } catch {
      setMessage("Não foi possível cancelar agora. Tente de novo em alguns minutos.");
    }
  };
  const busy = request.isPending || cancel.isPending;
  return (
    <div className="patient-plan-subsection" aria-label="Mudar de plano">
      <h3>Mudar de plano</h3>
      {data.pending ? (
        <>
          <p>
            Mudança pedida para {planLabel(data.pending.toPlanCode)} (
            {money(data.pending.amountCents)} por mês), a partir de{" "}
            {calendarDay(data.pending.effectiveOn)}.
          </p>
          <button
            type="button"
            className="patient-button-secondary"
            disabled={busy}
            onClick={() => void undo()}
          >
            Cancelar mudança
          </button>
        </>
      ) : (
        <>
          <p>
            {data.effectiveOn
              ? `O novo plano começa no próximo ciclo, em ${calendarDay(data.effectiveOn)}. A fidelidade continua a mesma.`
              : "O novo plano começa no próximo ciclo. A fidelidade continua a mesma."}
          </p>
          {data.options
            .filter((option) => option.reason !== "CURRENT_PLAN")
            .map((option) => (
              <div key={option.planCode} className="patient-plan-field">
                <span>
                  {planLabel(option.planCode)}: {money(option.amountCents)} por mês
                </span>
                {option.allowed ? (
                  <button
                    type="button"
                    className="patient-button"
                    disabled={busy}
                    onClick={() => void choose(option.planCode)}
                  >
                    {`Mudar para ${planLabel(option.planCode)}`}
                  </button>
                ) : (
                  <span className="patient-muted">
                    {option.reason ? REASONS[option.reason] : null}
                  </span>
                )}
              </div>
            ))}
        </>
      )}
      {message ? <p role="status">{message}</p> : null}
    </div>
  );
}
