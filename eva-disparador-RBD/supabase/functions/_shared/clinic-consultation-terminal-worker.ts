import { lookupConsultationHistory } from "./clinic-consultation-history.ts";

type Service = {
  rpc(name: string, input: Record<string, unknown>): Promise<{ data: unknown; error: unknown }>;
};
type Candidate = {
  attemptId: string;
  consultationCode: string;
  createdAt: string;
  empresaId: string;
  productId: string;
  clientId: string;
  cpf: string;
  providerBaseUrl: string;
};
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;
const TIMESTAMP = /^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(?:\.\d{1,9})?(?:Z|[+-]\d\d:\d\d)$/;

/** Read-only provider reconciliation; never trusts patient return parameters. */
export async function processClinicConsultationTerminals(
  dependencies: {
    service: Service;
    fetcher?: typeof fetch;
    resolveConfig(candidate: Candidate): Promise<{ base: string; token: string }>;
  },
  scope: { empresaId: string; productId: string; limit?: number },
) {
  const limit = scope.limit ?? 25;
  if (
    !UUID.test(scope.empresaId) ||
    !UUID.test(scope.productId) ||
    !Number.isSafeInteger(limit) ||
    limit < 1 ||
    limit > 25
  )
    throw new Error("clinic_terminal_scope_invalid");
  const { data, error } = await dependencies.service.rpc(
    "eva_clinic_consultation_terminal_candidates",
    {
      p_empresa_id: scope.empresaId,
      p_product_id: scope.productId,
      p_limit: limit,
    },
  );
  const rows = data && typeof data === "object" ? (data as { records?: unknown }).records : null;
  if (error || !Array.isArray(rows) || rows.length > limit)
    throw new Error("clinic_terminal_candidates_invalid");
  const seen = new Set<string>();
  const candidates = rows.map((value) => {
    if (!value || typeof value !== "object" || Array.isArray(value))
      throw new Error("clinic_terminal_candidates_invalid");
    const c = value as Candidate;
    if (
      !UUID.test(c.attemptId) ||
      !UUID.test(c.clientId) ||
      seen.has(c.attemptId) ||
      c.empresaId !== scope.empresaId ||
      c.productId !== scope.productId ||
      typeof c.cpf !== "string" ||
      !/^\d{11}$/.test(c.cpf) ||
      typeof c.consultationCode !== "string" ||
      !/^[^\s\p{Cc}]{1,180}$/u.test(c.consultationCode) ||
      typeof c.createdAt !== "string" ||
      !TIMESTAMP.test(c.createdAt) ||
      !Number.isFinite(Date.parse(c.createdAt))
    )
      throw new Error("clinic_terminal_candidates_invalid");
    let url: URL;
    try {
      url = new URL(c.providerBaseUrl);
    } catch {
      throw new Error("clinic_terminal_origin_invalid");
    }
    if (
      url.protocol !== "https:" ||
      url.username ||
      url.password ||
      url.port ||
      url.search ||
      url.hash ||
      url.pathname !== "/" ||
      !["portal.mobimedical.com.br", "mobimedicaltelemedicina.lsxmedical.com"].includes(
        url.hostname,
      )
    )
      throw new Error("clinic_terminal_origin_invalid");
    seen.add(c.attemptId);
    return c;
  });
  const result = {
    checked: candidates.length,
    finished: 0,
    canceled: 0,
    open: 0,
    unknown: 0,
    externalEffects: false as const,
  };
  for (const candidate of candidates) {
    try {
      const config = await dependencies.resolveConfig(candidate);
      if (
        !config ||
        typeof config.token !== "string" ||
        !config.token.trim() ||
        new URL(config.base).origin !== new URL(candidate.providerBaseUrl).origin
      )
        throw new Error("clinic_terminal_config_invalid");
      const receipt = await lookupConsultationHistory(dependencies.fetcher ?? fetch, config, {
        cpf: candidate.cpf,
        consultationCode: candidate.consultationCode,
        attemptCreatedAt: candidate.createdAt,
      });
      if (receipt.status === "OPEN" || receipt.status === "NOT_FOUND") {
        result.open++;
        continue;
      }
      if (!("receiptHash" in receipt)) throw new Error("clinic_terminal_provider_receipt_invalid");
      const { data: stored, error: recordError } = await dependencies.service.rpc(
        "eva_clinic_consultation_terminal_record",
        {
          p_attempt_id: candidate.attemptId,
          p_code: candidate.consultationCode,
          p_status: receipt.status,
          p_ended_at: receipt.endedAt,
          p_receipt_hash: receipt.receiptHash,
          p_doctor_cpf_hash: receipt.doctorCpfSha256 ?? null,
          p_doctor_crm_hash: receipt.doctorCrmSha256 ?? null,
        },
      );
      const record =
        stored && typeof stored === "object" ? (stored as Record<string, unknown>) : null;
      if (
        recordError ||
        record?.status !== receipt.status ||
        record?.clinicalCompleted !== (receipt.status === "FINISHED") ||
        record?.externalEffects !== false
      )
        throw new Error("clinic_terminal_receipt_unconfirmed");
      if (receipt.status === "FINISHED") result.finished++;
      else result.canceled++;
    } catch {
      // Missing/ambiguous provider or database proof is not medical completion.
      result.unknown++;
    }
  }
  return result;
}
