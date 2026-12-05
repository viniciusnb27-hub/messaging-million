import { sendText, type WhatsAppDevice } from "../_shared/whatsappProvider.ts";
import {
  createServiceClient,
  getDeviceCredentials,
  HttpError,
  requireInternalOrServiceRoleRequest,
} from "../_shared/request-security.ts";
import { keyedDigest, readJson, validUuid } from "../_shared/patient-self-registration.ts";
import { failureLogger, failureReason, prefixedReason } from "../_shared/failure-log.ts";
import { patientOtpDigest } from "../_shared/patient-otp-digest.ts";

const fail = failureLogger("eva-patient-first-access-otp-worker");
type OtpFlow = "first_access" | "recovery" | "self_registration";
/** Every OTP that is not delivered says why (never the OTP, phone or CPF). */
function otpNotDelivered<T extends "skipped" | "failed" | "unknown">(
  outcome: T,
  flow: OtpFlow,
  reason: string,
): T {
  fail(`patient_otp_delivery_${outcome}`, reason, { context: { flow } });
  return outcome;
}

function otp(): string {
  // Rejection sampling keeps every six-digit value equally likely.
  const max = Math.floor(0xffffffff / 1_000_000) * 1_000_000;
  const values = new Uint32Array(1);
  do crypto.getRandomValues(values);
  while (values[0] >= max);
  return String(values[0] % 1_000_000).padStart(6, "0");
}

function safeBody(request: Request): Response {
  return new Response(JSON.stringify({ ok: true }), {
    status: 202,
    headers: { "Content-Type": "application/json", "Cache-Control": "no-store" },
  });
}

