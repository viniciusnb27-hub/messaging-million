import { evaRpc, type EvaRpcArgsParam, type EvaRpcName } from "@/integrations/supabase/rpc";

// "Reenviar cadastro para a LSX" (20261025200000). The database authorizes the C-Level,
// queues the job and records it in the ledger; the scheduler worker makes the LSX call.
// This module only reads and parses what the RPCs return.

export type LsxProfileMirrorStatus = "PENDING" | "RUNNING" | "SUCCEEDED" | "SKIPPED" | "FAILED";
export type LsxProfileField = "name" | "email" | "phone";

export type LsxProfileMirrorJob = {
  jobId: string;
  status: LsxProfileMirrorStatus;
  code: string | null;
  source: string;
  attempts: number;
  fields: LsxProfileField[];
  updatedAt: string;
  nextAttemptAt: string | null;
};

export type LsxProfileMirrorDetail = {
  enabled: boolean;
  linked: boolean;
  job: LsxProfileMirrorJob | null;
};

export class LsxProfileMirrorError extends Error {}

const STATUSES: LsxProfileMirrorStatus[] = ["PENDING", "RUNNING", "SUCCEEDED", "SKIPPED", "FAILED"];
const FIELDS: LsxProfileField[] = ["name", "email", "phone"];

async function invoke<N extends EvaRpcName>(
  name: N,
  ...rest: EvaRpcArgsParam<N>
): Promise<unknown> {
  const { data, error } = await evaRpc(name, ...rest);
  if (error) {
    const message =
      error &&
      typeof error === "object" &&
      typeof (error as { message?: unknown }).message === "string"
        ? (error as { message: string }).message
        : "rpc_failed";
    throw new LsxProfileMirrorError(message);
  }
  return data;
}

export function parseLsxProfileMirrorJob(value: unknown): LsxProfileMirrorJob | null {
  if (!value || typeof value !== "object") return null;
  const row = value as Record<string, unknown>;
  if (
    typeof row.jobId !== "string" ||
    typeof row.status !== "string" ||
    !(STATUSES as string[]).includes(row.status) ||
    typeof row.updatedAt !== "string"
  )
    return null;
  return {
    jobId: row.jobId,
    status: row.status as LsxProfileMirrorStatus,
    code: typeof row.code === "string" ? row.code : null,
    source: typeof row.source === "string" ? row.source : "",
    attempts: typeof row.attempts === "number" ? row.attempts : 0,
    fields: Array.isArray(row.fields)
      ? (row.fields.filter((f) => (FIELDS as unknown[]).includes(f)) as LsxProfileField[])
      : [],
    updatedAt: row.updatedAt,
    nextAttemptAt: typeof row.nextAttemptAt === "string" ? row.nextAttemptAt : null,
  };
}

/** null when the viewer is not the C-Level (the card then renders nothing). */
export async function fetchLsxProfileMirrorDetail(
  empresaId: string,
  clientId: string,
): Promise<LsxProfileMirrorDetail | null> {
  const data = (await invoke("eva_clinic_lsx_profile_mirror_status", {
    p_empresa: empresaId,
    p_client_id: clientId,
  })) as Record<string, unknown> | null;
  if (!data || data.allowed !== true) return null;
  return {
    enabled: data.enabled === true,
    linked: data.linked === true,
    job: parseLsxProfileMirrorJob(data.job),
  };
}

export async function requestLsxProfileMirror(empresaId: string, clientId: string): Promise<void> {
  await invoke("eva_clinic_lsx_profile_mirror_request", {
    p_empresa: empresaId,
    p_client_id: clientId,
  });
}

const FIELD_TEXT: Record<LsxProfileField, string> = {
  name: "nome",
  email: "e-mail",
  phone: "telefone",
};

const CODE_TEXT: Record<string, string> = {
  updated: "Cadastro atualizado na LSX",
  already_in_sync: "A LSX já estava igual à EVA",
  no_confirmed_fields:
    "Nenhum dado confirmado para enviar (telefone sem OTP, e-mail sem verificação)",
  auth_link_missing: "O paciente não tem conta ligada na EVA",
  cpf_missing_or_invalid: "O paciente não tem CPF válido na EVA",
  lsx_patient_not_found: "Não há paciente com este CPF na LSX",
  lsx_patient_ambiguous: "Há mais de um paciente com este CPF na LSX",
  lsx_patient_bound_other_client: "Este CPF está ligado a outro cliente da EVA",
  lsx_patient_marked_other_client: "O paciente da LSX está marcado para outro cliente da EVA",
  lsx_patient_binding_mismatch: "O paciente da LSX não é o do vínculo da EVA",
  lsx_patient_identity_drift: "O CPF na LSX não confere",
  lsx_update_unverified: "A LSX não confirmou a alteração; nova tentativa agendada",
  lsx_update_rejected: "A LSX recusou a alteração",
  lsx_unauthorized: "A LSX recusou a credencial da EVA",
  lsx_unavailable: "LSX indisponível; nova tentativa agendada",
  lease_expired: "A tentativa não terminou; nova tentativa agendada",
};

export function lsxProfileMirrorText(job: LsxProfileMirrorJob): string {
  if (job.status === "PENDING")
    return job.attempts > 0
      ? `Na fila para nova tentativa (${job.attempts}ª falhou)`
      : "Na fila: a EVA envia em até 1 minuto";
  if (job.status === "RUNNING") return "Enviando para a LSX…";
  const base = (job.code && CODE_TEXT[job.code]) || job.code || "Concluído";
  const fields = job.fields.map((field) => FIELD_TEXT[field]).join(", ");
  return job.status === "SUCCEEDED" && fields && job.code === "updated"
    ? `${base}: ${fields}`
    : base;
}

export function lsxProfileMirrorErrorText(error: unknown): string {
  const message = error instanceof Error ? error.message : "";
  if (message.includes("lsx_profile_mirror_disabled"))
    return "O espelhamento para a LSX está desligado (flag eva.clinic_lsx_phone_mirror).";
  if (message.includes("lsx_profile_mirror_client_unlinked"))
    return "O paciente ainda não tem conta ligada na EVA.";
  if (message.includes("patient_principal_access_denied"))
    return "Somente a Diretoria com gestão da empresa pode reenviar.";
  return "Não foi possível pedir o reenvio agora.";
}
