// LSX -> EVA patient import (20261024270300). Reads LSX filter-patients page by page and
// hands each page to public.eva_clinic_lsx_import_apply_page. It never writes to LSX: the
// only LSX call is GET filter-patients. EVA -> LSX stays the patient's paid P.A. click.
// Pure library (no Deno globals) so vitest can drive it with fakes.

export const MOBIMEDICAL_LSX_IMPORT_SCOPE = {
  empresaId: "8669ed16-61bf-41e1-a95a-35d27ea2972e",
  productId: "60b8234a-cc43-4976-81ed-2919b3fde541",
} as const;

const PAGE_SIZE = 50;
const MAX_RESPONSE = 1_048_576;
const PROVIDER_HOSTS = new Set([
  "portal.mobimedical.com.br",
  "mobimedicaltelemedicina.lsxmedical.com",
]);

export type ClinicLsxImportMode = "DRY_RUN" | "APPLY";

export type ClinicLsxImportConfig =
  | { enabled: false; error: null }
  | { enabled: false; error: string }
  | {
      enabled: true;
      error: null;
      mode: ClinicLsxImportMode;
      courtesy: boolean;
      pagesPerTick: number;
      refreshMinutes: number;
      /** Reprocessing key: one full APPLY pass per key that re-reads LSX and refills the profile. */
      profileBackfillKey?: string | null;
    };

type RpcClient = {
  rpc(name: string, args?: Record<string, unknown>): Promise<{ data: unknown; error: unknown }>;
};

export type ClinicLsxImportDeps = {
  service: RpcClient;
  fetcher: typeof fetch;
  /** Server-side LSX token for an approved base URL; never logged or returned. */
  resolveToken: () => string;
};

export type ClinicLsxPatient = {
  providerPatientId: string;
  cpf: string;
  name: string;
  phone: string | null;
  providerStatus: "ACTIVE" | "INACTIVE" | null;
  planId: string | null;
  planExpiry: string | null;
  isHolder: boolean;
};

/** Contact and registration data LSX holds for a patient; stays out of the import snapshot. */
export type ClinicLsxPatientProfile = {
  providerPatientId: string;
  cpf: string;
  phone: string | null;
  profile: {
    email: string | null;
    birthDate: string | null;
    gender: "M" | "F" | "O" | null;
    nationality: string | null;
    address: Record<string, string> | null;
  };
};

export type ClinicLsxImportReport = {
  profile?: Record<string, unknown>;
  enabled: boolean;
  mode?: ClinicLsxImportMode;
  idle?: boolean;
  runId?: string;
  runStatus?: string;
  pagesThisTick?: number;
  counters?: Record<string, unknown>;
  providerCount?: number | null;
  missingCount?: number | null;
  courtesy?: { granted: number; failed: number; pendingDependency: boolean; enabled: boolean };
  errorCode?: string;
  externalEffects: false;
};

function fail(code: string): never {
  throw new Error(code);
}

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;

