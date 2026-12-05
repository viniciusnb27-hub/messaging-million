import { sha256Hex as digest } from "../_shared/hash.ts";
import { createClient } from "https://esm.sh/@supabase/supabase-js@2.49.4";
import { configuredPatientBrowserOrigins } from "../_shared/patient-browser-origins.ts";
import { failureLogger, failureReason, prefixedReason } from "../_shared/failure-log.ts";

// Neutral answers stay neutral for the caller; the reason goes to the log only.
const fail = failureLogger("eva-patient-account-lookup");

const allowedOrigins = new Set([
  ...configuredPatientBrowserOrigins(),
  "http://localhost:5173",
  "http://127.0.0.1:5173",
]);

function headers(request: Request): HeadersInit {
  const origin = request.headers.get("origin")?.replace(/\/$/, "") ?? "";
  return {
    ...(allowedOrigins.has(origin) ? { "Access-Control-Allow-Origin": origin } : {}),
    "Access-Control-Allow-Headers": "authorization, apikey, content-type, x-client-info",
    "Access-Control-Allow-Methods": "POST, OPTIONS",
    "Cache-Control": "no-store",
    "Content-Type": "application/json; charset=utf-8",
    Vary: "Origin",
  };
}

function neutral(request: Request, status = 202) {
  return new Response(JSON.stringify({ accepted: true }), { status, headers: headers(request) });
}

Deno.serve(async (request) => {
  if (request.method === "OPTIONS") {
    const origin = request.headers.get("origin")?.replace(/\/$/, "") ?? "";
    return new Response(null, {
      status: allowedOrigins.has(origin) ? 204 : 403,
      headers: headers(request),
    });
  }
  if (request.method !== "POST") return neutral(request, 405);

  try {
    const payload = (await request.json()) as { identifier?: unknown; action?: unknown };
    const identifier =
      typeof payload.identifier === "string" ? payload.identifier.replace(/\D/g, "") : "";
    if (!/^\d{10,15}$/.test(identifier)) {
      fail("patient_account_lookup_refused", "identifier_format", { status: 202 });
      return neutral(request);
    }

    const supabaseUrl = Deno.env.get("SUPABASE_URL")?.trim();
    const serviceRoleKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")?.trim();
    if (!supabaseUrl || !serviceRoleKey) {
      fail("patient_account_lookup_unavailable", "missing_configuration", { status: 202 });
      return neutral(request);
    }

    // Trust only the edge-generated client address, never X-Forwarded-For.
    const ip = request.headers.get("cf-connecting-ip")?.trim() || "unknown";
    const attemptKey = `patient-account-lookup:${await digest(`${serviceRoleKey}|${ip}|${identifier}`)}`;
    const service = createClient(supabaseUrl, serviceRoleKey, {
      auth: { persistSession: false, autoRefreshToken: false },
    });
    if (payload.action === "password_recovery") {
      const requestIpHash = await digest(`${serviceRoleKey}|${ip}`);
      const { data: recovery, error: recoveryError } = await service.rpc(
        "eva_patient_password_recovery_start",
        {
          p_identifier: identifier,
          p_request_ip_hash: requestIpHash,
        },
      );
      if (recoveryError)
        fail("patient_password_recovery_start_failed", prefixedReason("rpc_error", recoveryError), {
          status: 202,
        });
      else if (recovery?.outcome !== "ACCEPTED")
        fail(
          "patient_password_recovery_start_refused",
          failureReason(recovery?.outcome, "outcome_missing"),
          { status: 202 },
        );
      return new Response(
        JSON.stringify({
          accepted: true,
          recoveryChallenge:
            recovery?.outcome === "ACCEPTED" && typeof recovery.challengeId === "string"
              ? recovery.challengeId
              : crypto.randomUUID(),
        }),
        { status: 202, headers: headers(request) },
      );
    }
    const cutoff = new Date(Date.now() - 60 * 60_000).toISOString();
    const { count } = await service
      .from("eva_auth_login_attempts")
      .select("id", { count: "exact", head: true })
      .eq("attempt_key", attemptKey)
      .gte("attempted_at", cutoff);
    if ((count || 0) >= 5) {
      fail("patient_account_lookup_refused", "rate_limited", { status: 429 });
      return neutral(request, 429);
    }

    // The service-only resolver can inspect the identifier, but its answer is
    // intentionally discarded so the public endpoint cannot enumerate people.
    await service.rpc("eva_auth_login_resolve_identifier", { p_identifier: identifier });
    await service
      .from("eva_auth_login_attempts")
      .insert({ attempt_key: attemptKey, successful: false });
    void service
      .from("eva_auth_login_attempts")
      .delete()
      .eq("attempt_key", attemptKey)
      .lt("attempted_at", new Date(Date.now() - 24 * 60 * 60_000).toISOString());
    return neutral(request);
  } catch (error) {
    fail("patient_account_lookup_failed", prefixedReason("exception", error), { status: 202 });
    return neutral(request);
  }
});
