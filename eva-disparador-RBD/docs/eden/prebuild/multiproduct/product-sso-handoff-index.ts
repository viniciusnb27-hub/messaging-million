// PREBUILD ONLY - generic EVA product handoff Edge Function candidate.
// Do not deploy as-is. Reconcile canonical membership/capability helpers first.

import {
  HttpError,
  createServiceClient,
  errorResponse,
  handlePreflight,
  jsonResponse,
  logEvent,
  readValidatedJson,
  requirePost,
  requireUser,
  z,
} from "../../../supabase/functions/_shared/request-security.ts";

const requestSchema = z.object({ productCode: z.string().min(1).max(80) }).strict();
const HANDOFF_TTL_SECONDS = 60;

function randomToken(): string {
  const bytes = crypto.getRandomValues(new Uint8Array(32));
  return btoa(String.fromCharCode(...bytes))
    .replaceAll("+", "-")
    .replaceAll("/", "_")
    .replaceAll("=", "");
}

async function sha256(value: string): Promise<string> {
  const digest = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(value));
  return [...new Uint8Array(digest)].map((byte) => byte.toString(16).padStart(2, "0")).join("");
}

function validateLaunchTarget(host: string, path: string): string {
  if (!/^[a-z0-9.-]+$/i.test(host) || !path.startsWith("/") || path.includes("//")) {
    throw new HttpError(503, "product_launch_invalid", "Produto indisponível.");
  }
  const url = new URL(`https://${host}${path}`);
  if (url.protocol !== "https:" || url.username || url.password || url.port || url.hash) {
    throw new HttpError(503, "product_launch_invalid", "Produto indisponível.");
  }
  return url.toString();
}

Deno.serve(async (request) => {
  const preflight = handlePreflight(request);
  if (preflight) return preflight;

  try {
    requirePost(request);
    const body = await readValidatedJson(request, requestSchema);
    const user = await requireUser(request);
    const service = createServiceClient();

    // TODO PROMOTION: resolve empresa from the existing active membership context, never from browser input.
    const { data: product, error: productError } = await service
      .from("eva_products")
      .select("id, code, status, launch_mode, launch_host, launch_path")
      .eq("code", body.productCode)
      .maybeSingle();
    if (productError || !product)
      throw new HttpError(404, "product_not_found", "Produto indisponível.");
    if (product.status !== "active" || product.launch_mode !== "handoff") {
      throw new HttpError(403, "product_access_denied", "Produto não está liberado.");
    }

    // TODO PROMOTION: replace placeholder company resolution with canonical EVA membership RPC.
    const { data: memberships, error: membershipError } = await service
      .from("memberships")
      .select("empresa_id")
      .eq("user_id", user.id)
      .eq("is_active", true)
      .limit(2);
    if (membershipError || !memberships || memberships.length !== 1) {
      throw new HttpError(403, "product_context_required", "Selecione uma empresa válida.");
    }
    const empresaId = memberships[0].empresa_id as string;

    const { data: access, error: accessError } = await service
      .from("eva_user_product_access")
      .select("access_status, can_open, valid_from, valid_until")
      .eq("user_id", user.id)
      .eq("empresa_id", empresaId)
      .eq("product_id", product.id)
      .maybeSingle();
    if (accessError || !access || access.access_status !== "enabled" || !access.can_open) {
      throw new HttpError(
        403,
        "product_access_denied",
        "Produto não está liberado para este usuário.",
      );
    }

    const now = new Date();
    if (access.valid_from && new Date(access.valid_from) > now)
      throw new HttpError(403, "product_access_denied", "Produto não está liberado.");
    if (access.valid_until && new Date(access.valid_until) <= now)
      throw new HttpError(403, "product_access_denied", "Produto não está liberado.");

    const baseTarget = validateLaunchTarget(
      String(product.launch_host ?? ""),
      String(product.launch_path ?? ""),
    );
    const rawToken = randomToken();
    const nonceHash = await sha256(rawToken);
    const expiresAt = new Date(now.getTime() + HANDOFF_TTL_SECONDS * 1000);
    const correlationId = crypto.randomUUID();

    const { error: insertError } = await service.from("eva_product_handoffs").insert({
      user_id: user.id,
      empresa_id: empresaId,
      product_id: product.id,
      nonce_hash: nonceHash,
      audience: String(product.code),
      target_host: String(product.launch_host),
      target_path: String(product.launch_path),
      issued_at: now.toISOString(),
      expires_at: expiresAt.toISOString(),
      correlation_id: correlationId,
    });
    if (insertError)
      throw new HttpError(503, "product_launch_unavailable", "Produto indisponível.");

    const target = new URL(baseTarget);
    target.searchParams.set("sso_token", rawToken);

    logEvent("product_sso_handoff_issued", {
      product_code: String(product.code),
      correlation_id: correlationId,
    });
    return jsonResponse(request, 200, {
      targetUrl: target.toString(),
      expiresAt: expiresAt.toISOString(),
      correlationId,
    });
  } catch (error) {
    logEvent("product_sso_handoff_failed", {
      error_type: error instanceof Error ? error.name : typeof error,
    });
    return errorResponse(request, error);
  }
});
