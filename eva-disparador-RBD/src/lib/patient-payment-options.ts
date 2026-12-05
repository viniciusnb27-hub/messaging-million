import { useEffect, useState } from "react";
import { usePatientCompatibleAuth as useAuth } from "@/hooks/usePatientAuth";
import { patientDataRequest } from "@/lib/patient-auth-client";

/**
 * O que o portal pode oferecer no pagamento do plano (20261031236000): cartão recorrente
 * (flag eva.pagamento_cartao) e pagamento numa tela só (flag eva.checkout_tela_unica).
 * Qualquer erro, resposta estranha ou flag desligada = fluxo de hoje (só PIX, tela atual).
 */
export type PatientPaymentOptions = { cardEnabled: boolean; singleScreen: boolean };

export const PATIENT_PAYMENT_OPTIONS_DEFAULT: PatientPaymentOptions = {
  cardEnabled: false,
  singleScreen: false,
};

export function readPatientPaymentOptions(value: unknown): PatientPaymentOptions {
  if (!value || typeof value !== "object" || Array.isArray(value))
    return PATIENT_PAYMENT_OPTIONS_DEFAULT;
  const options = value as Record<string, unknown>;
  return {
    cardEnabled: options.cardEnabled === true,
    singleScreen: options.singleScreen === true,
  };
}

/** Lê as opções uma vez por paciente; enquanto lê (ou se falhar), vale o fluxo de hoje. */
export function usePatientPaymentOptions(enabled = true): PatientPaymentOptions {
  const { user } = useAuth();
  const userId = user?.id ?? null;
  const [options, setOptions] = useState(PATIENT_PAYMENT_OPTIONS_DEFAULT);
  useEffect(() => {
    setOptions(PATIENT_PAYMENT_OPTIONS_DEFAULT);
    if (!enabled || !userId) return;
    let alive = true;
    patientDataRequest<unknown>("rpc", "eva_patient_payment_options", {})
      .then((value) => {
        if (alive) setOptions(readPatientPaymentOptions(value));
      })
      .catch(() => {
        if (alive) setOptions(PATIENT_PAYMENT_OPTIONS_DEFAULT);
      });
    return () => {
      alive = false;
    };
  }, [enabled, userId]);
  return options;
}
