import { createServiceClient } from "../_shared/request-security.ts";
import { failureReason, logFailure } from "../_shared/failure-log.ts";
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
  requestIp,
  sha256,
  signChallenge,
  validSignedChallenge,
  validUuid,
} from "../_shared/patient-self-registration.ts";
import {
  existingAccountRefusal,
  recordRegistrationAttempt,
  requireNativePatientRegistration,
  validRegistrationDigest,
  validRegistrationUuid,
} from "../_shared/patient-native-registration.ts";

const enabled = () => Deno.env.get("EVA_PATIENT_SELF_REGISTRATION_ENABLED") === "true";

function wakePendingOtp(challengeId: string): void {
  const runtime = (globalThis as { EdgeRuntime?: { waitUntil: (task: Promise<unknown>) => void } })
    .EdgeRuntime;
  const url = Deno.env.get("SUPABASE_URL")?.replace(/\/+$/, "");
  const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  if (
    Deno.env.get("EVA_PATIENT_SELF_REGISTRATION_OTP_DELIVERY_ENABLED") !== "true" ||
    typeof runtime?.waitUntil !== "function" ||
    !url ||
    !serviceKey
  )
    return;

  // The challenge is already durable. This is only a bounded wakeup; the
  // scheduler remains the recovery path if the invocation or runtime fails.
  let registered = false;
  const task = Promise.resolve()
    .then(async () => {
      if (!registered) return;
      const response = await fetch(`${url}/functions/v1/eva-patient-first-access-otp-worker`, {
        method: "POST",
        headers: {
          Authorization: `Bearer ${serviceKey}`,
          apikey: serviceKey,
          "Content-Type": "application/json",
        },
        body: JSON.stringify({ purpose: "PATIENT_SELF_REGISTRATION", challenge_id: challengeId }),
        signal: AbortSignal.timeout(30_000),
      });
      if (!response.ok)
        logFailure({
          fn: "eva-patient-self-registration-start",
          event: "patient_otp_wakeup_failed",
          reason: `http_${response.status}`,
        });
      await response.body?.cancel();
    })
    .catch((error) =>
      // The scheduler still delivers the durable challenge; this only explains the delay.
      logFailure({
        fn: "eva-patient-self-registration-start",
        event: "patient_otp_wakeup_failed",
        reason: failureReason(error, "fetch_failed"),
      }),
    );
  try {
    runtime.waitUntil(task);
    registered = true;
  } catch {
    // Do not start an untracked send or replace the already-persisted token.
  }
}

// Neutral 202 for every refusal, with the reason only in the function log.
async function decoy(request: Request, challengeSecret: string, reason: string) {
  logRegistrationDecoy("start", reason);
  recordRegistrationAttempt("start", reason);
  return json(request, 202, { challenge: await opaqueDecoy(challengeSecret) });
}

const NATIVE_START_KEYS = [
  "fullName",
  "cpf",
  "phone",
  "consentVersion",
  "consentAccepted",
  "registrationTokenHash",
  "browserHash",
  "ipHash",
  "challenge",
  "resend",
];

async function opaqueDecoy(challengeSecret: string): Promise<string> {
  return (
    (await signChallenge(crypto.randomUUID(), challengeSecret)) ??
    `unavailable.${crypto.randomUUID()}`
  );
}

