import { patientLookupReceipt } from "./clinic-patient-onboarding.ts";

const CPF = /^\d{11}$/;
const PLAN_ID = 207;
const TAG_NAME = "Degustação";
const MAX = 1_048_576;
const PAGE_SIZE = 50;

type Patient = {
  trialId: string;
  name: string;
  cpf: string;
  email?: string;
  phone?: string;
  providerPlanId: number;
};
type Config = { base: string; token: string };
type Tag = { id: number; name: string };
type Result = { patientId: number; degustacaoTagId: number; receiptHash: string };

function approvedBase(value: string): URL {
  let url: URL;
  try {
    url = new URL(value);
  } catch {
    throw new Error("clinic_provider_origin_invalid");
  }
  if (
    url.protocol !== "https:" ||
    url.username ||
    url.password ||
    url.search ||
    url.hash ||
    url.pathname !== "/"
  )
    throw new Error("clinic_provider_origin_invalid");
  if (
    !["portal.mobimedical.com.br", "mobimedicaltelemedicina.lsxmedical.com"].includes(url.hostname)
  )
    throw new Error("clinic_provider_origin_invalid");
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

async function request(
  fetcher: typeof fetch,
  config: Config,
  path: string,
  init: RequestInit = {},
) {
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
    throw new Error("clinic_provider_unavailable");
  }
  if (Number(response.headers.get("content-length")) > MAX) {
    await response.body?.cancel();
    throw new Error("clinic_provider_response_too_large");
  }
  if (!response.body) throw new Error("clinic_provider_response_invalid");
  const reader = response.body.getReader();
  const decoder = new TextDecoder();
  let text = "";
  let size = 0;
  try {
    while (true) {
      const part = await reader.read();
      if (part.done) break;
      size += part.value.byteLength;
      if (size > MAX) {
        await reader.cancel();
        throw new Error("clinic_provider_response_too_large");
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
    throw new Error("clinic_provider_response_invalid");
  }
}

function tagsPage(value: unknown): Tag[] {
  if (!value || typeof value !== "object" || Array.isArray(value))
    throw new Error("clinic_tags_invalid");
  const row = value as Record<string, unknown>;
  if (
    typeof row.count !== "number" ||
    !Number.isSafeInteger(row.count) ||
    row.count < 0 ||
    row.count > PAGE_SIZE ||
    row.next !== null ||
    row.previous !== null ||
    !Array.isArray(row.results) ||
    row.results.length !== row.count
  )
    throw new Error("clinic_tags_ambiguous");
  return row.results.map((item) => {
    if (
      !item ||
      typeof item !== "object" ||
      typeof (item as any).name !== "string" ||
      !Number.isSafeInteger((item as any).id) ||
      (item as any).id <= 0
    )
      throw new Error("clinic_tags_invalid");
    return { id: (item as any).id, name: (item as any).name };
  });
}

async function resolveTag(
  fetcher: typeof fetch,
  config: Config,
  mode: "provision" | "reconcile",
): Promise<Tag> {
  const listed = tagsPage(
    await request(fetcher, config, `/api/clinic/patient-tags/?page=1&page_size=${PAGE_SIZE}`),
  );
  if (new Set(listed.map((tag) => tag.id)).size !== listed.length)
    throw new Error("clinic_tags_ambiguous");
  const matches = listed.filter((tag) => tag.name === TAG_NAME);
  if (matches.length > 1) throw new Error("clinic_degustacao_tag_ambiguous");
  if (matches[0]) return matches[0];
  if (mode === "reconcile") throw new Error("clinic_degustacao_tag_missing");
  const created = await request(fetcher, config, "/api/clinic/create-tag/", {
    method: "POST",
    body: JSON.stringify({ name: TAG_NAME }),
  });
  if (
    !created ||
    typeof created !== "object" ||
    !Number.isSafeInteger((created as any).id) ||
    (created as any).id <= 0 ||
    (created as any).name !== TAG_NAME
  )
    throw new Error("clinic_degustacao_tag_invalid");
  return { id: (created as any).id, name: TAG_NAME };
}

async function lookup(fetcher: typeof fetch, config: Config, cpf: string, trialId?: string) {
  const value = await request(
    fetcher,
    config,
    `/api/clinic/filter-patients/?cpf=${cpf}&page=1&page_size=50${trialId ? `&extra_fields__eva_trial_id=${encodeURIComponent(trialId)}` : ""}`,
  );
  const receipt = patientLookupReceipt(value, cpf, { providerPlanId: PLAN_ID });
  return { receipt, row: receipt.outcome === "VERIFIED" ? (value as any).results[0] : null };
}

export async function provisionClinicalTrial(
  fetcher: typeof fetch,
  config: Config,
  patient: Patient,
  mode: "provision" | "reconcile",
): Promise<Result> {
  if (
    !/^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i.test(
      patient.trialId,
    ) ||
    !validCpf(patient.cpf) ||
    patient.providerPlanId !== PLAN_ID ||
    !Number.isSafeInteger(patient.providerPlanId) ||
    !patient.name ||
    patient.name.length > 180 ||
    !["provision", "reconcile"].includes(mode) ||
    !config.token
  )
    throw new Error("clinic_trial_input_invalid");
  approvedBase(config.base);
  // A claimed CPF is not authority to adopt an existing clinical account.
  // The documented exact extra_fields filter binds recovery to this single
  // server-authorized trial, never to a matching CPF alone.
  let found = await lookup(
    fetcher,
    config,
    patient.cpf,
    mode === "reconcile" ? patient.trialId : undefined,
  );
  if (mode === "provision" && found.receipt.outcome !== "ABSENT")
    throw new Error("clinic_trial_preexisting_patient_denied");
  const tag = await resolveTag(fetcher, config, mode);
  if (found.receipt.outcome === "ABSENT") {
    if (mode === "reconcile") throw new Error("clinic_trial_patient_missing");
    await request(fetcher, config, "/api/clinic/create-patient/", {
      method: "POST",
      body: JSON.stringify({
        name: patient.name,
        cpf: patient.cpf,
        ...(patient.email ? { email: patient.email } : {}),
        ...(patient.phone ? { phone: patient.phone } : {}),
        plan_id: PLAN_ID,
        tags: [tag.id],
        extra_fields: { eva_trial_id: patient.trialId },
        no_email: true,
      }),
    });
    found = await lookup(fetcher, config, patient.cpf, patient.trialId);
  }
  if (found.receipt.outcome !== "VERIFIED" || !found.row)
    throw new Error("clinic_trial_patient_unverified");
  const row = found.row;
  if (!Array.isArray(row.tags)) throw new Error("clinic_patient_tags_missing");
  const existingTags = row.tags;
  if (!existingTags.every((id: unknown) => Number.isSafeInteger(id) && (id as number) > 0))
    throw new Error("clinic_patient_tags_invalid");
  const ids = existingTags as number[];
  if (new Set(ids).size !== ids.length) throw new Error("clinic_patient_tags_ambiguous");
  if (!ids.includes(tag.id)) {
    if (mode === "reconcile") throw new Error("clinic_trial_tag_missing");
    await request(fetcher, config, "/api/clinic/update-patient/", {
      method: "PATCH",
      body: JSON.stringify({ cpf: patient.cpf, tags: [...ids, tag.id] }),
    });
  }
  const final = await lookup(fetcher, config, patient.cpf, patient.trialId);
  if (
    final.receipt.outcome !== "VERIFIED" ||
    !final.row ||
    !Array.isArray(final.row.tags) ||
    !final.row.tags.every((id: unknown) => Number.isSafeInteger(id) && (id as number) > 0) ||
    !(final.row.tags as number[]).includes(tag.id) ||
    ids.some((id) => !(final.row.tags as number[]).includes(id)) ||
    Number(final.receipt.reference) !== Number(found.receipt.reference)
  )
    throw new Error("clinic_trial_reconciliation_failed");
  const receiptHash = Array.from(
    new Uint8Array(
      await crypto.subtle.digest(
        "SHA-256",
        new TextEncoder().encode(
          JSON.stringify({
            trialId: patient.trialId,
            cpf: patient.cpf,
            patientId: final.receipt.reference,
            planId: PLAN_ID,
            degustacaoTagId: tag.id,
            status: "ACTIVE",
            isHolder: true,
          }),
        ),
      ),
    ),
  )
    .map((v) => v.toString(16).padStart(2, "0"))
    .join("");
  return { patientId: Number(final.receipt.reference), degustacaoTagId: tag.id, receiptHash };
}
