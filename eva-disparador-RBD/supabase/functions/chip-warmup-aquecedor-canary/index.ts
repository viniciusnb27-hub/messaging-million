// One explicitly approved, one-shot external provision canary. This is not a
// browser endpoint and never accepts a warmup, provider, instance, token, URL,
// action, or idempotency key from a caller.
import {
  createUserClient,
  createServiceClient,
  errorResponse,
  HttpError,
  jsonResponse,
  requireEmpresaCapability,
  requirePost,
  requireUser,
} from "../_shared/request-security.ts";
import { provisionRaulInstance, RaulMaturadorError } from "../_shared/raulMaturador.ts";
import { resolveWarmupForRaul, RaulWarmupResolutionError } from "../_shared/raulWarmupResolver.ts";

const textEncoder = new TextEncoder();
const EFFECT_TYPE = "aquecedor.provision";

function requiredEnv(name: string): string {
  const value = Deno.env.get(name)?.trim();
  if (!value) throw new HttpError(500, "canary_configuration_missing", "Canário não configurado.");
  return value;
}

async function equalSecret(provided: string, expected: string): Promise<boolean> {
  const [providedDigest, expectedDigest] = await Promise.all(
    [provided, expected].map(
      async (value) =>
        new Uint8Array(await crypto.subtle.digest("SHA-256", textEncoder.encode(value))),
    ),
  );
  let difference = providedDigest.length ^ expectedDigest.length;
  const limit = Math.max(providedDigest.length, expectedDigest.length);
  for (let index = 0; index < limit; index += 1)
    difference |= (providedDigest[index] ?? 0) ^ (expectedDigest[index] ?? 0);
  return difference === 0;
}

type EffectBeginReceipt = { allowed?: boolean; attemptKey?: string };

async function requireCanaryAuthority(request: Request, empresaId: string): Promise<string> {
  const user = await requireUser(request);
  await requireEmpresaCapability(request, empresaId, "integrations.read");

  const { data, error } = await createUserClient(request).rpc("eva_my_runtime_context", {
    p_empresa_id: empresaId,
  });
  if (error) {
    throw new HttpError(
      503,
      "canary_authorization_unavailable",
      "Não foi possível validar o canário.",
    );
  }

  const roles = Array.isArray((data as { roles?: unknown } | null)?.roles)
    ? (data as { roles: unknown[] }).roles.filter(
        (role): role is string => typeof role === "string",
      )
    : [];
  if (!roles.some((role) => role === "admin" || role === "c_level")) {
    throw new HttpError(403, "canary_forbidden", "Canário restrito ao C-Level autorizado.");
  }
  return user.id;
}

