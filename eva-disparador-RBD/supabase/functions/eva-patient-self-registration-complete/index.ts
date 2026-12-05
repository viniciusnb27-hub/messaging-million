import {
  createServiceClient,
  requireInternalOrServiceRoleRequest,
} from "../_shared/request-security.ts";
import {
  recordRegistrationAttempt,
  requireNativePatientRegistration,
  validNativeLease,
  validRegistrationDigest,
  validRegistrationUuid,
  validUnlockUntil,
} from "../_shared/patient-native-registration.ts";
import {
  hasAllowedOrigin,
  identityRejection,
  json,
  keyedDigest,
  logRegistrationDecoy,
  normalizeIdentity,
  preflight,
  readJson,
  reasonCode,
  safePassword,
  sha256,
  validSignedChallenge,
  validUuid,
} from "../_shared/patient-self-registration.ts";

const enabled = () => Deno.env.get("EVA_PATIENT_SELF_REGISTRATION_ENABLED") === "true";
const neutral = (request: Request, reason?: string) => {
  // The neutral 202 never says why; the function log does, without request data.
  if (reason) {
    logRegistrationDecoy("complete", reason);
    recordRegistrationAttempt("complete", reason);
  }
  return json(request, 202, { accepted: true });
};
const success = (request: Request) => json(request, 200, { completed: true });

async function completeNativeRegistration(
  request: Request,
  body: Record<string, unknown>,
): Promise<Response> {
  const identity = normalizeIdentity(body);
  const challengeSecret =
    Deno.env.get("EVA_PATIENT_SELF_REGISTRATION_CHALLENGE_SECRET")?.trim() ?? "";
  const identitySecret =
    Deno.env.get("EVA_PATIENT_SELF_REGISTRATION_IDENTITY_HMAC_SECRET")?.trim() ?? "";
  const challengeId = await validSignedChallenge(body.challenge, challengeSecret);
  const previousDeviceHash = body.previousDeviceHash;
  const ciphertext = body.ciphertext;
  if (
    !enabled() ||
    !identity ||
    !challengeId ||
    challengeSecret.length < 32 ||
    identitySecret.length < 32 ||
    !validRegistrationDigest(body.registrationTokenHash) ||
    !validRegistrationDigest(body.browserHash) ||
    !validNativeLease(body.lease) ||
    !validRegistrationUuid(body.userId) ||
    !validRegistrationUuid(body.nativeSessionId) ||
    !validRegistrationDigest(body.deviceHash) ||
    typeof previousDeviceHash !== "string" ||
    (previousDeviceHash !== "" && !validRegistrationDigest(previousDeviceHash)) ||
    !validRegistrationDigest(body.proofHash) ||
    typeof ciphertext !== "string" ||
    ciphertext.length < 1 ||
    ciphertext.length > 12_000 ||
    Object.keys(body).some(
      (key) =>
        ![
          "fullName",
          "cpf",
          "phone",
          "consentVersion",
          "challenge",
          "registrationTokenHash",
          "browserHash",
          "lease",
          "userId",
          "nativeSessionId",
          "deviceHash",
          "previousDeviceHash",
          "proofHash",
          "ciphertext",
        ].includes(key),
    )
  )
    return neutral(
      request,
      !enabled()
        ? "disabled"
        : challengeSecret.length < 32 || identitySecret.length < 32
          ? "secret_config"
          : !identity
            ? (identityRejection(body) ?? "identity")
            : !challengeId
              ? "challenge_invalid"
              : "native_fields",
    );

  const [challengeSha256, cpfKeyHash, phoneKeyHash] = await Promise.all([
    sha256(body.challenge as string),
    keyedDigest(identitySecret, "cpf", identity.cpf),
    keyedDigest(identitySecret, "phone", identity.phone),
  ]);
  const service = createServiceClient();
  // No patient account is born without a confirmed phone (owner's rule): the
  // Auth user must already hold this exact number, confirmed by the OTP.
  const { data: native, error: nativeError } = await service.auth.admin.getUserById(
    body.userId as string,
  );
  const nativePhone = (native?.user?.phone ?? "").replace(/\D/g, "");
  if (
    nativeError ||
    !native?.user?.phone_confirmed_at ||
    (nativePhone !== identity.phone && nativePhone !== `55${identity.phone}`)
  )
    return neutral(request, "phone_unconfirmed");
  const { data: result, error } = await service.rpc("eva_patient_auth_command", {
    p_action: "registration_complete",
    p_payload: {
      challenge_id: challengeId,
      challenge_sha256: challengeSha256,
      token_hash: body.registrationTokenHash,
      browser_hash: body.browserHash,
      lease: body.lease,
      user_id: body.userId,
      native_session_id: body.nativeSessionId,
      device_hash: body.deviceHash,
      previous_device_hash: previousDeviceHash,
      proof_hash: body.proofHash,
      ciphertext,
      cpf_digits: identity.cpf,
      cpf_key_hash: cpfKeyHash,
      phone_key_hash: phoneKeyHash,
    },
  });
  // The phone was just verified, but the CPF already has an EVA identity
  // (20261019180000): nothing was bound. Say so instead of a neutral failure
  // that the patient would retry forever.
  if (!error && result?.completed === false && result?.reason === "CPF_IN_USE")
    return json(request, 200, { completed: false, reason: "cpf_in_use" });
  if (error || result?.completed !== true || !validUnlockUntil(result?.unlocked_until))
    return neutral(
      request,
      error
        ? reasonCode("complete_error", error.code)
        : reasonCode("complete_refused", result?.reason),
    );
  return json(request, 200, {
    completed: true,
    unlocked_until: result.unlocked_until,
  });
}

