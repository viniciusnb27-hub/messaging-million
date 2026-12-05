// Plano de chips: owner-triggered chip provisioning pipeline.
//
// One run = one chip: Salvy number (governed purchase, still approved and
// dispatched by salvy-provisioning) -> UAZAPI instance -> QR / pair code ->
// connected -> warm-up in Automind -> assigned (sales rotation). Every `advance` call executes at
// most one step for one run and re-checks the owner's budget and kill switch
// in the database first. Provider-facing steps also need
// CHIP_PIPELINE_PROVIDER_ENABLED=true; without it the pipeline is database
// only and answers 423, like every other external effect in Eva.
//
// This function never sends a WhatsApp message and never calls the Salvy
// purchase endpoint itself. The only Automind calls go through
// _shared/automindWarmup.ts, behind AUTOMIND_WARMUP_ENABLED and the fixed tenant.
import {
  createServiceClient,
  createUserClient,
  errorResponse,
  getDeviceCredentials,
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
  connectInstance,
  createInstance,
  getInstanceStatus,
  ProviderError,
} from "../_shared/whatsappProvider.ts";
import { configureAuthenticatedWebhook } from "../_shared/webhookAuth.ts";
import { chipPipelineInventoryPhone } from "../_shared/chip-integration-private-store.ts";
import {
  evaluateNumberReadiness,
  pairingOutcome,
  PROVIDER_FACING_STEPS,
  providerStepsEnabled,
  slugifyInstanceName,
  TERMINAL_STATUSES,
  type ChipPipelineStatus,
} from "../_shared/chipPipeline.ts";
import {
  AutomindOperationError,
  automindWarmupGate,
  enrollInAutomind,
  readAutomindState,
  removeFromAutomind,
  warmingDecision,
  type AutomindResult,
} from "../_shared/automindWarmup.ts";
import { automindEdgeDeps, automindEnv } from "../_shared/automindEdge.ts";

const reason = z.string().trim().min(1).max(500);
const inputSchema = z.discriminatedUnion("action", [
  z.object({ action: z.literal("overview"), empresaId: z.string().uuid() }),
  z.object({
    action: z.literal("budget_set"),
    empresaId: z.string().uuid(),
    productId: z.string().uuid(),
    enabled: z.boolean(),
    maxNumbersPerMonth: z.number().int().min(0).max(200),
    maxMonthlyCostCents: z.number().int().min(0),
    unitCostCents: z.number().int().min(0),
    defaultDailyLimit: z.number().int().min(1).max(120).default(20),
    reason,
  }),
  z.object({
    action: z.literal("plan"),
    empresaId: z.string().uuid(),
    count: z.number().int().min(1).max(20),
    areaCode: z
      .string()
      .trim()
      .regex(/^\d{2,3}$/),
    agentId: z.string().uuid().nullable().optional(),
    displayPrefix: z.string().trim().max(40).optional(),
    reason,
  }),
  z.object({
    action: z.literal("cancel"),
    empresaId: z.string().uuid(),
    runId: z.string().uuid(),
    reason,
  }),
  z.object({
    action: z.literal("advance"),
    empresaId: z.string().uuid(),
    runId: z.string().uuid(),
  }),
]);

type ClaimedRun = {
  id: string;
  status: ChipPipelineStatus;
  empresaId: string;
  productId: string;
  createdBy: string;
  agentId: string | null;
  areaCode: string;
  displayName: string;
  dailyLimit: number;
  salvyRequestId: string | null;
  salvyRequestStatus: string | null;
  inventoryItemId: string | null;
  inventoryItemIdByResource: string | null;
  deviceId: string | null;
  phoneSuffix: string | null;
};

function rpcFailure(status: number, code: string, message: string, error: { code?: string }) {
  if (error.code === "42501") return new HttpError(403, `${code}_forbidden`, message);
  if (error.code === "23514") return new HttpError(409, code, message);
  return new HttpError(status, code, message);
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
      "chip_pipeline_owner_required",
      "Só o dono ou a Diretoria opera o plano de chips.",
    );
  }
}

