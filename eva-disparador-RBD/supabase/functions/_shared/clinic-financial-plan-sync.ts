const CPF = /^\d{11}$/;
const PAGE_SIZE = 50;
const MAX_RESPONSE = 1_048_576;
const PLAN_IDS = new Set([203, 204, 206]);
const FINANCIAL_STATES = ["PAGANTE", "ATRASADO", "CANCELADO"] as const;
const MANAGED_TAG_LABELS = {
  PAGANTE: "Pagante",
  ATRASADO: "Atrasado",
  CANCELADO: "Cancelado",
  TRIAL: "Degustação",
} as const;
const MANAGED_TAG_KEYS = Object.keys(MANAGED_TAG_LABELS) as Array<keyof typeof MANAGED_TAG_LABELS>;

export type ClinicFinancialPlanInput = {
  clientId: string;
  cpf: string;
  name: string;
  email?: string;
  phone?: string;
  financialStatus: (typeof FINANCIAL_STATES)[number];
  providerPlanId: 203 | 204 | 206 | null;
  /** Exclusive coverage end; an ISO timestamp with an explicit timezone. */
  coverageUntil: string | null;
  holderCpf?: string;
  providerPatientId?: number;
  trialId?: string;
  /**
   * Degustação (20261026210000): while PAGANTE by the free trial, LSX gets the managed
   * "Degustação" tag instead of "Pagante". Only valid with PAGANTE.
   */
  lsxTag?: "TRIAL";
  /** Durable EVA sync lease used to recover a possibly-created patient. */
  provisioningId?: string;
  version: string;
  allowCreate: boolean;
  /**
   * The EVA binding came from the LSX import (20261024270300) and LSX does not carry the
   * EVA markers yet: a paid provision stamps them on the existing providerPatientId (never
   * creates a patient), with the same phone guard as the adoption of #741.
   */
  importedBinding?: boolean;
};

type Config = { base: string; token: string };
/**
 * provider_toggle: EVA calls LSX toggle-patient-status (needs the LSX-side
 * "inativar pacientes" permission). manual_review: EVA never deactivates in
 * LSX; a non-paying ACTIVE patient fails with a review code so C-Level can act.
 */
export type ClinicSuspensionMode = "provider_toggle" | "manual_review";
export type ClinicFinancialPlanOptions = { suspension?: ClinicSuspensionMode };
export const CLINIC_SUSPENSION_REVIEW_REQUIRED = "clinic_patient_suspension_manual_review_required";
export const CLINIC_STATUS_TOGGLE_FORBIDDEN = "clinic_patient_status_toggle_forbidden";
/** LSX answered a business refusal (4xx) to a patient creation: nothing was created. */
export const CLINIC_PROVIDER_REJECTED = "clinic_provider_rejected";
type PatientRow = Record<string, unknown> & { id: number; cpf: string };
type Tag = { id: number; name: string };
type Result = { patientId: number; tagId: number; receiptHash: string };

function fail(code: string): never {
  throw new Error(code);
}

function approvedBase(value: string): URL {
  let url: URL;
  try {
    url = new URL(value);
  } catch {
    return fail("clinic_provider_origin_invalid");
  }
  if (
    url.protocol !== "https:" ||
    url.username ||
    url.password ||
    url.port ||
    url.search ||
    url.hash ||
    url.pathname !== "/" ||
    !["portal.mobimedical.com.br", "mobimedicaltelemedicina.lsxmedical.com"].includes(url.hostname)
  )
    return fail("clinic_provider_origin_invalid");
  return url;
}

function validCpf(value: string): boolean {
  if (!CPF.test(value) || /^(\d)\1{10}$/.test(value)) return false;
  let sum = 0;
  for (let i = 0; i < 9; i++) sum += Number(value[i]) * (10 - i);
  let digit = (sum * 10) % 11;
  if (digit === 10) digit = 0;
  if (digit !== Number(value[9])) return false;
  sum = 0;
  for (let i = 0; i < 10; i++) sum += Number(value[i]) * (11 - i);
  digit = (sum * 10) % 11;
  if (digit === 10) digit = 0;
  return digit === Number(value[10]);
}

const SAO_PAULO_DATE = new Intl.DateTimeFormat("en-CA", {
  timeZone: "America/Sao_Paulo",
  year: "numeric",
  month: "2-digit",
  day: "2-digit",
});

