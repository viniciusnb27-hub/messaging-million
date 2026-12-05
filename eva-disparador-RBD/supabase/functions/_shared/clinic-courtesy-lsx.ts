// Cortesia da Diretoria -> LSX (20261026200100). The Diretoria turns a patient's courtesy on
// or off in EVA; for a patient imported from LSX whose binding is not stamped yet (no EVA
// marker in LSX, no CPF in clear in EVA) the change is queued in
// private.eva_clinic_courtesy_lsx_jobs and applied here: the LSX patient is found by its id
// in filter-patients, proven by the SHA-256 of its CPF, then update-patient sets the
// courtesy plan (Individual 203 until the last day) or removes it, and toggle-patient-status
// activates or inactivates it. Tags, holder and extra_fields stay with the financial sync.
// Pure library (no Deno globals) so vitest can drive it with fakes.

import type { ClinicSuspensionMode } from "./clinic-financial-plan-sync.ts";

export const MOBIMEDICAL_COURTESY_LSX_SCOPE = {
  empresaId: "8669ed16-61bf-41e1-a95a-35d27ea2972e",
  productId: "60b8234a-cc43-4976-81ed-2919b3fde541",
} as const;

const PAGE_SIZE = 50;
const MAX_PAGES = 40;
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;
const HASH = /^[0-9a-f]{64}$/;
const CODE = /^[a-z0-9_]{1,80}$/;

type RpcClient = {
  rpc(name: string, args?: Record<string, unknown>): Promise<{ data: unknown; error: unknown }>;
};

/** LSX calls through the Edge adapter (_shared/mobmedical.ts); the token stays inside it. */
export type CourtesyLsxApi = {
  page(page: number): Promise<unknown>;
  filterByCpf(cpf: string): Promise<unknown>;
  update(body: Record<string, unknown>): Promise<unknown>;
  toggle(body: { cpf: string; active: boolean }): Promise<unknown>;
};

export type ClinicCourtesyLsxDeps = {
  service: RpcClient;
  lsxFor(providerBaseUrl: string): CourtesyLsxApi;
  sha256Hex(value: string): Promise<string>;
};

export type CourtesyLsxRecord = {
  jobId: string;
  leaseId: string;
  clientId: string;
  providerPatientId: number;
  cpfSha256: string;
  active: boolean;
  providerPlanId: 203 | null;
  coverageUntil: string | null;
};

export type CourtesyLsxOutcome = {
  outcome: "VERIFIED" | "RETRY" | "FAILED" | "REVIEW";
  code: string;
};

export type ClinicCourtesyLsxReport = {
  claimed: number;
  skippedAtClaim: number;
  outcomes: Record<string, number>;
  codes: Record<string, number>;
  /** The pass stopped before finishing every record (claim/finish RPC failed). */
  errorCode?: string;
};

type LsxRow = Record<string, unknown> & { id: number; cpf: string };

function fail(code: string): never {
  throw new Error(code);
}

const digits = (value: unknown) => (typeof value === "string" ? value.replace(/\D/g, "") : "");

const SAO_PAULO_DATE = new Intl.DateTimeFormat("en-CA", {
  timeZone: "America/Sao_Paulo",
  year: "numeric",
  month: "2-digit",
  day: "2-digit",
});

/** LSX keeps the last covered day: the São Paulo date one millisecond before the end. */
export function lsxExpiry(coverageUntil: string): string {
  const instant = Date.parse(coverageUntil);
  if (!Number.isFinite(instant)) fail("lsx_coverage_until_invalid");
  return SAO_PAULO_DATE.format(new Date(instant - 1));
}

function rowsOf(value: unknown): { rows: LsxRow[]; hasNext: boolean } {
  if (!value || typeof value !== "object" || Array.isArray(value))
    fail("lsx_patient_lookup_invalid");
  const page = value as Record<string, unknown>;
  if (!Array.isArray(page.results) || page.results.length > PAGE_SIZE)
    fail("lsx_patient_lookup_invalid");
  const rows = (page.results as unknown[]).flatMap((item) => {
    if (!item || typeof item !== "object" || Array.isArray(item)) return [];
    const row = item as LsxRow;
    return Number.isSafeInteger(row.id) && row.id > 0 && typeof row.cpf === "string" ? [row] : [];
  });
  return { rows, hasNext: Boolean(page.next) };
}

/** Pages filter-patients until every wanted LSX id is found (bounded). */
export async function findLsxPatients(
  lsx: CourtesyLsxApi,
  ids: number[],
): Promise<Map<number, LsxRow>> {
  const wanted = new Set(ids);
  const found = new Map<number, LsxRow>();
  for (let page = 1; page <= MAX_PAGES && found.size < wanted.size; page++) {
    const { rows, hasNext } = rowsOf(await lsx.page(page));
    for (const row of rows) if (wanted.has(row.id)) found.set(row.id, row);
    if (!hasNext) break;
  }
  return found;
}