async function record(
  service: ReturnType<typeof createServiceClient>,
  runId: string,
  status: ChipPipelineStatus,
  patch: Record<string, unknown> = {},
  errorCode: string | null = null,
) {
  const { data, error } = await service.rpc("eva_chip_pipeline_record_step", {
    p_run_id: runId,
    p_status: status,
    p_patch: patch,
    p_error_code: errorCode,
  });
  if (error)
    throw new HttpError(503, "chip_pipeline_record_failed", "Não foi possível registrar a etapa.");
  return data;
}

function waiting(
  request: Request,
  run: ClaimedRun,
  waitingFor: string,
  extra: Record<string, unknown> = {},
) {
  return jsonResponse(request, 202, {
    runId: run.id,
    status: run.status,
    waitingFor,
    externalEffects: false,
    ...extra,
  });
}

async function stepQueued(
  request: Request,
  run: ClaimedRun,
  service: ReturnType<typeof createServiceClient>,
) {
  // Governed purchase request. It still needs an independent C-Level approval
  // and a dispatch through salvy-provisioning; nothing is bought here.
  const { data, error } = await createUserClient(request).rpc("eva_salvy_provision_batch", {
    p_empresa_id: run.empresaId,
    p_product_id: run.productId,
    p_idempotency_key: `chip-pipeline:${run.id}`,
    p_reason: `Plano de chips: ${run.displayName}`,
    p_requests: [{ areaCode: run.areaCode, name: run.displayName }],
  });
  if (error)
    throw rpcFailure(
      409,
      "chip_pipeline_salvy_request_rejected",
      "Pedido Salvy não foi registrado.",
      error,
    );
  const batch = data as { batchId: string; requestIds: string[] };
  const updated = await record(service, run.id, "number_requested", {
    salvyBatchId: batch.batchId,
    salvyRequestId: batch.requestIds?.[0] ?? null,
  });
  return jsonResponse(request, 200, {
    run: updated,
    externalEffects: false,
    next: "salvy_approval_dispatch",
  });
}

async function stepNumberRequested(
  request: Request,
  run: ClaimedRun,
  service: ReturnType<typeof createServiceClient>,
) {
  const readiness = evaluateNumberReadiness({
    status: run.salvyRequestStatus,
    inventoryItemId: run.inventoryItemIdByResource,
  });
  if ("failed" in readiness) {
    const updated = await record(service, run.id, "failed", {}, readiness.code);
    return jsonResponse(request, 200, { run: updated, externalEffects: false });
  }
  if (!readiness.ready) return waiting(request, run, readiness.waitingFor);
  const updated = await record(service, run.id, "number_ready", {
    inventoryItemId: readiness.inventoryItemId,
  });
  return jsonResponse(request, 200, {
    run: updated,
    externalEffects: false,
    next: "create_instance",
  });
}

