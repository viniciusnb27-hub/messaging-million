import { evaRpc, type EvaRpcResult } from "@/integrations/supabase/rpc";

export type ReconcileCandidate = {
  clientId: string;
  name: string;
  phoneMasked: string | null;
  status: string;
  blocked: boolean;
};

export type ReconcilePreview = {
  empresaId: string;
  userId: string;
  displayName: string;
  cpfMasked: string;
  phoneMasked: string | null;
  candidates: ReconcileCandidate[];
  fingerprint: string;
  externalEffects: false;
};

export type ReconcileReceipt = {
  status: "COMPLETED";
  clientId: string;
  userId: string;
  authLinkId: string;
  commandId: string;
  externalEffects: false;
};

export function normalizeCpf(value: string) {
  return value.replace(/\D/g, "");
}

export function validCpf(value: string) {
  const cpf = normalizeCpf(value);
  if (!/^\d{11}$/.test(cpf) || /^(\d)\1{10}$/.test(cpf)) return false;
  for (const length of [9, 10]) {
    let sum = 0;
    for (let index = 0; index < length; index++) sum += Number(cpf[index]) * (length + 1 - index);
    const digit = (sum * 10) % 11;
    if (Number(cpf[length]) !== (digit === 10 ? 0 : digit)) return false;
  }
  return true;
}

export function validReason(value: string) {
  const length = value.trim().length;
  return length >= 15 && length <= 500;
}

/** Falha de rede vira o mesmo código de antes; erro do banco continua em `error`. */
async function guarded<R>(call: Promise<EvaRpcResult<R>>): Promise<EvaRpcResult<R>> {
  try {
    return await call;
  } catch {
    throw new Error("clinic_reconcile_request_failed");
  }
}

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;
const HEX64 = /^[0-9a-f]{64}$/i;

export async function previewAuthReconcile(empresaId: string, cpf: string) {
  const { data: raw, error } = await guarded(
    evaRpc("eva_clinic_auth_reconcile_preview", {
      p_empresa_id: empresaId,
      p_cpf: normalizeCpf(cpf),
    }),
  );
  const data = raw as ReconcilePreview | null;
  if (
    error ||
    !data ||
    data.externalEffects !== false ||
    data.empresaId !== empresaId ||
    !UUID.test(data.userId) ||
    typeof data.displayName !== "string" ||
    !data.displayName ||
    typeof data.cpfMasked !== "string" ||
    !/^\*\*\*\.\*\*\*\.\*\*\*-\d{2}$/.test(data.cpfMasked) ||
    (data.phoneMasked !== null &&
      (typeof data.phoneMasked !== "string" || !/^\*\*\*\d{4}$/.test(data.phoneMasked))) ||
    !HEX64.test(data.fingerprint) ||
    !Array.isArray(data.candidates) ||
    data.candidates.length > 20 ||
    new Set(data.candidates.map((candidate) => candidate?.clientId)).size !==
      data.candidates.length ||
    data.candidates.some(
      (candidate) =>
        !candidate ||
        !UUID.test(candidate.clientId) ||
        typeof candidate.name !== "string" ||
        !candidate.name ||
        (candidate.phoneMasked !== null &&
          (typeof candidate.phoneMasked !== "string" ||
            !/^\*\*\*\d{4}$/.test(candidate.phoneMasked))) ||
        typeof candidate.status !== "string" ||
        typeof candidate.blocked !== "boolean",
    )
  )
    throw new Error("preview_unavailable");
  return data;
}

export async function confirmAuthReconcile(input: {
  empresaId: string;
  userId: string;
  clientId: string;
  expectedFingerprint: string;
  reason: string;
  idempotencyKey: string;
}) {
  const { data: raw, error } = await guarded(
    evaRpc("eva_clinic_auth_reconcile_confirm", {
      p_empresa_id: input.empresaId,
      p_user_id: input.userId,
      p_client_id: input.clientId,
      p_expected_fingerprint: input.expectedFingerprint,
      p_reason: input.reason.trim(),
      p_idempotency_key: input.idempotencyKey,
    }),
  );
  const data = raw as ReconcileReceipt | null;
  if (
    error ||
    !data ||
    data.status !== "COMPLETED" ||
    data.externalEffects !== false ||
    data.userId !== input.userId ||
    data.clientId !== input.clientId ||
    !UUID.test(data.authLinkId) ||
    !UUID.test(data.commandId)
  )
    throw new Error("reconcile_unavailable");
  return data;
}
