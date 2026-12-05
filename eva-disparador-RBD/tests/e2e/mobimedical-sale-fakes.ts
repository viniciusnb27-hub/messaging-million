// Synthetic providers for the MobiMedical sale journey (WhatsApp, Asaas, LSX).
// Nothing here opens a socket: every "provider" is an in-memory object and the
// browser only talks to the routes fulfilled by the spec. The real EVA modules
// that are pure TypeScript (link signing, Asaas webhook handler, LSX financial
// sync, LSX emergency client) run unchanged against these fakes.
import { randomUUID } from "node:crypto";

export const LSX_ORIGIN = "https://portal.mobimedical.com.br";

/** Plan code -> LSX plan id, as in the EVA migrations (FAMILY_PLUS_* share 206). */
export const LSX_PLAN_ID = {
  INDIVIDUAL: 203,
  DUAL: 204,
  FAMILY: 206,
  FAMILY_PLUS_1: 206,
  FAMILY_PLUS_2: 206,
} as const;

/** The approved patient catalogue the portal accepts (prices in cents). */
export const PLAN_CATALOG = [
  { planCode: "INDIVIDUAL", amountCents: 3990, totalLives: 1, dependentSlots: 0 },
  { planCode: "DUAL", amountCents: 5990, totalLives: 2, dependentSlots: 1 },
  { planCode: "FAMILY", amountCents: 8990, totalLives: 3, dependentSlots: 2 },
  { planCode: "FAMILY_PLUS_1", amountCents: 10890, totalLives: 4, dependentSlots: 3 },
] as const;

export type PlanCode = (typeof PLAN_CATALOG)[number]["planCode"];

// ---------------------------------------------------------------- PIX (Asaas)

function crc16(value: string) {
  let crc = 0xffff;
  for (let index = 0; index < value.length; index += 1) {
    crc ^= value.charCodeAt(index) << 8;
    for (let bit = 0; bit < 8; bit += 1)
      crc = crc & 0x8000 ? ((crc << 1) ^ 0x1021) & 0xffff : (crc << 1) & 0xffff;
  }
  return crc.toString(16).toUpperCase().padStart(4, "0");
}

const field = (id: string, value: string) =>
  `${id}${String(value.length).padStart(2, "0")}${value}`;

/** A BR Code with a valid CRC16, like the one Asaas returns for a PIX charge. */
export function syntheticPixCopyPaste(amountCents: number, txid: string) {
  const payload =
    field("00", "01") +
    field("26", field("00", "br.gov.bcb.pix") + field("01", "pix-sintetico@example.test")) +
    field("52", "0000") +
    field("53", "986") +
    field("54", (amountCents / 100).toFixed(2)) +
    field("58", "BR") +
    field("59", "MOBIMEDICAL SINTETICO") +
    field("60", "CURITIBA") +
    field("62", field("05", txid.replace(/[^A-Za-z0-9]/g, "").slice(0, 25))) +
    "6304";
  return payload + crc16(payload);
}

/** Base64 starting with the PNG signature, as the portal's PIX guard requires. */
export const SYNTHETIC_PIX_PNG = Buffer.concat([
  Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]),
  Buffer.alloc(120, 7),
]).toString("base64");

// ---------------------------------------------------------------- LSX

export type LsxPatient = {
  id: number;
  cpf: string;
  name: string;
  phone: string;
  plan_id: number | null;
  plan_expiry_date: string | null;
  tags: number[];
  extra_fields: Record<string, unknown>;
  status: "ACTIVE" | "INACTIVE";
  is_holder: boolean;
  holder_cpf: string | null;
};

export type LsxCall = { method: string; path: string; body: Record<string, unknown> | null };

/**
 * In-memory LSX clinic directory with the endpoints EVA calls. A patient can be
 * pre-registered to reproduce someone the team created in LSX outside EVA.
 */