async function startNativeRegistration(
  request: Request,
  body: Record<string, unknown>,
): Promise<Response> {
  const challengeSecret =
    Deno.env.get("EVA_PATIENT_SELF_REGISTRATION_CHALLENGE_SECRET")?.trim() ?? "";
  const identitySecret =
    Deno.env.get("EVA_PATIENT_SELF_REGISTRATION_IDENTITY_HMAC_SECRET")?.trim() ?? "";
  const identity = normalizeIdentity(body);
  const resend = body.resend === true;
  const suppliedChallengeId = resend
    ? await validSignedChallenge(body.challenge, challengeSecret)
    : null;
  const rejection = !enabled()
    ? "disabled"
    : challengeSecret.length < 32 || identitySecret.length < 32
      ? "secret_config"
      : !identity
        ? (identityRejection(body) ?? "identity")
        : body.consentAccepted !== true
          ? "consent_not_accepted"
          : !validRegistrationDigest(body.registrationTokenHash)
            ? "registration_token_hash"
            : !validRegistrationDigest(body.browserHash)
              ? "browser_hash"
              : !validRegistrationDigest(body.ipHash)
                ? "ip_hash"
                : Object.keys(body).some((key) => !NATIVE_START_KEYS.includes(key))
                  ? "unexpected_keys"
                  : (body.resend !== undefined && typeof body.resend !== "boolean") ||
                      (resend && !suppliedChallengeId) ||
                      (!resend && body.challenge !== undefined)
                    ? "resend_invalid"
                    : null;
  if (rejection || !identity) return decoy(request, challengeSecret, rejection ?? "identity");

  const service = createServiceClient();
  const candidateId = suppliedChallengeId ?? crypto.randomUUID();
  const candidateChallenge = await signChallenge(candidateId, challengeSecret);
  if (!candidateChallenge) return decoy(request, challengeSecret, "challenge_sign");
  const [challengeSha256, cpfKeyHash, phoneKeyHash] = await Promise.all([
    sha256(candidateChallenge),
    keyedDigest(identitySecret, "cpf", identity.cpf),
    keyedDigest(identitySecret, "phone", identity.phone),
  ]);
  const reservePayload = {
    challenge_id: candidateId,
    challenge_sha256: challengeSha256,
    full_name: identity.fullName,
    cpf_digits: identity.cpf,
    phone: identity.phone,
    consent_version: identity.consentVersion,
    cpf_key_hash: cpfKeyHash,
    phone_key_hash: phoneKeyHash,
    ip_hash: body.ipHash,
    token_hash: body.registrationTokenHash,
    browser_hash: body.browserHash,
    resend,
  };
  const { data: reserved, error: reserveError } = await service.rpc("eva_patient_auth_command", {
    p_action: "registration_reserve",
    p_payload: reservePayload,
  });
  // registration_reserve answers every refusal with the same {}. Only then,
  // ask the database why (read-only, 20261024270700), for the log and for
  // the case below; a failed lookup keeps the plain refusal.
  let refusalReason: unknown = reserved?.reason;
  if (!reserveError && reserved?.accepted !== true && refusalReason === undefined) {
    try {
      const { data: why } = await service.rpc("eva_patient_auth_command", {
        p_action: "registration_refusal_reason",
        p_payload: reservePayload,
      });
      refusalReason = why?.reason;
    } catch {
      refusalReason = undefined;
    }
  }
  // The CPF or phone already has an account (20261024270700). The browser
  // still gets the neutral answer, the BFF alone gets the flag and sends the
  // login code to the WhatsApp on file. A resend echoes the challenge the
  // patient already has, as an accepted resend does.
  if (!reserveError && reserved?.accepted !== true && existingAccountRefusal(refusalReason)) {
    const reason = reasonCode("reserve_refused", refusalReason);
    logRegistrationDecoy("start", reason);
    recordRegistrationAttempt("start", reason);
    return json(request, 202, {
      challenge:
        resend && typeof body.challenge === "string"
          ? body.challenge
          : await opaqueDecoy(challengeSecret),
      existingAccount: true,
    });
  }
  const acceptedId = reserved?.challenge_id;
  const userId = reserved?.user_id;
  const rebind = reserved?.rebind === true;
  if (
    reserveError ||
    reserved?.accepted !== true ||
    typeof reserved?.send !== "boolean" ||
    !validRegistrationUuid(acceptedId) ||
    (userId !== undefined && userId !== null && !validRegistrationUuid(userId)) ||
    (rebind && !validRegistrationUuid(userId))
  )
    return decoy(
      request,
      challengeSecret,
      reserveError
        ? reasonCode("reserve_error", reserveError.code)
        : reserved?.accepted !== true
          ? reasonCode("reserve_refused", refusalReason)
          : "reserve_invalid",
    );

  let boundUserId: string;
  if (validRegistrationUuid(userId)) {
    boundUserId = userId;
    if (rebind) {
      const { data: updated, error: updateError } = await service.auth.admin.updateUserById(
        userId,
        {
          app_metadata: {
            eva_patient_self_registration_challenge_id: acceptedId,
            eva_patient_native_registration: true,
          },
        },
      );
      if (updateError || updated.user?.id !== userId)
        return decoy(request, challengeSecret, reasonCode("auth_rebind_failed", updateError?.code));
    }
  } else {
    const { data: created, error: createError } = await service.auth.admin.createUser({
      phone: `+${identity.phone}`,
      phone_confirm: false,
      user_metadata: { full_name: identity.fullName },
      app_metadata: {
        eva_patient_self_registration_challenge_id: acceptedId,
        eva_patient_native_registration: true,
      },
    });
    if (createError || !validRegistrationUuid(created.user?.id))
      return decoy(request, challengeSecret, reasonCode("auth_create_failed", createError?.code));
    boundUserId = created.user.id;
  }

  const { data: bound, error: bindError } = await service.rpc("eva_patient_auth_command", {
    p_action: "registration_bind_pending",
    p_payload: {
      challenge_id: acceptedId,
      token_hash: body.registrationTokenHash,
      browser_hash: body.browserHash,
      user_id: boundUserId,
    },
  });
  if (bindError || bound?.completed !== true)
    return decoy(
      request,
      challengeSecret,
      bindError
        ? reasonCode("bind_error", bindError.code)
        : reasonCode("bind_refused", bound?.reason),
    );

  if (bound.send === true) {
    const { error: otpError } = await service.auth.signInWithOtp({
      phone: `+${identity.phone}`,
      options: { shouldCreateUser: false, channel: "sms" },
    });
    // The accepted private reservation remains retryable; a failed transport
    // must not replace its handle with a decoy and strand the patient's phone.
    // A challenge receipt never asserts delivery or grants a session.
    if (otpError) logRegistrationDecoy("start", reasonCode("otp_send_failed", otpError.code));
  }

  const acceptedChallenge = await signChallenge(acceptedId, challengeSecret);
  return json(request, 202, {
    challenge: acceptedChallenge ?? (await opaqueDecoy(challengeSecret)),
  });
}

