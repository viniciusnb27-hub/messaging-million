/**
 * The patient hostname is intentionally a small, exact allowlist: one host,
 * never a wildcard.  It is a presentation boundary only: EVA authorization and
 * the clinical identity checks stay server-authoritative.
 */
export const EVA_PATIENT_HOST = "app.mobimedical.com.br";

/**
 * Server environment variable read at container runtime (not at build time),
 * so one image serves production and the homologation host
 * (`paciente-homolog.yattatecnologia.com`).  Unset or invalid means the
 * production host above.
 */
export const EVA_PATIENT_HOST_ENV = "EVA_PATIENT_HOST";

/** SSR writes the configured host here; the browser bundle reads it back. */
export const EVA_PATIENT_HOST_META = "eva-patient-host";

// One lowercase DNS name with at least two labels: no wildcard, port, path,
// list or IP-literal shortcut can pass.
const PATIENT_HOST_PATTERN =
  /^(?=.{4,253}$)(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z](?:[a-z0-9-]{0,61}[a-z0-9])?$/;

export type PatientHostRequestDecision = "not_patient_host" | "allow" | "deny";

const PATIENT_APP_PATHS = new Set([
  "/planos",
  "/login",
  "/reset-password",
  "/primeiro-acesso",
  "/entrada-clinica",
  "/cliente/saude",
  "/cliente/empresa",
  "/privacidade",
  "/termos",
  // Public account-deletion page (Google Play requirement).
  "/excluir-conta",
]);

// This contains no operational readiness data. It exists solely to provide
// same-SHA release evidence for the public patient surface.
export const PATIENT_RELEASE_PATH = "/releasez";

// Public, read-only price list for the page before login (no session, GET only).
export const PATIENT_PUBLIC_PLANS_API_PATH = "/api/patient-public/plans";

// Public proposal page (/proposta/:token, F50-P): the token goes in a POST body, never a query.
export const PATIENT_PUBLIC_PROPOSAL_API_PATH = "/api/patient-public/proposal";
// One opaque 43-character token, nothing else after the prefix.
const PATIENT_PROPOSAL_PAGE = /^\/proposta\/[A-Za-z0-9_-]{43}$/;

// BFF do app MobiMedical (flag eva.patient_mobile_auth): rotas exatas sob /api/patient-mobile.
export const PATIENT_MOBILE_API_PREFIX = "/api/patient-mobile";
export const PATIENT_MOBILE_API_ROUTES: ReadonlySet<string> = new Set([
  "/session",
  "/refresh",
  "/logout",
  "/otp/request",
  "/otp/verify",
  "/pin",
  "/pin/login",
  "/registration/start",
  "/registration/complete",
  "/company/lookup",
  "/phone/request",
  "/phone/verify",
  "/privacy/accept",
  "/terms/accept",
  "/legal/current",
  "/account/delete-request",
  "/push/register",
  "/proxy",
]);
export function isPatientMobileApiPath(pathname: string): boolean {
  return (
    pathname.startsWith(`${PATIENT_MOBILE_API_PREFIX}/`) &&
    PATIENT_MOBILE_API_ROUTES.has(pathname.slice(PATIENT_MOBILE_API_PREFIX.length))
  );
}

// App-link verification files (apple-app-site-association, assetlinks.json), served by
// patient-well-known-server.ts with content from env.
const PATIENT_WELL_KNOWN_PATHS = new Set([
  "/.well-known/apple-app-site-association",
  "/.well-known/assetlinks.json",
]);

const PATIENT_STATIC_PATHS = new Set(["/favicon.ico", "/robots.txt"]);
const PATIENT_AUTH_PATHS = new Set([
  "/api/patient-auth/session",
  "/api/patient-auth/otp/request",
  "/api/patient-auth/otp/verify",
  "/api/patient-auth/pin",
  "/api/patient-auth/unlock",
  "/api/patient-auth/pin/login",
  "/api/patient-auth/lock",
  "/api/patient-auth/logout",
  "/api/patient-auth/proxy",
  "/api/patient-auth/profile",
  // Conta antiga sem celular (phone_required): cadastra o celular pelo código do WhatsApp.
  "/api/patient-auth/phone/request",
  "/api/patient-auth/phone/verify",
  // Troca de número (eva.troca_numero_otp_duplo, 20261031232930).
  "/api/patient-auth/phone-change/status",
  "/api/patient-auth/phone-change/request",
  "/api/patient-auth/phone-change/verify",
  "/api/patient-auth/privacy/accept",
  "/api/patient-auth/terms/accept",
  "/api/patient-auth/plan/cancel",
  "/api/patient-auth/account/delete-request",
  "/api/patient-auth/billing/accept",
  "/api/patient-auth/proposal/accept",
  "/api/patient-auth/registration/start",
  "/api/patient-auth/registration/complete",
  // Pré-cadastro do site → cadastro preenchido (20261031150000).
  "/api/patient-auth/registration/handoff",
  "/api/patient-auth/site/funnel",
  "/api/patient-auth/company/lookup",
  "/api/patient-auth/company/requests",
  "/api/patient-auth/first-access/redeem",
  "/api/patient-auth/first-access/session",
  "/api/patient-auth/first-access/pin",
  "/api/patient-auth/first-access/unlock",
  "/api/patient-auth/first-access/logout",
]);