function providerDate(value: string | null): string | null {
  if (value === null) return null;
  if (!/^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(?:\.\d{1,9})?(?:Z|[+-]\d\d:\d\d)$/.test(value))
    return fail("clinic_coverage_until_invalid");
  const instant = Date.parse(value);
  if (!Number.isFinite(instant)) return fail("clinic_coverage_until_invalid");
  // LSX stores date-only expiries. For an exclusive bound, the final covered
  // instant is one millisecond earlier; its São Paulo calendar date is the
  // provider expiry day. Coverage ends at São Paulo midnight (03:00Z) since
  // 20261019230100; the UTC date of 02:59Z would grant one extra day.
  return SAO_PAULO_DATE.format(new Date(instant - 1));
}

function validate(input: ClinicFinancialPlanInput, mode: string, config: Config) {
  if (
    !input ||
    typeof input !== "object" ||
    !/^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i.test(
      input.clientId,
    ) ||
    !validCpf(input.cpf) ||
    !input.name ||
    input.name.length > 180 ||
    !FINANCIAL_STATES.includes(input.financialStatus) ||
    !["provision", "reconcile"].includes(mode) ||
    typeof input.allowCreate !== "boolean" ||
    !/^[0-9a-f]{64}$/.test(input.version) ||
    !config?.token ||
    (input.providerPlanId !== null &&
      (!PLAN_IDS.has(input.providerPlanId) || !Number.isSafeInteger(input.providerPlanId))) ||
    (input.financialStatus === "PAGANTE" && (!input.providerPlanId || !input.coverageUntil)) ||
    (input.financialStatus !== "PAGANTE" && input.providerPlanId !== null) ||
    (input.holderCpf !== undefined && !validCpf(input.holderCpf)) ||
    (input.providerPatientId !== undefined &&
      (!Number.isSafeInteger(input.providerPatientId) || input.providerPatientId <= 0)) ||
    (input.trialId !== undefined &&
      !/^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i.test(
        input.trialId,
      )) ||
    (input.provisioningId !== undefined &&
      !/^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i.test(
        input.provisioningId,
      )) ||
    (input.allowCreate && !input.provisioningId) ||
    (input.importedBinding !== undefined && typeof input.importedBinding !== "boolean") ||
    (input.lsxTag !== undefined &&
      (input.lsxTag !== "TRIAL" || input.financialStatus !== "PAGANTE")) ||
    (input.importedBinding === true &&
      (input.allowCreate || !input.provisioningId || input.providerPatientId === undefined))
  )
    fail("clinic_financial_plan_input_invalid");
  const expiry = providerDate(input.coverageUntil);
  if (input.financialStatus === "PAGANTE" && !expiry) fail("clinic_coverage_until_invalid");
  if (input.financialStatus !== "PAGANTE" && input.coverageUntil !== null)
    fail("clinic_coverage_until_invalid");
  return { base: approvedBase(config.base), expiry };
}

