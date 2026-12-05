// Yatta Aquecimento via AUTOMIND: the dashboard /warmup and the scheduler
// sweep. Replaces the internal chip-to-chip engine (warmup-engine, retired).
//
// Guarantees:
//   * only the active C-Level owner (integrations.salvy.manage) changes
//     anything; the database re-checks it in every owner RPC;
//   * Automind is reached only with AUTOMIND_WARMUP_ENABLED=true and for the
//     fixed tenant AUTOMIND_WARMUP_EMPRESA_ID; enrolling a chip bought through
//     Salvy also needs the owner's chip budget switched on (kill switch, checked
//     by the database). An own chip has no budget: only the flag governs it;
//   * the chip's UAZAPI token is read here, on the server, and goes only to
//     Automind; it is never returned, stored with the enrollment or logged;
//   * enrolling twice does not call Automind again; a timeout or an ambiguous
//     answer is recorded as `unknown` and never retried automatically.
import {
  createServiceClient,
  createUserClient,
  errorResponse,
  handlePreflight,
  HttpError,
  jsonResponse,
  logEvent,
  requireEmpresaCapability,
  requirePost,
  requireUser,
  z,
} from "../_shared/request-security.ts";
import {
  AutomindOperationError,
  automindWarmupGate,
  cycleAutomind,
  enrollInAutomind,
  removeFromAutomind,
  sweepAutomind,
} from "../_shared/automindWarmup.ts";
import { automindEdgeDeps, automindEnv } from "../_shared/automindEdge.ts";
import { classifyWarmupReviewQueue, platformLlmClassifier } from "../_shared/warmupInbound.ts";
import {
  getPlatformLlmKey,
  PLATFORM_LLM_ENDPOINT,
  PLATFORM_LLM_MODEL,
} from "../_shared/platformLlm.ts";
import { CHIP_IN_AGENT_MESSAGE, chipsInSalesRotation } from "../_shared/chipSalesRotation.ts";

const reason = z.string().trim().min(1).max(500);
const empresaId = z.string().uuid();
const deviceId = z.string().uuid();
const inputSchema = z.discriminatedUnion("action", [
  z.object({ action: z.literal("overview"), empresaId }),
  z.object({
    action: z.literal("pool_set"),
    empresaId,
    deviceId,
    active: z.boolean(),
    personaName: z.string().trim().min(1).max(40),
    reason,
  }),
  z.object({ action: z.literal("enroll"), empresaId, deviceId }),
  // Lote: vários chips de uma vez (até 20 por chamada, um de cada vez). Cada chip passa
  // pelas mesmas travas do enroll individual; a falha de um não para os outros.
  z.object({
    action: z.literal("enroll_many"),
    empresaId,
    deviceIds: z.array(deviceId).min(1).max(20),
  }),
  z.object({ action: z.literal("remove"), empresaId, deviceId }),
  z.object({ action: z.literal("release"), empresaId, deviceId, released: z.boolean(), reason }),
  z.object({
    action: z.literal("set_days"),
    empresaId,
    days: z.number().int().min(1).max(60),
    reason,
  }),
  z.object({
    action: z.literal("resolve"),
    empresaId,
    deviceId,
    status: z.enum(["enrolled", "removed"]),
    reason,
  }),
  z.object({ action: z.literal("sweep"), limit: z.number().int().min(1).max(100).optional() }),
]);

function rpcFailure(code: string, message: string, error: { code?: string }) {
  if (error.code === "42501") return new HttpError(403, `${code}_forbidden`, message);
  if (error.code === "23514" || error.code === "22023") return new HttpError(409, code, message);
  return new HttpError(503, code, message);
}

async function requireOwner(request: Request, empresaId: string) {
  await requireEmpresaCapability(request, empresaId, "integrations.salvy.manage");
  // Dono ou Diretoria (c_level + admin globais, membro ativo): mesma regra de
  // private.eva_chip_can_manage, que as RPCs conferem de novo.
  const { data, error } = await createUserClient(request).rpc("eva_my_chip_management", {
    p_empresa_id: empresaId,
  });
  if (error || (data !== true && data !== "true")) {
    throw new HttpError(
      403,
      "warmup_owner_required",
      "Só o dono ou a Diretoria opera o aquecimento.",
    );
  }
}

function requireGate(empresaId: string) {
  const gate = automindWarmupGate(automindEnv(), empresaId);
  if (!gate.enabled) {
    throw new HttpError(
      423,
      gate.code,
      gate.code === "automind_tenant_not_allowed"
        ? "Esta empresa não está liberada para o Automind."
        : "O aquecimento pelo Automind ainda não foi ligado pelo dono.",
    );
  }
}