Deno.serve(async (request) => {
  const options = preflight(request);
  if (options) return options;
  if (request.method !== "POST") return neutral(request, "method_not_allowed");
  if (!hasAllowedOrigin(request)) return neutral(request, "origin_denied");

  try {
    const nativeRegistration = await requireNativePatientRegistration(request);
    const parsed = await readJson(request, nativeRegistration ? 16_384 : 4_096);
    const body = parsed && typeof parsed === "object" ? (parsed as Record<string, unknown>) : {};
    if (nativeRegistration) return await completeNativeRegistration(request, body);
    const passwordless = request.headers.get("x-eva-patient-passwordless") === "true";
    if (passwordless) {
      if (Deno.env.get("EVA_PATIENT_AUTH_ENABLED") !== "true")
        return neutral(request, "legacy_passwordless_disabled");
      await requireInternalOrServiceRoleRequest(request);
    }
    const identity = normalizeIdentity(body);
    const challengeSecret =
      Deno.env.get("EVA_PATIENT_SELF_REGISTRATION_CHALLENGE_SECRET")?.trim() ?? "";
    const identitySecret =
      Deno.env.get("EVA_PATIENT_SELF_REGISTRATION_IDENTITY_HMAC_SECRET")?.trim() ?? "";
    if (
      !enabled() ||
      !identity ||
      challengeSecret.length < 32 ||
      identitySecret.length < 32 ||
      Object.keys(body).some(
        (key) =>
          !["challenge", "otp", "password", "fullName", "cpf", "phone", "consentVersion"].includes(
            key,
          ),
      ) ||
      typeof body.otp !== "string" ||
      !/^\d{6}$/.test(body.otp) ||
      (passwordless
        ? body.password !== undefined
        : !safePassword(body.password, identity.cpf, identity.phone))
    )
      return neutral(
        request,
        !enabled()
          ? "legacy_disabled"
          : challengeSecret.length < 32 || identitySecret.length < 32
            ? "legacy_secret_config"
            : !identity
              ? `legacy_${identityRejection(body) ?? "identity"}`
              : typeof body.otp !== "string" || !/^\d{6}$/.test(body.otp)
                ? "legacy_otp_format"
                : "legacy_request",
      );

    const challengeId = await validSignedChallenge(body.challenge, challengeSecret);
    if (!challengeId) return neutral(request, "legacy_challenge_invalid");
    const service = createServiceClient();
    const [challengeSha256, otpKeyHash, cpfKeyHash, phoneKeyHash] = await Promise.all([
      sha256(body.challenge as string),
      keyedDigest(identitySecret, "otp", `${challengeId}:${body.otp}`),
      keyedDigest(identitySecret, "cpf", identity.cpf),
      keyedDigest(identitySecret, "phone", identity.phone),
    ]);
    const { data: verified, error: verifyError } = await service.rpc(
      "eva_patient_self_registration_verify",
      {
        p_challenge_id: challengeId,
        p_challenge_sha256: challengeSha256,
        p_otp_sha256: otpKeyHash,
        p_cpf_key_hash: cpfKeyHash,
        p_phone_key_hash: phoneKeyHash,
      },
    );
    if (verifyError || !verified)
      return neutral(
        request,
        verifyError ? reasonCode("legacy_verify_error", verifyError.code) : "legacy_verify_empty",
      );
    if (verified.outcome === "COMPLETED") {
      const { data: replay, error: replayError } = await service.rpc(
        "eva_patient_self_registration_find_auth_user",
        {
          p_challenge_id: challengeId,
          p_phone_key_hash: phoneKeyHash,
          p_cpf_digits: identity.cpf,
          p_cpf_key_hash: cpfKeyHash,
        },
      );
      return !replayError &&
        replay?.outcome === "COMPLETED" &&
        replay.user_id === verified.user_id &&
        validUuid(replay.user_id)
        ? success(request)
        : neutral(
            request,
            replayError
              ? reasonCode("legacy_replay_error", replayError.code)
              : "legacy_replay_mismatch",
          );
    }
    if (verified.outcome !== "READY")
      return neutral(request, reasonCode("legacy_verify", verified.outcome));

    const findExisting = () =>
      service.rpc("eva_patient_self_registration_find_auth_user", {
        p_challenge_id: challengeId,
        p_phone_key_hash: phoneKeyHash,
        p_cpf_digits: identity.cpf,
        p_cpf_key_hash: cpfKeyHash,
      });
    const { data: existing, error: existingError } = await findExisting();
    if (existingError || !existing)
      return neutral(
        request,
        existingError ? reasonCode("legacy_find_error", existingError.code) : "legacy_find_empty",
      );
    const canonicalName =
      typeof existing.full_name === "string" ? existing.full_name.trim().replace(/\s+/g, " ") : "";
    const canonicalPhone =
      typeof existing.phone === "string" ? existing.phone.replace(/\D/g, "") : "";
    if (
      canonicalName.length < 3 ||
      canonicalName.length > 160 ||
      !/[\p{L}]/u.test(canonicalName) ||
      canonicalPhone !== identity.phone
    )
      return neutral(request, "legacy_identity_mismatch");
    let userId = typeof existing.user_id === "string" ? existing.user_id : null;
    if (existing.outcome === "ACCEPTED") {
      const created = await service.auth.admin.createUser({
        phone: `+${canonicalPhone}`,
        phone_confirm: true,
        ...(passwordless ? {} : { password: body.password as string }),
        user_metadata: { full_name: canonicalName },
        app_metadata: { eva_patient_self_registration_challenge_id: challengeId },
      });
      if (created.error || !created.data.user) {
        // A concurrent retry may have created this exact challenge-bound user.
        // Never recover by changing the password of an existing account.
        const { data: raced, error: raceError } = await findExisting();
        if (
          raceError ||
          raced?.outcome !== "COMPLETED" ||
          typeof raced.phone !== "string" ||
          raced.phone.replace(/\D/g, "") !== identity.phone
        )
          return neutral(request, reasonCode("legacy_auth_create_failed", created.error?.code));
        userId = typeof raced.user_id === "string" ? raced.user_id : null;
      } else {
        userId = created.data.user.id;
      }
    } else if (existing.outcome !== "COMPLETED") {
      return neutral(request, reasonCode("legacy_find", existing.outcome));
    }
    if (!validUuid(userId)) return neutral(request, "legacy_user_invalid");

    const { data: bound, error: bindError } = await service.rpc(
      "eva_patient_self_registration_bind_account",
      {
        p_challenge_id: challengeId,
        p_user_id: userId,
        p_cpf_digits: identity.cpf,
        p_cpf_key_hash: cpfKeyHash,
        p_phone_key_hash: phoneKeyHash,
      },
    );
    if (bindError || bound?.outcome !== "COMPLETED")
      return neutral(
        request,
        bindError
          ? reasonCode("legacy_bind_error", bindError.code)
          : reasonCode("legacy_bind", bound?.outcome),
      );
    return success(request);
  } catch (error) {
    return neutral(
      request,
      reasonCode(
        "exception",
        error instanceof Error ? ((error as { code?: unknown }).code ?? error.message) : undefined,
      ),
    );
  }
});
