import * as mobmedical from "../_shared/mobmedical.ts";
import { liveSpecialtiesCache, specialtyLabel } from "../_shared/clinic-catalog.ts";
import { clinicAppointmentStartIso } from "../_shared/clinic-appointment-time.ts";
import {
  ClinicDoctorSelectionError,
  resolveClinicDoctorSelection,
} from "../_shared/clinic-doctor-selection.ts";
import { CLINIC_APPOINTMENT_ACTIONS } from "../_shared/clinic-runtime-boundaries.ts";
import {
  createServiceClient,
  createUserClient,
  errorResponse,
  handlePreflight,
  HttpError,
  jsonResponse,
  logEvent,
  readValidatedJson,
  requirePost,
  requireUser,
  z,
} from "../_shared/request-security.ts";

const requestSchema = z
  .object({
    request_id: z.string().uuid(),
    action: z.enum([...CLINIC_APPOINTMENT_ACTIONS]),
  })
  .strict();

const CPF_RE = /^[0-9]{11}$/;

type AuthorizedRequest = {
  request?: {
    id?: string;
    empresa_id?: string;
    product_id?: string;
    beneficiary_client_id?: string;
    requested_specialty?: string;
    requested_date?: string;
    requested_time?: string;
    requested_doctor?: string | null;
    status?: string;
    provider_key?: string;
  };
  provider?: {
    providerKey?: string;
    enabled?: boolean;
    effectMode?: "OFF" | "SHADOW" | "ACTIVE";
    configured?: boolean;
    defaultAgentId?: string | null;
    baseUrl?: string | null;
  } | null;
};

function providerReference(result: mobmedical.ConsultationResult): string | null {
  const value = result.consultation_code ?? result.consultation_id;
  return value == null ? null : String(value).trim().slice(0, 180) || null;
}

function stoppedResponse(request: Request, snapshot: Record<string, unknown> | undefined) {
  const status = snapshot?.status;
  if (!["CONFIRMED", "UNKNOWN", "COMMIT_PENDING", "REJECTED"].includes(String(status))) return null;
  return jsonResponse(request, status === "UNKNOWN" || status === "COMMIT_PENDING" ? 202 : 200, {
    ok: status === "CONFIRMED",
    status,
    appointmentId: snapshot?.appointment_id ?? null,
    providerReference: snapshot?.provider_reference ?? null,
    blindRetryAllowed: false,
    externalEffects: false,
  });
}

async function complete(
  service: ReturnType<typeof createServiceClient>,
  requestId: string,
  attemptId: string,
  status: string,
  providerRef: string | null,
  appointmentId: string | null,
  safeError: string | null = null,
) {
  const { data, error } = await service.rpc("eva_clinic_provider_complete", {
    p_request_id: requestId,
    p_attempt_id: attemptId,
    p_status: status,
    p_provider_reference: providerRef,
    p_appointment_id: appointmentId,
    p_safe_error: safeError,
  });
  if (
    error ||
    data?.request?.status !== status ||
    (status === "CONFIRMED" &&
      (data.request.appointment_id !== appointmentId ||
        data.request.provider_reference !== providerRef))
  )
    throw new HttpError(503, "clinic_reconciliation_failed", "Falha ao reconciliar a consulta.");
  return data;
}

async function reconcile(
  service: ReturnType<typeof createServiceClient>,
  requestId: string,
  status: string,
  providerRef?: string | null,
  appointmentId?: string | null,
  safeError?: string | null,
) {
  const { data, error } = await service.rpc("eva_clinic_provider_reconcile", {
    p_request_id: requestId,
    p_status: status,
    p_provider_reference: providerRef ?? null,
    p_appointment_id: appointmentId ?? null,
    p_safe_error: safeError ?? null,
  });
  if (error) {
    throw new HttpError(503, "clinic_reconciliation_failed", "Falha ao reconciliar a consulta.");
  }
  return data;
}

