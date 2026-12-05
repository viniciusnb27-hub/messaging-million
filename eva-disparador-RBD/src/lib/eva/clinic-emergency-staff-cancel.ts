import { supabase } from "@/integrations/supabase/client";
import type { ClinicEmergencyCancelOutcome } from "@/lib/eva/clinic-emergency-cancel";

// "Encerrar pronto atendimento" in the CRM (20261031232910): staff with the capability
// clinic.pa.cancel ends a patient's open pronto atendimento that is still waiting in the
// queue. The Edge eva-clinic-emergency-session (actions staff_cancel and
// staff_cancel_status) checks the capability in this company, finds the open visit and
// its code on the server and calls the clinic; this module only sends the company, the
// client and the reason, and turns the answer into plain Portuguese.

export const STAFF_CANCEL_REASON_MIN = 10;
export const STAFF_CANCEL_REASON_MAX = 300;

const OUTCOMES: readonly ClinicEmergencyCancelOutcome[] = [
  "CANCELED",
  "ALREADY_ENDED",
  "IN_CARE",
  "NOT_OPEN",
  "UNAVAILABLE",
  "NOT_CONFIRMED",
];

export type StaffCancelResult = {
  outcome: ClinicEmergencyCancelOutcome;
  /** CANCELED only: the server confirmed the patient can start a new visit. */
  newVisitAvailable: boolean;
};

/** Nothing is known to have changed: staff can simply try again. */
export class StaffCancelRetryError extends Error {
  constructor() {
    super("Não foi possível encerrar agora. Tente de novo.");
    this.name = "StaffCancelRetryError";
  }
}

type Invoke = (
  name: string,
  options: { body: Record<string, unknown> },
) => Promise<{ data: unknown; error: unknown }>;

function invoke(body: Record<string, unknown>) {
  const functions = supabase.functions as unknown as { invoke: Invoke };
  return functions.invoke("eva-clinic-emergency-session", { body });
}

/** The reason as it is sent: trimmed, between 10 and 300 characters. */
export function staffCancelReason(value: string) {
  const reason = value.trim();
  return reason.length >= STAFF_CANCEL_REASON_MIN && reason.length <= STAFF_CANCEL_REASON_MAX
    ? reason
    : null;
}

/**
 * Whether the CRM may offer the action now: the flag eva.clinic_staff_cancel_pa is on
 * for the company, the caller has clinic.pa.cancel there and the client has an open
 * paid visit. Read-only, never calls the clinic; any failure answers false.
 */
export async function fetchStaffCancelAvailability(empresaId: string, clientId: string) {
  try {
    const { data, error } = await invoke({
      action: "staff_cancel_status",
      empresa_id: empresaId,
      beneficiary_client_id: clientId,
    });
    return !error && Boolean(data) && (data as { available?: unknown }).available === true;
  } catch {
    return false;
  }
}

/** Ends the client's open visit. Only the scope and the reason are sent. */
export async function staffCancelOpenPa(
  empresaId: string,
  clientId: string,
  reasonText: string,
): Promise<StaffCancelResult> {
  const reason = staffCancelReason(reasonText);
  if (!reason) throw new StaffCancelRetryError();
  let answer: { data: unknown; error: unknown };
  try {
    answer = await invoke({
      action: "staff_cancel",
      empresa_id: empresaId,
      beneficiary_client_id: clientId,
      reason,
    });
  } catch {
    throw new StaffCancelRetryError();
  }
  const { data, error } = answer;
  if (error || !data || typeof data !== "object") throw new StaffCancelRetryError();
  const body = data as { outcome?: unknown; newVisitAvailable?: unknown };
  if (typeof body.outcome === "string" && (OUTCOMES as readonly string[]).includes(body.outcome))
    return {
      outcome: body.outcome as ClinicEmergencyCancelOutcome,
      newVisitAvailable: body.outcome === "CANCELED" && body.newVisitAvailable === true,
    };
  throw new StaffCancelRetryError();
}

export type StaffCancelMessage = { tone: "status" | "alert"; text: string };

/** What staff reads after the action. Never names the clinic provider. */
export function staffCancelMessage(result: StaffCancelResult | "RETRY"): StaffCancelMessage {
  if (result === "RETRY")
    return {
      tone: "alert",
      text: "Não foi possível encerrar agora. Nada mudou. Tente de novo em alguns instantes.",
    };
  switch (result.outcome) {
    case "CANCELED":
      return {
        tone: "status",
        text: result.newVisitAvailable
          ? "Pronto atendimento encerrado. O paciente saiu da fila e pode iniciar um novo atendimento."
          : "Pronto atendimento encerrado. O paciente saiu da fila.",
      };
    case "ALREADY_ENDED":
      return { tone: "status", text: "Este pronto atendimento já estava encerrado." };
    case "NOT_OPEN":
      return {
        tone: "status",
        text: "Não há pronto atendimento aberto para este paciente. Ele já estava encerrado.",
      };
    case "IN_CARE":
      return {
        tone: "alert",
        text: "O médico já está atendendo este paciente, então o pronto atendimento não foi encerrado.",
      };
    case "UNAVAILABLE":
      return {
        tone: "alert",
        text: "Encerrar por aqui está indisponível para este atendimento. Nada mudou.",
      };
    default:
      return {
        tone: "alert",
        text: "Não foi possível confirmar o encerramento. Nada mudou. Tente de novo em alguns instantes.",
      };
  }
}