async function request(
  fetcher: typeof fetch,
  config: Config,
  path: string,
  init: RequestInit = {},
): Promise<unknown> {
  const base = approvedBase(config.base);
  const response = await fetcher(`${base.origin}${path}`, {
    ...init,
    redirect: "error",
    signal: AbortSignal.timeout(15_000),
    headers: {
      Authorization: `Bearer ${config.token}`,
      Accept: "application/json",
      "Content-Type": "application/json",
      ...(init.headers ?? {}),
    },
  });
  if (!response.ok) {
    await response.body?.cancel();
    if (response.status === 403 && path.includes("toggle-patient-status"))
      fail(CLINIC_STATUS_TOGGLE_FORBIDDEN);
    // E.g. LSX plan 206 refusing a dependent beyond its limit (Familiar + pessoa adicional).
    if ([400, 409, 422].includes(response.status) && path.includes("create-patient"))
      fail(CLINIC_PROVIDER_REJECTED);
    console.error(
      JSON.stringify({
        event: "clinic_provider_http_error",
        status: response.status,
        path: path.split("?")[0],
      }),
    );
    fail("clinic_provider_unavailable");
  }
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

function pageRows(value: unknown): PatientRow[] {
  if (!value || typeof value !== "object" || Array.isArray(value))
    return fail("clinic_patient_lookup_invalid");
  const page = value as Record<string, unknown>;
  if (
    !Number.isSafeInteger(page.count) ||
    (page.count as number) < 0 ||
    (page.count as number) > 1 ||
    page.next !== null ||
    page.previous !== null ||
    !Array.isArray(page.results) ||
    page.results.length !== page.count
  )
    return fail("clinic_patient_lookup_ambiguous");
  return page.results.map((value) => {
    if (!value || typeof value !== "object" || Array.isArray(value))
      return fail("clinic_patient_lookup_invalid");
    const row = value as PatientRow;
    if (!Number.isSafeInteger(row.id) || row.id <= 0 || typeof row.cpf !== "string")
      return fail("clinic_patient_lookup_invalid");
    return row;
  });
}

async function lookup(
  fetcher: typeof fetch,
  config: Config,
  input: ClinicFinancialPlanInput,
  marker: "eva_client_id" | "eva_trial_id",
) {
  const params = new URLSearchParams({ cpf: input.cpf, page: "1", page_size: String(PAGE_SIZE) });
  params.set(
    `extra_fields__${marker}`,
    marker === "eva_trial_id" ? input.trialId! : input.clientId,
  );
  return pageRows(await request(fetcher, config, `/api/clinic/filter-patients/?${params}`));
}

async function lookupCreateLease(
  fetcher: typeof fetch,
  config: Config,
  input: ClinicFinancialPlanInput,
) {
  if (!input.provisioningId) fail("clinic_financial_plan_input_invalid");
  const params = new URLSearchParams({ cpf: input.cpf, page: "1", page_size: String(PAGE_SIZE) });
  params.set("extra_fields__eva_client_id", input.clientId);
  params.set("extra_fields__eva_financial_sync_id", input.provisioningId);
  return pageRows(await request(fetcher, config, `/api/clinic/filter-patients/?${params}`));
}

async function lookupCpf(fetcher: typeof fetch, config: Config, cpf: string) {
  const params = new URLSearchParams({ cpf, page: "1", page_size: String(PAGE_SIZE) });
  return pageRows(await request(fetcher, config, `/api/clinic/filter-patients/?${params}`));
}

function boundPatient(
  rows: PatientRow[],
  input: ClinicFinancialPlanInput,
  binding: "existing" | "create_lease" = "existing",
): PatientRow | null {
  if (rows.length === 0) return null;
  const row = rows[0];
  if (row.cpf.replace(/[.\-\s]/g, "") !== input.cpf) fail("clinic_patient_identity_drift");
  const fields = row.extra_fields as Record<string, unknown> | null | undefined;
  if (binding === "create_lease") {
    if (
      !(input.allowCreate || input.importedBinding === true) ||
      !input.provisioningId ||
      fields?.eva_client_id !== input.clientId ||
      fields?.eva_financial_sync_id !== input.provisioningId
    )
      fail("clinic_patient_identity_drift");
  } else {
    if (input.providerPatientId === undefined || row.id !== input.providerPatientId)
      fail("clinic_patient_binding_required");
    if (
      input.trialId
        ? fields?.eva_trial_id !== input.trialId
        : fields?.eva_client_id !== input.clientId
    )
      fail("clinic_patient_identity_drift");
  }
  return row;
}

function tags(value: unknown): Tag[] {
  if (!value || typeof value !== "object" || Array.isArray(value))
    return fail("clinic_tags_invalid");
  const page = value as Record<string, unknown>;
  if (
    !Number.isSafeInteger(page.count) ||
    (page.count as number) < 0 ||
    (page.count as number) > PAGE_SIZE ||
    page.next !== null ||
    page.previous !== null ||
    !Array.isArray(page.results) ||
    page.results.length !== page.count
  )
    return fail("clinic_tags_ambiguous");
  const result = page.results.map((item) => {
    if (
      !item ||
      typeof item !== "object" ||
      Array.isArray(item) ||
      !Number.isSafeInteger((item as any).id) ||
      (item as any).id <= 0 ||
      typeof (item as any).name !== "string"
    )
      return fail("clinic_tags_invalid");
    return { id: (item as any).id as number, name: (item as any).name as string };
  });
  if (new Set(result.map((tag) => tag.id)).size !== result.length) fail("clinic_tags_ambiguous");
  return result;
}

async function resolveTag(
  fetcher: typeof fetch,
  config: Config,
  mode: "provision" | "reconcile",
  name: string,
): Promise<Tag> {
  const listed = tags(
    await request(fetcher, config, `/api/clinic/patient-tags/?page=1&page_size=${PAGE_SIZE}`),
  );
  const label = MANAGED_TAG_LABELS[name as keyof typeof MANAGED_TAG_LABELS];
  if (!label) fail("clinic_managed_tag_invalid");
  const normalize = (value: string) =>
    value
      .normalize("NFD")
      .replace(/[\u0300-\u036f]/g, "")
      .toLocaleLowerCase("pt-BR")
      .trim();
  const matches = listed.filter((tag) => normalize(tag.name) === normalize(label));
  if (matches.length > 1) fail("clinic_managed_tag_ambiguous");
  if (matches[0]) return matches[0];
  if (mode === "reconcile") fail("clinic_managed_tag_missing");
  const created = await request(fetcher, config, "/api/clinic/create-tag/", {
    method: "POST",
    body: JSON.stringify({ name: label }),
  });
  if (
    !created ||
    typeof created !== "object" ||
    Array.isArray(created) ||
    !Number.isSafeInteger((created as any).id) ||
    (created as any).id <= 0 ||
    typeof (created as any).name !== "string" ||
    normalize((created as any).name) !== normalize(label)
  )
    fail("clinic_managed_tag_invalid");
  return { id: (created as any).id, name: (created as any).name };
}

function rowTags(row: PatientRow): number[] {
  if (
    !Array.isArray(row.tags) ||
    !row.tags.every((id) => Number.isSafeInteger(id) && id > 0) ||
    new Set(row.tags).size !== row.tags.length
  )
    fail("clinic_patient_tags_invalid");
  return row.tags as number[];
}

function stateMatches(
  row: PatientRow,
  input: ClinicFinancialPlanInput,
  expiry: string | null,
  tagId: number,
): boolean {
  const ids = rowTags(row);
  const expectedActive = input.financialStatus === "PAGANTE";
  const expectedPlan = expectedActive ? input.providerPlanId : 0;
  const actualPlan = row.plan_id === null ? 0 : row.plan_id;
  const expiryMatches = !expectedActive || row.plan_expiry_date === expiry;
  const holderMatches = input.holderCpf
    ? row.is_holder === false &&
      typeof row.holder_cpf === "string" &&
      row.holder_cpf.replace(/[.\-\s]/g, "") === input.holderCpf
    : row.is_holder === true;
  return (
    row.status === (expectedActive ? "ACTIVE" : "INACTIVE") &&
    actualPlan === expectedPlan &&
    expiryMatches &&
    holderMatches &&
    ids.includes(tagId)
  );
}

async function receiptHash(
  input: ClinicFinancialPlanInput,
  patientId: number,
  tagId: number,
  expiry: string | null,
): Promise<string> {
  const canonical = JSON.stringify({
    clientId: input.clientId,
    version: input.version,
    patientId,
    planId: input.providerPlanId,
    status: input.financialStatus,
    expiry,
    holderCpf: input.holderCpf ?? null,
    tagId,
  });
  const digest = new Uint8Array(
    await crypto.subtle.digest("SHA-256", new TextEncoder().encode(canonical)),
  );
  return Array.from(digest, (byte) => byte.toString(16).padStart(2, "0")).join("");
}

function lastDigits(value: unknown, size = 8) {
  return typeof value === "string" ? value.replace(/\D/g, "").slice(-size) : "";
}

/**
 * Adopts the single LSX patient with this CPF that EVA did not create. Only a
 * paid provision may do it, and a phone already on file in LSX must be the
 * patient's verified EVA phone (compared without the ninth digit).
 */
async function adoptExistingPatient(
  fetcher: typeof fetch,
  config: Config,
  input: ClinicFinancialPlanInput,
  mode: "provision" | "reconcile",
  byCpf: PatientRow[],
): Promise<PatientRow> {
  const imported = input.importedBinding === true;
  if (
    mode !== "provision" ||
    input.financialStatus !== "PAGANTE" ||
    !input.provisioningId ||
    (imported
      ? input.allowCreate || input.providerPatientId === undefined
      : !input.allowCreate || input.providerPatientId !== undefined)
  )
    fail("clinic_patient_unbound_denied");
  if (byCpf.length !== 1) fail("clinic_patient_identity_ambiguous");
  const existing = byCpf[0];
  if (existing.cpf.replace(/[.\-\s]/g, "") !== input.cpf) fail("clinic_patient_identity_drift");
  // An imported binding names the exact LSX patient; another one, or one already marked
  // for another EVA client, is drift and never a takeover.
  const existingMarker = (existing.extra_fields as Record<string, unknown> | null | undefined)
    ?.eva_client_id;
  if (
    imported &&
    (existing.id !== input.providerPatientId ||
      (existingMarker !== undefined &&
        existingMarker !== null &&
        existingMarker !== input.clientId))
  )
    fail("clinic_patient_identity_drift");
  const lsxPhone = lastDigits(existing.phone);
  if (lsxPhone && lsxPhone !== lastDigits(input.phone)) fail("clinic_patient_adopt_phone_mismatch");
  const fields = (existing.extra_fields as Record<string, unknown> | null | undefined) ?? {};
  await request(fetcher, config, "/api/clinic/update-patient/", {
    method: "PATCH",
    body: JSON.stringify({
      cpf: input.cpf,
      ...(input.phone && !lsxPhone ? { phone: input.phone } : {}),
      extra_fields: {
        ...fields,
        eva_client_id: input.clientId,
        eva_financial_sync_id: input.provisioningId,
      },
    }),
  });
  const leaseRows = await lookupCreateLease(fetcher, config, input);
  if (leaseRows.length > 1) fail("clinic_patient_identity_ambiguous");
  const adopted = boundPatient(leaseRows, input, "create_lease");
  if (!adopted || adopted.id !== existing.id) fail("clinic_patient_adopt_unverified");
  return adopted;
}

/** Applies or verifies EVA-authorized financial state in the LSX clinical directory. */
export async function syncClinicFinancialPlan(
  fetcher: typeof fetch,
  config: Config,
  input: ClinicFinancialPlanInput,
  mode: "provision" | "reconcile",
  options: ClinicFinancialPlanOptions = {},
): Promise<Result> {
  const suspension = options.suspension ?? "provider_toggle";
  if (suspension !== "provider_toggle" && suspension !== "manual_review")
    fail("clinic_suspension_mode_invalid");
  const { expiry } = validate(input, mode, config);
  // Only a still-ACTIVE non-paying patient awaits manual LSX inactivation.
  const awaitingManualSuspension = (row: PatientRow) =>
    suspension === "manual_review" &&
    input.financialStatus !== "PAGANTE" &&
    row.status === "ACTIVE";
  let row: PatientRow | null;
  const marker = input.trialId ? "eva_trial_id" : "eva_client_id";
  let leaseBound = false;
  if (mode === "reconcile" && input.allowCreate && input.providerPatientId === undefined) {
    // After a lost create response the clinical provider ID may not yet have
    // been committed in EVA. Discover it only through the exact, current
    // client + sync-lease marker pair, never via CPF or an older client marker.
    const leaseRows = await lookupCreateLease(fetcher, config, input);
    if (leaseRows.length > 1) fail("clinic_patient_identity_ambiguous");
    row = boundPatient(leaseRows, input, "create_lease");
    leaseBound = row !== null;
    if (!row) fail("clinic_patient_missing");
  } else if (mode === "provision" && input.providerPatientId === undefined) {
    // A paid provision with no EVA binding yet binds no LSX row by marker alone: a row with this
    // client's marker was stamped by an earlier attempt whose sync was reset, and a row
    // without it means LSX ignored the extra_fields filter. Both go through the CPF
    // adoption below, which re-proves the patient under this sync lease.
    row = null;
  } else {
    const owned = await lookup(fetcher, config, input, marker);
    if (owned.length > 1) fail("clinic_patient_identity_ambiguous");
    row = boundPatient(owned, input);
  }

  if (!row) {
    const byCpf = await lookupCpf(fetcher, config, input.cpf);
    if (byCpf.length > 0) {
      // A patient registered in LSX outside EVA (by the team, or an older test)
      // is adopted on a paid provision: the same update-patient call stamps the
      // EVA client + sync-lease markers, and the lease lookup below proves the
      // binding exactly as for a patient EVA created itself. A row already marked for
      // another EVA client is never taken over.
      const owner = (byCpf[0]?.extra_fields as Record<string, unknown> | null | undefined)
        ?.eva_client_id;
      if (byCpf.length === 1 && owner != null && owner !== input.clientId)
        fail("clinic_patient_identity_drift");
      row = await adoptExistingPatient(fetcher, config, input, mode, byCpf);
      leaseBound = true;
    } else if (mode === "reconcile") fail("clinic_patient_missing");
  }
  if (!row) {
    if (input.financialStatus !== "PAGANTE" || !input.allowCreate)
      fail("clinic_financial_patient_creation_denied");
    if (input.providerPatientId !== undefined) fail("clinic_patient_binding_required");
  }

  const targetTag = await resolveTag(
    fetcher,
    config,
    mode,
    input.lsxTag === "TRIAL" ? "TRIAL" : input.financialStatus,
  );
  if (!row) {
    await request(fetcher, config, "/api/clinic/create-patient/", {
      method: "POST",
      body: JSON.stringify({
        name: input.name,
        cpf: input.cpf,
        ...(input.email ? { email: input.email } : {}),
        ...(input.phone ? { phone: input.phone } : {}),
        plan_id: input.providerPlanId,
        ...(input.holderCpf ? { holder_cpf: input.holderCpf } : {}),
        plan_expiry_date: expiry,
        tags: [targetTag.id],
        extra_fields: {
          eva_client_id: input.clientId,
          eva_financial_sync_id: input.provisioningId,
          ...(input.trialId ? { eva_trial_id: input.trialId } : {}),
        },
        no_email: true,
      }),
    });
    const leaseRows = await lookupCreateLease(fetcher, config, input);
    if (leaseRows.length > 1) fail("clinic_patient_identity_ambiguous");
    row = boundPatient(leaseRows, input, "create_lease");
    if (!row) fail("clinic_patient_create_unverified");
    leaseBound = true;
  }

  const ids = rowTags(row);
  const managed = new Set(
    (
      await Promise.all(MANAGED_TAG_KEYS.map((name) => resolveTag(fetcher, config, mode, name)))
    ).map((tag) => tag.id),
  );
  const desiredTags = [...ids.filter((id) => !managed.has(id)), targetTag.id].filter(
    (id, i, all) => all.indexOf(id) === i,
  );
  if (mode === "reconcile") {
    if (
      awaitingManualSuspension(row) &&
      stateMatches({ ...row, status: "INACTIVE" }, input, expiry, targetTag.id) &&
      ids.length === desiredTags.length &&
      ids.every((id) => desiredTags.includes(id))
    )
      fail(CLINIC_SUSPENSION_REVIEW_REQUIRED);
    if (
      !stateMatches(row, input, expiry, targetTag.id) ||
      ids.length !== desiredTags.length ||
      ids.some((id) => !desiredTags.includes(id))
    )
      fail("clinic_financial_plan_reconciliation_required");
    return {
      patientId: row.id,
      tagId: targetTag.id,
      receiptHash: await receiptHash(input, row.id, targetTag.id, expiry),
    };
  }

  const active = input.financialStatus === "PAGANTE";
  const patch: Record<string, unknown> = {
    cpf: input.cpf,
    plan_id: active ? input.providerPlanId : 0,
    tags: desiredTags,
  };
  if (active) {
    patch.plan_expiry_date = expiry;
    patch.holder_cpf = input.holderCpf ?? null;
  }
  const alreadyState = row.status === (active ? "ACTIVE" : "INACTIVE");
  const alreadyPlan =
    (row.plan_id === null ? 0 : row.plan_id) === (active ? input.providerPlanId : 0);
  const existingExpiry = active
    ? row.plan_expiry_date === expiry
    : row.plan_expiry_date == null || row.plan_expiry_date === "";
  const holderMatches = input.holderCpf
    ? row.is_holder === false &&
      typeof row.holder_cpf === "string" &&
      row.holder_cpf.replace(/[.\-\s]/g, "") === input.holderCpf
    : row.is_holder === true;
  if (
    !alreadyPlan ||
    !existingExpiry ||
    !holderMatches ||
    ids.length !== desiredTags.length ||
    ids.some((id) => !desiredTags.includes(id))
  ) {
    await request(fetcher, config, "/api/clinic/update-patient/", {
      method: "PATCH",
      body: JSON.stringify(patch),
    });
  }
  // Plan removal and the financial tag above still apply; only the LSX
  // deactivation is left to a person, and no receipt is produced for it.
  if (!alreadyState && awaitingManualSuspension(row)) fail(CLINIC_SUSPENSION_REVIEW_REQUIRED);
  if (!alreadyState) {
    await request(fetcher, config, "/api/clinic/toggle-patient-status/", {
      method: "POST",
      body: JSON.stringify({ cpf: input.cpf, active }),
    });
  }
  const finalRows = leaseBound
    ? await lookupCreateLease(fetcher, config, input)
    : await lookup(fetcher, config, input, marker);
  const final = boundPatient(finalRows, input, leaseBound ? "create_lease" : "existing");
  if (!final || !stateMatches(final, input, expiry, targetTag.id))
    fail("clinic_financial_plan_final_verification_failed");
  const finalIds = rowTags(final);
  if (finalIds.length !== desiredTags.length || desiredTags.some((id) => !finalIds.includes(id)))
    fail("clinic_financial_plan_final_verification_failed");
  return {
    patientId: final.id,
    tagId: targetTag.id,
    receiptHash: await receiptHash(input, final.id, targetTag.id, expiry),
  };
}