Deno.serve(async (request) => {
  const preflight = handlePreflight(request);
  if (preflight) return preflight;

  try {
    requirePost(request);
    const user = await requireUser(request);
    const input = await readValidatedJson(request, requestSchema);
    const userClient = createUserClient(request);
    const service = createServiceClient();

    const { data: authorized, error: authorizedError } = await userClient.rpc(
      "eva_clinic_authorized_request",
      { p_request_id: input.request_id },
    );
    if (authorizedError) {
      throw new HttpError(403, "clinic_request_forbidden", "Solicitação clínica não autorizada.");
    }

    const snapshot = (authorized ?? {}) as AuthorizedRequest;
    const appointment = snapshot.request;
    const provider = snapshot.provider;
    const stopped = stoppedResponse(request, appointment);
    if (stopped) return stopped;
    if (
      !appointment?.id ||
      !appointment.requested_specialty ||
      !appointment.requested_date ||
      !appointment.requested_time
    ) {
      throw new HttpError(409, "clinic_request_incomplete", "Solicitação clínica incompleta.");
    }
    if (
      !provider?.enabled ||
      !provider.configured ||
      !provider.defaultAgentId ||
      !provider.baseUrl
    ) {
      throw new HttpError(
        409,
        "clinic_provider_not_ready",
        "ClinicProvider ainda não está pronto.",
      );
    }
    if (provider.providerKey !== "MOBIMEDICAL") {
      throw new HttpError(
        409,
        "clinic_provider_unsupported",
        "ClinicProvider não suportado neste runtime.",
      );
    }

    let startIso: string;
    try {
      startIso = clinicAppointmentStartIso(appointment.requested_date, appointment.requested_time);
    } catch {
      throw new HttpError(422, "invalid_appointment_time", "Data ou horário inválido ou ambíguo.");
    }

    const cfg = mobmedical.getMedicalConfigFromEnv(provider.baseUrl);

    // Availability is always rechecked immediately before any logical commit.
    const availableTimes = await mobmedical.listAvailableTimes(
      {
        specialty: appointment.requested_specialty,
        date: appointment.requested_date,
      },
      cfg,
    );
    const available = availableTimes.map(String).includes(String(appointment.requested_time));
    if (!available) {
      const reconciled = await reconcile(
        service,
        appointment.id,
        "REJECTED",
        null,
        null,
        "slot_unavailable",
      );
      const stopped = stoppedResponse(request, reconciled?.request);
      if (stopped) return stopped;
      return jsonResponse(request, 200, {
        ok: false,
        status: "REJECTED",
        reason: "slot_unavailable",
        externalEffects: false,
      });
    }

    // A requested doctor is re-derived from the provider's current slot catalog.
    // This happens before reconciliation/claim, so an invalid selection cannot mutate the request.
    let selectedDoctor: { doctor_id: string | number; is_real_doctor: boolean } | undefined;
    if (appointment.requested_doctor) {
      try {
        const doctors = await mobmedical.listDoctors(
          {
            specialty: appointment.requested_specialty,
            date: appointment.requested_date,
            time: appointment.requested_time,
          },
          cfg,
        );
        selectedDoctor = resolveClinicDoctorSelection(appointment.requested_doctor, doctors);
      } catch (error) {
        if (error instanceof ClinicDoctorSelectionError) {
          throw new HttpError(
            409,
            "clinic_selected_doctor_unavailable",
            "O médico selecionado não está disponível para este horário.",
          );
        }
        throw error;
      }
    }

    const availability = await reconcile(service, appointment.id, "AVAILABILITY_CONFIRMED");
    const advanced = stoppedResponse(request, availability?.request);
    if (advanced) return advanced;
    if (availability?.request?.status !== "AVAILABILITY_CONFIRMED") {
      throw new HttpError(409, "clinic_request_not_ready", "Solicitação clínica não está pronta.");
    }

    // Nome legível da especialidade (fonte única, cache curto). Falha aqui
    // não bloqueia a consulta: o id continua salvo.
    let specialtyName = String(appointment.requested_specialty);
    let specialtyResolved = false;
    try {
      specialtyName = specialtyLabel(
        await liveSpecialtiesCache.get(cfg.base, () => mobmedical.listSpecialties(cfg)),
        appointment.requested_specialty,
      );
      specialtyResolved = specialtyName !== String(appointment.requested_specialty);
    } catch {
      // mantém o id
    }

    // Consulta paga (flag eva.clinic_paid_consultation, desligada): o nome conferido aqui
    // na LSX define o preço no banco, e a confirmação só segue com o PIX pago. Sem o nome
    // conferido, nada é gravado (o id nunca vira preço).
    const { data: gate, error: gateError } = await service.rpc(
      "eva_clinic_paid_consultation_gate",
      { p_request_id: appointment.id, p_specialty_name: specialtyResolved ? specialtyName : null },
    );
    const payment = gate as { required?: unknown; paid?: unknown } | null;
    if (gateError || typeof payment?.required !== "boolean") {
      throw new HttpError(503, "clinic_payment_gate_unavailable", "Tente de novo em instantes.");
    }
    const paymentPending = payment.required === true && payment.paid !== true;

    if (input.action === "recheck" || provider.effectMode !== "ACTIVE") {
      return jsonResponse(request, 200, {
        ok: true,
        status: "AVAILABILITY_CONFIRMED",
        effectMode: provider.effectMode,
        realCommitAllowed: false,
        paymentRequired: payment.required === true,
        paid: payment.paid === true,
        externalEffects: false,
      });
    }

    if (paymentPending) {
      throw new HttpError(409, "clinic_payment_required", "Pague a consulta para confirmar.");
    }

    if (Deno.env.get("EVA_CLINIC_REAL_EFFECTS")?.trim() !== "1") {
      throw new HttpError(
        409,
        "clinic_real_effect_gate_off",
        "O gate global de efeito clínico real está desligado.",
      );
    }
    const { data: patientDocument, error: patientDocumentError } = await service.rpc(
      "eva_clinic_patient_document",
      {
        p_actor_user_id: user.id,
        p_request_id: appointment.id,
      },
    );
    const patientCpf = (patientDocument as { patientCpf?: unknown } | null)?.patientCpf;
    if (patientDocumentError || typeof patientCpf !== "string" || !CPF_RE.test(patientCpf)) {
      throw new HttpError(
        409,
        "clinic_identity_not_ready",
        "Identidade clínica ainda não está pronta.",
      );
    }

    const { data: claim, error: claimError } = await service.rpc("eva_clinic_provider_claim", {
      p_request_id: appointment.id,
    });
    if (claimError)
      throw new HttpError(503, "clinic_claim_failed", "Falha ao reservar a confirmação.");
    if (claim?.outcome !== "CLAIMED" || typeof claim.attemptId !== "string" || !claim.attemptId) {
      const stopped = stoppedResponse(request, claim?.request);
      if (stopped) return stopped;
      throw new HttpError(409, "clinic_request_not_ready", "Solicitação clínica não está pronta.");
    }

    let providerReturned = false;
    let externalReference: string | null = null;
    let localAppointmentId: string | null = null;
    try {
      // CPF is resolved only by the canonical server binding. CPF is used only in memory for this request.
      const created = await mobmedical.createConsultation(
        {
          patient_cpf: patientCpf,
          specialty_id: appointment.requested_specialty,
          date: appointment.requested_date,
          time: appointment.requested_time,
          ...(selectedDoctor ?? {}),
        },
        cfg,
      );
      providerReturned = true;
      externalReference = providerReference(created);
      if (created.success === false) {
        throw new HttpError(
          502,
          "clinic_provider_outcome_inconclusive",
          "Resultado clínico inconclusivo.",
        );
      }
      if (!externalReference) {
        throw new HttpError(
          502,
          "clinic_provider_reference_missing",
          "Confirmação clínica sem referência.",
        );
      }

      const { data: appointmentRow, error: insertError } = await service
        .from("appointments")
        .insert({
          user_id: user.id,
          agent_id: provider.defaultAgentId,
          contact_number: `CLIENT:${appointment.beneficiary_client_id ?? "UNKNOWN"}`,
          contact_name: null,
          start_time: startIso,
          clinic_name: "MobiMedical",
          specialty_name: specialtyName,
          external_id: externalReference,
          status: "confirmed",
        })
        .select("id")
        .single();
      if (insertError || !appointmentRow?.id) {
        // Provider may have accepted the consultation. Never blind-retry this ambiguity.
        throw new HttpError(503, "clinic_local_persistence_unknown", "Confirmação local pendente.");
      }

      localAppointmentId = appointmentRow.id;
      await complete(
        service,
        appointment.id,
        claim.attemptId,
        "CONFIRMED",
        externalReference,
        localAppointmentId,
      );
      return jsonResponse(request, 200, {
        ok: true,
        status: "CONFIRMED",
        appointmentId: appointmentRow.id,
        externalEffects: true,
      });
    } catch (error) {
      const knownReject =
        !providerReturned &&
        error instanceof mobmedical.MobMedicalError &&
        error.status >= 400 &&
        error.status < 500;
      const status = knownReject ? "REJECTED" : "UNKNOWN";
      let reconciliationPending = false;
      try {
        await complete(
          service,
          appointment.id,
          claim.attemptId,
          status,
          externalReference,
          localAppointmentId,
          knownReject ? `provider_rejected_${error.status}` : "provider_outcome_unknown",
        );
      } catch {
        // The durable claim remains closed even if the outcome cannot be saved.
        reconciliationPending = true;
      }
      logEvent("eva_clinic_appointment_provider_outcome", {
        request_id: appointment.id,
        status,
        error_type: error instanceof Error ? error.name : typeof error,
      });
      return jsonResponse(request, knownReject ? 409 : 202, {
        ok: false,
        status,
        blindRetryAllowed: false,
        reconciliationPending,
        externalEffects: status === "UNKNOWN",
      });
    }
  } catch (error) {
    logEvent("eva_clinic_appointment_failed", {
      error_type: error instanceof Error ? error.name : typeof error,
    });
    return errorResponse(request, error);
  }
});
