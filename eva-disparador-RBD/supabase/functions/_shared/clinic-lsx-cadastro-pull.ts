// LSX -> EVA: cadastro confirmado do paciente depois da consulta de degustação (20261031250100).
// The database queues one job per finished free consultation; this tick claims them, reads the
// patient in LSX by CPF (GET filter-patients through the Edge adapter, the only LSX call) and
// hands the normalized registration data back to eva_clinic_lsx_cadastro_finish. It never
// writes to LSX. Only name, phone, e-mail, birth date and address leave this module: no
// medical record, consultation or clinical data (LGPD).
// Pure library (no Deno globals) so vitest can drive it with fakes.

import {
  MOBIMEDICAL_LSX_IMPORT_SCOPE,
  normalizeLsxPatient,
  normalizeLsxPatientProfile,
} from "./clinic-lsx-patient-import.ts";
import { classify, onlyRow } from "./clinic-lsx-profile-mirror.ts";

export const MOBIMEDICAL_LSX_CADASTRO_SCOPE = MOBIMEDICAL_LSX_IMPORT_SCOPE;

type RpcClient = {
  rpc(name: string, args?: Record<string, unknown>): Promise<{ data: unknown; error: unknown }>;
};

/** Read-only view of the LSX adapter (_shared/mobmedical.ts); the token stays inside it. */
export type LsxCadastroApi = { filterByCpf(cpf: string): Promise<unknown> };

export type ClinicLsxCadastroPullDeps = {
  service: RpcClient;
  /** Builds the adapter for the approved base URL returned by the claim. */
  lsxFor(providerBaseUrl: string): LsxCadastroApi;
};

export type CadastroRecord = {
  jobId: string;
  leaseId: string;
  clientId: string;
  cpf: string;
  providerPatientId?: string;
};

/** The only fields the EVA takes from LSX after the consultation. */
export type CadastroData = {
  name?: string;
  phone?: string;
  email?: string;
  birthDate?: string;
  address?: Record<string, string>;
};

export type CadastroOutcome = {
  outcome: "SUCCEEDED" | "SKIPPED" | "RETRY" | "FAILED";
  code: string;
  providerPatientId?: string;
  data?: CadastroData;
};

export type ClinicLsxCadastroPullReport = {
  enabled: boolean;
  claimed: number;
  skippedAtClaim: number;
  outcomes: Record<string, number>;
  codes: Record<string, number>;
  /** Field names only (never values), summed over the tick. */
  fields: Record<string, number>;
};

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;

function fail(code: string): never {
  throw new Error(code);
}

const digits = (value: unknown) => (typeof value === "string" ? value.replace(/\D/g, "") : "");

/** Picks the allowed registration fields from one LSX row, through the import normalizers. */
export function cadastroFromLsxRow(row: unknown): CadastroData | null {
  const patient = normalizeLsxPatient(row);
  const profile = normalizeLsxPatientProfile(row);
  if (!patient || !profile) return null;
  const data: CadastroData = {};
  if (patient.name) data.name = patient.name;
  if (profile.phone) data.phone = profile.phone;
  if (profile.profile.email) data.email = profile.profile.email;
  if (profile.profile.birthDate) data.birthDate = profile.profile.birthDate;
  if (profile.profile.address) data.address = profile.profile.address;
  return data;
}

/** Reads one claimed patient in LSX. Never throws and never writes to LSX. */
export async function pullOne(
  lsx: LsxCadastroApi,
  record: CadastroRecord,
): Promise<CadastroOutcome> {
  try {
    const found = onlyRow(await lsx.filterByCpf(record.cpf));
    if (found === "ambiguous") return { outcome: "SKIPPED", code: "lsx_patient_ambiguous" };
    if (!found) return { outcome: "SKIPPED", code: "lsx_patient_not_found" };
    const providerPatientId = String(found.id);
    if (digits(found.cpf) !== record.cpf)
      return { outcome: "SKIPPED", code: "lsx_patient_identity_drift" };
    if (record.providerPatientId && record.providerPatientId !== providerPatientId)
      return { outcome: "SKIPPED", code: "lsx_patient_binding_mismatch" };
    // A patient marked for another EVA client is never read into this one.
    const marker = (found.extra_fields as Record<string, unknown> | null | undefined)
      ?.eva_client_id;
    if (marker !== undefined && marker !== null && marker !== "" && marker !== record.clientId)
      return { outcome: "SKIPPED", code: "lsx_patient_marked_other_client" };
    const data = cadastroFromLsxRow(found);
    if (!data || Object.keys(data).length === 0)
      return { outcome: "SKIPPED", code: "lsx_cadastro_empty", providerPatientId };
    return { outcome: "SUCCEEDED", code: "read", providerPatientId, data };
  } catch (error) {
    const { outcome, code } = classify(error, false);
    return { outcome, code };
  }
}