async function deliverOne(
  service: ReturnType<typeof createServiceClient>,
  candidate: Record<string, unknown>,
) {
  const plain = otp();
  const handoffId = String(candidate.handoffId ?? candidate.recoveryId);
  const recovery = candidate.purpose === "PASSWORD_RECOVERY";
  // HMAC with a pepper outside the database, bound to this challenge.
  const otpDigest = await patientOtpDigest(handoffId, plain);
  if (!otpDigest)
    return otpNotDelivered("skipped", recovery ? "recovery" : "first_access", "otp_pepper_missing");
  const { data: issued, error: issueError } = await service.rpc(
    recovery ? "eva_patient_password_recovery_issue" : "eva_patient_first_access_otp_issue",
    {
      ...(recovery ? { p_recovery_id: handoffId } : { p_handoff_id: handoffId }),
      p_otp_sha256: otpDigest,
    },
  );
  if (
    issueError ||
    issued?.outcome !== "PENDING_DELIVERY" ||
    issued.replayed === true ||
    !(issued.otpId || issued.recoveryId)
  )
    return otpNotDelivered(
      "skipped",
      recovery ? "recovery" : "first_access",
      issueError
        ? prefixedReason("issue_error", issueError)
        : issued?.replayed === true
          ? "issue_replayed"
          : `issue_${failureReason(issued?.outcome, "invalid")}`,
    );

  const credentials = await getDeviceCredentials(service, String(candidate.deviceId));
  if (!credentials.instance_token && String(candidate.provider) === "uazapi")
    return otpNotDelivered(
      "skipped",
      recovery ? "recovery" : "first_access",
      "device_instance_token_missing",
    );
  const device: WhatsAppDevice & { id: string } = {
    id: String(candidate.deviceId),
    provider: String(candidate.provider),
    api_url: credentials.api_url ?? String(candidate.apiUrl ?? ""),
    instance_name: String(candidate.instanceName),
    api_token: credentials.api_token,
    instance_token: credentials.instance_token,
    admin_token: credentials.admin_token,
  };
  const outboxPayload = {
    conversation_id: null,
    device_id: device.id,
    source: "clinic_first_access_otp",
    idempotency_key: `${recovery ? "patient-password-recovery" : "patient-first-access-otp"}:${issued.otpId ?? issued.recoveryId}:${String(issued.deliveryGeneration ?? candidate.deliveryGeneration ?? 1)}`,
    content: recovery ? "Código de recuperação de acesso" : "Código de primeiro acesso",
    status: "pending",
  };
  const { data: outbox, error: outboxError } = await service
    .from("message_delivery_outbox")
    .insert(outboxPayload)
    .select("id")
    .single();
  if (outboxError || !outbox?.id) {
    await service.rpc(
      recovery
        ? "eva_patient_password_recovery_delivery_failed"
        : "eva_patient_first_access_otp_delivery_failed",
      recovery ? { p_recovery_id: handoffId } : { p_otp_id: issued.otpId },
    );
    return otpNotDelivered(
      "failed",
      recovery ? "recovery" : "first_access",
      prefixedReason("outbox_insert_error", outboxError),
    );
  }
  const { data: recorded, error: recordError } = await service.rpc(
    recovery
      ? "eva_patient_password_recovery_delivery_record"
      : "eva_patient_first_access_otp_delivery_record",
    recovery
      ? { p_recovery_id: handoffId, p_outbox_id: outbox.id }
      : { p_otp_id: issued.otpId, p_outbox_id: outbox.id },
  );
  if (recordError || recorded !== true) {
    await service.rpc(
      recovery
        ? "eva_patient_password_recovery_delivery_failed"
        : "eva_patient_first_access_otp_delivery_failed",
      recovery ? { p_recovery_id: handoffId } : { p_otp_id: issued.otpId },
    );
    return otpNotDelivered(
      "failed",
      recovery ? "recovery" : "first_access",
      recordError
        ? prefixedReason("delivery_record_error", recordError)
        : "delivery_record_refused",
    );
  }
  await service
    .from("message_delivery_outbox")
    .update({ status: "sending", attempt_count: 1, last_attempt_at: new Date().toISOString() })
    .eq("id", outbox.id);
  try {
    const result = await sendText(
      device,
      String(candidate.phone),
      `Seu código de ${recovery ? "recuperação de acesso" : "primeiro acesso"} é ${plain}. Ele expira em 10 minutos.`,
    );
    const sentAt = new Date().toISOString();
    const { error: receiptError } = await service
      .from("message_delivery_outbox")
      .update({
        status: "sent",
        provider_message_id: result.messageId ?? null,
        sent_at: sentAt,
        updated_at: sentAt,
      })
      .eq("id", outbox.id);
    if (receiptError) {
      // The provider may have accepted the OTP, so never expire/reissue it.
      // Preserve an explicit reconciliation state instead of claiming delivery.
      await service
        .from("message_delivery_outbox")
        .update({ status: "delivery_unknown", updated_at: new Date().toISOString() })
        .eq("id", outbox.id);
      return otpNotDelivered(
        "unknown",
        recovery ? "recovery" : "first_access",
        prefixedReason("receipt_error", receiptError),
      );
    }
    return "delivered";
  } catch (error) {
    await service
      .from("message_delivery_outbox")
      .update({
        status: "failed",
        provider_category: "unknown",
        provider_code: "otp_delivery_failed",
        last_error: "O provedor rejeitou a mensagem.",
        updated_at: new Date().toISOString(),
      })
      .eq("id", outbox.id);
    await service.rpc(
      recovery
        ? "eva_patient_password_recovery_delivery_failed"
        : "eva_patient_first_access_otp_delivery_failed",
      recovery ? { p_recovery_id: handoffId } : { p_otp_id: issued.otpId },
    );
    return otpNotDelivered(
      "failed",
      recovery ? "recovery" : "first_access",
      prefixedReason("whatsapp_send", error),
    );
  }
}