async function stepNumberReady(
  request: Request,
  run: ClaimedRun,
  service: ReturnType<typeof createServiceClient>,
  userId: string,
) {
  const apiUrl = (Deno.env.get("UAZAPI_URL") ?? "").replace(/\/+$/, "");
  const adminToken = Deno.env.get("UAZAPI_ADMIN_TOKEN") ?? "";
  if (!apiUrl || !adminToken)
    throw new HttpError(503, "uazapi_not_configured", "UAZAPI não configurada.");
  const instanceName = slugifyInstanceName(run.displayName, run.id.slice(0, 6));
  const created = await createInstance({
    provider: "uazapi",
    api_url: apiUrl,
    admin_token: adminToken,
    instance_name: instanceName,
  });
  if (!created.instance_token)
    throw new HttpError(
      502,
      "uazapi_instance_token_missing",
      "UAZAPI não devolveu o token da instância.",
    );

  const { data: device, error: insertError } = await service
    .from("devices")
    .insert({
      user_id: userId,
      name: run.displayName,
      provider: "uazapi",
      instance_name: instanceName,
      status: "connecting",
    })
    .select("id")
    .single();
  if (insertError || !device)
    throw new HttpError(500, "device_insert_failed", "Não foi possível registrar o chip.");

  const { error: credentialError } = await service.rpc("upsert_device_credentials_for_service", {
    p_device_id: device.id,
    p_api_url: apiUrl,
    p_api_token: null,
    p_admin_token: adminToken,
    p_instance_token: created.instance_token,
  });
  if (credentialError) {
    await service.from("devices").delete().eq("id", device.id);
    throw new HttpError(
      500,
      "device_credentials_failed",
      "Falha ao proteger as credenciais do chip.",
    );
  }
  const { error: assignmentError } = await service
    .from("device_empresa_assignments")
    .insert({ device_id: device.id, empresa_id: run.empresaId, assigned_by: userId });
  if (assignmentError) {
    await service.from("devices").delete().eq("id", device.id);
    throw new HttpError(
      500,
      "device_assignment_failed",
      "Não foi possível vincular o chip à empresa.",
    );
  }
  // Link the Salvy number to the chip so the dispatch guard (salvy readiness)
  // knows this device and confirms the activation when it connects.
  if (run.inventoryItemId) {
    const { error: allocateError } = await createUserClient(request).rpc(
      "eva_salvy_allocate_number",
      {
        p_inventory_item_id: run.inventoryItemId,
        p_empresa_id: run.empresaId,
        p_product_id: run.productId,
        p_device_id: device.id,
        p_idempotency_key: `chip-pipeline:${run.id}:allocate`,
        p_reason: `Plano de chips: ${run.displayName}`,
      },
    );
    if (allocateError) {
      logEvent("chip_pipeline_allocate_failed", {
        run_id: run.id,
        code: allocateError.code ?? null,
      });
      const updated = await record(
        service,
        run.id,
        "instance_created",
        { deviceId: device.id },
        "salvy_allocate_failed",
      );
      return jsonResponse(request, 200, {
        run: updated,
        externalEffects: true,
        warning: "salvy_allocate_failed",
      });
    }
  }
  const updated = await record(service, run.id, "instance_created", { deviceId: device.id });
  return jsonResponse(request, 200, { run: updated, externalEffects: true, next: "pairing" });
}

async function loadDevice(service: ReturnType<typeof createServiceClient>, deviceId: string) {
  const { data: device } = await service
    .from("devices")
    .select("id, provider, instance_name, status, phone_number, last_connected_at")
    .eq("id", deviceId)
    .maybeSingle();
  if (!device)
    throw new HttpError(409, "chip_pipeline_device_missing", "O chip desta etapa não existe mais.");
  const credentials = await getDeviceCredentials(service, deviceId);
  return { ...device, ...credentials, provider: "uazapi" as const };
}

async function stepInstanceCreated(
  request: Request,
  run: ClaimedRun,
  service: ReturnType<typeof createServiceClient>,
) {
  if (!run.deviceId) throw new HttpError(409, "chip_pipeline_device_missing", "Etapa sem chip.");
  const device = await loadDevice(service, run.deviceId);
  const phoneLookup = run.inventoryItemId
    ? await chipPipelineInventoryPhone(service, run.inventoryItemId)
    : { phone: undefined, error: null };
  if (phoneLookup.error) console.error(phoneLookup.error);
  const phoneHint = phoneLookup.phone;
  const outcome = pairingOutcome(await connectInstance(device, phoneHint));
  const webhookUrl = `${Deno.env.get("SUPABASE_URL")}/functions/v1/uazapi-webhook`;
  await configureAuthenticatedWebhook(service, device, webhookUrl);
  if (outcome.state === "connected") {
    await service
      .from("devices")
      .update({
        status: "connected",
        phone_number: outcome.phone ?? device.phone_number,
        qr_code: null,
        pair_code: null,
        last_connected_at: new Date().toISOString(),
      })
      .eq("id", device.id);
    await service.rpc("eva_salvy_activation_confirm_connected", {
      p_device_id: device.id,
      p_connected_phone: outcome.phone,
    });
    const updated = await record(service, run.id, "connected", {
      phoneE164: outcome.phone ?? phoneHint ?? null,
    });
    return jsonResponse(request, 200, {
      run: updated,
      externalEffects: true,
      next: "attach_agent",
    });
  }
  await service
    .from("devices")
    .update({ status: "connecting", qr_code: outcome.qrCode, pair_code: outcome.pairCode })
    .eq("id", device.id);
  const updated = await record(service, run.id, "pairing", { phoneE164: phoneHint ?? null });
  return jsonResponse(request, 200, {
    run: updated,
    externalEffects: true,
    qrCode: outcome.qrCode,
    pairCode: outcome.pairCode,
    next: "scan_qr",
  });
}