async function isInternalCaller(request: Request): Promise<boolean> {
  const secret = request.headers.get("x-eva-scheduler-secret")?.trim();
  const runtime = Deno.env.get("EVA_SCHEDULER_SHARED_SECRET")?.trim();
  if (!secret || !runtime || secret.length !== runtime.length) return false;
  let diff = 0;
  for (let i = 0; i < secret.length; i += 1) diff |= secret.charCodeAt(i) ^ runtime.charCodeAt(i);
  return diff === 0;
}

function logResult(
  event: string,
  result: { deviceId: string; status: string; code: string | null },
) {
  logEvent(event, { device_id: result.deviceId, status: result.status, code: result.code });
}

Deno.serve(async (request) => {
  const preflight = handlePreflight(request);
  if (preflight) return preflight;
  try {
    requirePost(request);
    const raw = (await request.json().catch(() => ({}))) as Record<string, unknown>;
    // The scheduler posts an empty body with its secret: that is a sweep.
    const internal = await isInternalCaller(request);
    if (internal && !raw.action) raw.action = "sweep";
    const parsed = inputSchema.safeParse(raw);
    if (!parsed.success) throw new HttpError(400, "invalid_payload", "Solicitação inválida.");
    const input = parsed.data;
    const service = createServiceClient();

    if (input.action === "sweep") {
      if (!internal) throw new HttpError(403, "forbidden", "Somente o agendador.");
      // Aquecimento observado primeiro, mesmo com o Automind desligado: prazo de 2 h da revisão
      // (vencido = cliente, a IA responde), retenção de 15 dias e a fila do LLM curto (só sugere,
      // só com a flag eva.aquecimento_revisar_llm). Falha aqui não para o sweep.
      await service.rpc("eva_warmup_observed_purge", { p_days: 15 }).then(
        () => undefined,
        () => undefined,
      );
      const reviewQueue = await classifyWarmupReviewQueue(
        service,
        platformLlmClassifier(getPlatformLlmKey(), {
          endpoint: PLATFORM_LLM_ENDPOINT,
          model: PLATFORM_LLM_MODEL,
        }),
      ).catch(() => ({ classified: 0 }));
      if ((automindEnv().AUTOMIND_WARMUP_ENABLED ?? "").trim().toLowerCase() !== "true") {
        return jsonResponse(request, 200, { ok: true, automind: "disabled", reviewQueue });
      }
      const result = await sweepAutomind(
        automindEdgeDeps(service),
        automindEnv(),
        input.limit ?? 20,
      );
      for (const item of result.results)
        logEvent("automind_sweep_item", {
          device_id: item.deviceId,
          trigger: item.trigger,
          outcome: item.outcome,
          code: item.code ?? null,
        });
      // Ciclo (AUTOMIND_WARMUP_CYCLE_ENABLED + flag eva.aquecimento_ciclo). Falha aqui não desfaz
      // o sweep.
      let cycle: { enabled: boolean; results?: unknown[]; error?: string };
      try {
        const done = await cycleAutomind(
          automindEdgeDeps(service),
          automindEnv(),
          input.limit ?? 20,
        );
        for (const item of done.results)
          logEvent("automind_cycle_item", {
            device_id: item.deviceId,
            operation: item.operation,
            outcome: item.outcome,
            code: item.code ?? null,
          });
        cycle = done;
      } catch (failure) {
        cycle = {
          enabled: true,
          error: failure instanceof AutomindOperationError ? failure.code : "automind_cycle_failed",
        };
      }
      return jsonResponse(request, 200, { ok: true, ...result, cycle, reviewQueue });
    }

    await requireUser(request);
    const userClient = createUserClient(request);

    if (input.action === "overview") {
      await requireEmpresaCapability(request, input.empresaId, "integrations.read");
      const { data, error } = await userClient.rpc("eva_warmup_overview", {
        p_empresa_id: input.empresaId,
      });
      if (error) throw rpcFailure("warmup_overview_failed", "Aquecimento indisponível.", error);
      const gate = automindWarmupGate(automindEnv(), input.empresaId);
      // A RPC não olha agent_devices: marca aqui os candidatos que já têm agente.
      const overview = (data ?? {}) as { candidates?: { deviceId: string }[] };
      const candidates = Array.isArray(overview.candidates) ? overview.candidates : [];
      let inAgent = new Set<string>();
      try {
        inAgent = await chipsInSalesRotation(
          service,
          candidates.map((candidate) => candidate.deviceId),
        );
      } catch {
        // Sem a marca, o servidor ainda recusa o chip em uso (pool_set confere de novo).
        logEvent("warmup_overview_rotation_unavailable", { empresa_id: input.empresaId });
      }
      return jsonResponse(request, 200, {
        ...(data as object),
        candidates: candidates.map((candidate) => ({
          ...candidate,
          inSalesRotation: inAgent.has(candidate.deviceId),
        })),
        automindEnabled: gate.enabled,
        automindGate: gate.code,
      });
    }

    await requireOwner(request, input.empresaId);
    const deps = automindEdgeDeps(service);

    if (input.action === "pool_set") {
      // Entrar no grupo só vale se o chip puder aquecer. Chip com agente ativo/draining é
      // recusado antes, para a tentativa não deixar o chip dentro do grupo.
      if (input.active) {
        let inAgent: Set<string>;
        try {
          inAgent = await chipsInSalesRotation(service, [input.deviceId]);
        } catch {
          throw new HttpError(
            503,
            "warmup_rotation_check_failed",
            "Não foi possível conferir se o chip está em uso por agente.",
          );
        }
        if (inAgent.has(input.deviceId)) {
          throw new HttpError(409, "chip_in_sales_rotation", CHIP_IN_AGENT_MESSAGE);
        }
      }
      const { data, error } = await userClient.rpc("eva_warmup_pool_set", {
        p_empresa_id: input.empresaId,
        p_device_id: input.deviceId,
        p_active: input.active,
        p_persona_name: input.personaName,
        p_reason: input.reason,
      });
      if (error)
        throw rpcFailure(
          "warmup_pool_rejected",
          "Não foi possível alterar o pool (chip sem número ou sem vínculo?).",
          error,
        );
      // A retired chip leaves Automind right away when the gate is open; the
      // scheduler sweep catches it otherwise.
      let automind = null;
      if (!input.active && automindWarmupGate(automindEnv(), input.empresaId).enabled) {
        automind = await removeFromAutomind(deps, service, {
          empresaId: input.empresaId,
          deviceId: input.deviceId,
          trigger: "retired",
        });
        logResult("automind_remove_retired", automind);
      }
      return jsonResponse(request, 200, {
        member: data,
        automind,
        externalEffects: automind?.externalEffects ?? false,
      });
    }

    if (input.action === "enroll") {
      requireGate(input.empresaId);
      const result = await enrollInAutomind(deps, userClient, input);
      logResult("automind_enroll", result);
      return jsonResponse(request, 200, {
        automind: result,
        externalEffects: result.externalEffects,
      });
    }

    if (input.action === "enroll_many") {
      requireGate(input.empresaId);
      const results: Array<
        | { deviceId: string; ok: true; automind: unknown }
        | { deviceId: string; ok: false; code: string }
      > = [];
      for (const id of new Set(input.deviceIds)) {
        try {
          const result = await enrollInAutomind(deps, userClient, {
            empresaId: input.empresaId,
            deviceId: id,
          });
          logResult("automind_enroll", result);
          results.push({ deviceId: id, ok: true, automind: result });
        } catch (failure) {
          const code =
            failure instanceof AutomindOperationError ? failure.code : "automind_enroll_failed";
          logEvent("automind_enroll_many_item", { device_id: id, code });
          results.push({ deviceId: id, ok: false, code });
        }
      }
      return jsonResponse(request, 200, {
        results,
        externalEffects: results.some(
          (r) => r.ok && (r.automind as { externalEffects?: unknown }).externalEffects !== false,
        ),
      });
    }

    if (input.action === "remove") {
      requireGate(input.empresaId);
      const result = await removeFromAutomind(deps, userClient, { ...input, trigger: "manual" });
      logResult("automind_remove_manual", result);
      return jsonResponse(request, 200, {
        automind: result,
        externalEffects: result.externalEffects,
      });
    }

    if (input.action === "release") {
      const { data, error } = await userClient.rpc("eva_automind_release", {
        p_empresa_id: input.empresaId,
        p_device_id: input.deviceId,
        p_released: input.released,
        p_reason: input.reason,
      });
      if (error)
        throw rpcFailure("automind_release_rejected", "Não foi possível liberar o chip.", error);
      return jsonResponse(request, 200, { state: data, externalEffects: false });
    }

    if (input.action === "set_days") {
      const { data, error } = await userClient.rpc("eva_automind_set_required_days", {
        p_empresa_id: input.empresaId,
        p_days: input.days,
        p_reason: input.reason,
      });
      if (error)
        throw rpcFailure(
          "automind_days_rejected",
          "Não foi possível gravar os dias (configure antes o orçamento no Plano de chips).",
          error,
        );
      return jsonResponse(request, 200, { ...(data as object), externalEffects: false });
    }

    // resolve: the owner checked with Automind and closes an unknown attempt.
    const { data, error } = await userClient.rpc("eva_automind_resolve", {
      p_empresa_id: input.empresaId,
      p_device_id: input.deviceId,
      p_status: input.status,
      p_reason: input.reason,
    });
    if (error)
      throw rpcFailure("automind_resolve_rejected", "Nada a confirmar para este chip.", error);
    return jsonResponse(request, 200, { state: data, externalEffects: false });
  } catch (error) {
    if (error instanceof AutomindOperationError) {
      return jsonResponse(request, error.status, {
        error: { code: error.code, message: error.message },
      });
    }
    return errorResponse(request, error);
  }
});
