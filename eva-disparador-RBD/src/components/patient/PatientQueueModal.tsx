import { useEffect, useId, useRef, useState } from "react";
import { CheckCircle2, Stethoscope, TriangleAlert } from "lucide-react";
import type { ClinicCatalogScope } from "@/lib/eva/clinic-client";
import {
  useClinicEmergencyCancelAvailability,
  useClinicEmergencySessionCancel,
} from "@/lib/eva/clinic-emergency-cancel";
import {
  EMERGENCY_CANCEL_CONFIRM_TEXT,
  emergencyCancelMessage,
} from "@/lib/eva/clinic-emergency-cancel-text";

export type PatientQueuePhase = "waiting" | "ready" | "error" | "stalled";

const TIPS = [
  "Permita o uso da câmera e do microfone quando o navegador pedir.",
  "Fique num lugar com boa internet.",
  "Deixe um documento com foto à mão.",
] as const;

const FOCUSABLE = 'button:not([disabled]), a[href], [tabindex]:not([tabindex="-1"])';

/**
 * "Conectando você com o médico": modal while the pronto atendimento request is in the
 * queue. It only shows state the page already has (the request in flight, the video link
 * arriving, a failure); it asks the server for nothing new. Cancelling uses the existing
 * patient cancel (eva.clinic_patient_cancel_pa), after a confirmation.
 */