Deno.serve(async (request) => {
  const options = preflight(request);
  if (options) return options;
  const challengeSecret =
    Deno.env.get("EVA_PATIENT_SELF_REGISTRATION_CHALLENGE_SECRET")?.trim() ?? "";
  if (request.method !== "POST")
    return json(request, 405, { challenge: await opaqueDecoy(challengeSecret) });
  if (!hasAllowedOrigin(request)) {
    logRegistrationDecoy("start", "origin_denied");
    return json(request, 403, { challenge: await opaqueDecoy(challengeSecret) });
  }

  try {
    const nativeRegistration = await requireNativePatientRegistration(request);
    const parsed = await readJson(request);
    const body = parsed && typeof parsed === "object" ? (parsed as Record<string, unknown>) : {};
    if (nativeRegistration) return await startNativeRegistration(request, body);
    const identity = normalizeIdentity(body);
    const resend = body.resend === true;
    const suppliedChallengeId = resend
      ? await validSignedChallenge(
          body.challenge,
          Deno.env.get("EVA_PATIENT_SELF_REGISTRATION_CHALLENGE_SECRET")?.trim() ?? "",
        )
      : null;
    const identitySecret =
      Deno.env.get("EVA_PATIENT_SELF_REGISTRATION_IDENTITY_HMAC_SECRET")?.trim() ?? "";
    if (
      !enabled() ||
      !identity ||
      body.consentAccepted !== true ||
      challengeSecret.length < 32 ||
      identitySecret.length < 32 ||
      Object.keys(body).some(
        (key) =>
          ![
            "fullName",
            "cpf",
            "phone",
            "consentVersion",
            "consentAccepted",
            ...(resend ? ["challenge", "resend"] : []),
          ].includes(key),
      ) ||
      (body.resend !== undefined && typeof body.resend !== "boolean") ||
      (resend && !suppliedChallengeId) ||
      (!resend && (body.challenge !== undefined || body.resend !== undefined))
    )
      return decoy(
        request,
        challengeSecret,
        !enabled() ? "legacy_disabled" : `legacy_${identityRejection(body) ?? "request"}`,
      );

    const service = createServiceClient();
    const challengeId = suppliedChallengeId ?? crypto.randomUUID();
    const challenge = await signChallenge(challengeId, challengeSecret);
    if (!challenge) return decoy(request, challengeSecret, "legacy_challenge_sign");
    const challengeSha256 = await sha256(challenge);
    const [cpfKeyHash, phoneKeyHash, requestIpHash] = await Promise.all([
      keyedDigest(identitySecret, "cpf", identity.cpf),
      keyedDigest(identitySecret, "phone", identity.phone),
      keyedDigest(identitySecret, "ip", requestIp(request)),
    ]);
    const { data, error } = await service.rpc("eva_patient_self_registration_request", {
      p_challenge_id: challengeId,
      p_challenge_sha256: challengeSha256,
      p_full_name: identity.fullName,
      p_cpf_digits: identity.cpf,
      p_phone: identity.phone,
      p_consent_version: identity.consentVersion,
      p_cpf_key_hash: cpfKeyHash,
      p_phone_key_hash: phoneKeyHash,
      p_request_ip_hash: requestIpHash,
      p_resend: resend,
    });
    const acceptedChallengeId = data?.challenge_id ?? data?.challengeId;
    const acceptedToken =
      !error && data?.outcome === "ACCEPTED" && validUuid(acceptedChallengeId)
        ? await signChallenge(acceptedChallengeId, challengeSecret)
        : null;
    // Repeated initial requests can reuse an existing challenge. Do not let
    // those replays cause unbounded wakeups; an accepted resend is separately
    // rate-limited by the persisted request RPC.
    if (acceptedToken && acceptedChallengeId === challengeId && (!resend || data?.resend === true))
      wakePendingOtp(acceptedChallengeId);
    if (!acceptedToken)
      logRegistrationDecoy(
        "start",
        error
          ? reasonCode("legacy_request_error", error.code)
          : reasonCode("legacy", data?.outcome),
      );
    return json(request, 202, {
      challenge: acceptedToken ?? (await opaqueDecoy(challengeSecret)),
    });
  } catch (error) {
    // requireNativePatientRegistration throws when EVA_PATIENT_AUTH_ENABLED is off
    // or the caller is not the BFF service credential; readJson on a bad body.
    return decoy(
      request,
      challengeSecret,
      reasonCode(
        "exception",
        error instanceof Error ? ((error as { code?: unknown }).code ?? error.message) : undefined,
      ),
    );
  }
});