function planOf(row: LsxRow): number {
  const plan = row.plan_id;
  if (plan === null || plan === undefined || plan === "") return 0;
  const value = typeof plan === "number" ? plan : Number(plan);
  return Number.isSafeInteger(value) ? value : -1;
}

function matches(row: LsxRow, record: CourtesyLsxRecord, expiry: string | null): boolean {
  if (row.status !== (record.active ? "ACTIVE" : "INACTIVE")) return false;
  if (planOf(row) !== (record.active ? record.providerPlanId : 0)) return false;
  return !record.active || row.plan_expiry_date === expiry;
}

function httpStatus(error: unknown): number | null {
  const status = (error as { status?: unknown } | null)?.status;
  return typeof status === "number" && Number.isInteger(status) ? status : null;
}

/** Applies one claimed record. Never throws. */
export async function applyCourtesyToLsx(
  lsx: CourtesyLsxApi,
  record: CourtesyLsxRecord,
  row: LsxRow | undefined,
  sha256Hex: (value: string) => Promise<string>,
  suspension: ClinicSuspensionMode,
): Promise<CourtesyLsxOutcome> {
  let step: "read" | "update" | "toggle" = "read";
  try {
    if (!row) return { outcome: "FAILED", code: "lsx_patient_not_found" };
    const cpf = digits(row.cpf);
    if (cpf.length !== 11 || (await sha256Hex(cpf)) !== record.cpfSha256)
      return { outcome: "FAILED", code: "lsx_patient_identity_drift" };
    const marker = (row.extra_fields as Record<string, unknown> | null | undefined)?.eva_client_id;
    if (marker !== undefined && marker !== null && marker !== "" && marker !== record.clientId)
      return { outcome: "FAILED", code: "lsx_patient_marked_other_client" };
    // The courtesy is an Individual plan of the holder; a dependent row needs a person.
    if (row.is_holder === false || digits(row.holder_cpf).length > 0)
      return { outcome: "REVIEW", code: "lsx_patient_dependent" };

    const expiry = record.active && record.coverageUntil ? lsxExpiry(record.coverageUntil) : null;
    if (matches(row, record, expiry)) return { outcome: "VERIFIED", code: "already_in_sync" };

    const desiredPlan = record.active ? record.providerPlanId : 0;
    if (planOf(row) !== desiredPlan || (record.active && row.plan_expiry_date !== expiry)) {
      step = "update";
      await lsx.update({
        cpf,
        plan_id: desiredPlan,
        ...(record.active ? { plan_expiry_date: expiry } : {}),
      });
    }
    const desiredStatus = record.active ? "ACTIVE" : "INACTIVE";
    if (row.status !== desiredStatus) {
      // manual_review: EVA never inactivates in LSX; the plan is already removed above.
      if (!record.active && suspension === "manual_review")
        return { outcome: "REVIEW", code: "lsx_suspension_manual_review" };
      step = "toggle";
      await lsx.toggle({ cpf, active: record.active });
    }
    step = "read";
    const after = rowsOf(await lsx.filterByCpf(cpf)).rows.filter((item) => item.id === row.id);
    if (after.length !== 1 || !matches(after[0], record, expiry))
      return { outcome: "RETRY", code: "lsx_update_unverified" };
    return { outcome: "VERIFIED", code: "updated" };
  } catch (error) {
    const status = httpStatus(error);
    if (step === "toggle" && status === 403)
      return { outcome: "REVIEW", code: "lsx_status_toggle_forbidden" };
    if (status === 401 || status === 403) return { outcome: "FAILED", code: "lsx_unauthorized" };
    if (step !== "read" && (status === 400 || status === 422))
      return { outcome: "FAILED", code: "lsx_update_rejected" };
    if (error instanceof Error && CODE.test(error.message) && error.message.startsWith("lsx_"))
      return { outcome: "RETRY", code: error.message };
    return { outcome: "RETRY", code: "lsx_unavailable" };
  }
}

