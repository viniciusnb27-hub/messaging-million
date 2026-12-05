import { createServiceClient } from "../_shared/request-security.ts";
import { configuredPatientBrowserOrigins } from "../_shared/patient-browser-origins.ts";
import { failureLogger, failureReason, prefixedReason } from "../_shared/failure-log.ts";
import { patientOtpDigest } from "../_shared/patient-otp-digest.ts";

const origins = new Set([
  ...configuredPatientBrowserOrigins(),
  "http://localhost:5173",
  "http://127.0.0.1:5173",
]);
const headers = (request: Request): HeadersInit => {
  const origin = request.headers.get("origin")?.replace(/\/$/, "") ?? "";
  return {
    ...(origins.has(origin) ? { "Access-Control-Allow-Origin": origin } : {}),
    "Access-Control-Allow-Headers": "authorization, apikey, content-type, x-client-info",
    "Access-Control-Allow-Methods": "POST, OPTIONS",
    "Cache-Control": "no-store",
    "Content-Type": "application/json; charset=utf-8",
    Vary: "Origin",
  };
};
const fail = failureLogger("eva-patient-password-recovery");
// The neutral 202 never says why; the function log does, without request data.
const neutral = (request: Request, reason?: string) => {
  if (reason) fail("patient_password_recovery_refused", reason, { status: 202 });
  return new Response(JSON.stringify({ accepted: true }), {
    status: 202,
    headers: headers(request),
  });
};
// These aliases remain server-side. Never send plaintext passwords to SQL.
const normalize = (value: string) => value.toLowerCase().replace(/[^a-z0-9]/g, "");
const matchesAlias = (aliases: unknown[], password: string) =>
  aliases.some(
    (alias) =>
      typeof alias === "string" &&
      normalize(alias).length >= 6 &&
      normalize(alias) === normalize(password),
  );

Deno.serve(async (request) => {
  if (request.method === "OPTIONS")
    return new Response(null, { status: 204, headers: headers(request) });
  if (request.method !== "POST") return neutral(request, "method_not_allowed");
  try {
    const body = (await request.json()) as {
      recoveryChallenge?: unknown;
      otp?: unknown;
      password?: unknown;
    };
    const challenge = typeof body.recoveryChallenge === "string" ? body.recoveryChallenge : "";
    const otp = typeof body.otp === "string" ? body.otp : "";
    const password = typeof body.password === "string" ? body.password : "";
    if (
      !/^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$/i.test(challenge) ||
      !/^\d{6}$/.test(otp) ||
      password.length < 12 ||
      password.length > 1024
    )
      return neutral(
        request,
        !/^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$/i.test(challenge)
          ? "challenge_format"
          : !/^\d{6}$/.test(otp)
            ? "otp_format"
            : "password_length",
      );
    const otpDigest = await patientOtpDigest(challenge, otp);
    if (!otpDigest) return neutral(request, "otp_pepper_missing");
    const service = createServiceClient();
    // The password is checked against the identity before the code is spent:
    // a refused password must not burn the code the patient received.
    const { data: preflight, error: preflightError } = await service.rpc(
      "eva_patient_password_recovery_aliases",
      { p_recovery_id: challenge },
    );
    if (preflightError || preflight?.outcome !== "AVAILABLE" || !Array.isArray(preflight.aliases))
      return neutral(
        request,
        preflightError
          ? prefixedReason("aliases_error", preflightError)
          : `aliases_${failureReason(preflight?.outcome, "invalid")}`,
      );
    if (matchesAlias(preflight.aliases, password))
      return neutral(request, "password_matches_identity");
    const { data: verified, error: verifyError } = await service.rpc(
      "eva_patient_password_recovery_verify",
      { p_recovery_id: challenge, p_otp_sha256: otpDigest },
    );
    if (
      verifyError ||
      verified?.outcome !== "PASSWORD_UPDATE_CLAIMED" ||
      typeof verified.userId !== "string" ||
      !Array.isArray(verified.aliases)
    )
      return neutral(
        request,
        verifyError
          ? prefixedReason("verify_error", verifyError)
          : `verify_${failureReason(verified?.outcome, "invalid")}`,
      );
    // Defensive: the identity may have changed between the two reads.
    if (matchesAlias(verified.aliases, password))
      return neutral(request, "password_matches_identity");
    const { error: updateError } = await service.auth.admin.updateUserById(verified.userId, {
      password,
    });
    if (updateError) return neutral(request, prefixedReason("auth_update_failed", updateError));
    // A stolen session must not outlive the new password. A revocation failure
    // never undoes the change: it is retried once and, if it still fails, raises a
    // high-severity alert (Sentry + failure ledger) for someone to revoke by hand.
    const revokeSessions = () =>
      service.rpc("eva_auth_revoke_user_sessions", { p_user_id: verified.userId });
    let { data: revoked, error: revokeError } = await revokeSessions();
    if (revokeError || revoked?.outcome !== "REVOKED")
      ({ data: revoked, error: revokeError } = await revokeSessions());
    if (revokeError || revoked?.outcome !== "REVOKED")
      fail(
        "patient_password_recovery_sessions_not_revoked",
        revokeError
          ? prefixedReason("revoke_error", revokeError)
          : `revoke_${failureReason(revoked?.outcome, "invalid")}`,
        {
          status: 500,
          message:
            "Alerta alto: a senha do paciente foi trocada, mas as sessões e os aparelhos antigos não foram encerrados depois de 2 tentativas. Revogue à mão com eva_auth_revoke_user_sessions.",
          context: { severity: "high", attempts: 2 },
        },
      );
    const { data: consumed, error: consumeError } = await service.rpc(
      "eva_patient_password_recovery_consume",
      { p_recovery_id: challenge, p_user_id: verified.userId },
    );
    if (consumeError || consumed?.outcome !== "CONSUMED")
      return neutral(
        request,
        consumeError
          ? prefixedReason("consume_error", consumeError)
          : `consume_${failureReason(consumed?.outcome, "invalid")}`,
      );
    return new Response(JSON.stringify({ completed: true }), {
      status: 200,
      headers: headers(request),
    });
  } catch (error) {
    return neutral(request, prefixedReason("exception", error));
  }
});