/** Reads the import settings without throwing; a bad value turns the import off (fail closed). */
export function readClinicLsxImportConfig(
  env: (name: string) => string | undefined,
  scope: { empresaId: string; productId: string } = MOBIMEDICAL_LSX_IMPORT_SCOPE,
): ClinicLsxImportConfig {
  if (env("EVA_CLINIC_LSX_IMPORT_ENABLED")?.trim() !== "true")
    return { enabled: false, error: null };
  let authorization: unknown;
  try {
    authorization = JSON.parse(env("EVA_CLINIC_LSX_IMPORT_AUTHORIZATION") ?? "null");
  } catch {
    return { enabled: false, error: "clinic_lsx_import_authorization_invalid" };
  }
  if (
    !authorization ||
    typeof authorization !== "object" ||
    Array.isArray(authorization) ||
    (authorization as Record<string, unknown>).empresaId !== scope.empresaId ||
    (authorization as Record<string, unknown>).productId !== scope.productId ||
    (authorization as Record<string, unknown>).enabled !== true
  )
    return { enabled: false, error: "clinic_lsx_import_authorization_invalid" };
  const rawMode = env("EVA_CLINIC_LSX_IMPORT_MODE")?.trim() || "dry_run";
  if (rawMode !== "dry_run" && rawMode !== "apply")
    return { enabled: false, error: "clinic_lsx_import_mode_invalid" };
  const pages = Number(env("EVA_CLINIC_LSX_IMPORT_PAGES_PER_TICK") || 4);
  const refresh = Number(env("EVA_CLINIC_LSX_IMPORT_REFRESH_MINUTES") || 360);
  if (!Number.isSafeInteger(pages) || pages < 1 || pages > 10)
    return { enabled: false, error: "clinic_lsx_import_pages_invalid" };
  if (!Number.isSafeInteger(refresh) || refresh < 60 || refresh > 10_080)
    return { enabled: false, error: "clinic_lsx_import_refresh_invalid" };
  const mode: ClinicLsxImportMode = rawMode === "apply" ? "APPLY" : "DRY_RUN";
  const rawKey = env("EVA_CLINIC_LSX_IMPORT_PROFILE_BACKFILL_KEY")?.trim() ?? "";
  if (rawKey && !/^[a-z0-9][a-z0-9_.-]{0,39}$/.test(rawKey))
    return { enabled: false, error: "clinic_lsx_import_profile_key_invalid" };
  return {
    enabled: true,
    error: null,
    mode,
    // The courtesy is an EVA grant (no LSX call); it only runs on an APPLY import.
    courtesy: mode === "APPLY" && env("EVA_CLINIC_LSX_IMPORT_COURTESY_ENABLED")?.trim() === "true",
    pagesPerTick: pages,
    refreshMinutes: refresh,
    profileBackfillKey: mode === "APPLY" && rawKey ? rawKey : null,
  };
}

function approvedOrigin(value: unknown): URL {
  if (typeof value !== "string") return fail("clinic_provider_origin_invalid");
  let url: URL;
  try {
    url = new URL(value);
  } catch {
    return fail("clinic_provider_origin_invalid");
  }
  const path = url.pathname.replace(/\/+$/, "") || "/";
  if (
    url.protocol !== "https:" ||
    url.username ||
    url.password ||
    url.port ||
    url.search ||
    url.hash ||
    (path !== "/" && !/^\/api\/clinic$/i.test(path)) ||
    !PROVIDER_HOSTS.has(url.hostname)
  )
    return fail("clinic_provider_origin_invalid");
  return url;
}

function approvedPageLink(value: unknown, origin: string): boolean {
  if (value === null) return true;
  if (typeof value !== "string" || !value.trim()) return false;
  try {
    const link = new URL(value);
    return (
      link.protocol === "https:" &&
      link.origin === origin &&
      !link.username &&
      !link.password &&
      !link.hash
    );
  } catch {
    return false;
  }
}

async function readBoundedJson(response: Response): Promise<unknown> {
  if (Number(response.headers.get("content-length")) > MAX_RESPONSE) {
    await response.body?.cancel();
    fail("clinic_provider_response_too_large");
  }
  if (!response.body) fail("clinic_provider_response_invalid");
  const reader = response.body.getReader();
  const decoder = new TextDecoder();
  let size = 0;
  let body = "";
  try {
    while (true) {
      const part = await reader.read();
      if (part.done) break;
      size += part.value.byteLength;
      if (size > MAX_RESPONSE) {
        await reader.cancel();
        fail("clinic_provider_response_too_large");
      }
      body += decoder.decode(part.value, { stream: true });
    }
    body += decoder.decode();
  } finally {
    reader.releaseLock();
  }
  try {
    return JSON.parse(body) as unknown;
  } catch {
    return fail("clinic_provider_response_invalid");
  }
}

const text = (value: unknown) => (typeof value === "string" ? value.trim() : "");

/** Maps one LSX row to the minimum the import needs. Raw extra fields, tags and e-mail stay out. */
export function normalizeLsxPatient(row: unknown): ClinicLsxPatient | null {
  if (!row || typeof row !== "object" || Array.isArray(row)) return null;
  const source = row as Record<string, unknown>;
  const rawId = source.id;
  const providerPatientId =
    typeof rawId === "number" && Number.isSafeInteger(rawId) && rawId > 0
      ? String(rawId)
      : /^[1-9]\d{0,14}$/.test(text(rawId))
        ? text(rawId)
        : "";
  const name = text(source.name ?? source.full_name)
    .replace(/\s+/g, " ")
    .slice(0, 160);
  if (!providerPatientId || !name) return null;
  const holderCpf = text(source.holder_cpf).replace(/\D/g, "");
  const status = text(source.status).toUpperCase();
  const plan = source.plan_id;
  const expiry = text(source.plan_expiry_date);
  const phone = text(source.phone).replace(/\D/g, "");
  return {
    providerPatientId,
    cpf: text(source.cpf).replace(/\D/g, ""),
    name,
    phone: phone ? phone.slice(-13) : null,
    providerStatus: status === "ACTIVE" || status === "INACTIVE" ? status : null,
    planId:
      typeof plan === "number" && Number.isSafeInteger(plan) && plan >= 0
        ? String(plan)
        : /^\d{1,9}$/.test(text(plan))
          ? text(plan)
          : null,
    planExpiry: /^\d{4}-\d\d-\d\d$/.test(expiry) ? expiry : null,
    isHolder: source.is_holder === false || holderCpf.length > 0 ? false : true,
  };
}

