export const CLINIC_PATIENT_ONBOARDING_ACTIONS = [
  "context",
  "register",
  "provision",
  "reconcile",
] as const;
export type ClinicPatientOnboardingAction = (typeof CLINIC_PATIENT_ONBOARDING_ACTIONS)[number];

const CPF = /^[0-9]{11}$/;
const SHA256 = /^[0-9a-f]{64}$/;

export function providerEnrollmentReceipt(value: unknown, cpf: string) {
  if (!value || typeof value !== "object" || Array.isArray(value) || !CPF.test(cpf)) return null;
  const row = value as Record<string, unknown>;
  const reference = [row.id, row.patient_id, row.patientId].find(
    (item) => typeof item === "string" || typeof item === "number",
  );
  // A creation acknowledgement which does not echo the submitted identity is
  // ambiguous. The caller must reconcile instead of claiming a verification.
  if (String(row.cpf ?? "") !== cpf || reference == null) return null;
  const text = String(reference).trim();
  return text && text.length <= 180 && !/\s|\p{Cc}/u.test(text) ? text : null;
}

export function isSha256(value: unknown): value is string {
  return typeof value === "string" && SHA256.test(value);
}

// LSX authenticated documentation /painel/api/, reviewed 2026-09-08:
// filter-patients?cpf=<digits>&page=1&page_size=50 returns count/next/previous/results.
// CPF filtering can be partial; only one complete, exact, active holder is valid.
export function patientLookupReceipt(
  value: unknown,
  cpf: string,
  options: { providerPlanId?: number; holderCpf?: string } = {},
): { outcome: "ABSENT" } | { outcome: "VERIFIED"; reference: string } {
  if (!value || typeof value !== "object" || Array.isArray(value) || !CPF.test(cpf))
    throw new Error("patient_lookup_invalid");
  const page = value as Record<string, unknown>;
  if (
    !Number.isSafeInteger(page.count) ||
    (page.count !== 0 && page.count !== 1) ||
    page.next !== null ||
    page.previous !== null ||
    !Array.isArray(page.results) ||
    page.results.length !== page.count
  )
    throw new Error("patient_lookup_ambiguous");
  if (page.count === 0) return { outcome: "ABSENT" };
  const row = page.results[0];
  if (
    !row ||
    typeof row !== "object" ||
    Array.isArray(row) ||
    typeof row.cpf !== "string" ||
    row.cpf.replace(/[.\-\s]/g, "") !== cpf ||
    !Number.isSafeInteger(row.id) ||
    row.id <= 0 ||
    row.status !== "ACTIVE" ||
    (options.holderCpf === undefined ? row.is_holder !== true : row.is_holder !== false)
  )
    throw new Error("patient_lookup_identity_denied");
  if (options.providerPlanId !== undefined) {
    if (!Number.isSafeInteger(options.providerPlanId) || options.providerPlanId <= 0)
      throw new Error("patient_lookup_plan_invalid");
    if (row.plan_id !== options.providerPlanId) throw new Error("patient_lookup_plan_mismatch");
  }
  if (options.holderCpf !== undefined) {
    if (!CPF.test(options.holderCpf) || row.is_holder !== false)
      throw new Error("patient_lookup_dependent_invalid");
    const holderCpf =
      typeof row.holder_cpf === "string" ? row.holder_cpf.replace(/[.\-\s]/g, "") : "";
    if (holderCpf !== options.holderCpf) throw new Error("patient_lookup_holder_mismatch");
  }
  return { outcome: "VERIFIED", reference: String(row.id) };
}

export async function nativePatientProviderRequest(
  fetcher: typeof fetch,
  config: { base: string; token: string },
  request:
    | { action: "lookup"; cpf: string }
    | {
        action: "create";
        patient: {
          name: string;
          cpf: string;
          email?: string;
          phone?: string;
          providerPlanId?: number;
        };
      },
): Promise<unknown> {
  // config must first pass getMedicalConfig's approved-origin boundary.
  if (
    request.action === "create" &&
    request.patient.providerPlanId !== undefined &&
    (!Number.isSafeInteger(request.patient.providerPlanId) || request.patient.providerPlanId <= 0)
  )
    throw new Error("patient_provider_plan_invalid");
  const path =
    request.action === "lookup"
      ? `/api/clinic/filter-patients/?${new URLSearchParams({ cpf: request.cpf, page: "1", page_size: "50" })}`
      : "/api/clinic/create-patient/";
  const response = await fetcher(`${config.base}${path}`, {
    method: request.action === "lookup" ? "GET" : "POST",
    redirect: "error",
    signal: AbortSignal.timeout(15_000),
    headers: {
      Authorization: `Bearer ${config.token}`,
      "Content-Type": "application/json",
      Accept: "application/json",
    },
    ...(request.action === "create"
      ? {
          body: JSON.stringify({
            ...request.patient,
            ...(typeof request.patient.providerPlanId === "number"
              ? { plan_id: request.patient.providerPlanId }
              : {}),
            providerPlanId: undefined,
            no_email: true,
          }),
        }
      : {}),
  });
  if (!response.ok) {
    await response.body?.cancel();
    throw new Error("patient_provider_unavailable");
  }
  const max = 1_048_576;
  if (Number(response.headers.get("content-length")) > max) {
    await response.body?.cancel();
    throw new Error("patient_response_too_large");
  }
  if (!response.body) throw new Error("patient_response_invalid");
  const reader = response.body.getReader();
  const decoder = new TextDecoder();
  let size = 0;
  let text = "";
  try {
    while (true) {
      const part = await reader.read();
      if (part.done) break;
      size += part.value.byteLength;
      if (size > max) {
        await reader.cancel();
        throw new Error("patient_response_too_large");
      }
      text += decoder.decode(part.value, { stream: true });
    }
    text += decoder.decode();
  } finally {
    reader.releaseLock();
  }
  // The creation response is deliberately not trusted as identity proof.
  if (request.action === "create") return null;
  try {
    return JSON.parse(text);
  } catch {
    throw new Error("patient_response_invalid");
  }
}
