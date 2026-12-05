import { createClient } from "@supabase/supabase-js";

const ORIGIN = "https://crm.yattatecnologia.com";
const TARGETS = new Set([
  "642b0f3a-48e5-489c-997f-b3cc9ef6d3a0",
  "25214032-b9b5-4e06-bb38-861ff0965660",
  "1d4c16ba-7a0d-483a-9f48-02e0259243fb",
]);
const UUID = /^[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}$/;
const MAX_BODY_BYTES = 2_048;
type Options = { env?: NodeJS.ProcessEnv; fetchImpl?: typeof fetch };
type Receipt = {
  operationId: string;
  targetUserId: string;
  status: string;
  phoneCleared?: boolean;
};

function response(body: object, status = 200) {
  return Response.json(body, {
    status,
    headers: {
      "cache-control": "no-store, max-age=0",
      pragma: "no-cache",
      "x-content-type-options": "nosniff",
      vary: "Authorization, Origin",
    },
  });
}

async function input(
  request: Request,
  signal: AbortSignal,
): Promise<Record<string, unknown> | null> {
  const length = request.headers.get("content-length");
  if (length !== null && (!/^\d+$/.test(length) || Number(length) > MAX_BODY_BYTES)) return null;
  if (!request.body) return null;
  const reader = request.body.getReader();
  const cancel = () => {
    void reader.cancel().catch(() => undefined);
  };
  signal.addEventListener("abort", cancel, { once: true });
  const chunks: Uint8Array[] = [];
  let size = 0;
  try {
    if (signal.aborted) return null;
    while (true) {
      const part = await reader.read();
      if (part.done) break;
      size += part.value.byteLength;
      if (size > MAX_BODY_BYTES) {
        await reader.cancel();
        return null;
      }
      chunks.push(part.value);
    }
    if (signal.aborted) return null;
    const value: unknown = JSON.parse(
      new TextDecoder("utf-8", { fatal: true }).decode(Buffer.concat(chunks)),
    );
    return value && typeof value === "object" && !Array.isArray(value)
      ? (value as Record<string, unknown>)
      : null;
  } catch {
    return null;
  } finally {
    signal.removeEventListener("abort", cancel);
    reader.releaseLock();
  }
}

function receipt(value: unknown, target: string): value is Receipt {
  if (!value || typeof value !== "object" || Array.isArray(value)) return false;
  const row = value as Record<string, unknown>;
  return (
    typeof row.operationId === "string" &&
    UUID.test(row.operationId) &&
    row.targetUserId === target &&
    TARGETS.has(target) &&
    (row.status === "prepared" || row.status === "completed")
  );
}