async function stepPairing(
  request: Request,
  run: ClaimedRun,
  service: ReturnType<typeof createServiceClient>,
) {
  if (!run.deviceId) throw new HttpError(409, "chip_pipeline_device_missing", "Etapa sem chip.");
  const device = await loadDevice(service, run.deviceId);
  const current = await getInstanceStatus(device);
  if (current.status !== "connected") {
    return waiting(request, run, "scan_qr", { deviceId: device.id });
  }
  const webhookUrl = `${Deno.env.get("SUPABASE_URL")}/functions/v1/uazapi-webhook`;
  await configureAuthenticatedWebhook(service, device, webhookUrl);
  await service
    .from("devices")
    .update({
      status: "connected",
      phone_number: current.phone_number ?? device.phone_number,
      qr_code: null,
      pair_code: null,
      last_connected_at: new Date().toISOString(),
    })
    .eq("id", device.id);
  await service.rpc("eva_salvy_activation_confirm_connected", {
    p_device_id: device.id,
    p_connected_phone: current.phone_number ?? null,
  });
  const updated = await record(service, run.id, "connected", {
    phoneE164: current.phone_number ?? null,
  });
  return jsonResponse(request, 200, { run: updated, externalEffects: true, next: "attach_agent" });
}

// connected -> warming: warming now means "in Automind" (Yatta Aquecimento).
// The chip is NOT in the sales rotation yet; it joins the warm-up pool and,
// when AUTOMIND_WARMUP_ENABLED and the fixed tenant allow it, is enrolled in
// Automind right away. Otherwise the warming step enrolls it later.
async function stepConnected(
  request: Request,
  run: ClaimedRun,
  service: ReturnType<typeof createServiceClient>,
  userClient: ReturnType<typeof createUserClient>,
) {
  if (!run.agentId) return waiting(request, run, "agent_required");
  const { data, error } = await service.rpc("eva_chip_pipeline_attach_agent", { p_run_id: run.id });
  if (error)
    throw rpcFailure(
      409,
      "chip_pipeline_attach_failed",
      "Não foi possível começar o aquecimento do chip.",
      error,
    );
  const automind = await joinAutomindWarmup(run, service, userClient, true);
  return jsonResponse(request, 200, {
    run: data,
    automind,
    externalEffects: automind?.externalEffects ?? false,
    next: "automind",
  });
}

async function joinAutomindWarmup(
  run: ClaimedRun,
  service: ReturnType<typeof createServiceClient>,
  userClient: ReturnType<typeof createUserClient>,
  joinPool: boolean,
): Promise<AutomindResult | null> {
  if (!run.deviceId) return null;
  if (joinPool) {
    const { error } = await userClient.rpc("eva_warmup_pool_set", {
      p_empresa_id: run.empresaId,
      p_device_id: run.deviceId,
      p_active: true,
      p_persona_name: run.displayName.slice(0, 40),
      p_reason: "Plano de chips: aquecimento pelo Automind",
    });
    if (error) {
      logEvent("chip_pipeline_warmup_pool_failed", { run_id: run.id, code: error.code ?? null });
      return null;
    }
  }
  if (!automindWarmupGate(automindEnv(), run.empresaId).enabled) return null;
  try {
    return await enrollInAutomind(automindEdgeDeps(service), userClient, {
      empresaId: run.empresaId,
      deviceId: run.deviceId,
    });
  } catch (error) {
    logEvent("chip_pipeline_automind_enroll_failed", {
      run_id: run.id,
      code: error instanceof AutomindOperationError ? error.code : "unknown",
    });
    return null;
  }
}