async function deliverSelfRegistrationOne(
  service: ReturnType<typeof createServiceClient>,
  candidate: Record<string, unknown>,
  identitySecret: string,
) {
  const challengeId = String(candidate.challenge_id ?? "");
  const deviceId = String(candidate.device_id ?? "");
  const phone = String(candidate.phone ?? "");
  const candidateGeneration = Number(candidate.delivery_generation ?? 0);
  if (
    candidate.reconcile_delivered === true &&
    validUuid(challengeId) &&
    validUuid(candidate.outbox_id)
  ) {
    const { data, error } = await service.rpc("eva_patient_self_registration_otp_delivered", {
      p_challenge_id: challengeId,
      p_outbox_id: candidate.outbox_id,
    });
    return !error && data?.outcome === "READY"
      ? "delivered"
      : otpNotDelivered(
          "unknown",
          "self_registration",
          error
            ? prefixedReason("reconcile_error", error)
            : `reconcile_${failureReason(data?.outcome, "invalid")}`,
        );
  }
  if (
    !/^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$/i.test(challengeId) ||
    !/^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$/i.test(deviceId) ||
    !/^\d{10,15}$/.test(phone) ||
    !Number.isInteger(candidateGeneration) ||
    candidateGeneration < 0 ||
    candidateGeneration >= 3 ||
    String(candidate.provider ?? "").toLowerCase() !== "uazapi"
  )
    return otpNotDelivered(
      "skipped",
      "self_registration",
      String(candidate.provider ?? "").toLowerCase() !== "uazapi"
        ? "provider_not_uazapi"
        : candidateGeneration >= 3
          ? "generation_exhausted"
          : "candidate_invalid",
    );

  const plain = otp();
  const { data: issued, error: issueError } = await service.rpc(
    candidate.recover_pending === true
      ? "eva_patient_self_registration_otp_recover_pending"
      : "eva_patient_self_registration_otp_issue",
    {
      p_challenge_id: challengeId,
      p_otp_sha256: await keyedDigest(identitySecret, "otp", `${challengeId}:${plain}`),
    },
  );
  const generation = Number(issued?.delivery_generation);
  const idempotencyKey = issued?.idempotency_key;
  if (
    issueError ||
    issued?.outcome !== "READY" ||
    !Number.isInteger(generation) ||
    generation < 1 ||
    generation > 3 ||
    typeof idempotencyKey !== "string" ||
    idempotencyKey !== `patient-self-registration:${challengeId}:${generation}`
  )
    return otpNotDelivered(
      "skipped",
      "self_registration",
      issueError
        ? prefixedReason("issue_error", issueError)
        : `issue_${failureReason(issued?.outcome, "invalid")}`,
    );

  let credentials: Awaited<ReturnType<typeof getDeviceCredentials>>;
  try {
    credentials = await getDeviceCredentials(service, deviceId);
  } catch (credentialError) {
    await service.rpc("eva_patient_self_registration_otp_delivery_failed", {
      p_challenge_id: challengeId,
    });
    return otpNotDelivered(
      "failed",
      "self_registration",
      prefixedReason("device_credentials", credentialError),
    );
  }
  if (
    !credentials.instance_token ||
    !String(candidate.instance_name ?? candidate.instanceName ?? "").trim()
  ) {
    await service.rpc("eva_patient_self_registration_otp_delivery_failed", {
      p_challenge_id: challengeId,
    });
    return otpNotDelivered(
      "failed",
      "self_registration",
      !credentials.instance_token
        ? "device_instance_token_missing"
        : "device_instance_name_missing",
    );
  }
  const device: WhatsAppDevice & { id: string } = {
    id: deviceId,
    provider: "uazapi",
    api_url: credentials.api_url ?? String(candidate.api_url ?? candidate.apiUrl ?? ""),
    instance_name: String(candidate.instance_name ?? candidate.instanceName ?? ""),
    api_token: credentials.api_token,
    instance_token: credentials.instance_token,
    admin_token: credentials.admin_token,
  };
  let outboxId =
    typeof issued.outbox_id === "string"
      ? issued.outbox_id
      : typeof candidate.outbox_id === "string"
        ? candidate.outbox_id
        : null;
  if (!outboxId) {
    const { data: inserted, error: insertError } = await service
      .from("message_delivery_outbox")
      .insert({
        conversation_id: null,
        device_id: deviceId,
        source: "clinic_self_registration_otp",
        idempotency_key: idempotencyKey,
        content: "Código de cadastro do Portal MobiMedical",
        status: "pending",
      })
      .select("id,status")
      .single();
    let reusable = inserted;
    if (insertError || !inserted?.id) {
      const { data: existingOutbox, error: lookupError } = await service
        .from("message_delivery_outbox")
        .select("id,status")
        .eq("idempotency_key", idempotencyKey)
        .maybeSingle();
      if (!lookupError && existingOutbox?.id && existingOutbox.status === "pending") {
        reusable = existingOutbox;
      } else if (lookupError || existingOutbox) {
        // A non-pending or unreadable idempotency row may already represent a
        // provider attempt; keep the challenge for reconciliation, never resend.
        return otpNotDelivered(
          "unknown",
          "self_registration",
          lookupError ? prefixedReason("outbox_lookup_error", lookupError) : "outbox_not_pending",
        );
      } else {
        await service.rpc("eva_patient_self_registration_otp_delivery_failed", {
          p_challenge_id: challengeId,
        });
        return otpNotDelivered(
          "failed",
          "self_registration",
          prefixedReason("outbox_insert_error", insertError),
        );
      }
    }
    if (!reusable?.id || reusable.status !== "pending")
      return otpNotDelivered("unknown", "self_registration", "outbox_not_pending");
    outboxId = String(reusable.id);
  }

  const { data: claimed, error: claimError } = await service.rpc(
    "eva_patient_self_registration_otp_claim_outbox",
    { p_challenge_id: challengeId, p_outbox_id: outboxId },
  );
  if (claimError || claimed?.outcome !== "READY")
    return otpNotDelivered(
      "skipped",
      "self_registration",
      claimError
        ? prefixedReason("outbox_claim_error", claimError)
        : `outbox_claim_${failureReason(claimed?.outcome, "invalid")}`,
    );

  const attemptAt = new Date().toISOString();
  const { data: sending, error: sendingError } = await service
    .from("message_delivery_outbox")
    .update({ status: "sending", attempt_count: 1, last_attempt_at: attemptAt })
    .eq("id", outboxId)
    .eq("status", "pending")
    .select("id")
    .maybeSingle();
  if (sendingError || sending?.id !== outboxId) {
    await service
      .from("message_delivery_outbox")
      .update({ status: "delivery_unknown", updated_at: new Date().toISOString() })
      .eq("id", outboxId)
      .eq("status", "pending");
    return otpNotDelivered(
      "unknown",
      "self_registration",
      sendingError ? prefixedReason("outbox_sending_error", sendingError) : "outbox_sending_lost",
    );
  }
  try {
    const sent = await sendText(
      device,
      phone,
      `Seu código para criar o acesso ao Portal MobiMedical é ${plain}. Ele expira em 10 minutos.`,
    );
    if (!sent.messageId || sent.outcome !== "confirmed") {
      await service
        .from("message_delivery_outbox")
        .update({ status: "delivery_unknown", updated_at: new Date().toISOString() })
        .eq("id", outboxId)
        .eq("status", "sending");
      return otpNotDelivered("unknown", "self_registration", "provider_unconfirmed");
    }
    const sentAt = new Date().toISOString();
    const { data: receipt, error: receiptError } = await service
      .from("message_delivery_outbox")
      .update({
        status: "sent",
        provider_message_id: sent.messageId ?? null,
        sent_at: sentAt,
        updated_at: sentAt,
      })
      .eq("id", outboxId)
      .eq("status", "sending")
      .select("id")
      .maybeSingle();
    if (receiptError || receipt?.id !== outboxId) {
      await service
        .from("message_delivery_outbox")
        .update({ status: "delivery_unknown", updated_at: new Date().toISOString() })
        .eq("id", outboxId)
        .eq("status", "sending");
      return otpNotDelivered(
        "unknown",
        "self_registration",
        receiptError ? prefixedReason("receipt_error", receiptError) : "receipt_lost",
      );
    }
    const { data: delivered, error: deliveredError } = await service.rpc(
      "eva_patient_self_registration_otp_delivered",
      { p_challenge_id: challengeId, p_outbox_id: outboxId },
    );
    if (deliveredError || delivered?.outcome !== "READY")
      return otpNotDelivered(
        "unknown",
        "self_registration",
        deliveredError
          ? prefixedReason("delivered_error", deliveredError)
          : `delivered_${failureReason(delivered?.outcome, "invalid")}`,
      );
    return "delivered";
  } catch (error) {
    const providerOutcome =
      error && typeof error === "object" && "outcome" in error
        ? (error as { outcome?: unknown }).outcome
        : null;
    const providerConfirmedRejection = providerOutcome === "rejected";
    await service
      .from("message_delivery_outbox")
      .update({
        status: providerConfirmedRejection ? "failed" : "delivery_unknown",
        provider_category: "unknown",
        provider_code: providerConfirmedRejection
          ? "otp_provider_rejected"
          : "otp_delivery_unknown",
        last_error: providerConfirmedRejection
          ? "O provedor recusou a mensagem."
          : "O resultado do envio não pôde ser confirmado.",
        updated_at: new Date().toISOString(),
      })
      .eq("id", outboxId)
      .eq("status", "sending");
    // Once the HTTP request has started, even a rejection response is not
    // enough to safely rotate the OTP: provider behavior must be reconciled.
    return otpNotDelivered(
      providerConfirmedRejection ? "failed" : "unknown",
      "self_registration",
      prefixedReason(
        providerConfirmedRejection ? "whatsapp_rejected" : "whatsapp_send_unknown",
        error,
      ),
    );
  }
}