/** The owner JWT authorizes both RPCs. The separate admin key can only soft-delete a prepared target. */
export async function createPatientTestResetResponse(
  request: Request,
  options: Options = {},
): Promise<Response> {
  const url = new URL(request.url);
  if (
    (request.headers.get("host") ?? url.host) !== "crm.yattatecnologia.com" ||
    url.pathname !== "/api/patient-test-reset" ||
    url.search ||
    !(
      url.protocol === "https:" ||
      (url.protocol === "http:" &&
        request.headers.get("host") === "crm.yattatecnologia.com" &&
        request.headers.get("x-forwarded-proto") === "https")
    )
  )
    return response({ error: "not_found" }, 404);
  if (request.method !== "POST") return response({ error: "method_not_allowed" }, 405);
  if (
    request.headers.get("origin") !== ORIGIN ||
    ![null, "same-origin"].includes(request.headers.get("sec-fetch-site"))
  )
    return response({ error: "origin_denied" }, 403);
  const authorization = request.headers.get("authorization") ?? "";
  if (
    authorization.length > 8_192 ||
    !/^Bearer [A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+$/.test(authorization)
  )
    return response({ error: "authentication_required" }, 401);
  if (!/^application\/json(?:\s*;|$)/i.test(request.headers.get("content-type") ?? ""))
    return response({ error: "invalid_request" }, 400);
  const deadline = AbortSignal.any([request.signal, AbortSignal.timeout(30_000)]);
  const body = await input(request, deadline);
  if (
    !body ||
    Object.keys(body).some((key) => !["targetId", "reason", "confirmed"].includes(key)) ||
    typeof body.targetId !== "string" ||
    !TARGETS.has(body.targetId) ||
    body.confirmed !== true ||
    typeof body.reason !== "string" ||
    body.reason.trim().length < 8 ||
    body.reason.length > 300 ||
    Array.from(body.reason).some(
      (character) => character.charCodeAt(0) < 32 || character.charCodeAt(0) === 127,
    )
  )
    return response({ error: "invalid_request" }, 400);

  const env = options.env ?? process.env;
  const supabaseUrl = env.SUPABASE_URL ?? env.VITE_SUPABASE_URL;
  const publicKey =
    env.EVA_PATIENT_AUTH_PUBLISHABLE_KEY ??
    env.SUPABASE_PUBLISHABLE_KEY ??
    env.VITE_SUPABASE_PUBLISHABLE_KEY ??
    env.SUPABASE_ANON_KEY;
  const serviceKey = env.EVA_PATIENT_AUTH_SERVICE_KEY ?? env.SUPABASE_SERVICE_ROLE_KEY;
  if (!supabaseUrl || !publicKey || !serviceKey)
    return response({ error: "reset_unavailable" }, 503);
  const token = authorization.slice(7);
  let prepared: Receipt | undefined;
  let preparationAttempted = false;
  const pending = () =>
    response(
      {
        stage: "PENDING",
        error: "patient_test_reset_pending",
        ...(prepared
          ? { operationId: prepared.operationId, targetUserId: prepared.targetUserId }
          : {}),
      },
      202,
    );
  try {
    const guardedFetch: typeof fetch = async (resource, init = {}) => {
      try {
        return await (options.fetchImpl ?? fetch)(resource, {
          ...init,
          redirect: "error",
          signal: AbortSignal.any([
            deadline,
            AbortSignal.timeout(15_000),
            ...(init.signal ? [init.signal] : []),
          ]),
        });
      } catch {
        // The Auth SDK may log thrown transport errors. Never propagate credentials or raw upstream text.
        return Response.json({ message: "reset_transport_unavailable" }, { status: 503 });
      }
    };
    const authOptions = {
      persistSession: false,
      autoRefreshToken: false,
      detectSessionInUrl: false,
    };
    const owner = createClient(supabaseUrl, publicKey, {
      auth: authOptions,
      global: { fetch: guardedFetch, headers: { Authorization: authorization } },
    });
    const authenticated = await owner.auth.getUser(token);
    if (authenticated.error || !authenticated.data.user?.id)
      return response({ error: "authentication_required" }, 401);
    preparationAttempted = true;
    const preparation = await owner.rpc("eva_patient_test_reset_prepare", {
      p_target_id: body.targetId,
      p_reason: body.reason,
    });
    if (preparation.error) {
      if (preparation.status === 0 || preparation.status >= 500) return pending();
      return response({ error: "reset_denied" }, 403);
    }
    if (!receipt(preparation.data, body.targetId)) return pending();
    prepared = preparation.data;
    if (prepared.status === "prepared") {
      const admin = createClient(supabaseUrl, serviceKey, {
        auth: authOptions,
        global: { fetch: guardedFetch },
      });
      // Never fall back to hard deletion or accept a target supplied by the browser after prepare.
      const deleted = await admin.auth.admin.deleteUser(prepared.targetUserId, true);
      if (deleted.error) return pending();
    }
    const completion = await owner.rpc("eva_patient_test_reset_complete", {
      p_operation_id: prepared.operationId,
    });
    if (
      completion.error ||
      !receipt(completion.data, prepared.targetUserId) ||
      completion.data.operationId !== prepared.operationId ||
      completion.data.status !== "completed" ||
      completion.data.phoneCleared !== true
    )
      return pending();
    return response({
      stage: "COMPLETED",
      operationId: prepared.operationId,
      targetUserId: prepared.targetUserId,
      phoneCleared: true,
    });
  } catch {
    return preparationAttempted ? pending() : response({ error: "reset_unavailable" }, 503);
  }
}
