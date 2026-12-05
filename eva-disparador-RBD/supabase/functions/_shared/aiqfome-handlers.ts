import { aiqfomeCityMatchesSource, parseAiqfomeStoreUrl } from "./aiqfome-catalog.ts";

export type AiqfomeRpc = (
  name: string,
  args: {
    p_operation?: string;
    p_payload: Record<string, unknown>;
  },
) => Promise<{ data: unknown; error: unknown }>;
export type AiqfomeHandlerDependencies = {
  env: (name: string) => string | undefined;
  rpc: AiqfomeRpc;
};
export const AIQFOME_MAX_REQUEST_BYTES = 1_048_576;
export const AIQFOME_MAX_BATCH = 20;
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;
const STORE_ID = /^[1-9][0-9]{0,119}$/;
const CITY_KEY = /^[a-z0-9][a-z0-9-]{0,119}$/;

class RequestError extends Error {
  status: number;
  code: string;
  constructor(status: number, code: string) {
    super(code);
    this.status = status;
    this.code = code;
  }
}
function reject(code = "invalid_payload", status = 400): never {
  throw new RequestError(status, code);
}
function record(value: unknown): value is Record<string, unknown> {
  return value !== null && typeof value === "object" && !Array.isArray(value);
}
function keys(value: Record<string, unknown>, allowed: readonly string[]) {
  if (Object.keys(value).some((key) => !allowed.includes(key))) reject();
}
function text(value: unknown, min: number, max: number): value is string {
  return (
    typeof value === "string" &&
    value === value.trim() &&
    value.length >= min &&
    value.length <= max &&
    !Array.from(value).some(
      (character) => character.charCodeAt(0) < 32 || character.charCodeAt(0) === 127,
    )
  );
}
function nullableText(value: unknown, max: number) {
  return value === null || text(value, 1, max);
}
function validContacts(value: unknown) {
  if (!record(value)) return false;
  keys(value, ["phones", "activity", "address"]);
  if (!Array.isArray(value.phones) || value.phones.length > 5) return false;
  for (const phone of value.phones) {
    if (!record(phone)) return false;
    keys(phone, ["raw", "e164", "kind"]);
    if (
      !text(phone.raw, 1, 40) ||
      typeof phone.e164 !== "string" ||
      !/^55[1-9][0-9](?:[2-5][0-9]{7}|9[0-9]{8})$/.test(phone.e164) ||
      !["MOBILE", "LANDLINE"].includes(String(phone.kind))
    )
      return false;
  }
  if (value.activity !== undefined && !nullableText(value.activity, 180)) return false;
  if (value.address !== undefined && value.address !== null) {
    if (!record(value.address)) return false;
    keys(value.address, ["street", "number", "neighborhood", "postal_code"]);
    const limits = { street: 160, number: 20, neighborhood: 120, postal_code: 20 } as const;
    for (const [name, max] of Object.entries(limits)) {
      const part = value.address[name];
      if (part !== undefined && !nullableText(part, max)) return false;
    }
  }
  return true;
}
function iso(value: unknown): value is string {
  if (
    typeof value !== "string" ||
    !/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d{1,6})?(?:Z|[+-]\d{2}:\d{2})$/.test(value)
  )
    return false;
  const day = value.slice(0, 10);
  if (
    Number(value.slice(11, 13)) > 23 ||
    Number(value.slice(14, 16)) > 59 ||
    Number(value.slice(17, 19)) > 59
  )
    return false;
  const date = new Date(`${day}T00:00:00Z`);
  return (
    Number.isFinite(date.getTime()) &&
    date.toISOString().startsWith(day) &&
    Number.isFinite(Date.parse(value))
  );
}
function integer(value: unknown, min: number, max: number): value is number {
  return typeof value === "number" && Number.isSafeInteger(value) && value >= min && value <= max;
}
function cursor(value: unknown) {
  if (!record(value)) return false;
  return (
    Object.keys(value).every((key) => ["id", "observed_at"].includes(key)) &&
    typeof value.id === "string" &&
    UUID.test(value.id) &&
    iso(value.observed_at)
  );
}
function sourceIdentity(value: Record<string, unknown>, cityKey: unknown) {
  const source = parseAiqfomeStoreUrl(value.source_url);
  if (
    !source ||
    !text(cityKey, 1, 120) ||
    !CITY_KEY.test(cityKey) ||
    !aiqfomeCityMatchesSource(source, cityKey) ||
    typeof value.source_store_id !== "string" ||
    !STORE_ID.test(value.source_store_id)
  )
    reject("invalid_source_identity", 422);
  return source;
}
async function authenticate(
  request: Request,
  deps: AiqfomeHandlerDependencies,
  kind: "BASE_ENRICHMENT" | "CATALOG_SYNC",
) {
  if (request.method !== "POST") reject("method_not_allowed", 405);
  if (request.headers.has("origin")) reject("browser_origin_forbidden", 403);
  const prefix = `AIQFOME_${kind}`;
  if (deps.env(`${prefix}_ENABLED`) !== "true") reject(`${prefix.toLowerCase()}_disabled`, 423);
  const ack = kind === "BASE_ENRICHMENT" ? "ADDITIVE_BASE_CONFIRMED" : "CLINIC_FINALIZED";
  if (deps.env(`${prefix}_ACK`) !== ack) reject(`${prefix.toLowerCase()}_ack_required`, 423);
  const expected = deps.env(`${prefix}_SECRET`)?.trim();
  const actual = request.headers.get("x-eva-internal-secret")?.trim();
  const encoder = new TextEncoder();
  if (
    expected &&
    (encoder.encode(expected).byteLength < 32 || encoder.encode(expected).byteLength > 4096)
  )
    reject("internal_auth_configuration_required", 423);
  if (!expected || !actual || actual.length > 4096) reject("internal_auth_required", 401);
  if (encoder.encode(actual).byteLength > 4096) reject("internal_auth_required", 401);
  const [left, right] = await Promise.all(
    [actual, expected].map(
      async (value) => new Uint8Array(await crypto.subtle.digest("SHA-256", encoder.encode(value))),
    ),
  );
  let difference = 0;
  for (let i = 0; i < left.length; i++) difference |= left[i] ^ right[i];
  if (difference !== 0) reject("internal_auth_required", 401);
}
async function readBody(request: Request): Promise<Record<string, unknown>> {
  if (!/^application\/json(?:\s*;|\s*$)/i.test(request.headers.get("content-type") ?? ""))
    reject("unsupported_media_type", 415);
  const declared = request.headers.get("content-length");
  if (declared !== null && !/^\d+$/.test(declared)) reject("invalid_content_length");
  if (declared !== null && Number(declared) > AIQFOME_MAX_REQUEST_BYTES)
    reject("payload_too_large", 413);
  if (!request.body) reject("invalid_json");
  const reader = request.body.getReader();
  const chunks: Uint8Array[] = [];
  let total = 0;
  let timer: ReturnType<typeof setTimeout> | undefined;
  const timeout = new Promise<never>((_, fail) => {
    timer = setTimeout(() => fail(new RequestError(408, "request_body_timeout")), 10_000);
  });
  try {
    while (true) {
      const next = await Promise.race([reader.read(), timeout]);
      if (next.done) break;
      total += next.value.byteLength;
      if (total > AIQFOME_MAX_REQUEST_BYTES) reject("payload_too_large", 413);
      chunks.push(next.value);
    }
  } finally {
    clearTimeout(timer);
    // An untrusted stream's cancellation promise must not delay the denial.
    void reader.cancel().catch(() => undefined);
    reader.releaseLock();
  }
  const bytes = new Uint8Array(total);
  let offset = 0;
  for (const chunk of chunks) {
    bytes.set(chunk, offset);
    offset += chunk.byteLength;
  }
  let value: unknown;
  try {
    value = JSON.parse(new TextDecoder("utf-8", { fatal: true }).decode(bytes));
  } catch {
    reject("invalid_json");
  }
  if (!record(value)) reject();
  return value;
}
function json(status: number, body: unknown) {
  return new Response(JSON.stringify(body), {
    status,
    headers: {
      "Content-Type": "application/json; charset=utf-8",
      "Cache-Control": "no-store",
    },
  });
}
function handler(
  deps: AiqfomeHandlerDependencies,
  kind: "BASE_ENRICHMENT" | "CATALOG_SYNC",
  execute: (payload: Record<string, unknown>) => Promise<Record<string, unknown>>,
) {
  return async (request: Request): Promise<Response> => {
    try {
      await authenticate(request, deps, kind);
      return json(200, { ...(await execute(await readBody(request))), external_effects: false });
    } catch (error) {
      return json(error instanceof RequestError ? error.status : 503, {
        error: { code: error instanceof RequestError ? error.code : "aiqfome_write_unavailable" },
      });
    }
  };
}
export function createAiqfomeBaseEnrichmentHandler(deps: AiqfomeHandlerDependencies) {
  return handler(deps, "BASE_ENRICHMENT", async (payload) => {
    keys(payload, [
      "base_key",
      "record_ref",
      "base_revision",
      "city_source_key",
      "source_store_id",
      "source_url",
      "provenance",
      "limit",
      "cursor",
    ]);
    if (
      !text(payload.base_key, 2, 100) ||
      !text(payload.record_ref, 1, 320) ||
      !text(payload.base_revision, 1, 180) ||
      (payload.provenance !== undefined && !record(payload.provenance)) ||
      (payload.limit !== undefined && !integer(payload.limit, 1, 100)) ||
      (payload.cursor !== undefined && !cursor(payload.cursor))
    )
      reject();
    sourceIdentity(payload, payload.city_source_key);
    let allowedBases: unknown;
    try {
      allowedBases = JSON.parse(deps.env("AIQFOME_BASE_ENRICHMENT_BASE_KEYS") ?? "null");
    } catch {
      reject("base_scope_configuration_required", 423);
    }
    if (
      !Array.isArray(allowedBases) ||
      !integer(allowedBases.length, 1, 100) ||
      allowedBases.some((value) => !text(value, 2, 100))
    )
      reject("base_scope_configuration_required", 423);
    if (!allowedBases.includes(payload.base_key)) reject("base_scope_forbidden", 403);
    const { data, error } = await deps.rpc("eva_aiqfome_base_enrichment_write", {
      p_operation: "upsert_base_reference",
      p_payload: payload,
    });
    if (error || !record(data)) reject("aiqfome_write_unavailable", 503);
    if (data.outcome === "APPEND_ENRICHMENT_VERSION") {
      if (
        typeof data.reference_id !== "string" ||
        !UUID.test(data.reference_id) ||
        !integer(data.appended, 0, typeof payload.limit === "number" ? payload.limit : 100) ||
        typeof data.has_more !== "boolean" ||
        !(data.next_cursor === null || cursor(data.next_cursor)) ||
        (data.has_more && data.next_cursor === null)
      )
        reject("invalid_write_receipt", 503);
      return {
        outcome: data.outcome,
        reference_id: data.reference_id,
        appended: data.appended,
        has_more: data.has_more,
        next_cursor: data.next_cursor,
      };
    }
    if (
      (data.outcome === "NO_MATCH" && data.reason === "source_not_cataloged") ||
      (data.outcome === "REVIEW_REQUIRED" &&
        typeof data.reason === "string" &&
        [
          "source_identity_conflict",
          "source_url_mismatch",
          "revision_provenance_conflict",
        ].includes(String(data.reason)))
    )
      return { outcome: data.outcome, reason: data.reason };
    reject("invalid_write_receipt", 503);
  });
}
export function createAiqfomeCatalogHandler(deps: AiqfomeHandlerDependencies) {
  return handler(deps, "CATALOG_SYNC", async (payload) => {
    keys(payload, ["operation", "receipt_id", "cycle_date", "observations"]);
    if (
      payload.operation !== "ingest_observations" ||
      typeof payload.receipt_id !== "string" ||
      !UUID.test(payload.receipt_id) ||
      typeof payload.cycle_date !== "string" ||
      !/^\d{4}-\d{2}-\d{2}$/.test(payload.cycle_date) ||
      !iso(`${payload.cycle_date}T00:00:00Z`) ||
      !Array.isArray(payload.observations) ||
      !integer(payload.observations.length, 1, AIQFOME_MAX_BATCH)
    )
      reject();
    for (const item of payload.observations) {
      if (!record(item) || !record(item.city)) reject();
      keys(item, [
        "city",
        "source_store_id",
        "display_name",
        "source_url",
        "source_status",
        "observed_at",
        "html_sha256",
        "raw_status",
        "contacts",
      ]);
      keys(item.city, ["source_key", "display_name", "source_url"]);
      const source = sourceIdentity(item, item.city.source_key);
      if (
        !text(item.display_name, 1, 280) ||
        !text(item.city.display_name, 1, 180) ||
        typeof item.source_status !== "string" ||
        !["OPEN", "CLOSED", "UNKNOWN"].includes(item.source_status) ||
        !iso(item.observed_at) ||
        typeof item.html_sha256 !== "string" ||
        !/^[0-9a-f]{64}$/.test(item.html_sha256) ||
        (item.raw_status !== undefined &&
          item.raw_status !== null &&
          !text(item.raw_status, 0, 280)) ||
        (item.contacts !== undefined && !validContacts(item.contacts)) ||
        typeof item.city.source_url !== "string" ||
        ![
          `https://aiqfome.com/restaurantes/${source.citySlug}-${source.stateCode}`,
          `https://aiqfome.com/cidade/${item.city.source_key}`,
        ].includes(String(item.city.source_url))
      )
        reject();
    }
    const { operation, ...dataPayload } = payload;
    // Contacts are stored by their own RPC; the status ledger function rejects unknown keys.
    const observations = payload.observations as Record<string, unknown>[];
    dataPayload.observations = observations.map(({ contacts: _contacts, ...rest }) => rest);
    const { data, error } = await deps.rpc("eva_aiqfome_catalog_write", {
      p_operation: String(operation),
      p_payload: dataPayload,
    });
    if (
      error ||
      !record(data) ||
      data.accepted !== true ||
      data.receipt_id !== payload.receipt_id ||
      !integer(data.appended, 0, payload.observations.length) ||
      typeof data.run_id !== "string" ||
      !UUID.test(data.run_id)
    )
      reject("invalid_write_receipt", 503);
    const withContacts = observations.filter((item) => item.contacts !== undefined);
    if (withContacts.length > 0) {
      const written = await deps.rpc("eva_aiqfome_catalog_contacts_write", {
        p_payload: {
          items: withContacts.map((item) => ({
            source_url: item.source_url,
            source_store_id: item.source_store_id,
            observed_at: item.observed_at,
            contacts: item.contacts,
          })),
        },
      });
      if (
        written.error ||
        !record(written.data) ||
        written.data.accepted !== true ||
        written.data.upserted !== withContacts.length
      )
        reject("invalid_write_receipt", 503);
    }
    return {
      accepted: true,
      receipt_id: data.receipt_id,
      appended: data.appended,
      run_id: data.run_id,
    };
  });
}
