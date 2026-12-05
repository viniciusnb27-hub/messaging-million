import { useState } from "react";
import { PatientSupportLink } from "@/components/patient/PatientFinanceSections";
import { PatientPixPayment } from "@/components/patient/PatientPixPayment";
import { recheckClientAppointment } from "@/lib/eva/clinic-client";
import {
  type PatientConsultationPayResult,
  usePatientConsultationContext,
  usePatientConsultationPay,
} from "@/lib/patient-consultation-client";

function money(cents: number) {
  return new Intl.NumberFormat("pt-BR", { style: "currency", currency: "BRL" }).format(cents / 100);
}

const ERRORS: Record<string, string> = {
  patient_consultation_quote_changed: "O valor mudou. Confira o novo valor e gere o PIX de novo.",
  patient_consultation_pending: "Já existe um PIX desta consulta. Pague esse primeiro.",
  patient_consultation_requires_plan:
    "Para pagar pelo portal é preciso ter um plano ativo. Fale com a equipe.",
  patient_consultation_unavailable: "Esta consulta não pode mais ser paga. Confira o estado.",
  patient_consultation_disabled: "O pagamento de consultas ainda não está disponível pelo portal.",
  patient_consultation_identity_incomplete:
    "Para gerar o PIX precisamos do seu CPF e nome no cadastro. Fale com a equipe.",
  patient_consultation_provider_unavailable:
    "O pagamento está temporariamente indisponível. Tente de novo em alguns minutos.",
};

/**
 * Consulta com especialista paga, por solicitação (flag eva.clinic_paid_consultation).
 * Flag desligada: não mostra nada e a solicitação segue como hoje. Ligada:
 * conferir vaga e valor → gerar PIX → confirmar o agendamento depois do pagamento.
 */
export default function PatientPaidConsultation({
  requestId,
  onChanged,
}: {
  requestId: string;
  onChanged: () => void;
}) {
  const context = usePatientConsultationContext(requestId);
  const pay = usePatientConsultationPay(requestId);
  const [busy, setBusy] = useState(false);
  const [message, setMessage] = useState<string | null>(null);
  const [result, setResult] = useState<PatientConsultationPayResult | null>(null);
  const data = context.data;
  if (!data || !data.enabled) return null;

  const run = async (commit: boolean) => {
    if (busy) return;
    setBusy(true);
    setMessage(null);
    try {
      await recheckClientAppointment(requestId, commit);
      if (commit) setMessage("Consulta confirmada com a clínica.");
      onChanged();
    } catch (error) {
      setMessage(
        error instanceof Error
          ? error.message
          : "Não foi possível conferir agora. Tente de novo em instantes.",
      );
    } finally {
      setBusy(false);
      void context.refetch();
    }
  };

  if (!data.quoted)
    return (
      <div className="patient-paid-consultation" aria-label="Pagamento da consulta">
        <button
          type="button"
          className="patient-button-secondary"
          disabled={busy}
          onClick={() => void run(false)}
        >
          {busy ? "Conferindo…" : "Conferir vaga e valor"}
        </button>
        {message ? <p role="status">{message}</p> : null}
      </div>
    );

  const consultation = data.consultation;
  const generate = async () => {
    try {
      setMessage(null);
      const created = await pay.mutateAsync(data.amountCents);
      setResult(created);
      setMessage(
        created.status === "DRAFT_PREPARED"
          ? "Pedido registrado. O PIX será liberado pela equipe."
          : "Pague o PIX. Depois, volte aqui para confirmar o horário.",
      );
    } catch (error) {
      setMessage(
        ERRORS[error instanceof Error ? error.message : ""] ??
          "Não foi possível gerar o PIX agora. Tente de novo em alguns minutos.",
      );
    }
  };

  return (
    <div className="patient-paid-consultation" aria-label="Pagamento da consulta">
      <p className="text-sm">
        {data.credit ? (
          <strong>{data.label}</strong>
        ) : (
          <>
            {data.label}: <strong>{money(data.amountCents)}</strong>
            {data.subscriber ? " (preço de assinante)" : null}
          </>
        )}
      </p>
      {data.courtesy && !data.credit ? (
        <p className="text-sm text-muted-foreground">
          Seu plano é cortesia: a mensalidade é isenta e a consulta avulsa é cobrada normalmente.
        </p>
      ) : null}
      {consultation?.status === "PAID" ? (
        <>
          <p className="text-sm text-muted-foreground">
            {data.credit
              ? "Usa 1 crédito, gasto só quando a clínica confirmar."
              : "Pagamento confirmado."}
          </p>
          <button
            type="button"
            className="patient-button"
            disabled={busy}
            onClick={() => void run(true)}
          >
            {busy ? "Confirmando…" : "Confirmar horário"}
          </button>
        </>
      ) : consultation?.status === "AWAITING_PAYMENT" ? (
        <>
          <PatientPixPayment
            pix={
              result?.consultationId === consultation.consultationId ? (result.pix ?? null) : null
            }
            paymentUrl={consultation.paymentUrl ?? result?.paymentUrl ?? null}
          />
          <button
            type="button"
            className="patient-button-secondary"
            disabled={context.isFetching}
            onClick={() => void context.refetch()}
          >
            Já paguei
          </button>
        </>
      ) : data.payable ? (
        <button
          type="button"
          className="patient-button"
          disabled={pay.isPending}
          onClick={() => void generate()}
        >
          {`Gerar PIX de ${money(data.amountCents)}`}
        </button>
      ) : (
        <>
          <p className="text-sm text-muted-foreground">
            Para pagar a consulta pelo portal é preciso ter um plano ativo.
          </p>
          <PatientSupportLink />
        </>
      )}
      {message ? <p role="status">{message}</p> : null}
    </div>
  );
}