const EMAIL = /^[^\s@]+@[^\s@]+\.[^\s@]+$/;
const clip = (value: unknown, max: number) => text(value).replace(/\s+/g, " ").slice(0, max);

function profileGender(value: unknown): "M" | "F" | "O" | null {
  const v = text(value).toLowerCase().normalize("NFD").replace(/[̀-ͯ]/g, "");
  if (["m", "male", "masculino", "homem"].includes(v)) return "M";
  if (["f", "female", "feminino", "mulher"].includes(v)) return "F";
  if (["o", "other", "outro", "outros", "nao binario", "non-binary"].includes(v)) return "O";
  return null;
}

function profileBirthDate(value: unknown): string | null {
  const v = text(value).slice(0, 10);
  if (!/^\d{4}-\d\d-\d\d$/.test(v)) return null;
  const date = new Date(v + "T00:00:00Z");
  if (Number.isNaN(date.getTime()) || date.toISOString().slice(0, 10) !== v) return null;
  return v >= "1900-01-01" && date.getTime() <= Date.now() ? v : null;
}

const ADDRESS_KEYS: Array<[string, string[], number]> = [
  ["street", ["street", "address", "logradouro", "address_line", "line1"], 160],
  ["number", ["number", "numero", "street_number"], 20],
  ["complement", ["complement", "complemento", "line2"], 80],
  ["neighborhood", ["neighborhood", "district", "bairro"], 80],
  ["city", ["city", "cidade"], 80],
  ["state", ["state", "uf", "estado"], 40],
  ["zipCode", ["zip_code", "zipcode", "postal_code", "cep", "zip"], 12],
];

function profileAddress(source: Record<string, unknown>): Record<string, string> | null {
  const nested = source.address;
  const from =
    nested && typeof nested === "object" && !Array.isArray(nested)
      ? (nested as Record<string, unknown>)
      : source;
  const out: Record<string, string> = {};
  for (const [key, names, max] of ADDRESS_KEYS) {
    for (const name of names) {
      const raw = from[name];
      const value =
        typeof raw === "string" || typeof raw === "number" ? clip(String(raw), max) : "";
      if (value) {
        out[key] = key === "zipCode" ? value.replace(/\D/g, "") || value : value;
        break;
      }
    }
  }
  return Object.keys(out).length ? out : null;
}

/** Contact and registration fields of one LSX row, for the profile RPC only. */
export function normalizeLsxPatientProfile(row: unknown): ClinicLsxPatientProfile | null {
  const patient = normalizeLsxPatient(row);
  if (!patient) return null;
  const source = row as Record<string, unknown>;
  const email = text(source.email).toLowerCase();
  return {
    providerPatientId: patient.providerPatientId,
    cpf: patient.cpf,
    phone: patient.phone,
    profile: {
      email: email && email.length <= 254 && EMAIL.test(email) ? email : null,
      birthDate: profileBirthDate(source.birth_date ?? source.birthdate ?? source.date_of_birth),
      gender: profileGender(source.gender ?? source.sex ?? source.sexo),
      nationality: clip(source.nationality, 60) || null,
      address: profileAddress(source),
    },
  };
}