// warming -> assigned: after the required days in Automind (or the owner's
// manual release) Eva takes the chip out of Automind and only then puts it in
// the agent's sales rotation (eva_chip_pipeline_assign_after_warmup).
async function stepWarming(
  request: Request,
  run: ClaimedRun,
  service: ReturnType<typeof createServiceClient>,
  userClient: ReturnType<typeof createUserClient>,
) {
  if (!run.deviceId) throw new HttpError(409, "chip_pipeline_device_missing", "Etapa sem chip.");
  const deps = automindEdgeDeps(service);
  const state = await readAutomindState(deps, run.deviceId);
  const gateOpen = automindWarmupGate(automindEnv(), run.empresaId).enabled;
  const decision = warmingDecision(state, gateOpen);
  const progress = { daysInWarmup: state.daysInWarmup, requiredDays: state.requiredDays };

  if (decision.kind === "wait") return waiting(request, run, decision.waitingFor, progress);
  if (decision.kind === "enroll") {
    const automind = await joinAutomindWarmup(run, service, userClient, !state.empresaId);
    return waiting(
      request,
      run,
      automind?.status === "enrolled" ? "automind_days" : "automind_enroll",
      { ...progress, automind, externalEffects: automind?.externalEffects ?? false },
    );
  }

  let removal: AutomindResult | null = null;
  if (decision.kind === "remove_then_assign") {
    removal = await removeFromAutomind(deps, service, {
      empresaId: run.empresaId,
      deviceId: run.deviceId,
      trigger: "ready",
    });
    if (removal.status !== "removed") {
      return waiting(
        request,
        run,
        removal.status === "unknown" ? "automind_unknown" : "automind_error",
        { ...progress, automind: removal, externalEffects: removal.externalEffects },
      );
    }
  }
  const { data, error } = await service.rpc("eva_chip_pipeline_assign_after_warmup", {
    p_run_id: run.id,
  });
  if (error)
    throw rpcFailure(
      409,
      "chip_pipeline_assign_failed",
      "Não foi possível colocar o chip no rodízio de venda.",
      error,
    );
  return jsonResponse(request, 200, {
    run: data,
    automind: removal,
    externalEffects: removal?.externalEffects ?? false,
  });
}

