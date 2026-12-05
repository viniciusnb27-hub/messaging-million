import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { useRef } from "react";
import { usePatientCompatibleAuth as useAuth } from "@/hooks/usePatientAuth";
import { ClinicAppointmentCheckError, recheckClientAppointment } from "@/lib/eva/clinic-client";
import { patientDataRequest } from "@/lib/patient-auth-client";
import {
  isSafePatientPaymentUrl,
  type PatientPix,
  safePatientPix,
} from "@/lib/patient-plan-client";

/**
 * Carrinho de sessões de Saúde mental (20261106160000), atrás da flag
 * eva.clinic_session_package. O banco decide o preço e o saldo; o portal só mostra.
 */
export type PatientSessionPackageItem = {
  packageId: string;
  sessions: number;
  unitCents: number;
  totalCents: number;
  status: "AWAITING_PAYMENT" | "PAID";
  expiresAt: string | null;
  availableCredits: number;
  refundableCredits: number;
  paymentUrl: string | null;
  own: boolean;
  specialtyName: string | null;
  slots: { date: string; time: string }[];
};

export type PatientSessionSlotInput = {
  beneficiaryClientId: string;
  specialty: string;
  date: string;
  time: string;
  doctor: string | null;
};

export type PatientSessionPackageContext =
  | { enabled: false; externalEffects: false }
  | {
      enabled: true;
      payable: boolean;
      reason: "REQUIRES_PLAN" | "DISABLED" | null;
      unitCents: number;
      subscriber: boolean;
      options: { sessions: number; totalCents: number }[];
      availableCredits: number;
      matchingCredits: number;
      pendingSlots: { slotId: string; date: string; time: string }[];
      paymentReview: boolean;
      reservedCredits: number;
      packages: PatientSessionPackageItem[];
      statement: {
        kind: "PURCHASE" | "CONSUME" | "RESTORE" | "REFUND" | "EXPIRE" | "REVERSAL";
        delta: number;
        refundCents: number | null;
        createdAt: string;
      }[];
      sessions: { requestId: string; scheduledAt: string; cancelable: boolean }[];
      externalEffects: false;
    };

export type PatientSessionPackageBuyResult = {
  status: "DRAFT_PREPARED" | "CREATED" | "IN_PROGRESS" | "UNKNOWN" | "REVIEW";
  packageId: string;
  totalCents: number;
  paymentUrl: string | null;
  pix?: PatientPix | null;
  benefitActivated: false;
};

const sessionPackageKey = (userId: string | undefined) => ["eva-patient-session-package", userId];

function stableError(error: unknown, fallback: string) {
  return new Error(
    error instanceof Error && /^patient_[a-z0-9_]{3,80}$/.test(error.message)
      ? error.message
      : fallback,
  );
}

/** Com specialtyName, o preço e as opções daquela especialidade; sem ela, os de Psicologia. */
export function usePatientSessionPackageContext(specialtyName?: string, enabled = true) {
  const { user } = useAuth();
  return useQuery({
    queryKey: [...sessionPackageKey(user?.id), specialtyName ?? null],
    enabled: Boolean(user?.id) && enabled,
    retry: false,
    queryFn: () =>
      patientDataRequest<PatientSessionPackageContext>(
        "rpc",
        "eva_clinic_session_package_context",
        specialtyName ? { p_specialty_name: specialtyName } : {},
      ).then((result) => {
        if (!result || result.externalEffects !== false || typeof result.enabled !== "boolean")
          throw new Error("session_package_context_invalid");
        if (
          result.enabled &&
          result.packages.some(
            (item) => item.paymentUrl && !isSafePatientPaymentUrl(item.paymentUrl),
          )
        )
          throw new Error("unsafe_payment_url");
        return result;
      }),
  });
}

