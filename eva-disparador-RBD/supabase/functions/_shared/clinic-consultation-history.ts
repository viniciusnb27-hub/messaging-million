import { sha256Hex as sha256 } from "./hash.ts";

const MAX_BYTES = 1_048_576;
const MAX_PAGES = 5;
const MAX_ROWS = 250;
const CPF = /^\d{11}$/;
const APPROVED_HOSTS = new Set([
  "portal.mobimedical.com.br",
  "mobimedicaltelemedicina.lsxmedical.com",
]);

export type ConsultationHistoryConfig = { base: string; token: string };
export type ConsultationHistoryResult =
  | { status: "OPEN" | "NOT_FOUND" }
  | {
      status: "FINISHED" | "CANCELED";
      clinicalCompleted: boolean;
      endedAt: string | null;
      doctorCpfSha256?: string;
      doctorCrmSha256?: string;
      receiptHash: string;
    };

function validCpf(value: string) {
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
function normalizeCpf(value: string) {
  if (!/^[\d.\-\s]+$/.test(value)) throw new Error("clinic_history_patient_mismatch");
  const digits = value.replace(/[.\-\s]/g, "");
  if (!validCpf(digits)) throw new Error("clinic_history_input_invalid");
  return digits;
}
function explicitDate(value: unknown): value is string {
  return (
    typeof value === "string" &&
    /T\d{2}:\d{2}:\d{2}(?:\.\d+)?(?:Z|[+-]\d{2}:\d{2})$/.test(value) &&
    Number.isFinite(Date.parse(value))
  );
}
function parseExplicitDate(value: unknown) {
  if (!explicitDate(value)) throw new Error("clinic_history_time_invalid");
  return Date.parse(value);
}

function baseUrl(base: string) {
  const url = new URL(base);
  if (
    url.protocol !== "https:" ||
    !APPROVED_HOSTS.has(url.hostname) ||
    url.port ||
    url.username ||
    url.password ||
    url.search ||
    url.hash ||
    url.pathname !== "/"
  )
    throw new Error("clinic_history_origin_invalid");
  return url;
}

async function json(fetcher: typeof fetch, config: ConsultationHistoryConfig, path: string) {
  const origin = baseUrl(config.base);
  const response = await fetcher(`${origin.origin}${path}`, {
    redirect: "error",
    signal: AbortSignal.timeout(15_000),
    headers: { Authorization: `Bearer ${config.token}`, Accept: "application/json" },
  });
  if (!response.ok) {
    await response.body?.cancel();
    throw new Error("clinic_history_unavailable");
  }
  const length = Number(response.headers.get("content-length"));
  if (Number.isFinite(length) && length > MAX_BYTES) throw new Error("clinic_history_too_large");
  if (!response.body) throw new Error("clinic_history_invalid");
  const reader = response.body.getReader();
  const decoder = new TextDecoder();
  let text = "";
  let size = 0;
  try {
    while (true) {
      const part = await reader.read();
      if (part.done) break;
      size += part.value.byteLength;
      if (size > MAX_BYTES) {
        await reader.cancel();
        throw new Error("clinic_history_too_large");
      }
      text += decoder.decode(part.value, { stream: true });
    }
    text += decoder.decode();
  } finally {
    reader.releaseLock();
  }
  try {
    return JSON.parse(text) as unknown;
  } catch {
    throw new Error("clinic_history_invalid");
  }
}

function nextPath(value: unknown, origin: URL, cpf: string, page: number) {
  if (value === null) return null;
  if (typeof value !== "string") throw new Error("clinic_history_pagination_invalid");
  const next = new URL(value, origin);
  if (next.origin !== origin.origin || next.pathname !== "/api/clinic/consultation-history/")
    throw new Error("clinic_history_pagination_invalid");
  if (
    next.username ||
    next.password ||
    next.hash ||
    next.searchParams.get("cpf") !== cpf ||
    next.searchParams.get("type") !== "POOL" ||
    next.searchParams.get("page_size") !== "50" ||
    [...next.searchParams.keys()].some((key) => !["cpf", "type", "page", "page_size"].includes(key))
  )
    throw new Error("clinic_history_pagination_invalid");
  const nextPage = Number(next.searchParams.get("page"));
  if (!Number.isSafeInteger(nextPage) || nextPage !== page + 1)
    throw new Error("clinic_history_pagination_invalid");
  return `${next.pathname}?${next.searchParams.toString()}`;
}

export async function lookupConsultationHistory(
  fetcher: typeof fetch,
  config: ConsultationHistoryConfig,
  input: { cpf: string; consultationCode: string; attemptCreatedAt?: string; now?: Date },
): Promise<ConsultationHistoryResult> {
  const cpf = normalizeCpf(input.cpf);
  if (
    !validCpf(cpf) ||
    !input.consultationCode ||
    input.consultationCode.length > 160 ||
    !config.token ||
    !input.attemptCreatedAt ||
    !explicitDate(input.attemptCreatedAt)
  )
    throw new Error("clinic_history_input_invalid");
  const origin = baseUrl(config.base);
  const now = input.now ?? new Date();
  const lowerBound = Date.parse(input.attemptCreatedAt) - 30_000;
  if (!Number.isFinite(now.getTime())) throw new Error("clinic_history_input_invalid");
  let path: string | null =
    `/api/clinic/consultation-history/?cpf=${cpf}&type=POOL&page=1&page_size=50`;
  let seen = 0;
  let expectedCount: number | null = null;
  const matches: any[] = [];
  for (let page = 1; page <= MAX_PAGES && path; page++) {
    const body = await json(fetcher, config, path);
    if (!body || typeof body !== "object" || !Array.isArray((body as any).results))
      throw new Error("clinic_history_invalid");
    const row = body as any;
    if (
      !Number.isSafeInteger(row.count) ||
      row.count < 0 ||
      row.count > MAX_ROWS ||
      row.results.length > 50
    )
      throw new Error("clinic_history_invalid");
    if (expectedCount === null) expectedCount = row.count;
    else if (expectedCount !== row.count) throw new Error("clinic_history_pagination_invalid");
    for (const item of row.results) {
      if (!item || typeof item !== "object") throw new Error("clinic_history_invalid");
      if (item.type !== "POOL") throw new Error("clinic_history_invalid");
      const code = String(item.code ?? "");
      if (code === input.consultationCode) matches.push(item);
      if (++seen > MAX_ROWS) throw new Error("clinic_history_too_many");
    }
    path = nextPath(row.next, origin, cpf, page);
  }
  if (path) throw new Error("clinic_history_pagination_limit");
  if (expectedCount !== seen) throw new Error("clinic_history_pagination_invalid");
  if (matches.length > 1) throw new Error("clinic_history_ambiguous");
  const item = matches[0];
  if (!item) return { status: "NOT_FOUND" };
  const patientCpf = normalizeCpf(String(item.patient?.cpf ?? ""));
  if (patientCpf !== cpf) throw new Error("clinic_history_patient_mismatch");
  // LSX marks a visit the patient left before a doctor joined as ABANDONED: it is
  // over, with no care given, exactly like CANCELED. Treating it as OPEN kept
  // sending the patient back to a dead queue entry.
  const providerStatus = item.meeting_status;
  const status = providerStatus === "ABANDONED" ? "CANCELED" : providerStatus;
  if (status !== "FINISHED" && status !== "CANCELED") return { status: "OPEN" };
  // A canceled visit proves no care, and LSX stamps it with start_at === end_at
  // (or no end_at), so the FINISHED time window below does not apply to it.
  const canceledStart = explicitDate(item.start_at) ? Date.parse(item.start_at) : NaN;
  const canceledEnd = explicitDate(item.end_at) ? Date.parse(item.end_at) : NaN;
  if (
    status === "CANCELED" &&
    (!item.end_at ||
      !Number.isFinite(canceledStart) ||
      !Number.isFinite(canceledEnd) ||
      canceledStart >= canceledEnd)
  )
    return {
      status,
      clinicalCompleted: false,
      endedAt: null,
      receiptHash: await sha256(
        JSON.stringify([cpf, input.consultationCode, providerStatus, null]),
      ),
    };
  const start = parseExplicitDate(item.start_at);
  const end = parseExplicitDate(item.end_at);
  if (
    !Number.isFinite(start) ||
    !Number.isFinite(end) ||
    start >= end ||
    end > now.getTime() ||
    start < lowerBound
  )
    throw new Error("clinic_history_time_invalid");
  const doctorCpf = item.doctor?.cpf ? normalizeCpf(String(item.doctor.cpf)) : "";
  const doctorName = String(item.doctor?.name ?? "").trim();
  const crm = String(item.doctor?.crm ?? "").trim();
  const doctorValid =
    validCpf(doctorCpf) &&
    doctorName.length > 0 &&
    doctorName.length <= 200 &&
    crm.length > 0 &&
    crm.length <= 100 &&
    !/\p{Cc}/u.test(doctorName + crm);
  if (status === "FINISHED" && !doctorValid) throw new Error("clinic_history_doctor_missing");
  const doctorCpfSha256 =
    status === "FINISHED" && doctorValid ? await sha256(doctorCpf) : undefined;
  const doctorCrmSha256 = status === "FINISHED" && doctorValid ? await sha256(crm) : undefined;
  const receiptHash = await sha256(
    JSON.stringify([
      cpf,
      input.consultationCode,
      status,
      item.start_at,
      item.end_at,
      doctorCpfSha256 ?? "",
      doctorCrmSha256 ?? "",
    ]),
  );
  return {
    status,
    clinicalCompleted: status === "FINISHED" && doctorValid,
    endedAt: String(item.end_at),
    ...(doctorCpfSha256 ? { doctorCpfSha256 } : {}),
    ...(doctorCrmSha256 ? { doctorCrmSha256 } : {}),
    receiptHash,
  };
}