Deno.serve(async (request) => {
  const preflight = handlePreflight(request);
  if (preflight) return preflight;
  try {
    requirePost(request);
    const user = await requireUser(request);
    const raw = await request.json().catch(() => ({}));
    const parsed = inputSchema.safeParse(raw);
    if (!parsed.success) throw new HttpError(400, "invalid_payload", "Solicitação inválida.");
    const input = parsed.data;
    const userClient = createUserClient(request);

    if (input.action === "overview") {
      await requireEmpresaCapability(request, input.empresaId, "integrations.read");
      const { data, error } = await userClient.rpc("eva_chip_pipeline_overview", {
        p_empresa_id: input.empresaId,
      });
      if (error)
        throw rpcFailure(
          503,
          "chip_pipeline_overview_failed",
          "Plano de chips indisponível.",
          error,
        );
      return jsonResponse(request, 200, {
        ...(data as object),
        providerStepsEnabled: providerStepsEnabled({
          CHIP_PIPELINE_PROVIDER_ENABLED:
            Deno.env.get("CHIP_PIPELINE_PROVIDER_ENABLED") ?? undefined,
        }),
      });
    }

    await requireOwner(request, input.empresaId);

    if (input.action === "budget_set") {
      const { data, error } = await userClient.rpc("eva_chip_budget_set", {
        p_empresa_id: input.empresaId,
        p_product_id: input.productId,
        p_enabled: input.enabled,
        p_max_numbers_per_month: input.maxNumbersPerMonth,
        p_max_monthly_cost_cents: input.maxMonthlyCostCents,
        p_unit_cost_cents: input.unitCostCents,
        p_default_daily_limit: input.defaultDailyLimit,
        p_reason: input.reason,
      });
      if (error)
        throw rpcFailure(409, "chip_budget_rejected", "Orçamento de chips não foi gravado.", error);
      return jsonResponse(request, 200, { budget: data, externalEffects: false });
    }

    if (input.action === "plan") {
      const { data, error } = await userClient.rpc("eva_chip_pipeline_plan", {
        p_empresa_id: input.empresaId,
        p_count: input.count,
        p_area_code: input.areaCode,
        p_agent_id: input.agentId ?? null,
        p_display_prefix: input.displayPrefix ?? null,
        p_reason: input.reason,
      });
      if (error)
        throw rpcFailure(
          409,
          "chip_plan_rejected",
          "O plano de chips foi recusado (orçamento ou dados).",
          error,
        );
      return jsonResponse(request, 202, { ...(data as object), externalEffects: false });
    }

    if (input.action === "cancel") {
      const { data, error } = await userClient.rpc("eva_chip_pipeline_cancel", {
        p_empresa_id: input.empresaId,
        p_run_id: input.runId,
        p_reason: input.reason,
      });
      if (error) throw rpcFailure(409, "chip_cancel_rejected", "Não foi possível cancelar.", error);
      return jsonResponse(request, 200, { run: data, externalEffects: false });
    }

    // advance: one step for one run, kill switch checked by the claim.
    const service = createServiceClient();
    const { data: claim, error: claimError } = await service.rpc("eva_chip_pipeline_claim_step", {
      p_run_id: input.runId,
    });
    if (claimError || !claim) {
      throw rpcFailure(
        409,
        "chip_pipeline_step_refused",
        "Etapa recusada (orçamento desligado ou chip encerrado).",
        claimError ?? {},
      );
    }
    const run = claim as ClaimedRun;
    if (run.empresaId !== input.empresaId)
      throw new HttpError(404, "chip_run_not_found", "Chip não encontrado nesta empresa.");
    if (TERMINAL_STATUSES.has(run.status))
      throw new HttpError(409, "chip_pipeline_terminal", "Este chip já terminou.");
    if (
      PROVIDER_FACING_STEPS.has(run.status) &&
      !providerStepsEnabled({
        CHIP_PIPELINE_PROVIDER_ENABLED: Deno.env.get("CHIP_PIPELINE_PROVIDER_ENABLED") ?? undefined,
      })
    ) {
      throw new HttpError(
        423,
        "chip_pipeline_provider_disabled",
        "As etapas com a UAZAPI ainda não foram liberadas pelo dono.",
      );
    }

    try {
      switch (run.status) {
        case "queued":
          return await stepQueued(request, run, service);
        case "number_requested":
          return await stepNumberRequested(request, run, service);
        case "number_ready":
          return await stepNumberReady(request, run, service, user.id);
        case "instance_created":
          return await stepInstanceCreated(request, run, service);
        case "pairing":
          return await stepPairing(request, run, service);
        case "connected":
          return await stepConnected(request, run, service, userClient);
        case "warming":
          return await stepWarming(request, run, service, userClient);
        default:
          throw new HttpError(409, "chip_pipeline_unknown_step", "Etapa desconhecida.");
      }
    } catch (error) {
      if (error instanceof ProviderError) {
        logEvent("chip_pipeline_provider_failed", {
          run_id: run.id,
          step: run.status,
          category: error.category ?? null,
        });
        throw new HttpError(
          error.status ?? 502,
          "chip_pipeline_provider_failed",
          "O provedor WhatsApp não respondeu como esperado.",
        );
      }
      throw error;
    }
  } catch (error) {
    return errorResponse(request, error);
  }
});