Deno.serve(async (request) => {
  let service: ReturnType<typeof createServiceClient> | null = null;
  let warmupId: string | null = null;
  let attemptKey: string | null = null;
  let empresaId: string | null = null;
  let actorUserId: string | null = null;

  try {
    requirePost(request);
    await requireUser(request);
    if (Deno.env.get("AQUECEDOR_CANARY_ENABLED") !== "true") {
      throw new HttpError(423, "external_effects_off", "Canário externo desabilitado.");
    }
    if (
      !(await equalSecret(
        request.headers.get("x-aquecedor-canary-key") ?? "",
        requiredEnv("AQUECEDOR_CANARY_KEY"),
      ))
    ) {
      throw new HttpError(401, "unauthorized", "Autorização de canário obrigatória.");
    }

    warmupId = requiredEnv("AQUECEDOR_CANARY_WARMUP_ID");
    empresaId = requiredEnv("AQUECEDOR_CANARY_EMPRESA_ID");
    const expectedInstanceName = requiredEnv("AQUECEDOR_CANARY_INSTANCE_NAME");
    actorUserId = await requireCanaryAuthority(request, empresaId);
    service = createServiceClient();

    // Claim via the canonical external-effect lock before reading a token or
    // reaching the network. Any result is finalized closed, so retry is never
    // available for this canary even when an upstream outcome is unknown.
    attemptKey = crypto.randomUUID();
    const { data: begin, error: beginError } = await service.rpc("eva_external_effect_begin", {
      p_effect_type: EFFECT_TYPE,
      p_aggregate_id: warmupId,
      p_empresa_id: empresaId,
      p_attempt_key: attemptKey,
    });
    if (beginError)
      throw new HttpError(503, "canary_lock_unavailable", "Não foi possível reservar o canário.");
    const effect = begin as EffectBeginReceipt;
    if (!effect.allowed || effect.attemptKey !== attemptKey) {
      throw new HttpError(
        409,
        "canary_already_claimed",
        "Canário já executado ou em estado desconhecido.",
      );
    }

    const warmup = await resolveWarmupForRaul(service, { warmupId, empresaId, requireToken: true });
    if (warmup.provider !== "uazapi" || warmup.instanceName !== expectedInstanceName) {
      throw new HttpError(409, "canary_target_drift", "O alvo aprovado do canário mudou.");
    }

    // The rotated Automind credential, provider endpoint, and chip token are
    // resolved only server-side; the caller cannot supply or override them.
    const receipt = await provisionRaulInstance({
      provider: warmup.provider,
      instanceName: warmup.instanceName,
      token: warmup.token!,
    });
    const result = {
      canary: true,
      operation: "provision",
      externalEffects: true,
      provider: receipt.provider,
      upstreamStatus: receipt.status,
      responseKind: receipt.responseKind,
    };
    const [finishResult, ledgerResult] = await Promise.all([
      service.rpc("eva_external_effect_finish", {
        p_effect_type: EFFECT_TYPE,
        p_aggregate_id: warmupId,
        p_attempt_key: attemptKey,
        p_status: "confirmed",
        p_provider_message_id: null,
        p_safe_error: null,
      }),
      service.from("eva_event_ledger").insert({
        empresa_id: empresaId,
        aggregate_type: "CHIP_WARMUP",
        aggregate_id: warmupId,
        event_type: "chip.warmup.aquecedor.canary.executed",
        reason_code: "CLEVEL_DECISION",
        actor_user_id: actorUserId,
        payload: result,
      }),
    ]);
    if (finishResult.error || ledgerResult.error) {
      throw new HttpError(
        503,
        "canary_audit_unavailable",
        "Recibo do canário não pôde ser registrado.",
      );
    }
    return jsonResponse(request, 200, { ok: true, ...result });
  } catch (error) {
    if (service && warmupId && attemptKey && empresaId && actorUserId) {
      const known = error instanceof RaulMaturadorError ? error : null;
      const result = {
        canary: true,
        operation: "provision",
        externalEffects: "unknown",
        safeError: known?.code ?? "canary_execution_failed",
      };
      const [finishResult, ledgerResult] = await Promise.all([
        service.rpc("eva_external_effect_finish", {
          p_effect_type: EFFECT_TYPE,
          p_aggregate_id: warmupId,
          p_attempt_key: attemptKey,
          p_status: "unknown",
          p_provider_message_id: null,
          p_safe_error: result.safeError,
        }),
        service.from("eva_event_ledger").insert({
          empresa_id: empresaId,
          aggregate_type: "CHIP_WARMUP",
          aggregate_id: warmupId,
          event_type: "chip.warmup.aquecedor.canary.unknown",
          reason_code: "CLEVEL_DECISION",
          actor_user_id: actorUserId,
          payload: result,
        }),
      ]);
      if (finishResult.error || ledgerResult.error) {
        throw new HttpError(
          503,
          "canary_audit_unavailable",
          "Recibo do canário não pôde ser registrado.",
        );
      }
    }
    if (error instanceof RaulMaturadorError || error instanceof RaulWarmupResolutionError) {
      return jsonResponse(request, error.status, {
        error: { code: error.code, message: "Canário do Aquecedor não foi concluído." },
      });
    }
    return errorResponse(request, error);
  }
});
