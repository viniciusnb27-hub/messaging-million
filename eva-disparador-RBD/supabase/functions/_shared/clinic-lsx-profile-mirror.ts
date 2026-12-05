// EVA -> LSX patient profile mirror (20261025200000). The EVA is the source of the patient's
// name, e-mail and phone: each confirmed change queued in
// private.eva_clinic_lsx_profile_mirror_jobs is applied with LSX update-patient. The CPF is the
// key and is never changed; plan, tags, holder and extra_fields stay with the financial sync.
// Pure library (no Deno globals) so vitest can drive it with fakes.

export const MOBIMEDICAL_LSX_PROFILE_MIRROR_SCOPE = {
  empresaId: "8669ed16-61bf-41e1-a95a-35d27ea2972e",
  productId: "60b8234a-cc43-4976-81ed-2919b3fde541",
} as const;

export const PROFILE_FIELDS = ["name", "email", "phone"] as const;
export type ProfileField = (typeof PROFILE_FIELDS)[number];
export type Profile = Partial<Record<ProfileField, string>>;

type RpcClient = {
  rpc(name: string, args?: Record<string, unknown>): Promise<{ data: unknown; error: unknown }>;
};

/** LSX calls through the Edge adapter (_shared/mobmedical.ts); the token stays inside it. */
export type LsxPatientApi = {
  filterByCpf(cpf: string): Promise<unknown>;
  update(body: Record<string, unknown>): Promise<unknown>;
};

export type ClinicLsxProfileMirrorDeps = {
  service: RpcClient;
  /** Builds the adapter for the approved base URL returned by the claim. */
  lsxFor(providerBaseUrl: string): LsxPatientApi;
};

export type MirrorRecord = {
  jobId: string;
  leaseId: string;
  clientId: string;
  dryRun: boolean;
  cpf: string;
  providerPatientId?: string;
  profile: Profile;
};

export type MirrorOutcome = {
  outcome: "SUCCEEDED" | "SKIPPED" | "RETRY" | "FAILED";
  code: string;
  providerPatientId?: string;
  fields: ProfileField[];
};

export type ClinicLsxProfileMirrorReport = {
  enabled: boolean;
  claimed: number;
  skippedAtClaim: number;
  outcomes: Record<string, number>;
  codes: Record<string, number>;
  errorCode?: string;
};

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;
const CODE = /^[a-z0-9_]{1,80}$/;

function fail(code: string): never {
  throw new Error(code);
}

export type LsxRow = Record<string, unknown> & { id: number; cpf: string };

const digits = (value: unknown) => (typeof value === "string" ? value.replace(/\D/g, "") : "");
const spaced = (value: unknown) =>
  typeof value === "string" ? value.replace(/\s+/g, " ").trim() : "";

/** National number: without the Brazilian country code. */
function nationalPhone(value: unknown): string {
  const d = digits(value);
  return d.length >= 12 && d.startsWith("55") ? d.slice(2) : d;
}

/** Fields whose LSX value differs from the confirmed EVA value. */
export function divergentFields(row: Record<string, unknown>, profile: Profile): ProfileField[] {
  const out: ProfileField[] = [];
  if (profile.name && spaced(row.name) !== spaced(profile.name)) out.push("name");
  if (profile.email && spaced(row.email).toLowerCase() !== spaced(profile.email).toLowerCase())
    out.push("email");
  if (profile.phone && nationalPhone(row.phone) !== nationalPhone(profile.phone)) out.push("phone");
  return out;
}

/** LSX may reformat what it stores: a field counts as applied when it reads back equivalent. */
function applied(row: Record<string, unknown>, profile: Profile, field: ProfileField): boolean {
  if (field === "name")
    return (
      spaced(row.name).toLocaleLowerCase("pt-BR") ===
      spaced(profile.name).toLocaleLowerCase("pt-BR")
    );
  if (field === "email")
    return spaced(row.email).toLowerCase() === spaced(profile.email).toLowerCase();
  const lsx = digits(row.phone);
  return lsx.length >= 8 && lsx.slice(-8) === digits(profile.phone).slice(-8);
}

