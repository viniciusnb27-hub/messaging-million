// MobMedical API client (Deno). Pure library — do not add Deno.serve here.
// Follows the same fetch/error pattern as _shared/whatsappProvider.ts.

export class MobMedicalError extends Error {
  constructor(
    public status: number,
    public raw: string,
    message: string,
  ) {
    super(message);
  }
}

export interface MedicalConfig {
  base: string;
  token: string;
}

export interface ConfigOverride {
  base?: string;
  token?: string;
}

export interface Specialty {
  id: number | string;
  name: string;
  price?: number | string | null;
  [k: string]: unknown;
}

export interface Doctor {
  id: number | string;
  name: string;
  specialty?: string | number | null;
  price?: number | string | null;
  is_real?: boolean;
  [k: string]: unknown;
}

export interface ConsultationResult {
  success: boolean;
  consultation_code?: string;
  consultation_id?: string | number;
  scheduled_for?: string;
  patient_link?: string;
  is_paid?: boolean;
  price?: number | string | null;
  [k: string]: unknown;
}

export interface MagicLinkResult {
  magic_link: string;
  expires_at?: string;
  message?: string;
  [k: string]: unknown;
}

export interface EmergencyConsultationInput {
  cpf: string;
  /** Must be EVA-owned and validated by the caller; never accept it from a browser unchecked. */
  external_url?: string;
}

export interface EmergencyConsultationResult {
  magic_link: string;
  consultation_code: string;
  created: boolean;
  /** The documented emergency flow keeps the link valid while the consultation remains open. */
  expires_at: null;
  external_url?: string;
}

const DEFAULT_MOBIMEDICAL_ORIGIN = "https://portal.mobimedical.com.br";
const EXTRA_ALLOWED_ORIGINS_ENV = "EVA_MOBIMEDICAL_ALLOWED_ORIGINS";
const MEDICAL_API_TOKEN_ENV = "MEDICAL_API_TOKEN";

type RuntimeWithDeno = typeof globalThis & {
  Deno?: { env?: { get?: (name: string) => string | undefined } };
};

function isPrivateOrLocalHost(hostname: string): boolean {
  const host = hostname.toLowerCase().replace(/\.$/, "");
  return (
    host === "localhost" ||
    host.endsWith(".localhost") ||
    host === "local" ||
    host.endsWith(".local") ||
    /^\d{1,3}(?:\.\d{1,3}){3}$/.test(host) ||
    host.startsWith("[")
  );
}

function parseAllowedOrigin(value: string, source: "configured" | "environment"): URL {
  let parsed: URL;
  try {
    parsed = new URL(value);
  } catch {
    throw new MobMedicalError(500, "", "Private clinic credentials are required");
  }

  const pathname = parsed.pathname.replace(/\/+$/, "") || "/";
  const allowedPath =
    source === "configured"
      ? /^\/api\/clinic$/i.test(pathname) || pathname === "/"
      : pathname === "/";
  if (
    parsed.protocol !== "https:" ||
    parsed.username ||
    parsed.password ||
    parsed.search ||
    parsed.hash ||
    isPrivateOrLocalHost(parsed.hostname) ||
    !parsed.hostname.includes(".") ||
    !allowedPath
  ) {
    throw new MobMedicalError(500, "", "Private clinic credentials are required");
  }
  return parsed;
}

function allowedOrigins(): Set<string> {
  const origins = new Set<string>([DEFAULT_MOBIMEDICAL_ORIGIN]);
  const configured = (globalThis as RuntimeWithDeno).Deno?.env?.get?.(EXTRA_ALLOWED_ORIGINS_ENV);
  if (!configured?.trim()) return origins;

  for (const entry of configured.split(",")) {
    const value = entry.trim();
    if (!value) throw new MobMedicalError(500, "", "Private clinic credentials are required");
    const parsed = parseAllowedOrigin(value, "environment");
    if (parsed.pathname !== "/") {
      throw new MobMedicalError(500, "", "Private clinic credentials are required");
    }
    origins.add(parsed.origin);
  }
  return origins;
}

