import { sha256Hex as digest } from "../_shared/hash.ts";
import { createClient } from "https://esm.sh/@supabase/supabase-js@2.49.4";
import { configuredPatientBrowserOrigins } from "../_shared/patient-browser-origins.ts";
import { failureLogger, failureReason, prefixedReason } from "../_shared/failure-log.ts";

const allowedOrigins = new Set([
  "https://crm.yattatecnologia.com",
  ...configuredPatientBrowserOrigins(),
  "https://academy.yattatecnologia.com",
  "https://erp.yattatecnologia.com",
  "https://fruto.yattatecnologia.com",
  "https://www.yattatecnologia.com",
]);

function corsHeaders(request: Request) {
  const origin = request.headers.get("origin") || "";
  return {
    ...(allowedOrigins.has(origin) ? { "Access-Control-Allow-Origin": origin } : {}),
    "Access-Control-Allow-Headers": "authorization, apikey, content-type, x-client-info",
    "Access-Control-Allow-Methods": "POST, OPTIONS",
    "Cache-Control": "no-store",
    "Content-Type": "application/json; charset=utf-8",
    Vary: "Origin",
  };
}

function json(request: Request, status: number, body: Record<string, unknown>) {
  return new Response(JSON.stringify(body), { status, headers: corsHeaders(request) });
}

// Login answers stay generic ("Credenciais invalidas"); the log says which
// step refused, never the identifier, password, e-mail or phone.
const fail = failureLogger("eva-auth-login");

