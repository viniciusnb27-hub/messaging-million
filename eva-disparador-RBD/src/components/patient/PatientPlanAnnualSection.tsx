import { useState } from "react";
import { PatientPixPayment } from "@/components/patient/PatientPixPayment";
import {
  type PatientPlanAnnualResult,
  usePatientPlanAnnual,
  usePatientPlanAnnualContext,
} from "@/lib/patient-plan-client";
import { PATIENT_PLAN_OPTIONS, type PatientPlanCode } from "@/lib/patient-plan-selection";

function calendarDay(value: string) {
  const match = /^(\d{4})-(\d{2})-(\d{2})$/.exec(value);
  return match ? `${match[3]}/${match[2]}/${match[1]}` : value;
}

function money(cents: number) {
  return new Intl.NumberFormat("pt-BR", { style: "currency", currency: "BRL" }).format(cents / 100);
}

function planName(code: PatientPlanCode) {
  return PATIENT_PLAN_OPTIONS.find((option) => option.planCode === code)?.name ?? code;
}

const REASONS: Record<string, string> = {
  PAYMENT_REQUIRED: "Disponível depois do pagamento da mensalidade atual.",
  UPGRADE_PENDING: "Pague o PIX já pedido antes de pedir outro.",
  SUBSCRIPTION_UNAVAILABLE: "Disponível quando a assinatura mensal estiver ativa.",
};

const ERRORS: Record<string, string> = {
  patient_plan_annual_quote_changed:
    "O valor mudou (virou o dia). Confira o novo valor e confirme de novo.",
  patient_plan_annual_pending:
    "Já existe um PIX do anual esperando pagamento. Pague esse primeiro.",
  patient_plan_annual_disabled: "O plano anual ainda não está disponível pelo portal.",
  patient_plan_annual_unavailable: "O plano anual não está disponível agora.",
};

/**
 * "Anual — pague 12 meses à vista com 20% de desconto" para quem já tem o
 * plano mensal pago (também com mais vidas). O ano começa quando termina o
 * que já está pago; a mensalidade volta depois, e renovar o anual é opcional.
 */
export default function PatientPlanAnnualSection({ contractId }: { contractId: string }) {
  const context = usePatientPlanAnnualContext(contractId);
  const annual = usePatientPlanAnnual(contractId);
  const [message, setMessage] = useState<string | null>(null);
  const [result, setResult] = useState<PatientPlanAnnualResult | null>(null);
  const data = context.data;
  if (!data || !data.enabled) return null;
  const options = data.options.filter((option) => option.kind === "RENEWAL");

  if (data.pending) {
    return (
      <div className="patient-plan-subsection" aria-label="Plano anual">
        <h3>Plano anual</h3>
        <p>
          Anual {planName(data.pending.toPlanCode)} esperando o PIX de{" "}
          {money(data.pending.totalCents)}. Cobertura de {calendarDay(data.pending.blockStart)} a{" "}
          {calendarDay(data.pending.blockEnd)}, assim que o pagamento for confirmado.
        </p>
        <PatientPixPayment
          pix={result?.annualId === data.pending.annualId ? result.pix : null}
          paymentUrl={data.pending.paymentUrl ?? result?.paymentUrl ?? null}
        />
      </div>
    );
  }
  if (options.length === 0) return null;

  const confirm = async (planCode: PatientPlanCode, totalCents: number) => {
    try {
      setMessage(null);
      const created = await annual.mutateAsync({ planCode, expectedTotalCents: totalCents });
      setResult(created);
      setMessage(
        created.status === "DRAFT_PREPARED"
          ? "Pedido registrado. O PIX será liberado pela equipe."
          : "Pague o PIX para garantir os 12 meses.",
      );
    } catch (error) {
      setMessage(
        ERRORS[error instanceof Error ? error.message : ""] ??
          "Não foi possível pedir o plano anual agora. Tente de novo em alguns minutos.",
      );
    }
  };

  return (
    <div className="patient-plan-subsection" aria-label="Plano anual">
      <h3>Anual — pague 12 meses à vista com 20% de desconto</h3>
      {options.map((option) => (
        <div key={option.planCode} className="patient-plan-field">
          <span>
            {planName(option.planCode)}: {money(option.totalCents)}
            {option.prorataCents > 0
              ? ` (${money(option.annualCents)} do ano + ${money(option.prorataCents)} da diferença deste mês)`
              : ""}
            . Você economiza {money(option.savingsCents)}. Cobertura de{" "}
            {calendarDay(option.blockStart)} a {calendarDay(option.blockEnd)}.
          </span>
          {option.allowed ? (
            <button
              type="button"
              className="patient-button"
              disabled={annual.isPending}
              onClick={() => void confirm(option.planCode, option.totalCents)}
            >
              {`Pagar o ano ${planName(option.planCode)}`}
            </button>
          ) : (
            <span className="patient-muted">{option.reason ? REASONS[option.reason] : null}</span>
          )}
        </div>
      ))}
      {result?.status === "CREATED" ? (
        <PatientPixPayment pix={result.pix} paymentUrl={result.paymentUrl} />
      ) : null}
      {message ? <p role="status">{message}</p> : null}
    </div>
  );
}