/**
 * Verifies a provider-issued session URL before an EVA handler redirects a patient to it.
 * The adapter deliberately does not follow or resolve this URL: it is an opaque session URL.
 */
export function assertApprovedProviderSessionUrl(value: string): string {
  const raw = String(value ?? "").trim();
  if (!raw || /\p{Cc}/u.test(raw)) {
    throw new MobMedicalError(502, "", "Provider returned an invalid session URL");
  }
  let parsed: URL;
  try {
    parsed = new URL(raw);
  } catch {
    throw new MobMedicalError(502, "", "Provider returned an invalid session URL");
  }

  if (
    parsed.protocol !== "https:" ||
    parsed.username ||
    parsed.password ||
    parsed.hash ||
    isPrivateOrLocalHost(parsed.hostname) ||
    !allowedOrigins().has(parsed.origin)
  ) {
    throw new MobMedicalError(502, "", "Provider returned an unapproved session URL");
  }
  return parsed.toString();
}

function emergencyConsultationResult(value: unknown): EmergencyConsultationResult {
  if (!value || typeof value !== "object" || Array.isArray(value)) {
    throw new MobMedicalError(502, "", "Provider returned an invalid emergency consultation");
  }
  const source = value as Record<string, unknown>;
  const consultationCode =
    typeof source.consultation_code === "string" ? source.consultation_code.trim() : "";
  if (!consultationCode || typeof source.created !== "boolean" || source.expires_at !== null) {
    throw new MobMedicalError(502, "", "Provider returned an invalid emergency consultation");
  }
  return {
    magic_link: assertApprovedProviderSessionUrl(
      typeof source.magic_link === "string" ? source.magic_link : "",
    ),
    consultation_code: consultationCode,
    created: source.created,
    expires_at: null,
    ...(typeof source.external_url === "string" ? { external_url: source.external_url } : {}),
  };
}

function normalizeBase(value: string): string {
  const parsed = parseAllowedOrigin(String(value ?? "").trim(), "configured");
  if (!allowedOrigins().has(parsed.origin)) {
    throw new MobMedicalError(500, "", "Private clinic credentials are required");
  }
  return parsed.origin;
}

export function getMedicalConfig(overrideBase?: string, overrideToken?: string): MedicalConfig {
  const rawBase = overrideBase?.trim() ?? "";
  const rawToken = overrideToken?.trim() ?? "";
  const token = String(rawToken ?? "").trim();
  if (!rawBase || !token) {
    throw new MobMedicalError(500, "", "Private clinic credentials are required");
  }
  const base = normalizeBase(rawBase);
  return { base, token };
}

/**
 * Resolves the one server-side MobiMedical credential for live clinical calls.
 * Callers must still authorize the exact tenant, product, beneficiary and provider
 * before using this config. The returned token stays in memory and is never logged.
 */
export function getMedicalApiToken(): string {
  const token = (globalThis as RuntimeWithDeno).Deno?.env?.get?.(MEDICAL_API_TOKEN_ENV)?.trim();
  if (!token) {
    throw new MobMedicalError(409, "", "Private clinic credentials are required");
  }
  return token;
}

export function getMedicalConfigFromEnv(base: string): MedicalConfig {
  return getMedicalConfig(base, getMedicalApiToken());
}

function authHeaders(token: string): Record<string, string> {
  return { Authorization: `Bearer ${token}`, "Content-Type": "application/json" };
}

// A hung LSX call must fail inside the Edge (and its catch must run) before
// the patient BFF gives up at 30 s; without a deadline the Edge could be
// killed mid-call and leave a P.A. attempt in COMMIT_PENDING.
const MEDICAL_FETCH_TIMEOUT_MS = 12_000;

async function medicalFetch(label: string, url: string, init: RequestInit): Promise<any> {
  const response = await fetch(url, {
    ...init,
    redirect: "error",
    signal: init.signal ?? AbortSignal.timeout(MEDICAL_FETCH_TIMEOUT_MS),
  });
  const raw = await response.text();
  console.log(
    JSON.stringify({ event: "mobmedical_response", operation: label, status: response.status }),
  );
  let data: any = {};
  try {
    data = raw ? JSON.parse(raw) : {};
  } catch {
    data = { raw };
  }
  if (!response.ok)
    throw new MobMedicalError(response.status, raw, `${label} failed (${response.status})`);
  return data;
}

