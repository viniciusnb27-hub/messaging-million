import { z } from "https://esm.sh/zod@4.4.3";
import { createClient } from "https://esm.sh/@supabase/supabase-js@2.49.0";
import { configuredPatientBrowserOrigins } from "../_shared/patient-browser-origins.ts";
import { failureLogger, failureReason, prefixedReason } from "../_shared/failure-log.ts";
import { patientOtpDigest } from "../_shared/patient-otp-digest.ts";

const fail = failureLogger("eva-patient-first-access-request");

const allowedBrowserOrigins = new Set([
  ...configuredPatientBrowserOrigins(),
  "http://localhost:5173",
  "http://127.0.0.1:5173",
]);
const bodySchema = z
  .object({
    challenge: z.string().trim().max(160),
    otp: z.string().regex(/^\d{6}$/),
    cpf: z.string().trim().min(11).max(32),
    email: z.string().email().max(320).optional(),
    password: z.string().min(12).max(1024),
  })
  .strict();
function headers(request: Request): HeadersInit {
  const origin = request.headers.get("origin")?.replace(/\/$/, "");
  return {
    ...(origin && allowedBrowserOrigins.has(origin)
      ? { "Access-Control-Allow-Origin": origin }
      : {}),
    "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
    "Access-Control-Allow-Methods": "POST, OPTIONS",
    "Cache-Control": "no-store",
    "Content-Type": "application/json; charset=utf-8",
    Vary: "Origin",
  };
}
// The neutral answer never says why; the function log does, without request data.
function neutral(request: Request, status = 202, reason?: string) {
  if (reason) fail("patient_first_access_refused", reason, { status });
  return new Response(JSON.stringify({ accepted: true }), { status, headers: headers(request) });
}
function firstAccessPreflight(request: Request): Response | null {
  if (request.method !== "OPTIONS") return null;
  const origin = request.headers.get("origin")?.replace(/\/$/, "");
  return new Response(null, {
    status: !origin || !allowedBrowserOrigins.has(origin) ? 403 : 204,
    headers: headers(request),
  });
}
function decode(value: string): Uint8Array | null {
  if (!/^[A-Za-z0-9_-]{42,44}$/.test(value)) return null;
  try {
    return Uint8Array.from(
      atob(value.replace(/-/g, "+").replace(/_/g, "/") + "===".slice((value.length + 3) % 4)),
      (c) => c.charCodeAt(0),
    );
  } catch {
    return null;
  }
}
async function signature(id: string): Promise<Uint8Array | null> {
  const secret = Deno.env.get("EVA_PATIENT_FIRST_ACCESS_CHALLENGE_SECRET")?.trim();
  if (!secret) return null;
  const key = await crypto.subtle.importKey(
    "raw",
    new TextEncoder().encode(secret),
    { name: "HMAC", hash: "SHA-256" },
    false,
    ["sign"],
  );
  return new Uint8Array(await crypto.subtle.sign("HMAC", key, new TextEncoder().encode(id)));
}
async function validChallenge(value: string): Promise<string | null> {
  const [id, encoded, ...extra] = value.split(".");
  if (extra.length || !/^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$/i.test(id ?? "")) return null;
  const supplied = decode(encoded ?? "");
  const expected = await signature(id);
  if (!supplied || !expected || supplied.length !== expected.length) return null;
  let mismatch = 0;
  for (let i = 0; i < expected.length; i += 1) mismatch |= supplied[i] ^ expected[i];
  return mismatch === 0 ? id : null;
}
function weakAlias(password: string, aliases: string[]): boolean {
  const normalized = password.toLocaleLowerCase("pt-BR").replace(/[^a-z0-9]/g, "");
  return aliases.some((alias) => {
    const candidate = alias.toLocaleLowerCase("pt-BR").replace(/[^a-z0-9]/g, "");
    return candidate.length >= 6 && normalized === candidate;
  });
}