/** GET filter-patients for one page; the only LSX call of the import. */
export async function readLsxPatientPage(
  fetcher: typeof fetch,
  base: string,
  token: string,
  page: number,
): Promise<{
  count: number;
  hasNext: boolean;
  patients: ClinicLsxPatient[];
  profiles: ClinicLsxPatientProfile[];
  invalidRows: number;
}> {
  const origin = approvedOrigin(base).origin;
  if (!token) fail("clinic_provider_credentials_missing");
  if (!Number.isSafeInteger(page) || page < 1) fail("clinic_lsx_import_page_invalid");
  const response = await fetcher(
    `${origin}/api/clinic/filter-patients/?page=${page}&page_size=${PAGE_SIZE}`,
    {
      method: "GET",
      redirect: "error",
      signal: AbortSignal.timeout(15_000),
      headers: { Authorization: `Bearer ${token}`, Accept: "application/json" },
    },
  );
  if (!response.ok) {
    await response.body?.cancel();
    fail("clinic_provider_unavailable");
  }
  const value = await readBoundedJson(response);
  if (!value || typeof value !== "object" || Array.isArray(value))
    fail("clinic_provider_shape_unsupported");
  const body = value as Record<string, unknown>;
  if (
    !Number.isSafeInteger(body.count) ||
    (body.count as number) < 0 ||
    !Array.isArray(body.results) ||
    body.results.length > PAGE_SIZE ||
    !approvedPageLink(body.next, origin) ||
    !approvedPageLink(body.previous, origin)
  )
    fail("clinic_provider_shape_unsupported");
  const rows = body.results as unknown[];
  const patients = rows
    .map(normalizeLsxPatient)
    .filter((row): row is ClinicLsxPatient => row !== null);
  const profiles = rows
    .map(normalizeLsxPatientProfile)
    .filter((row): row is ClinicLsxPatientProfile => row !== null);
  return {
    count: body.count as number,
    hasNext: body.next !== null,
    patients,
    profiles,
    invalidRows: rows.length - patients.length,
  };
}

function rpcCode(error: unknown): string {
  const record = (error ?? {}) as Record<string, unknown>;
  return typeof record.code === "string" ? record.code : "";
}

/** The courtesy RPC is being created by Frente B; a missing function is a known dependency. */
function missingFunction(error: unknown): boolean {
  const code = rpcCode(error);
  return code === "PGRST202" || code === "42883";
}

async function grantCourtesies(
  deps: ClinicLsxImportDeps,
  scope: { empresaId: string; productId: string },
) {
  const result = { granted: 0, failed: 0, pendingDependency: false, enabled: true };
  const { data, error } = await deps.service.rpc("eva_clinic_lsx_import_courtesy_claim", {
    p_empresa_id: scope.empresaId,
    p_product_id: scope.productId,
    p_limit: 25,
  });
  if (error) fail("clinic_lsx_import_courtesy_claim_failed");
  const records = (data as { records?: unknown })?.records;
  if (!Array.isArray(records) || records.length > 50)
    fail("clinic_lsx_import_courtesy_claim_invalid");
  for (const record of records as Array<Record<string, unknown>>) {
    if (!UUID.test(String(record.receiptId)) || !UUID.test(String(record.clientId)))
      fail("clinic_lsx_import_courtesy_claim_invalid");
    const grant = await deps.service.rpc("eva_clinic_courtesy_grant", {
      p_client_id: record.clientId,
      p_days: 30,
      p_reason: `lsx_import:${record.receiptId}`,
    });
    const missing = Boolean(grant.error) && missingFunction(grant.error);
    const mark = await deps.service.rpc("eva_clinic_lsx_import_courtesy_mark", {
      p_receipt_id: record.receiptId,
      p_granted: !grant.error,
      p_code: grant.error ? (missing ? "courtesy_rpc_missing" : "courtesy_grant_failed") : null,
    });
    if (mark.error) fail("clinic_lsx_import_courtesy_mark_failed");
    if (grant.error) result.failed += 1;
    else result.granted += 1;
    if (missing) {
      // No point calling a function that does not exist for the rest of the batch.
      result.pendingDependency = true;
      break;
    }
  }
  return result;
}