/**
 * Normalizes only casing and an optional DNS root dot.  A port is deliberately
 * not stripped: the dedicated surface is valid only for the exact public Host
 * header, not a lookalike or alternate-port origin.
 */
export function normalizePatientHost(host: string | null | undefined): string {
  const normalized = host?.trim().toLowerCase() ?? "";
  return normalized.endsWith(".") ? normalized.slice(0, -1) : normalized;
}

/** Validates a configured host; anything but one plain DNS name falls back to production. */
export function resolvePatientHost(value: string | null | undefined): string {
  const host = normalizePatientHost(value);
  return PATIENT_HOST_PATTERN.test(host) ? host : EVA_PATIENT_HOST;
}

/**
 * The patient host for this server process (runtime env) or for this page
 * (the meta tag SSR wrote).  An explicit env wins, which keeps tests and the
 * patient BFF on the env they were handed.
 */
export function configuredPatientHost(env?: Record<string, string | undefined>): string {
  if (env) return resolvePatientHost(env[EVA_PATIENT_HOST_ENV]);
  if (typeof document !== "undefined") {
    const meta = document.querySelector<HTMLMetaElement>(`meta[name="${EVA_PATIENT_HOST_META}"]`);
    return resolvePatientHost(meta?.content);
  }
  return resolvePatientHost(
    typeof process !== "undefined" ? process.env[EVA_PATIENT_HOST_ENV] : undefined,
  );
}

export function isEvaPatientHost(
  host: string | null | undefined,
  patientHost: string = configuredPatientHost(),
): boolean {
  return normalizePatientHost(host) === patientHost;
}

/**
 * The old patient host (until 26/10). Links already sent by WhatsApp and e-mail point
 * to it. The proxy is expected to 301 it to the brand host; if a request with this Host
 * still reaches the app, it is redirected here too (PR #712, Trem 47), so the staff CRM
 * is never rendered under a patient domain.
 */
export const EVA_PATIENT_LEGACY_HOST = "paciente.yattatecnologia.com";

export type PatientHostRedirect = { location: string; status: 301 | 308 };

/**
 * Only the old production host, and only while the configured host is the production
 * brand host (homologation and any other host never redirect). Same path and query;
 * GET/HEAD get 301, other methods 308 (method and body kept).
 */
export function patientHostRedirect(
  host: string | null | undefined,
  method: string,
  pathname: string,
  search: string,
  patientHost: string = configuredPatientHost(),
): PatientHostRedirect | null {
  if (normalizePatientHost(host) !== EVA_PATIENT_LEGACY_HOST || patientHost !== EVA_PATIENT_HOST)
    return null;
  const keepsMethod = method !== "GET" && method !== "HEAD";
  return {
    location: `https://${patientHost}${pathname}${search}`,
    status: keepsMethod ? 308 : 301,
  };
}

export function isEvaPatientAppPath(pathname: string): boolean {
  return PATIENT_APP_PATHS.has(pathname) || PATIENT_PROPOSAL_PAGE.test(pathname);
}

function isPatientStaticPath(pathname: string): boolean {
  return (
    PATIENT_STATIC_PATHS.has(pathname) ||
    pathname.startsWith("/assets/") ||
    pathname.startsWith("/brand/") ||
    pathname.startsWith("/fonts/")
  );
}

/**
 * Decides whether the Node entry may handle this request.  Static files are
 * needed to render the exact allowed SPA paths, but all other application endpoints
 * and operational routes fail closed on the patient hostname.
 */
export function patientHostRequestDecision(
  host: string | null | undefined,
  pathname: string,
  patientHost: string = configuredPatientHost(),
): PatientHostRequestDecision {
  if (!isEvaPatientHost(host, patientHost)) return "not_patient_host";
  return isEvaPatientAppPath(pathname) ||
    PATIENT_AUTH_PATHS.has(pathname) ||
    isPatientMobileApiPath(pathname) ||
    pathname === "/" ||
    pathname === PATIENT_RELEASE_PATH ||
    pathname === PATIENT_PUBLIC_PLANS_API_PATH ||
    pathname === PATIENT_PUBLIC_PROPOSAL_API_PATH ||
    PATIENT_WELL_KNOWN_PATHS.has(pathname) ||
    isPatientStaticPath(pathname)
    ? "allow"
    : "deny";
}