function buildQuery(params: Record<string, unknown>): string {
  const sp = new URLSearchParams();
  for (const [k, v] of Object.entries(params ?? {})) {
    if (v === undefined || v === null) continue;
    sp.append(k, typeof v === "string" ? v : String(v));
  }
  const s = sp.toString();
  return s ? `?${s}` : "";
}

// ---------- PACIENTES ----------

export interface CreatePatientInput {
  name: string;
  cpf: string;
  email?: string;
  birth_date?: string;
  phone?: string;
  gender?: string;
  holder_cpf?: string;
  tags?: unknown;
  extra_fields?: Record<string, unknown>;
  address?: Record<string, unknown>;
  no_email?: boolean;
  [k: string]: unknown;
}

export async function createPatient(input: CreatePatientInput, cfg?: ConfigOverride) {
  const { base, token } = getMedicalConfig(cfg?.base, cfg?.token);
  return medicalFetch("createPatient", `${base}/api/clinic/create-patient/`, {
    method: "POST",
    headers: authHeaders(token),
    body: JSON.stringify(input),
  });
}

export async function loginPatient(
  params: { cpf: string },
  cfg?: ConfigOverride,
): Promise<MagicLinkResult> {
  const { base, token } = getMedicalConfig(cfg?.base, cfg?.token);
  return medicalFetch("loginPatient", `${base}/api/clinic/login-patient/`, {
    method: "POST",
    headers: authHeaders(token),
    body: JSON.stringify({ cpf: params.cpf }),
  });
}

export interface UpdatePatientInput extends Record<string, unknown> {
  cpf: string;
}

export async function updatePatient(
  input: UpdatePatientInput,
  cfg?: ConfigOverride,
  method: "PUT" | "PATCH" = "PATCH",
) {
  const { base, token } = getMedicalConfig(cfg?.base, cfg?.token);
  return medicalFetch("updatePatient", `${base}/api/clinic/update-patient/`, {
    method,
    headers: authHeaders(token),
    body: JSON.stringify(input),
  });
}

export async function togglePatientStatus(
  params: { cpf: string; active: boolean },
  cfg?: ConfigOverride,
) {
  const { base, token } = getMedicalConfig(cfg?.base, cfg?.token);
  return medicalFetch("togglePatientStatus", `${base}/api/clinic/toggle-patient-status/`, {
    method: "POST",
    headers: authHeaders(token),
    body: JSON.stringify({ cpf: params.cpf, active: params.active }),
  });
}

export async function filterPatients(params: Record<string, unknown>, cfg?: ConfigOverride) {
  const { base, token } = getMedicalConfig(cfg?.base, cfg?.token);
  return medicalFetch(
    "filterPatients",
    `${base}/api/clinic/filter-patients/${buildQuery(params)}`,
    {
      method: "GET",
      headers: authHeaders(token),
    },
  );
}

export interface ConsultationHistoryParams extends Record<string, unknown> {
  cpf: string;
}

export async function consultationHistory(params: ConsultationHistoryParams, cfg?: ConfigOverride) {
  const { base, token } = getMedicalConfig(cfg?.base, cfg?.token);
  return medicalFetch(
    "consultationHistory",
    `${base}/api/clinic/consultation-history/${buildQuery(params)}`,
    {
      method: "GET",
      headers: authHeaders(token),
    },
  );
}

// ---------- AGENDAMENTO ----------

export async function listSpecialties(cfg?: ConfigOverride): Promise<Specialty[]> {
  const { base, token } = getMedicalConfig(cfg?.base, cfg?.token);
  return medicalFetch("listSpecialties", `${base}/api/clinic/scheduling/specialties/`, {
    method: "GET",
    headers: authHeaders(token),
  });
}

