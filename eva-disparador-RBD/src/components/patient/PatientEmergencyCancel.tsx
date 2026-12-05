import { useEffect, useId, useRef, useState } from "react";
import { PatientSupportLink } from "@/components/patient/PatientFinanceSections";
import type { ClinicCatalogScope } from "@/lib/eva/clinic-client";
import {
  useClinicEmergencyCancelAvailability,
  useClinicEmergencySessionCancel,
  type ClinicEmergencyCancelResult,
} from "@/lib/eva/clinic-emergency-cancel";
import {
  EMERGENCY_CANCEL_CONFIRM_TEXT,
  emergencyCancelMessage,
} from "@/lib/eva/clinic-emergency-cancel-text";

/**
 * "Encerrar consulta" for the patient's own open pronto atendimento (still in
 * the queue, e.g. after losing the connection). Offered only when the server says
 * so (company flag on, patient or guardian, not the old free 207 visit). Two
 * steps: the button opens a confirmation; the confirmation sends only the scope.
 * The result stays in a persistent status region after the visit closes.
 */
export default function PatientEmergencyCancel({
  scope,
  active,
  disabled = false,
  onClosed,
  onPendingChange,
}: {
  scope: ClinicCatalogScope;
  /** The portal readiness says this person has an ACTIVE video visit. */
  active: boolean;
  /** Another PA action is running (opening, preparing, reloading the portal). */
  disabled?: boolean;
  /** The visit is over (or was not open): the page hides "Continuar" and drops stale PA state. */
  onClosed?: () => void;
  /** While the cancel runs, the page must not reopen the old visit link. */
  onPendingChange?: (pending: boolean) => void;
}) {
  const cancel = useClinicEmergencySessionCancel();
  const availability = useClinicEmergencyCancelAvailability(scope, active);
  const [confirming, setConfirming] = useState(false);
  const [closedHere, setClosedHere] = useState(false);
  const [result, setResult] = useState<ClinicEmergencyCancelResult | "RETRY" | null>(null);
  const inFlight = useRef(false);
  const confirmId = useId();
  const confirmRef = useRef<HTMLButtonElement>(null);
  const openerRef = useRef<HTMLButtonElement>(null);
  const statusRef = useRef<HTMLParagraphElement>(null);
  const refocusOpener = useRef(false);
  const focusStatus = useRef(false);
  const scopeKey = `${scope.empresaId}:${scope.productId}:${scope.beneficiaryClientId}`;

  // Another person selected: nothing from the previous one stays on screen.
  useEffect(() => {
    setConfirming(false);
    setClosedHere(false);
    setResult(null);
  }, [scopeKey]);
  // The readiness saw the visit closed: a later visit gets its own button again.
  useEffect(() => {
    if (!active) setClosedHere(false);
  }, [active]);
  // Focus follows the step: into the confirmation, back to the opener on
  // "Continuar na fila", onto the result after the visit is ended.
  useEffect(() => {
    if (confirming) confirmRef.current?.focus();
    else if (refocusOpener.current) openerRef.current?.focus();
    refocusOpener.current = false;
  }, [confirming]);
  useEffect(() => {
    if (focusStatus.current && result) statusRef.current?.focus();
    focusStatus.current = false;
  }, [result]);

  const pending = cancel.isPending;
  useEffect(() => {
    onPendingChange?.(pending);
  }, [pending, onPendingChange]);
  // Leaving the page (or another person selected) never leaves the PA button blocked.
  useEffect(() => () => onPendingChange?.(false), [onPendingChange]);

  const submit = () => {
    if (inFlight.current || pending || disabled) return;
    inFlight.current = true;
    setResult(null);
    cancel.mutate(scope, {
      onSuccess: (answer) => {
        const over =
          answer.outcome === "CANCELED" ||
          answer.outcome === "ALREADY_ENDED" ||
          answer.outcome === "NOT_OPEN";
        focusStatus.current = over;
        setResult(answer);
        setConfirming(false);
        if (over) {
          setClosedHere(true);
          onClosed?.();
        }
      },
      onError: () => setResult("RETRY"),
      onSettled: () => {
        inFlight.current = false;
      },
    });
  };

  const message = result ? emergencyCancelMessage(result) : null;
  const offered = active && !closedHere && availability.data === true;
  const statusText = pending
    ? "Encerrando sua consulta…"
    : message?.tone === "status"
      ? message.text
      : "";
  return (
    <div className="patient-pa-cancel" data-testid="patient-emergency-cancel">
      {offered && !confirming ? (
        <button
          ref={openerRef}
          type="button"
          className="patient-button-secondary"
          data-testid="patient-emergency-cancel-open"
          onClick={() => {
            setResult(null);
            setConfirming(true);
          }}
          disabled={disabled || pending}
        >
          Encerrar consulta
        </button>
      ) : null}
      {offered && confirming ? (
        <div
          id={confirmId}
          className="patient-pa-cancel-confirm"
          role="group"
          aria-labelledby={`${confirmId}-text`}
          aria-busy={pending}
        >
          <p id={`${confirmId}-text`}>{EMERGENCY_CANCEL_CONFIRM_TEXT}</p>
          <div className="patient-pa-cancel-actions">
            <button
              ref={confirmRef}
              type="button"
              className="patient-button"
              data-testid="patient-emergency-cancel-confirm"
              onClick={submit}
              disabled={disabled || pending}
            >
              {pending ? "Encerrando…" : "Sim, encerrar consulta"}
            </button>
            <button
              type="button"
              className="patient-button-secondary"
              onClick={() => {
                refocusOpener.current = true;
                setConfirming(false);
              }}
              disabled={pending}
            >
              Continuar na fila
            </button>
          </div>
        </div>
      ) : null}
      {/* Live region kept in place from the moment a visit is open until its result
          is read, so progress and the confirmation are announced in the same node. */}
      {offered || pending || result ? (
        <p ref={statusRef} className="patient-pa-cancel-status" role="status" tabIndex={-1}>
          {statusText}
        </p>
      ) : null}
      {message?.tone === "alert" ? (
        <div className="patient-pa-cancel-result" role="alert">
          <p>{message.text}</p>
          {message.support ? <PatientSupportLink /> : null}
        </div>
      ) : null}
    </div>
  );
}
