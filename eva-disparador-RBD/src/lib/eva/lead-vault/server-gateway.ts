import type { LeadVaultFilters, LeadVaultReadContext } from "./types";
import type { LeadVaultOperation } from "./http-client";
export type LeadVaultGatewayProvider = (
  operation: LeadVaultOperation,
  filters: LeadVaultFilters | undefined,
  limit: number | undefined,
  context: LeadVaultReadContext,
) => Promise<unknown>;
export type LeadVaultGatewayOptions = {
  resolveContext: (request: Request, empresaId: string) => Promise<LeadVaultReadContext | null>;
  provider: LeadVaultGatewayProvider;
  sourceMode: "NODE_PRIMARY";
};
const uuid = /^[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;
const MAX_BODY_BYTES = 12_000;
const FILTER_KEYS = new Set([
  "source",
  "activeOnly",
  "mei",
  "ifood",
  "market",
  "cnae",
  "phone",
  "uf",
  "city",
  "contactState",
  "fit",
]);
const validFilters = (filters: unknown) => {
  if (filters === undefined) return true;
  if (!filters || typeof filters !== "object" || Array.isArray(filters)) return false;
  const entries = Object.entries(filters);
  return (
    entries.length <= FILTER_KEYS.size &&
    entries.every(
      ([key, value]) =>
        FILTER_KEYS.has(key) &&
        (typeof value === "boolean" || (typeof value === "string" && value.length <= 120)),
    )
  );
};
const json = (status: number, body: unknown) =>
  Response.json(body, { status, headers: { "cache-control": "no-store, max-age=0" } });

export async function createLeadVaultGatewayResponse(
  request: Request,
  options: LeadVaultGatewayOptions,
): Promise<Response> {
  if (request.method !== "POST") return json(405, { error: "method_not_allowed" });
  if (!request.headers.get("authorization")?.startsWith("Bearer "))
    return json(401, { error: "unauthorized" });
  const declaredLength = Number(request.headers.get("content-length") || "0");
  if (!Number.isFinite(declaredLength) || declaredLength > MAX_BODY_BYTES)
    return json(413, { error: "payload_too_large" });
  let body: unknown;
  try {
    const raw = await request.text();
    if (new TextEncoder().encode(raw).byteLength > MAX_BODY_BYTES)
      return json(413, { error: "payload_too_large" });
    body = JSON.parse(raw);
  } catch {
    return json(400, { error: "invalid_json" });
  }
  if (!body || typeof body !== "object" || Array.isArray(body))
    return json(400, { error: "invalid_request" });
  const value = body as Record<string, unknown>;
  const empresaId = typeof value.empresaId === "string" ? value.empresaId : "";
  const operation = value.operation;
  const filters = value.filters;
  if (
    !uuid.test(empresaId) ||
    !["overview", "segment.preview", "segment.exact", "sample"].includes(String(operation)) ||
    !validFilters(filters)
  )
    return json(400, { error: "invalid_request" });
  const context = await options.resolveContext(request, empresaId);
  if (!context || context.empresaId !== empresaId || context.ownerCLevel !== true)
    return json(403, { error: "forbidden" });
  try {
    const data = await options.provider(
      operation as LeadVaultOperation,
      filters as LeadVaultFilters | undefined,
      typeof value.limit === "number"
        ? Math.min(100, Math.max(1, Math.trunc(value.limit)))
        : undefined,
      context,
    );
    return json(200, {
      data,
      meta: { sourceMode: options.sourceMode, externalEffects: false },
    });
  } catch {
    return json(503, { error: "lead_data_unavailable" });
  }
}