export async function listBusinessDays(
  params: { specialty: number | string; patient_cpf?: string },
  cfg?: ConfigOverride,
): Promise<string[]> {
  const { base, token } = getMedicalConfig(cfg?.base, cfg?.token);
  return medicalFetch("listBusinessDays", `${base}/api/clinic/scheduling/business-days/`, {
    method: "POST",
    headers: authHeaders(token),
    body: JSON.stringify(params),
  });
}

export async function listAvailableTimes(
  params: { specialty: number | string; date: string; patient_cpf?: string },
  cfg?: ConfigOverride,
): Promise<string[]> {
  const { base, token } = getMedicalConfig(cfg?.base, cfg?.token);
  return medicalFetch("listAvailableTimes", `${base}/api/clinic/scheduling/available-times/`, {
    method: "POST",
    headers: authHeaders(token),
    body: JSON.stringify(params),
  });
}

export async function listDoctors(
  params: { specialty: number | string; date: string; time: string },
  cfg?: ConfigOverride,
): Promise<Doctor[]> {
  const { base, token } = getMedicalConfig(cfg?.base, cfg?.token);
  return medicalFetch("listDoctors", `${base}/api/clinic/scheduling/doctors/`, {
    method: "POST",
    headers: authHeaders(token),
    body: JSON.stringify(params),
  });
}

export interface CreateConsultationInput {
  patient_cpf: string;
  specialty_id: number | string;
  date: string;
  time: string;
  doctor_id?: number | string;
  is_real_doctor?: boolean;
  is_paid?: boolean;
}

export async function createConsultation(
  input: CreateConsultationInput,
  cfg?: ConfigOverride,
): Promise<ConsultationResult> {
  const { base, token } = getMedicalConfig(cfg?.base, cfg?.token);
  return medicalFetch("createConsultation", `${base}/api/clinic/scheduling/create-consultation/`, {
    method: "POST",
    headers: authHeaders(token),
    body: JSON.stringify(input),
  });
}

export interface UpdatePaymentStatusInput {
  consultation_code?: string;
  consultation_id?: string | number;
  is_paid: boolean;
  patient_cpf?: string;
}

export async function updatePaymentStatus(input: UpdatePaymentStatusInput, cfg?: ConfigOverride) {
  const { base, token } = getMedicalConfig(cfg?.base, cfg?.token);
  return medicalFetch(
    "updatePaymentStatus",
    `${base}/api/clinic/scheduling/update-payment-status/`,
    {
      method: "POST",
      headers: authHeaders(token),
      body: JSON.stringify(input),
    },
  );
}

export async function createEmergencyConsultation(
  input: EmergencyConsultationInput,
  cfg?: ConfigOverride,
): Promise<EmergencyConsultationResult> {
  const { base, token } = getMedicalConfig(cfg?.base, cfg?.token);
  const response = await medicalFetch(
    "createEmergencyConsultation",
    `${base}/api/clinic/create-emergency-consultation/`,
    {
      method: "POST",
      headers: authHeaders(token),
      body: JSON.stringify(input),
    },
  );
  return emergencyConsultationResult(response);
}

export interface CancelEmergencyConsultationInput {
  /** Read by the caller from EVA's own open session; never taken from a browser. */
  consultation_code: string;
}

/**
 * Documented answers of cancel-emergency-consultation. ENDED covers both the
 * cancellation done by this call (canceled: true) and a consultation that had
 * already ended (canceled: false, current status): the call is retry-safe.
 */
export type CancelEmergencyConsultationResult =
  | { outcome: "ENDED"; consultation_code: string; status: string; canceled: boolean }
  /** 409: a professional is already attending; only the clinic can end it. */
  | { outcome: "IN_CARE" }
  /** 400: the code is not an emergency (PA) consultation. */
  | { outcome: "NOT_EMERGENCY" }
  /** 404: the consultation does not exist or belongs to another clinic. */
  | { outcome: "NOT_FOUND" };

const CANCEL_CONSULTATION_CODE_RE = /^[^\s\p{Cc}]{1,180}$/u;
const CANCEL_STATUS_RE = /^[A-Z][A-Z_]{0,39}$/;

