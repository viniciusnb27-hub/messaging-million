import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { usePatientCompatibleAuth as useAuth } from "@/hooks/usePatientAuth";
import { getSelectedEmpresaId } from "@/lib/empresa-selection";
import {
  fetchClientScope,
  invokePatientFunction,
  isPatientPortalAccountOnlyState,
  type ClinicCatalogScope,
} from "@/lib/eva/clinic-client";

/**
 * "Encerrar consulta": what the server answered (Edge eva-clinic-emergency-session,
 * action "cancel").
 * CANCELED / ALREADY_ENDED: the visit is over.
 * IN_CARE: a doctor is already attending; nothing changed.
 * NOT_OPEN: there is no open visit to end. UNAVAILABLE: ending here is off or not
 * allowed for this visit. NOT_CONFIRMED: the end could not be proven; nothing changed.
 */
export type ClinicEmergencyCancelOutcome =
  | "CANCELED"
  | "ALREADY_ENDED"
  | "IN_CARE"
  | "NOT_OPEN"
  | "UNAVAILABLE"
  | "NOT_CONFIRMED";
const OUTCOMES: readonly ClinicEmergencyCancelOutcome[] = [
  "CANCELED",
  "ALREADY_ENDED",
  "IN_CARE",
  "NOT_OPEN",
  "UNAVAILABLE",
  "NOT_CONFIRMED",
];

export type ClinicEmergencyCancelResult = {
  outcome: ClinicEmergencyCancelOutcome;
  /** CANCELED only: the server confirmed a new pronto atendimento can start. */
  newVisitAvailable: boolean;
};

/** Nothing is known to have changed: the patient can simply try again. */
export class ClinicEmergencyCancelError extends Error {
  constructor() {
    super("Não foi possível encerrar a consulta agora. Tente de novo.");
    this.name = "ClinicEmergencyCancelError";
  }
}

const CANCEL_AVAILABILITY_KEY = "emergency-cancel-availability";

async function authorizedScope(
  queryClient: ReturnType<typeof useQueryClient>,
  userId: string | undefined,
  scope: ClinicCatalogScope,
) {
  const authorized = await fetchClientScope(queryClient, userId, getSelectedEmpresaId(userId));
  return (
    !isPatientPortalAccountOnlyState(authorized) &&
    authorized.empresaId === scope.empresaId &&
    authorized.productId === scope.productId
  );
}

function scopeBody(action: "cancel" | "cancel_status", scope: ClinicCatalogScope) {
  return {
    action,
    empresa_id: scope.empresaId,
    product_id: scope.productId,
    beneficiary_client_id: scope.beneficiaryClientId,
  };
}

/**
 * Whether "Encerrar consulta" may be offered for this open visit: the company
 * turned eva.clinic_patient_cancel_pa on, the caller is the patient or their
 * guardian, and it is not the old free 207 visit. Any failure hides the button.
 * The key starts with "eva-client-health", so a readiness refresh reads it again.
 */
export function useClinicEmergencyCancelAvailability(
  scope: ClinicCatalogScope | undefined,
  enabled: boolean,
) {
  const { user } = useAuth();
  const queryClient = useQueryClient();
  return useQuery({
    queryKey: [
      "eva-client-health",
      CANCEL_AVAILABILITY_KEY,
      user?.id,
      scope?.empresaId,
      scope?.productId,
      scope?.beneficiaryClientId,
    ],
    enabled: Boolean(enabled && scope && user?.id),
    retry: false,
    staleTime: 30_000,
    queryFn: async () => {
      if (!scope || !(await authorizedScope(queryClient, user?.id, scope))) return false;
      const { data, error } = await invokePatientFunction("eva-clinic-emergency-session", {
        body: scopeBody("cancel_status", scope),
      });
      return !error && Boolean(data) && (data as { available?: unknown }).available === true;
    },
  });
}

export function useClinicEmergencySessionCancel() {
  const { user } = useAuth();
  const queryClient = useQueryClient();
  return useMutation({
    retry: false,
    // Only the scope is sent: the server finds the open visit and its code.
    mutationFn: async (scope: ClinicCatalogScope): Promise<ClinicEmergencyCancelResult> => {
      if (!(await authorizedScope(queryClient, user?.id, scope)))
        throw new ClinicEmergencyCancelError();
      const { data, error } = await invokePatientFunction("eva-clinic-emergency-session", {
        body: scopeBody("cancel", scope),
      });
      if (error || !data || typeof data !== "object") throw new ClinicEmergencyCancelError();
      const answer = data as { outcome?: unknown; newVisitAvailable?: unknown };
      if (
        typeof answer.outcome === "string" &&
        (OUTCOMES as readonly string[]).includes(answer.outcome)
      )
        return {
          outcome: answer.outcome as ClinicEmergencyCancelOutcome,
          newVisitAvailable: answer.outcome === "CANCELED" && answer.newVisitAvailable === true,
        };
      throw new ClinicEmergencyCancelError();
    },
    // The visit may have closed (or been found closed): read the readiness again
    // so "Continuar pronto atendimento" turns back into "Iniciar".
    onSettled: () => {
      void queryClient.invalidateQueries({ queryKey: ["eva-client-health"] });
    },
  });
}