Deno.serve(async (request) => {
  try {
    await requireInternalOrServiceRoleRequest(request);
    if (request.method !== "POST")
      throw new HttpError(405, "method_not_allowed", "Método não permitido.");
    let input: unknown;
    try {
      input = request.body ? await readJson(request, 512) : {};
    } catch {
      throw new HttpError(400, "invalid_worker_payload", "Payload inválido.");
    }
    if (!input || typeof input !== "object" || Array.isArray(input))
      throw new HttpError(400, "invalid_worker_payload", "Payload inválido.");
    const payload = input as Record<string, unknown>;
    const targetRequested = Object.keys(payload).length > 0;
    if (
      targetRequested &&
      (Object.keys(payload).length !== 2 ||
        payload.purpose !== "PATIENT_SELF_REGISTRATION" ||
        !validUuid(payload.challenge_id))
    )
      throw new HttpError(400, "invalid_worker_payload", "Payload inválido.");
    const targetChallengeId = targetRequested ? String(payload.challenge_id).toLowerCase() : null;
    const legacyOtpEnabled =
      !targetRequested && Deno.env.get("EVA_PATIENT_FIRST_ACCESS_OTP_DELIVERY_ENABLED") === "true";
    const selfRegistrationEnabled =
      Deno.env.get("EVA_PATIENT_SELF_REGISTRATION_ENABLED") === "true" &&
      Deno.env.get("EVA_PATIENT_SELF_REGISTRATION_OTP_DELIVERY_ENABLED") === "true";
    const selfRegistrationIdentitySecret =
      Deno.env.get("EVA_PATIENT_SELF_REGISTRATION_IDENTITY_HMAC_SECRET")?.trim() ?? "";
    if (selfRegistrationEnabled && selfRegistrationIdentitySecret.length < 32)
      throw new HttpError(503, "self_registration_otp_key_unavailable", "Serviço indisponível.");
    if (!legacyOtpEnabled && !selfRegistrationEnabled) return safeBody(request);
    const service = createServiceClient();
    let delivered = 0;
    if (legacyOtpEnabled) {
      const { data: candidates, error } = await service.rpc(
        "eva_patient_first_access_otp_candidates",
        { p_limit: 10 },
      );
      if (error) throw new HttpError(503, "candidate_lookup_unavailable", "Serviço indisponível.");
      const { data: recoveryCandidates, error: recoveryError } = await service.rpc(
        "eva_patient_password_recovery_candidates",
        { p_limit: 10 },
      );
      if (recoveryError)
        throw new HttpError(503, "recovery_candidate_lookup_unavailable", "Serviço indisponível.");
      for (const candidate of [
        ...(Array.isArray(candidates) ? candidates : []),
        ...(Array.isArray(recoveryCandidates) ? recoveryCandidates : []),
      ]) {
        if ((await deliverOne(service, candidate)) === "delivered") delivered += 1;
      }
    }
    if (selfRegistrationEnabled) {
      const { data: candidates, error } = await service.rpc(
        "eva_patient_self_registration_otp_candidates",
        { p_limit: targetRequested ? 50 : 10 },
      );
      if (error)
        throw new HttpError(
          503,
          "self_registration_candidate_lookup_unavailable",
          "Serviço indisponível.",
        );
      const available = Array.isArray(candidates) ? candidates : [];
      // The existing RPC caps the ordered batch at 50. A target outside that
      // batch stays queued for the scheduler; never send another person's OTP
      // or run the legacy first-access/recovery paths for a targeted wakeup.
      const selected = targetChallengeId
        ? available.filter((candidate) => candidate?.challenge_id === targetChallengeId).slice(0, 1)
        : available;
      for (const candidate of selected) {
        if (
          (await deliverSelfRegistrationOne(service, candidate, selfRegistrationIdentitySecret)) ===
          "delivered"
        )
          delivered += 1;
      }
    }
    return new Response(JSON.stringify({ ok: true, delivered }), {
      status: 200,
      headers: { "Content-Type": "application/json", "Cache-Control": "no-store" },
    });
  } catch (error) {
    // Do not disguise an invalid internal credential or an unavailable worker
    // as a successful no-op: callers need a retryable failure receipt.
    const status = error instanceof HttpError && error.status < 500 ? error.status : 503;
    fail(
      "patient_otp_worker_failed",
      error instanceof HttpError ? error.code : prefixedReason("exception", error),
      { status },
    );
    return new Response(JSON.stringify({ ok: false }), {
      status,
      headers: { "Content-Type": "application/json", "Cache-Control": "no-store" },
    });
  }
});