Deno.serve(async (request) => {
  if (request.method === "OPTIONS") {
    return new Response(null, { status: 204, headers: corsHeaders(request) });
  }
  if (request.method !== "POST") return json(request, 405, { error: "Metodo nao permitido." });

  const supabaseUrl = Deno.env.get("SUPABASE_URL") || "";
  const publishableKey =
    Deno.env.get("SUPABASE_ANON_KEY") || Deno.env.get("SUPABASE_PUBLISHABLE_KEY") || "";
  const serviceRoleKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") || "";
  if (!supabaseUrl || !publishableKey || !serviceRoleKey) {
    fail("auth_login_unavailable", "missing_configuration", { status: 503 });
    return json(request, 503, { error: "Autenticacao indisponivel." });
  }

  const payload = (await request.json().catch(() => null)) as {
    identifier?: unknown;
    password?: unknown;
  } | null;
  const identifier =
    typeof payload?.identifier === "string" ? payload.identifier.trim().toLowerCase() : "";
  const password = typeof payload?.password === "string" ? payload.password : "";
  if (!identifier || identifier.length > 320 || password.length < 6 || password.length > 1024) {
    fail("auth_login_refused", !identifier ? "identifier_missing" : "credential_format", {
      status: 400,
    });
    return json(request, 400, { error: "Informe usuario e senha validos." });
  }

  // Trust only the edge-generated client address: X-Forwarded-For is set by the
  // caller and would give a fresh lock bucket per request.
  const ip = request.headers.get("cf-connecting-ip")?.trim() || "unknown";
  const canonicalIdentifier = identifier.includes("@") ? identifier : identifier.replace(/\D/g, "");
  const attemptKey = await digest(`${ip}|${canonicalIdentifier}`);
  // A second, account-wide bucket stops guessing one account from many IPs.
  const accountKey = await digest(`account|${canonicalIdentifier}`);
  // A third bucket per address (any account) drives a growing wait, so one
  // address cannot sweep many accounts. "unknown" is shared, so it is skipped.
  const ipKey = ip === "unknown" ? null : await digest(`ip|${ip}`);
  const service = createClient(supabaseUrl, serviceRoleKey, {
    auth: { persistSession: false, autoRefreshToken: false },
  });

  const cutoff = new Date(Date.now() - 15 * 60_000).toISOString();
  const failures = async (key: string) => {
    const { count } = await service
      .from("eva_auth_login_attempts")
      .select("id", { count: "exact", head: true })
      .eq("attempt_key", key)
      .eq("successful", false)
      .gte("attempted_at", cutoff);
    return count || 0;
  };
  const recordFailure = () =>
    service
      .from("eva_auth_login_attempts")
      .insert([
        { attempt_key: attemptKey, successful: false },
        { attempt_key: accountKey, successful: false },
        ...(ipKey ? [{ attempt_key: ipKey, successful: false }] : []),
      ]);
  // Growing wait per address: from the 5th failure in one hour, 30 s, then
  // 1 min, 2 min... up to 15 min after the last failure.
  const ipWaitMs = async () => {
    if (!ipKey) return 0;
    const { data: lastFailure, count } = await service
      .from("eva_auth_login_attempts")
      .select("attempted_at", { count: "exact" })
      .eq("attempt_key", ipKey)
      .eq("successful", false)
      .gte("attempted_at", new Date(Date.now() - 60 * 60_000).toISOString())
      .order("attempted_at", { ascending: false })
      .limit(1);
    const total = count || 0;
    if (total < 5) return 0;
    const wait = Math.min(30_000 * 2 ** (total - 5), 15 * 60_000);
    const last = Date.parse(String(lastFailure?.[0]?.attempted_at ?? ""));
    return Number.isFinite(last) ? Math.max(0, last + wait - Date.now()) : 0;
  };
  const pairFailures = await failures(attemptKey);
  // The account-wide bucket no longer locks the owner out: once it is full,
  // only an address that already failed on this account is refused. A fresh
  // address (the owner's) still gets its attempts, limited by the other two.
  if (
    pairFailures >= 10 ||
    (pairFailures > 0 && (await failures(accountKey)) >= 30) ||
    (await ipWaitMs()) > 0
  ) {
    fail("auth_login_refused", "rate_limited", {
      status: 429,
      message:
        "Login recusado por excesso de tentativas deste endereço ou nesta conta. Aguarde alguns minutos.",
    });
    return json(request, 429, { error: "Muitas tentativas. Aguarde alguns minutos." });
  }

  const { data: resolved, error: resolveError } = await service.rpc(
    "eva_auth_login_resolve_identifier",
    { p_identifier: identifier },
  );
  if (
    resolveError ||
    !resolved ||
    typeof resolved !== "object" ||
    resolved.outcome !== "AVAILABLE" ||
    (typeof resolved.email !== "string" && typeof resolved.phone !== "string")
  ) {
    // A database error used to look exactly like a wrong password.
    fail(
      resolveError ? "auth_login_resolver_failed" : "auth_login_refused",
      resolveError
        ? prefixedReason("resolve_error", resolveError)
        : `resolve_${failureReason(
            resolved && typeof resolved === "object" ? resolved.outcome : null,
            "no_contact",
          )}`,
      { status: 401 },
    );
    await recordFailure();
    return json(request, 401, { error: "Credenciais invalidas." });
  }
  const email = typeof resolved.email === "string" ? resolved.email.toLowerCase() : "";
  const phone = typeof resolved.phone === "string" ? resolved.phone.replace(/\D/g, "") : "";
  const profileStatus = typeof resolved.status === "string" ? resolved.status : "active";

  // A suspended or pending_reset account is only told apart after the password
  // check: a wrong password gets the same generic 401 and a recorded attempt,
  // so the answer never tells a stranger the account state.
  const auth = createClient(supabaseUrl, publishableKey, {
    auth: { persistSession: false, autoRefreshToken: false },
  });
  const { data, error } = await auth.auth.signInWithPassword(
    phone ? { phone, password } : { email, password },
  );
  if (error) await recordFailure();
  else
    await service
      .from("eva_auth_login_attempts")
      .insert({ attempt_key: attemptKey, successful: true });
  void service
    .from("eva_auth_login_attempts")
    .delete()
    .lt("attempted_at", new Date(Date.now() - 24 * 60 * 60_000).toISOString());

  if (error || !data.session) {
    fail("auth_login_refused", error ? prefixedReason("sign_in", error) : "sign_in_no_session", {
      status: 401,
      context: { channel: phone ? "phone" : "email_address" },
    });
    return json(request, 401, { error: "Credenciais invalidas." });
  }
  if (profileStatus === "suspended") {
    // The session just issued is revoked and never returned.
    await service.auth.admin.signOut(data.session.access_token).catch(() => undefined);
    fail("auth_login_refused", "profile_suspended", {
      status: 401,
      message:
        "Senha correta, mas a conta está suspensa. A resposta é genérica; reative a conta em Usuários.",
    });
    return json(request, 401, { error: "Credenciais invalidas." });
  }
  if (profileStatus === "pending_reset") {
    // Right password, but the migration still requires a new one: the session
    // just issued is revoked and never returned.
    await service.auth.admin.signOut(data.session.access_token).catch(() => undefined);
    return json(request, 403, {
      error: "Defina uma nova senha para concluir a migracao.",
      code: "PASSWORD_RESET_REQUIRED",
    });
  }
  return json(request, 200, {
    session: {
      access_token: data.session.access_token,
      refresh_token: data.session.refresh_token,
      expires_in: data.session.expires_in,
      token_type: data.session.token_type,
    },
    user: { id: data.user.id, email: data.user.email },
  });
});