/** The single LSX patient with this CPF; more than one is never guessed (also used by the post-consultation pull). */
export function onlyRow(value: unknown): LsxRow | null | "ambiguous" {
  let rows: unknown[];
  if (Array.isArray(value)) rows = value;
  else if (
    value &&
    typeof value === "object" &&
    Array.isArray((value as Record<string, unknown>).results)
  ) {
    const page = value as Record<string, unknown>;
    if (typeof page.count === "number" && page.count > 1) return "ambiguous";
    if (page.next) return "ambiguous";
    rows = page.results as unknown[];
  } else return fail("lsx_patient_lookup_invalid");
  if (rows.length > 1) return "ambiguous";
  if (rows.length === 0) return null;
  const row = rows[0];
  if (!row || typeof row !== "object" || Array.isArray(row)) fail("lsx_patient_lookup_invalid");
  const r = row as LsxRow;
  if (!Number.isSafeInteger(r.id) || r.id <= 0 || typeof r.cpf !== "string")
    fail("lsx_patient_lookup_invalid");
  return r;
}

/** HTTP status from the adapter's error (MobMedicalError carries it); null for network/timeout. */
function httpStatus(error: unknown): number | null {
  const status = (error as { status?: unknown } | null)?.status;
  return typeof status === "number" && Number.isInteger(status) ? status : null;
}

export function classify(error: unknown, writing: boolean): MirrorOutcome {
  if (error instanceof Error && CODE.test(error.message) && error.message.startsWith("lsx_"))
    return { outcome: "RETRY", code: error.message, fields: [] };
  const status = httpStatus(error);
  if (status === 401 || status === 403)
    return { outcome: "FAILED", code: "lsx_unauthorized", fields: [] };
  if (writing && (status === 400 || status === 422))
    return { outcome: "FAILED", code: "lsx_update_rejected", fields: [] };
  if (status === 404) return { outcome: "FAILED", code: "lsx_endpoint_not_found", fields: [] };
  return { outcome: "RETRY", code: "lsx_unavailable", fields: [] };
}

/** Applies (or, in a dry run, only compares) one claimed record. Never throws. */
export async function mirrorOne(lsx: LsxPatientApi, record: MirrorRecord): Promise<MirrorOutcome> {
  let writing = false;
  try {
    const found = onlyRow(await lsx.filterByCpf(record.cpf));
    if (found === "ambiguous")
      return { outcome: "SKIPPED", code: "lsx_patient_ambiguous", fields: [] };
    if (!found) return { outcome: "SKIPPED", code: "lsx_patient_not_found", fields: [] };
    const providerPatientId = String(found.id);
    if (digits(found.cpf) !== record.cpf)
      return { outcome: "SKIPPED", code: "lsx_patient_identity_drift", fields: [] };
    if (record.providerPatientId && record.providerPatientId !== providerPatientId)
      return { outcome: "SKIPPED", code: "lsx_patient_binding_mismatch", fields: [] };
    // A patient marked for another EVA client is never touched.
    const marker = (found.extra_fields as Record<string, unknown> | null | undefined)
      ?.eva_client_id;
    if (marker !== undefined && marker !== null && marker !== "" && marker !== record.clientId)
      return { outcome: "SKIPPED", code: "lsx_patient_marked_other_client", fields: [] };

    const fields = divergentFields(found, record.profile);
    if (fields.length === 0)
      return { outcome: "SUCCEEDED", code: "already_in_sync", providerPatientId, fields };
    if (record.dryRun)
      return { outcome: "SUCCEEDED", code: "dry_run_divergent", providerPatientId, fields };

    writing = true;
    const body: Record<string, unknown> = { cpf: record.cpf };
    for (const field of fields) body[field] = record.profile[field];
    await lsx.update(body);
    writing = false;

    const after = onlyRow(await lsx.filterByCpf(record.cpf));
    if (!after || after === "ambiguous" || String(after.id) !== providerPatientId)
      return { outcome: "RETRY", code: "lsx_update_unverified", providerPatientId, fields };
    if (!fields.every((field) => applied(after, record.profile, field)))
      return { outcome: "RETRY", code: "lsx_update_unverified", providerPatientId, fields };
    return { outcome: "SUCCEEDED", code: "updated", providerPatientId, fields };
  } catch (error) {
    return classify(error, writing);
  }
}