export default function PatientQueueModal({
  phase,
  scope,
  queuePosition = null,
  estimatedWaitMinutes = null,
  errorText,
  canRetry = true,
  onRetry,
  onClose,
  onCancelled,
}: {
  phase: PatientQueuePhase;
  scope: ClinicCatalogScope;
  /** Only when the status the portal reads brings it. */
  queuePosition?: number | null;
  estimatedWaitMinutes?: number | null;
  errorText?: string;
  /** False when trying again cannot help (e.g. no coverage). */
  canRetry?: boolean;
  onRetry: () => void;
  onClose: () => void;
  /** The visit was ended by the patient (or was already over). */
  onCancelled: () => void;
}) {
  const titleId = useId();
  const statusId = useId();
  const dialogRef = useRef<HTMLDivElement>(null);
  const cancel = useClinicEmergencySessionCancel();
  const availability = useClinicEmergencyCancelAvailability(scope, phase === "waiting");
  const [confirming, setConfirming] = useState(false);
  const [cancelAlert, setCancelAlert] = useState<string | null>(null);
  const inFlight = useRef(false);

  // Focus goes in on open and returns to where it was on close.
  useEffect(() => {
    const previous = document.activeElement as HTMLElement | null;
    dialogRef.current?.focus();
    return () => previous?.focus?.();
  }, []);
  // Focus follows the phase, so a screen reader lands on the new state.
  useEffect(() => {
    if (phase === "error" || phase === "stalled") dialogRef.current?.focus();
  }, [phase]);

  const trap = (event: React.KeyboardEvent<HTMLDivElement>) => {
    if (event.key === "Escape") {
      // Waiting: the patient leaves the queue only through "Cancelar atendimento".
      if (phase === "error" || phase === "stalled") onClose();
      return;
    }
    if (event.key !== "Tab") return;
    const items = Array.from(dialogRef.current?.querySelectorAll<HTMLElement>(FOCUSABLE) ?? []);
    if (items.length === 0) {
      event.preventDefault();
      dialogRef.current?.focus();
      return;
    }
    const first = items[0];
    const last = items[items.length - 1];
    const active = document.activeElement;
    if (event.shiftKey && (active === first || active === dialogRef.current)) {
      event.preventDefault();
      last.focus();
    } else if (!event.shiftKey && active === last) {
      event.preventDefault();
      first.focus();
    }
  };

  const submitCancel = () => {
    if (inFlight.current || cancel.isPending) return;
    inFlight.current = true;
    setCancelAlert(null);
    cancel.mutate(scope, {
      onSuccess: (answer) => {
        if (
          answer.outcome === "CANCELED" ||
          answer.outcome === "ALREADY_ENDED" ||
          answer.outcome === "NOT_OPEN"
        ) {
          onCancelled();
          return;
        }
        setConfirming(false);
        setCancelAlert(emergencyCancelMessage(answer).text);
      },
      onError: () => {
        setConfirming(false);
        setCancelAlert(emergencyCancelMessage("RETRY").text);
      },
      onSettled: () => {
        inFlight.current = false;
      },
    });
  };

  const queueLine =
    queuePosition !== null && queuePosition > 0
      ? `Você é o ${queuePosition}º da fila.`
      : estimatedWaitMinutes !== null && estimatedWaitMinutes > 0
        ? `Tempo estimado: cerca de ${estimatedWaitMinutes} min.`
        : "Aguardando o próximo médico disponível";
  const waiting = phase === "waiting";
  const title =
    phase === "ready"
      ? "Médico pronto!"
      : waiting
        ? "Conectando você com o médico"
        : "Não foi possível conectar";
  const statusText = waiting
    ? cancel.isPending
      ? "Encerrando seu atendimento…"
      : "Você está na fila. Não feche esta tela."
    : phase === "ready"
      ? "Médico pronto! Abrindo o vídeo…"
      : (errorText ??
        (phase === "stalled"
          ? "Ainda estamos confirmando seu pedido. Aguarde um instante e atualize o portal."
          : "Não conseguimos conectar você com o médico agora. Tente de novo."));

  return (
    <div className="patient-queue-backdrop">
      <div
        ref={dialogRef}
        className="patient-queue-modal"
        role="dialog"
        aria-modal="true"
        aria-labelledby={titleId}
        aria-describedby={statusId}
        aria-busy={waiting}
        tabIndex={-1}
        data-testid="patient-queue-modal"
        data-phase={phase}
        onKeyDown={trap}
      >
        <div
          className={`patient-queue-icon${waiting ? " patient-queue-icon-pulse" : ""}`}
          aria-hidden="true"
        >
          {phase === "ready" ? <CheckCircle2 /> : waiting ? <Stethoscope /> : <TriangleAlert />}
        </div>
        <h2 id={titleId} className="patient-queue-title">
          {title}
        </h2>
        <p id={statusId} className="patient-queue-status" role="status" aria-live="polite">
          {statusText}
        </p>
        {waiting ? (
          <>
            <p className="patient-queue-position" data-testid="patient-queue-position">
              {queueLine}
            </p>
            <ul className="patient-queue-tips" aria-label="Dicas para a consulta">
              {TIPS.map((tip) => (
                <li key={tip}>{tip}</li>
              ))}
            </ul>
            {cancelAlert ? (
              <p className="patient-queue-alert" role="alert">
                {cancelAlert}
              </p>
            ) : null}
            {availability.data === true ? (
              confirming ? (
                <div className="patient-queue-confirm" role="group" aria-label="Confirmar">
                  <p>{EMERGENCY_CANCEL_CONFIRM_TEXT}</p>
                  <div className="patient-queue-actions">
                    <button
                      type="button"
                      className="patient-button"
                      data-testid="patient-queue-cancel-confirm"
                      onClick={submitCancel}
                      disabled={cancel.isPending}
                    >
                      {cancel.isPending ? "Encerrando…" : "Sim, cancelar atendimento"}
                    </button>
                    <button
                      type="button"
                      className="patient-button-secondary"
                      onClick={() => setConfirming(false)}
                      disabled={cancel.isPending}
                    >
                      Continuar na fila
                    </button>
                  </div>
                </div>
              ) : (
                <button
                  type="button"
                  className="patient-button-secondary"
                  data-testid="patient-queue-cancel-open"
                  onClick={() => {
                    setCancelAlert(null);
                    setConfirming(true);
                  }}
                >
                  Cancelar atendimento
                </button>
              )
            ) : null}
          </>
        ) : null}
        {phase === "error" || phase === "stalled" ? (
          <div className="patient-queue-actions">
            {phase === "error" && canRetry ? (
              <button
                type="button"
                className="patient-button"
                data-testid="patient-queue-retry"
                onClick={onRetry}
              >
                Tentar de novo
              </button>
            ) : null}
            <button type="button" className="patient-button-secondary" onClick={onClose}>
              Fechar
            </button>
          </div>
        ) : null}
      </div>
    </div>
  );
}