function cancelEmergencyConsultationResult(
  value: unknown,
  consultationCode: string,
): CancelEmergencyConsultationResult {
  if (!value || typeof value !== "object" || Array.isArray(value)) {
    throw new MobMedicalError(502, "", "Provider returned an invalid cancellation");
  }
  const source = value as Record<string, unknown>;
  // The documented 200 echoes the code; tolerate its absence (or a number), but an
  // answer about another consultation is never applied to this session.
  const echoed = source.consultation_code;
  const otherConsultation =
    echoed !== undefined && echoed !== null && String(echoed).trim() !== consultationCode.trim();
  const status = typeof source.status === "string" ? source.status.trim().toUpperCase() : "";
  if (otherConsultation || typeof source.canceled !== "boolean" || !CANCEL_STATUS_RE.test(status)) {
    throw new MobMedicalError(502, "", "Provider returned an invalid cancellation");
  }
  return {
    outcome: "ENDED",
    consultation_code: consultationCode,
    status,
    canceled: source.canceled,
  };
}

/**
 * Ends an emergency (PA) consultation that is still waiting in the queue. The
 * provider records it as a queue abandonment and the patient's link stops working.
 * Throws MobMedicalError for every other answer (401/403/5xx, an invalid body,
 * timeout or network failure): nothing is known to have changed, and a retry is
 * safe because the provider endpoint is idempotent.
 */
export async function cancelEmergencyConsultation(
  input: CancelEmergencyConsultationInput,
  cfg?: ConfigOverride,
): Promise<CancelEmergencyConsultationResult> {
  const consultationCode = String(input?.consultation_code ?? "");
  if (!CANCEL_CONSULTATION_CODE_RE.test(consultationCode)) {
    throw new MobMedicalError(400, "", "Invalid consultation code");
  }
  const { base, token } = getMedicalConfig(cfg?.base, cfg?.token);
  let response: unknown;
  try {
    response = await medicalFetch(
      "cancelEmergencyConsultation",
      `${base}/api/clinic/cancel-emergency-consultation/`,
      {
        method: "POST",
        headers: authHeaders(token),
        body: JSON.stringify({ consultation_code: consultationCode }),
      },
    );
  } catch (error) {
    if (error instanceof MobMedicalError) {
      if (error.status === 409) return { outcome: "IN_CARE" };
      if (error.status === 400) return { outcome: "NOT_EMERGENCY" };
      if (error.status === 404) return { outcome: "NOT_FOUND" };
      // The provider body is never carried forward: it may echo patient data.
      throw new MobMedicalError(error.status, "", error.message);
    }
    // Timeout (AbortSignal), redirect refusal or network failure.
    throw new MobMedicalError(503, "", "cancelEmergencyConsultation unavailable");
  }
  return cancelEmergencyConsultationResult(response, consultationCode);
}

// ---------- TAGS ----------

export async function createTag(params: { name: string }, cfg?: ConfigOverride) {
  const { base, token } = getMedicalConfig(cfg?.base, cfg?.token);
  return medicalFetch("createTag", `${base}/api/clinic/create-tag/`, {
    method: "POST",
    headers: authHeaders(token),
    body: JSON.stringify({ name: params.name }),
  });
}

export async function updateTag(
  params: { id: string | number; name: string },
  cfg?: ConfigOverride,
  method: "PUT" | "PATCH" = "PATCH",
) {
  const { base, token } = getMedicalConfig(cfg?.base, cfg?.token);
  return medicalFetch("updateTag", `${base}/api/clinic/update-tag/`, {
    method,
    headers: authHeaders(token),
    body: JSON.stringify(params),
  });
}

export async function deleteTag(params: { id: string | number }, cfg?: ConfigOverride) {
  const { base, token } = getMedicalConfig(cfg?.base, cfg?.token);
  return medicalFetch("deleteTag", `${base}/api/clinic/delete-tag/`, {
    method: "DELETE",
    headers: authHeaders(token),
    body: JSON.stringify(params),
  });
}

export async function listPatientTags(cfg?: ConfigOverride) {
  const { base, token } = getMedicalConfig(cfg?.base, cfg?.token);
  return medicalFetch("listPatientTags", `${base}/api/clinic/patient-tags/`, {
    method: "GET",
    headers: authHeaders(token),
  });
}