Deno.serve(async (request) => {
  const preflight = firstAccessPreflight(request);
  if (preflight) return preflight;
  if (request.method !== "POST") return neutral(request, 405, "method_not_allowed");
  try {
    const parsed = bodySchema.safeParse(await request.json());
    if (!parsed.success)
      return neutral(
        request,
        202,
        `body_${failureReason(parsed.error.issues[0]?.path[0], "invalid")}`,
      );
    const body = parsed.data;
    const handoffId = await validChallenge(body.challenge);
    const cpf = body.cpf.replace(/\D/g, "");
    const email = body.email?.trim().toLowerCase() ?? "";
    if (
      !handoffId ||
      !/^\d{11}$/.test(cpf) ||
      weakAlias(body.password, [cpf, email, email.split("@")[0]])
    )
      return neutral(
        request,
        202,
        !handoffId ? "challenge_invalid" : !/^\d{11}$/.test(cpf) ? "cpf_format" : "weak_password",
      );
    const url = Deno.env.get("SUPABASE_URL")?.trim();
    const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")?.trim();
    if (!url || !serviceKey) return neutral(request, 202, "missing_configuration");
    const service = createClient(url, serviceKey, {
      auth: { persistSession: false, autoRefreshToken: false },
    });
    // The signed handoff is validated before any Auth or database mutation.
    const otpDigest = await patientOtpDigest(handoffId, body.otp);
    if (!otpDigest) return neutral(request, 202, "otp_pepper_missing");
    const { data: context, error: contextError } = await service.rpc(
      "eva_patient_first_access_otp_context",
      { p_handoff_id: handoffId, p_otp_sha256: otpDigest, p_cpf_digits: cpf },
    );
    if (
      contextError ||
      !context ||
      !["VERIFIED", "COMPLETED"].includes(context.outcome) ||
      typeof context.otpId !== "string" ||
      (email && context.email !== email) ||
      weakAlias(body.password, [cpf, email, email.split("@")[0], String(context.phone ?? "")])
    )
      return neutral(
        request,
        202,
        contextError
          ? prefixedReason("context_error", contextError)
          : !context || !["VERIFIED", "COMPLETED"].includes(context.outcome)
            ? `context_${failureReason(context?.outcome, "missing")}`
            : typeof context.otpId !== "string"
              ? "context_otp_missing"
              : email && context.email !== email
                ? "context_email_mismatch"
                : "weak_password",
      );
    if (context.outcome === "COMPLETED")
      return new Response(JSON.stringify({ completed: true }), {
        status: 200,
        headers: headers(request),
      });
    const phone = typeof context.phone === "string" ? context.phone.replace(/\D/g, "") : "";
    const lookupRpc = email
      ? "eva_patient_first_access_auth_user_lookup"
      : "eva_patient_first_access_auth_user_lookup_phone";
    const { data: lookup, error: lookupError } = await service.rpc(
      lookupRpc,
      email
        ? { p_otp_id: context.otpId, p_email: email }
        : { p_otp_id: context.otpId, p_phone: phone },
    );
    if (lookupError || lookup?.outcome !== "READY")
      return neutral(
        request,
        202,
        lookupError
          ? prefixedReason("lookup_error", lookupError)
          : `lookup_${failureReason(lookup?.outcome, "missing")}`,
      );
    let userId = typeof lookup.userId === "string" ? lookup.userId : null;
    // A verified first-access OTP may create a new account, but it must never
    // silently change or claim an existing account's password. Existing users
    // use the separate recovery contract once it is available.
    if (userId && lookup.reservedUserId !== userId)
      return neutral(request, 202, "existing_account_not_reserved");
    if (!userId) {
      const created = email
        ? await service.auth.admin.createUser({
            email,
            password: body.password,
            email_confirm: false,
          })
        : await service.auth.admin.createUser({
            phone,
            password: body.password,
            phone_confirm: true,
          });
      if (created.error || !created.data.user)
        return neutral(request, 202, prefixedReason("auth_create_failed", created.error));
      userId = created.data.user.id;
    }
    const { data: reserved, error: reserveError } = await service.rpc(
      "eva_patient_first_access_otp_reserve_user",
      { p_otp_id: context.otpId, p_user_id: userId },
    );
    if (reserveError || reserved?.outcome !== "RESERVED" || reserved.userId !== userId)
      return neutral(
        request,
        202,
        reserveError
          ? prefixedReason("reserve_error", reserveError)
          : `reserve_${failureReason(reserved?.outcome, "mismatch")}`,
      );
    const { data: bound, error: bindError } = email
      ? await service.rpc("eva_patient_first_access_otp_bind_reserved_account", {
          p_otp_id: context.otpId,
          p_user_id: userId,
          p_email: email,
          p_cpf_digits: cpf,
          p_cnpj_digits: null,
        })
      : await service.rpc("eva_patient_first_access_otp_bind_phone_account", {
          p_otp_id: context.otpId,
          p_user_id: userId,
          p_phone: phone,
          p_cpf_digits: cpf,
        });
    if (bindError || bound?.outcome !== "COMPLETED")
      return neutral(
        request,
        202,
        bindError
          ? prefixedReason("bind_error", bindError)
          : `bind_${failureReason(bound?.outcome, "missing")}`,
      );
    return new Response(JSON.stringify({ completed: true }), {
      status: 200,
      headers: headers(request),
    });
  } catch (error) {
    return neutral(request, 202, prefixedReason("exception", error));
  }
});