/** Gera o PIX do carrinho pela Edge do checkout (mesma fila da consulta paga). */
export function usePatientSessionPackageBuy() {
  const queryClient = useQueryClient();
  const { user } = useAuth();
  const intentKeys = useRef(new Map<string, string>());
  return useMutation({
    retry: false,
    mutationFn: async (input: {
      sessions: number;
      totalCents: number;
      specialtyName: string;
      slots: PatientSessionSlotInput[];
    }): Promise<PatientSessionPackageBuyResult> => {
      const intent = JSON.stringify([user?.id ?? "anonymous", input]);
      const idempotencyKey = intentKeys.current.get(intent) ?? crypto.randomUUID();
      intentKeys.current.set(intent, idempotencyKey);
      try {
        const result = await patientDataRequest<PatientSessionPackageBuyResult>(
          "function",
          "eva-patient-plan-checkout",
          {
            session_package_sessions: input.sessions,
            session_package_specialty: input.specialtyName,
            session_package_slots: input.slots,
            expected_total_cents: input.totalCents,
            idempotency_key: idempotencyKey,
          },
        );
        if (
          !result ||
          !["DRAFT_PREPARED", "CREATED", "IN_PROGRESS", "UNKNOWN", "REVIEW"].includes(
            result.status,
          ) ||
          result.benefitActivated !== false ||
          typeof result.packageId !== "string"
        )
          throw new Error("session_package_buy_failed");
        // Resposta do servidor: o próximo pacote igual é outra compra, com outra chave. Repetir
        // agora não duplica, o banco devolve o PIX aberto.
        intentKeys.current.delete(intent);
        if (result.paymentUrl !== null && !isSafePatientPaymentUrl(result.paymentUrl))
          throw new Error("unsafe_payment_url");
        return { ...result, pix: result.status === "CREATED" ? safePatientPix(result.pix) : null };
      } catch (error) {
        // Recusa com código do banco é definitiva; erro de rede repete a mesma chave.
        if (error instanceof Error && /^patient_[a-z0-9_]{3,80}$/.test(error.message))
          intentKeys.current.delete(intent);
        throw stableError(error, "session_package_buy_failed");
      }
    },
    onSettled: () => void queryClient.invalidateQueries({ queryKey: sessionPackageKey(user?.id) }),
  });
}

/**
 * Depois do PIX: um pedido por horário do carrinho e a confirmação de sempre. Repetir é seguro, o
 * banco devolve o mesmo pedido. Horário que saiu deixa o crédito no saldo, nunca cobra de novo.
 */
export function usePatientSessionSlotsConfirm() {
  const queryClient = useQueryClient();
  const { user } = useAuth();
  return useMutation({
    retry: false,
    mutationFn: async (slotIds: string[]) => {
      const outcome = { confirmed: 0, lost: 0, waiting: 0 };
      for (const slotId of slotIds) {
        try {
          const slot = await patientDataRequest<{ requestId: string; status: string }>(
            "rpc",
            "eva_clinic_session_slot_request",
            { p_slot_id: slotId },
          );
          const done = await recheckClientAppointment(slot.requestId, true);
          if (done.status === "CONFIRMED") outcome.confirmed += 1;
          else outcome.waiting += 1;
        } catch (error) {
          if (error instanceof ClinicAppointmentCheckError && error.status === "NOT_CONFIRMED")
            outcome.lost += 1;
          else outcome.waiting += 1;
        }
      }
      return outcome;
    },
    onSettled: () => {
      void queryClient.invalidateQueries({ queryKey: sessionPackageKey(user?.id) });
      void queryClient.invalidateQueries({ queryKey: ["eva-client-health"] });
    },
  });
}

/** Reembolso em dinheiro só de crédito não agendado; o estorno sai pela equipe. */
export function usePatientSessionPackageRefund() {
  const queryClient = useQueryClient();
  const { user } = useAuth();
  const intentKeys = useRef(new Map<string, string>());
  return useMutation({
    retry: false,
    mutationFn: async (input: { packageId: string; quantity: number }) => {
      const intent = `${input.packageId}:${input.quantity}`;
      const idempotencyKey = intentKeys.current.get(intent) ?? crypto.randomUUID();
      intentKeys.current.set(intent, idempotencyKey);
      try {
        const result = await patientDataRequest<{ refunded: true; refundCents: number }>(
          "rpc",
          "eva_clinic_session_package_refund",
          {
            p_package_id: input.packageId,
            p_quantity: input.quantity,
            p_idempotency_key: idempotencyKey,
          },
        );
        // Só depois da resposta: um erro de rede repete a mesma chave, nunca um 2º reembolso.
        intentKeys.current.delete(intent);
        return result;
      } catch (error) {
        throw stableError(error, "session_package_refund_failed");
      }
    },
    onSettled: () => void queryClient.invalidateQueries({ queryKey: sessionPackageKey(user?.id) }),
  });
}

/** Cancelar com 24 h de antecedência devolve o crédito na hora, nunca dinheiro. */
export function usePatientSessionCancel() {
  const queryClient = useQueryClient();
  const { user } = useAuth();
  return useMutation({
    retry: false,
    mutationFn: async (requestId: string) => {
      try {
        return await patientDataRequest<{ cancelled: true; creditRestored: boolean }>(
          "rpc",
          "eva_clinic_session_cancel",
          { p_request_id: requestId },
        );
      } catch (error) {
        throw stableError(error, "session_cancel_failed");
      }
    },
    onSettled: () => void queryClient.invalidateQueries({ queryKey: sessionPackageKey(user?.id) }),
  });
}