function parseRecord(value: unknown): MirrorRecord | null {
  if (!value || typeof value !== "object" || Array.isArray(value)) return null;
  const v = value as Record<string, unknown>;
  const profile: Profile = {};
  const source = (v.profile ?? {}) as Record<string, unknown>;
  for (const field of PROFILE_FIELDS) {
    const item = source[field];
    if (typeof item === "string" && item.trim() && item.length <= 254) profile[field] = item.trim();
  }
  if (
    typeof v.jobId !== "string" ||
    !UUID.test(v.jobId) ||
    typeof v.leaseId !== "string" ||
    !UUID.test(v.leaseId) ||
    typeof v.clientId !== "string" ||
    !UUID.test(v.clientId) ||
    typeof v.cpf !== "string" ||
    !/^\d{11}$/.test(v.cpf) ||
    (v.providerPatientId !== undefined &&
      (typeof v.providerPatientId !== "string" || !/^[1-9]\d{0,14}$/.test(v.providerPatientId))) ||
    Object.keys(profile).length === 0
  )
    return null;
  return {
    jobId: v.jobId,
    leaseId: v.leaseId,
    clientId: v.clientId,
    dryRun: v.dryRun === true,
    cpf: v.cpf,
    ...(typeof v.providerPatientId === "string" ? { providerPatientId: v.providerPatientId } : {}),
    profile,
  };
}

async function rpc(service: RpcClient, name: string, args: Record<string, unknown>) {
  const { data, error } = await service.rpc(name, args);
  if (error)
    fail(`${name.replace(/^eva_clinic_lsx_profile_mirror_/, "lsx_profile_mirror_")}_failed`);
  return data;
}

/** One scheduler tick: claim, mirror each record, finish each record. Counters only. */
export async function runClinicLsxProfileMirrorTick(
  deps: ClinicLsxProfileMirrorDeps,
  scope: { empresaId: string; productId: string } = MOBIMEDICAL_LSX_PROFILE_MIRROR_SCOPE,
  limit = 10,
): Promise<ClinicLsxProfileMirrorReport> {
  const claim = (await rpc(deps.service, "eva_clinic_lsx_profile_mirror_claim", {
    p_empresa_id: scope.empresaId,
    p_product_id: scope.productId,
    p_limit: limit,
  })) as Record<string, unknown> | null;
  const report: ClinicLsxProfileMirrorReport = {
    enabled: claim?.enabled === true,
    claimed: 0,
    skippedAtClaim: typeof claim?.skipped === "number" ? claim.skipped : 0,
    outcomes: {},
    codes: {},
  };
  if (!report.enabled) return report;
  const records = Array.isArray(claim?.records) ? claim.records : [];
  report.claimed = records.length;
  if (records.length === 0) return report;

  let lsx: LsxPatientApi | null = null;
  let configCode: string | null = null;
  try {
    lsx = deps.lsxFor(String(claim?.providerBaseUrl ?? ""));
  } catch {
    configCode = "lsx_config_invalid";
  }

  for (const raw of records) {
    const record = parseRecord(raw);
    const jobId = (raw as Record<string, unknown> | null)?.jobId;
    const leaseId = (raw as Record<string, unknown> | null)?.leaseId;
    let result: MirrorOutcome;
    if (!record)
      result = { outcome: "FAILED", code: "lsx_profile_mirror_record_invalid", fields: [] };
    else if (!lsx)
      result = { outcome: "RETRY", code: configCode ?? "lsx_config_invalid", fields: [] };
    else result = await mirrorOne(lsx, record);
    report.outcomes[result.outcome] = (report.outcomes[result.outcome] ?? 0) + 1;
    report.codes[result.code] = (report.codes[result.code] ?? 0) + 1;
    if (typeof jobId !== "string" || typeof leaseId !== "string") continue;
    await rpc(deps.service, "eva_clinic_lsx_profile_mirror_finish", {
      p_job_id: jobId,
      p_lease_id: leaseId,
      p_outcome: result.outcome,
      p_code: result.code,
      p_provider_patient_id: result.providerPatientId ?? null,
      p_fields: result.fields,
    });
  }
  return report;
}
