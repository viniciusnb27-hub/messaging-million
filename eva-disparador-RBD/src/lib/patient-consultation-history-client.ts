import { useQuery } from "@tanstack/react-query";
import { usePatientCompatibleAuth as useAuth } from "@/hooks/usePatientAuth";
import { patientDataRequest } from "@/lib/patient-auth-client";

/**
 * Histórico de consultas do próprio paciente e dos dependentes ativos dele
 * (20261031236500), atrás da flag eva.portal_historico_consultas. O banco decide
 * quem aparece; o portal só mostra. Sem CPF, telefone, médico ou dado clínico.
 */
export type PatientConsultationHistoryItem = {
  requestId: string;
  who: "self" | "dependent";
  firstName: string | null;
  specialty: string | null;
  at: string | null;
  status: "CONFIRMED" | "REJECTED" | "PENDING";
};

export type PatientConsultationHistory = {
  enabled: boolean;
  items: PatientConsultationHistoryItem[];
  externalEffects: false;
};

export function usePatientConsultationHistory() {
  const { user } = useAuth();
  return useQuery({
    queryKey: ["eva-patient-consultation-history", user?.id],
    enabled: Boolean(user?.id),
    retry: false,
    queryFn: () =>
      patientDataRequest<PatientConsultationHistory>("rpc", "eva_patient_consultation_history", {
        p_limit: 50,
      }).then((result) => {
        if (
          !result ||
          result.externalEffects !== false ||
          typeof result.enabled !== "boolean" ||
          !Array.isArray(result.items)
        )
          throw new Error("consultation_history_invalid");
        return result;
      }),
  });
}