function parseRecord(value: unknown): CadastroRecord | null {
  if (!value || typeof value !== "object" || Array.isArray(value)) return null;
  const v = value as Record<string, unknown>;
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
      (typeof v.providerPatientId !== "string" || !/^[1-9]\d{0,14}$/.test(v.providerPatientId)))
  )
    return null;
  return {
    jobId: v.jobId,
    leaseId: v.leaseId,
    clientId: v.clientId,
    cpf: v.cpf,
    ...(typeof v.providerPatientId === "string" ? { providerPatientId: v.providerPatientId } : {}),
  };
}

async function rpc(service: RpcClient, name: string, args: Record<string, unknown>) {
  const { data, error } = await service.rpc(name, args);
  if (error) fail(`${name.replace(/^eva_clinic_lsx_cadastro_/, "lsx_cadastro_")}_failed`);
  return data;
}

/** One scheduler tick: claim, read each patient in LSX, finish each job. Counters only. */
export async function runClinicLsxCadastroPullTick(
  deps: ClinicLsxCadastroPullDeps,
  scope: { empresaId: string; productId: string } = MOBIMEDICAL_LSX_CADASTRO_SCOPE,
  limit = 10,
): Promise<ClinicLsxCadastroPullReport> {
  const claim = (await rpc(deps.service, "eva_clinic_lsx_cadastro_claim", {
    p_empresa_id: scope.empresaId,
    p_product_id: scope.productId,
    p_limit: limit,
  })) as Record<string, unknown> | null;
  const report: ClinicLsxCadastroPullReport = {
    enabled: claim?.enabled === true,
    claimed: 0,
    skippedAtClaim: typeof claim?.skipped === "number" ? claim.skipped : 0,
    outcomes: {},
    codes: {},
    fields: {},
  };
  if (!report.enabled) return report;
  const records = Array.isArray(claim?.records) ? claim.records : [];
  report.claimed = records.length;
  if (records.length === 0) return report;

  let lsx: LsxCadastroApi | null = null;
  try {
    lsx = deps.lsxFor(String(claim?.providerBaseUrl ?? ""));
  } catch {
    lsx = null;
  }

  for (const raw of records) {
    const record = parseRecord(raw);
    const jobId = (raw as Record<string, unknown> | null)?.jobId;
    const leaseId = (raw as Record<string, unknown> | null)?.leaseId;
    let result: CadastroOutcome;
    if (!record) result = { outcome: "FAILED", code: "lsx_cadastro_record_invalid" };
    else if (!lsx) result = { outcome: "RETRY", code: "lsx_config_invalid" };
    else result = await pullOne(lsx, record);
    if (typeof jobId !== "string" || typeof leaseId !== "string") {
      report.outcomes[result.outcome] = (report.outcomes[result.outcome] ?? 0) + 1;
      report.codes[result.code] = (report.codes[result.code] ?? 0) + 1;
      continue;
    }
    const finished = (await rpc(deps.service, "eva_clinic_lsx_cadastro_finish", {
      p_job_id: jobId,
      p_lease_id: leaseId,
      p_outcome: result.outcome,
      p_code: result.code,
      p_provider_patient_id: result.providerPatientId ?? null,
      p_data: result.outcome === "SUCCEEDED" ? (result.data ?? null) : null,
    })) as Record<string, unknown> | null;
    const status = typeof finished?.status === "string" ? finished.status : result.outcome;
    const code = typeof finished?.code === "string" ? finished.code : result.code;
    report.outcomes[status] = (report.outcomes[status] ?? 0) + 1;
    report.codes[code] = (report.codes[code] ?? 0) + 1;
    for (const field of Array.isArray(finished?.fields) ? finished.fields : [])
      if (typeof field === "string") report.fields[field] = (report.fields[field] ?? 0) + 1;
  }
  return report;
}