export function createFakeLsx(preRegistered: LsxPatient[] = []) {
  const patients: LsxPatient[] = preRegistered.map((patient) => structuredClone(patient));
  const tags: Array<{ id: number; name: string }> = [];
  const calls: LsxCall[] = [];
  const consultations: Array<{ cpf: string; code: string; magicLink: string }> = [];
  let nextPatientId = 7000;
  let nextTagId = 50;

  const json = (body: unknown, status = 200) =>
    new Response(JSON.stringify(body), {
      status,
      headers: { "content-type": "application/json" },
    });
  const page = <T>(results: T[]) => ({
    count: results.length,
    next: null,
    previous: null,
    results,
  });

  const fetcher = async (input: string | URL | Request, init: RequestInit = {}) => {
    const url = new URL(
      typeof input === "string" ? input : input instanceof URL ? input : input.url,
    );
    if (url.origin !== LSX_ORIGIN) throw new Error(`fake_lsx_unexpected_origin:${url.origin}`);
    const headers = new Headers(init.headers);
    if (headers.get("authorization") !== "Bearer lsx-synthetic-token")
      return json({ detail: "unauthorized" }, 401);
    const method = (init.method ?? "GET").toUpperCase();
    const body =
      typeof init.body === "string" ? (JSON.parse(init.body) as Record<string, unknown>) : null;
    calls.push({ method, path: url.pathname, body });

    if (method === "GET" && url.pathname === "/api/clinic/filter-patients/") {
      const cpf = url.searchParams.get("cpf");
      const extras = [...url.searchParams.entries()].filter(([key]) =>
        key.startsWith("extra_fields__"),
      );
      return json(
        page(
          patients
            .filter((patient) => patient.cpf === cpf)
            .filter((patient) =>
              extras.every(
                ([key, value]) =>
                  patient.extra_fields[key.slice("extra_fields__".length)] === value,
              ),
            ),
        ),
      );
    }
    if (method === "GET" && url.pathname === "/api/clinic/patient-tags/") return json(page(tags));
    if (method === "POST" && url.pathname === "/api/clinic/create-tag/") {
      const tag = { id: nextTagId++, name: String(body?.name) };
      tags.push(tag);
      return json(tag, 201);
    }
    if (method === "POST" && url.pathname === "/api/clinic/create-patient/") {
      if (patients.some((patient) => patient.cpf === body?.cpf))
        return json({ cpf: ["Paciente com este CPF já existe."] }, 400);
      const holderCpf = typeof body?.holder_cpf === "string" ? body.holder_cpf : null;
      patients.push({
        id: nextPatientId++,
        cpf: String(body?.cpf),
        name: String(body?.name),
        phone: typeof body?.phone === "string" ? body.phone : "",
        plan_id: Number(body?.plan_id),
        // A trial (plan 207) is created without an expiry date.
        plan_expiry_date: typeof body?.plan_expiry_date === "string" ? body.plan_expiry_date : null,
        tags: (body?.tags as number[]) ?? [],
        extra_fields: (body?.extra_fields as Record<string, unknown>) ?? {},
        status: "ACTIVE",
        is_holder: holderCpf === null,
        holder_cpf: holderCpf,
      });
      return json({ ok: true }, 201);
    }
    if (method === "PATCH" && url.pathname === "/api/clinic/update-patient/") {
      const patient = patients.find((candidate) => candidate.cpf === body?.cpf);
      if (!patient) return json({ detail: "not found" }, 404);
      for (const [key, value] of Object.entries(body ?? {})) {
        if (key === "cpf") continue;
        if (key === "holder_cpf") {
          patient.holder_cpf = (value as string | null) ?? null;
          patient.is_holder = patient.holder_cpf === null;
        } else (patient as Record<string, unknown>)[key] = value;
      }
      return json({ ok: true });
    }
    if (method === "POST" && url.pathname === "/api/clinic/toggle-patient-status/") {
      const patient = patients.find((candidate) => candidate.cpf === body?.cpf);
      if (!patient) return json({ detail: "not found" }, 404);
      patient.status = body?.active === true ? "ACTIVE" : "INACTIVE";
      return json({ ok: true });
    }
    if (method === "POST" && url.pathname === "/api/clinic/create-emergency-consultation/") {
      const patient = patients.find((candidate) => candidate.cpf === body?.cpf);
      // LSX opens the emergency room only for an active patient with a plan.
      if (!patient || patient.status !== "ACTIVE" || !patient.plan_id)
        return json({ detail: "patient not eligible" }, 403);
      const code = `PA-${consultations.length + 1}-${patient.id}`;
      const magicLink = `${LSX_ORIGIN}/atendimento/${code}?token=${randomUUID()}`;
      consultations.push({ cpf: patient.cpf, code, magicLink });
      return json({
        magic_link: magicLink,
        consultation_code: code,
        created: true,
        expires_at: null,
      });
    }
    return json({ detail: "unmocked LSX endpoint" }, 404);
  };

  return { fetcher, patients, tags, calls, consultations };
}

/**
 * Runs `task` with the process fetch pointed at the fake LSX. The LSX emergency
 * client reads the global fetch; Playwright tests in one worker run one at a
 * time, and the original fetch is always restored.
 */
export async function withLsxFetch<T>(
  lsx: ReturnType<typeof createFakeLsx>,
  task: () => Promise<T>,
): Promise<T> {
  const original = globalThis.fetch;
  globalThis.fetch = lsx.fetcher as typeof fetch;
  try {
    return await task();
  } finally {
    globalThis.fetch = original;
  }
}
