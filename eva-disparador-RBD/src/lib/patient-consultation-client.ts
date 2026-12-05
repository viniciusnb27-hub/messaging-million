import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { useRef } from "react";
import { usePatientCompatibleAuth as useAuth } from "@/hooks/usePatientAuth";
import { patientDataRequest } from "@/lib/patient-auth-client";
import {
  isSafePatientPaymentUrl,
  type PatientPix,
  safePatientPix,
} from "@/lib/patient-plan-client";

/**
 * Consulta com especialista paga (20261027200000), atrás da flag
 * eva.clinic_paid_consultation. O banco decide o preço pela tabela única
 * (eva_consultation_price_table); o portal só mostra e gera o PIX.
 */
export type PatientConsultationContext =
  | { enabled: false; externalEffects: false }
  | { enabled: true; quoted: false; externalEffects: false }
  | {
      enabled: true;
      quoted: true;
      // Coberta por crédito do pacote de sessões (20261106160000): nada a pagar.
      credit?: boolean;
      specialtyName: string;
      priceRule: "ESPECIALISTA" | "PSICOLOGIA_NUTRICAO";
      label: string;
      subscriber: boolean;
      amountCents: number;
      payable: boolean;
      reason: "REQUIRES_PLAN" | null;
      // Cortesia (20261115740000): mensalidade isenta, consulta avulsa paga como pagante.
      courtesy?: boolean;
      requestStatus: string;
      consultation: {
        consultationId: string;
        status: "AWAITING_PAYMENT" | "PAID";
        amountCents: number;
        paymentUrl: string | null;
      } | null;
      externalEffects: false;
    };

export type PatientConsultationPayResult = {
  status: "DRAFT_PREPARED" | "CREATED" | "IN_PROGRESS" | "UNKNOWN" | "REVIEW";
  consultationId: string;
  amountCents: number;
  paymentUrl: string | null;
  pix?: PatientPix | null;
  benefitActivated: false;
};

export const consultationKey = (userId: string | undefined, requestId: string) => [
  "eva-patient-consultation",
  userId,
  requestId,
];

export function usePatientConsultationContext(requestId: string, enabled = true) {
  const { user } = useAuth();
  return useQuery({
    queryKey: consultationKey(user?.id, requestId),
    enabled: Boolean(user?.id && requestId && enabled),
    retry: false,
    queryFn: () =>
      patientDataRequest<PatientConsultationContext>(
        "rpc",
        "eva_clinic_paid_consultation_context",
        { p_request_id: requestId },
      ).then((result) => {
        if (!result || result.externalEffects !== false || typeof result.enabled !== "boolean")
          throw new Error("consultation_context_invalid");
        if (
          result.enabled &&
          result.quoted &&
          result.consultation?.paymentUrl &&
          !isSafePatientPaymentUrl(result.consultation.paymentUrl)
        )
          throw new Error("unsafe_payment_url");
        return result;
      }),
  });
}

/** Gera o PIX da consulta pela Edge do checkout (mesma fila do upgrade). */
export function usePatientConsultationPay(requestId: string) {
  const queryClient = useQueryClient();
  const { user } = useAuth();
  const intentKeys = useRef(new Map<string, string>());
  return useMutation({
    retry: false,
    mutationFn: async (expectedCents: number): Promise<PatientConsultationPayResult> => {
      const intent = `${user?.id ?? "anonymous"}:${requestId}:${expectedCents}`;
      const idempotencyKey = intentKeys.current.get(intent) ?? crypto.randomUUID();
      intentKeys.current.set(intent, idempotencyKey);
      try {
        const result = await patientDataRequest<PatientConsultationPayResult>(
          "function",
          "eva-patient-plan-checkout",
          {
            consultation_request_id: requestId,
            expected_cents: expectedCents,
            idempotency_key: idempotencyKey,
          },
        );
        if (
          !result ||
          !["DRAFT_PREPARED", "CREATED", "IN_PROGRESS", "UNKNOWN", "REVIEW"].includes(
            result.status,
          ) ||
          result.benefitActivated !== false ||
          typeof result.consultationId !== "string"
        )
          throw new Error("consultation_pay_failed");
        if (result.paymentUrl !== null && !isSafePatientPaymentUrl(result.paymentUrl))
          throw new Error("unsafe_payment_url");
        return { ...result, pix: result.status === "CREATED" ? safePatientPix(result.pix) : null };
      } catch (error) {
        if (error instanceof Error && /^patient_[a-z0-9_]{3,80}$/.test(error.message))
          throw new Error(error.message);
        throw new Error("consultation_pay_failed");
      }
    },
    onSettled: () =>
      void queryClient.invalidateQueries({ queryKey: consultationKey(user?.id, requestId) }),
  });
}
