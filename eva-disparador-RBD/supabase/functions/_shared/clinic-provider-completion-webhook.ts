import {
  hmacSha256Hex as hmacHex,
  sha256Hex,
  timingSafeEqualText as constantTimeEqual,
} from "./hash.ts";

type RpcResult = { data: unknown; error: unknown };

export type ClinicCompletionWebhookService = {
  rpc: (name: string, args: Record<string, unknown>) => Promise<RpcResult>;
};

export type ClinicCompletionWebhookDependencies = {
  service: ClinicCompletionWebhookService;
  getEnv: (name: string) => string | undefined;
  now?: () => number;
};

type ClinicCompletionEvent = {
  eventId: string;
  handoffId: string;
  appointmentRequestId: string;
  providerReference: string;
  completedAt: string;
};

const MAX_BODY_BYTES = 8 * 1024;
const MAX_CLOCK_SKEW_SECONDS = 5 * 60;
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;
const EVENT_ID = /^[A-Za-z0-9._:-]{1,128}$/;
const PROVIDER_REFERENCE = /^[A-Za-z0-9._:-]{1,255}$/;
const RFC3339_UTC = /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d{1,6})?Z$/;

const json = (status: number, body: Record<string, boolean>) =>
  new Response(JSON.stringify(body), {
    status,
    headers: { "content-type": "application/json; charset=utf-8", "cache-control": "no-store" },
  });

const isRecord = (value: unknown): value is Record<string, unknown> =>
  typeof value === "object" && value !== null && !Array.isArray(value);

const hasExactKeys = (value: Record<string, unknown>, expected: string[]) => {
  const actual = Object.keys(value).sort();
  return actual.length === expected.length && actual.every((key, index) => key === expected[index]);
};

function parseEvent(raw: string): ClinicCompletionEvent | null {
  let value: unknown;
  try {
    value = JSON.parse(raw);
  } catch {
    return null;
  }
  if (
    !isRecord(value) ||
    !hasExactKeys(value, [
      "appointment_request_id",
      "completed_at",
      "event_id",
      "event_type",
      "handoff_id",
      "provider_reference",
    ])
  )
    return null;
  if (
    value.event_type !== "appointment.completed" ||
    typeof value.event_id !== "string" ||
    !EVENT_ID.test(value.event_id) ||
    typeof value.handoff_id !== "string" ||
    !UUID.test(value.handoff_id) ||
    typeof value.appointment_request_id !== "string" ||
    !UUID.test(value.appointment_request_id) ||
    typeof value.provider_reference !== "string" ||
    !PROVIDER_REFERENCE.test(value.provider_reference) ||
    typeof value.completed_at !== "string" ||
    !RFC3339_UTC.test(value.completed_at) ||
    Number.isNaN(Date.parse(value.completed_at))
  )
    return null;
  return {
    eventId: value.event_id,
    handoffId: value.handoff_id,
    appointmentRequestId: value.appointment_request_id,
    providerReference: value.provider_reference,
    completedAt: value.completed_at,
  };
}

export function createClinicProviderCompletionWebhookHandler({
  service,
  getEnv,
  now = () => Date.now(),
}: ClinicCompletionWebhookDependencies) {
  return async (request: Request): Promise<Response> => {
    if (request.method !== "POST") return json(405, { ok: false });
    if (
      request.headers.get("content-type")?.split(";", 1)[0]?.trim().toLowerCase() !==
      "application/json"
    ) {
      return json(415, { ok: false });
    }

    const secret = getEnv("EVA_CLINIC_COMPLETION_WEBHOOK_SECRET")?.trim();
    const timestamp = request.headers.get("x-eva-clinic-timestamp")?.trim() ?? "";
    const signature = request.headers.get("x-eva-clinic-signature")?.trim().toLowerCase() ?? "";
    const declaredLength = Number(request.headers.get("content-length") ?? "0");
    if (
      !secret ||
      secret.length < 32 ||
      !/^\d{10}$/.test(timestamp) ||
      Math.abs(Math.floor(now() / 1000) - Number(timestamp)) > MAX_CLOCK_SKEW_SECONDS ||
      !/^v1=[0-9a-f]{64}$/.test(signature) ||
      !Number.isFinite(declaredLength) ||
      declaredLength < 0 ||
      declaredLength > MAX_BODY_BYTES
    )
      return json(401, { ok: false });

    const raw = await request.text();
    if (new TextEncoder().encode(raw).byteLength > MAX_BODY_BYTES) return json(413, { ok: false });
    const expected = await hmacHex(secret, `${timestamp}.${raw}`);
    if (!constantTimeEqual(signature.slice(3), expected)) return json(401, { ok: false });

    const event = parseEvent(raw);
    if (!event) return json(400, { ok: false });

    let result: RpcResult;
    try {
      result = await service.rpc("eva_clinic_provider_completion_webhook_receive", {
        p_provider_event_id: event.eventId,
        p_handoff_id: event.handoffId,
        p_appointment_request_id: event.appointmentRequestId,
        p_provider_reference: event.providerReference,
        p_request_sha256: await sha256Hex(raw),
        p_completed_at: event.completedAt,
      });
    } catch {
      return json(503, { ok: false });
    }
    if (
      result.error ||
      !isRecord(result.data) ||
      !["COMPLETED", "NOT_COMPLETED"].includes(String(result.data.outcome))
    ) {
      return json(503, { ok: false });
    }
    return json(202, { ok: true });
  };
}