/** One scheduler tick: resume or open a run, read up to N LSX pages, apply them, grant courtesies. */
export async function runClinicLsxImportTick(
  deps: ClinicLsxImportDeps,
  config: ClinicLsxImportConfig,
  scope: { empresaId: string; productId: string } = MOBIMEDICAL_LSX_IMPORT_SCOPE,
): Promise<ClinicLsxImportReport> {
  if (!config.enabled)
    return {
      enabled: false,
      externalEffects: false,
      ...(config.error ? { errorCode: config.error } : {}),
    };
  // A reprocessing key opens (or resumes) one full pass per key; once done it goes idle and
  // the regular refresh below takes over.
  let backfill = false;
  let began = config.profileBackfillKey
    ? await deps.service.rpc("eva_clinic_lsx_import_profile_backfill_start", {
        p_empresa_id: scope.empresaId,
        p_product_id: scope.productId,
        p_key: config.profileBackfillKey,
      })
    : null;
  if (began && !began.error && (began.data as Record<string, unknown>)?.idle !== true)
    backfill = true;
  else began = null;
  const { data: started, error: startError } =
    began ??
    (await deps.service.rpc("eva_clinic_lsx_import_run_start", {
      p_empresa_id: scope.empresaId,
      p_product_id: scope.productId,
      p_mode: config.mode,
      p_min_interval_minutes: config.refreshMinutes,
    }));
  if (startError) {
    const message = String((startError as Record<string, unknown>).message ?? "");
    return {
      enabled: true,
      mode: config.mode,
      externalEffects: false,
      errorCode: /^lsx_import_[a-z_]+$/.test(message) ? message : "clinic_lsx_import_start_failed",
    };
  }
  const run = started as Record<string, unknown>;
  const report: ClinicLsxImportReport = {
    enabled: true,
    mode: config.mode,
    externalEffects: false,
  };
  if (run?.idle === true) report.idle = true;
  else {
    if (
      !UUID.test(String(run?.runId)) ||
      !Number.isSafeInteger(run?.nextPage) ||
      run.mode !== config.mode
    )
      fail("clinic_lsx_import_start_invalid");
    report.runId = String(run.runId);
    let page = run.nextPage as number;
    let pages = 0;
    const token = deps.resolveToken();
    while (pages < config.pagesPerTick) {
      let read;
      try {
        read = await readLsxPatientPage(deps.fetcher, String(run.providerBaseUrl), token, page);
      } catch (error) {
        const code = error instanceof Error ? error.message : "clinic_provider_unavailable";
        // A shape LSX no longer honours closes the run; a transient failure retries next tick.
        if (
          code === "clinic_provider_shape_unsupported" ||
          code === "clinic_provider_origin_invalid"
        ) {
          await deps.service.rpc("eva_clinic_lsx_import_run_fail", {
            p_run_id: report.runId,
            p_error_code: code,
          });
          report.runStatus = "FAILED";
        }
        report.errorCode = code;
        break;
      }
      const { data, error } = await deps.service.rpc("eva_clinic_lsx_import_apply_page", {
        p_run_id: report.runId,
        p_page: page,
        p_patients: read.patients,
        p_next_page: read.hasNext ? page + 1 : null,
        p_provider_count: read.count,
      });
      if (error) fail("clinic_lsx_import_apply_failed");
      const applied = data as Record<string, unknown>;
      if (config.mode === "APPLY") {
        // Data only: fills phone, e-mail and registration data. A failure never loses the page.
        const profile = await deps.service.rpc("eva_clinic_lsx_import_profile_apply_page", {
          p_run_id: report.runId,
          p_patients: read.profiles,
        });
        if (profile.error) {
          report.profile = { errorCode: "clinic_lsx_import_profile_failed" };
          if (backfill && applied.status === "RUNNING")
            await deps.service.rpc("eva_clinic_lsx_import_run_fail", {
              p_run_id: report.runId,
              p_error_code: "clinic_lsx_import_profile_failed",
            });
          report.errorCode = "clinic_lsx_import_profile_failed";
          pages += 1;
          report.runStatus =
            backfill && applied.status === "RUNNING" ? "FAILED" : String(applied.status);
          break;
        }
        report.profile = (profile.data as Record<string, unknown>) ?? {};
      }
      pages += 1;
      report.runStatus = String(applied.status);
      report.counters = (applied.counters as Record<string, unknown>) ?? {};
      if (read.invalidRows > 0)
        report.counters = { ...report.counters, providerRowsUnreadableThisTick: read.invalidRows };
      report.providerCount = (applied.providerCount as number | null) ?? null;
      report.missingCount = (applied.missingCount as number | null) ?? null;
      if (applied.status !== "RUNNING") break;
      page += 1;
    }
    report.pagesThisTick = pages;
  }
  report.courtesy = config.courtesy
    ? await grantCourtesies(deps, scope)
    : { granted: 0, failed: 0, pendingDependency: false, enabled: false };
  return report;
}