function parseRecord(value: unknown): CourtesyLsxRecord | null {
  if (!value || typeof value !== "object" || Array.isArray(value)) return null;
  const v = value as Record<string, unknown>;
  const pid = Number(v.providerPatientId);
  if (
    typeof v.jobId !== "string" ||
    !UUID.test(v.jobId) ||
    typeof v.leaseId !== "string" ||
    !UUID.test(v.leaseId) ||
    typeof v.clientId !== "string" ||
    !UUID.test(v.clientId) ||
    !Number.isSafeInteger(pid) ||
    pid <= 0 ||
    typeof v.cpfSha256 !== "string" ||
    !HASH.test(v.cpfSha256) ||
    typeof v.active !== "boolean"
  )
    return null;
  if (v.active) {
    if (Number(v.providerPlanId) !== 203 || typeof v.coverageUntil !== "string") return null;
    if (!Number.isFinite(Date.parse(v.coverageUntil))) return null;
  } else if (v.providerPlanId != null || v.coverageUntil != null) return null;
  return {
    jobId: v.jobId,
    leaseId: v.leaseId,
    clientId: v.clientId,
    providerPatientId: pid,
    cpfSha256: v.cpfSha256,
    active: v.active,
    providerPlanId: v.active ? 203 : null,
    coverageUntil: v.active ? (v.coverageUntil as string) : null,
  };
}

async function rpc(service: RpcClient, name: string, args: Record<string, unknown>) {
  const { data, error } = await service.rpc(name, args);
  if (error) fail(`${name.replace(/^eva_clinic_courtesy_lsx_/, "courtesy_lsx_")}_failed`);
  return data;
}

/** One pass: claim, find the LSX patients, apply and finish each record. Counters only. */
export async function runClinicCourtesyLsxTick(
  deps: ClinicCourtesyLsxDeps,
  scope: { empresaId: string; productId: string; suspension: ClinicSuspensionMode },
  limit = 10,
): Promise<ClinicCourtesyLsxReport> {
  const claim = (await rpc(deps.service, "eva_clinic_courtesy_lsx_claim", {
    p_empresa_id: scope.empresaId,
    p_product_id: scope.productId,
    p_limit: limit,
  })) as Record<string, unknown> | null;
  const raw = Array.isArray(claim?.records) ? (claim.records as unknown[]) : [];
  const report: ClinicCourtesyLsxReport = {
    claimed: raw.length,
    skippedAtClaim: typeof claim?.skipped === "number" ? claim.skipped : 0,
    outcomes: {},
    codes: {},
  };
  if (raw.length === 0) return report;

  const records = raw.map(parseRecord);
  let lsx: CourtesyLsxApi | null = null;
  let rows = new Map<number, LsxRow>();
  let setupCode: string | null = null;
  try {
    lsx = deps.lsxFor(String(claim?.providerBaseUrl ?? ""));
    rows = await findLsxPatients(
      lsx,
      records.flatMap((record) => (record ? [record.providerPatientId] : [])),
    );
  } catch (error) {
    setupCode =
      error instanceof Error && CODE.test(error.message) && error.message.startsWith("lsx_")
        ? error.message
        : "lsx_unavailable";
  }

  for (const [index, record] of records.entries()) {
    const item = raw[index] as Record<string, unknown> | null;
    let result: CourtesyLsxOutcome;
    if (!record) result = { outcome: "FAILED", code: "courtesy_lsx_record_invalid" };
    else if (!lsx || setupCode) result = { outcome: "RETRY", code: setupCode ?? "lsx_unavailable" };
    else
      result = await applyCourtesyToLsx(
        lsx,
        record,
        rows.get(record.providerPatientId),
        deps.sha256Hex,
        scope.suspension,
      );
    report.outcomes[result.outcome] = (report.outcomes[result.outcome] ?? 0) + 1;
    report.codes[result.code] = (report.codes[result.code] ?? 0) + 1;
    if (typeof item?.jobId !== "string" || typeof item?.leaseId !== "string") continue;
    await rpc(deps.service, "eva_clinic_courtesy_lsx_finish", {
      p_job_id: item.jobId,
      p_lease_id: item.leaseId,
      p_outcome: result.outcome,
      p_code: result.code,
    });
  }
  return report;
}

/** Same pass, but a failure is a report code: it never stops the caller's other work. */
export async function runClinicCourtesyLsxTickSafely(
  deps: ClinicCourtesyLsxDeps,
  scope: { empresaId: string; productId: string; suspension: ClinicSuspensionMode },
  limit = 10,
): Promise<ClinicCourtesyLsxReport> {
  try {
    return await runClinicCourtesyLsxTick(deps, scope, limit);
  } catch (error) {
    const code =
      error instanceof Error && CODE.test(error.message) ? error.message : "courtesy_lsx_failed";
    console.error(JSON.stringify({ event: "clinic_courtesy_lsx_failed", code }));
    return { claimed: 0, skippedAtClaim: 0, outcomes: {}, codes: {}, errorCode: code };
  }
}

export { sha256Hex } from "./hash.ts";
