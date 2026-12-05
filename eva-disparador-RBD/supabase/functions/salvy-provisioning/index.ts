import {
  createServiceClient,
  createUserClient,
  errorResponse,
  handlePreflight,
  HttpError,
  jsonResponse,
  requireEmpresaCapability,
  requirePost,
  requireUser,
  z,
} from "../_shared/request-security.ts";
import { salvyRequest } from "../_shared/salvy.ts";
import {
  type ProvisioningRequestState,
  readProvisioningRequestState,
  SalvyStoreError,
} from "../_shared/salvy-private-store.ts";
import {
  createSalvyVirtualPhoneAccount,
  evaluateSalvyProvisioningGate,
  listSalvyAvailableAreaCodes,
  reconcileSalvyVirtualPhoneAccount,
  SalvyProvisioningError,
} from "../_shared/salvyProvisioning.ts";

const customFieldValue = z.union([z.string().max(256), z.number().finite(), z.boolean()]);
const customFieldsSchema = z.record(z.string().max(80), customFieldValue).optional();
const requestItemSchema = z.object({
  areaCode: z.string().trim().min(1).max(32),
  name: z.string().trim().max(120).nullable().optional(),
  costCenter: z.string().trim().max(120).nullable().optional(),
  employeeId: z.string().trim().max(120).nullable().optional(),
  customFields: customFieldsSchema,
});
const inputSchema = z.discriminatedUnion("action", [
  z.object({ action: z.literal("area_codes"), empresaId: z.string().uuid() }),
  z.object({
    action: z.literal("request"),
    empresaId: z.string().uuid(),
    productId: z.string().uuid(),
    idempotencyKey: z.string().trim().min(1).max(160),
    reason: z.string().trim().min(1).max(500),
    requests: z.array(requestItemSchema).min(1).max(20),
  }),
  z.object({
    action: z.literal("approve"),
    empresaId: z.string().uuid(),
    batchId: z.string().uuid(),
    reason: z.string().trim().min(1).max(500),
  }),
  z.object({
    action: z.literal("dispatch"),
    empresaId: z.string().uuid(),
    requestId: z.string().uuid(),
  }),
  z.object({
    action: z.literal("reconcile"),
    empresaId: z.string().uuid(),
    requestId: z.string().uuid(),
  }),
]);

function requiredToken(): string {
  const token = Deno.env.get("SALVY_API_TOKEN")?.trim();
  if (!token) throw new HttpError(503, "salvy_not_configured", "Integração Salvy não configurada.");
  return token;
}

function cleanCustomFields(value: Record<string, string | number | boolean> | undefined) {
  const fields = value ?? {};
  if (Object.keys(fields).length > 50) {
    throw new HttpError(400, "invalid_custom_fields", "Limite de campos adicionais excedido.");
  }
  for (const key of Object.keys(fields)) {
    if (
      /(token|secret|password|authorization|sms|code|otp|credential)/i.test(key) ||
      key.toLowerCase() === "evaprovisioningrequestid"
    ) {
      throw new HttpError(400, "invalid_custom_fields", "Campo adicional reservado ou sensível.");
    }
  }
  return fields;
}

async function requireCLevel(request: Request, empresaId: string) {
  // Dono ou Diretoria (c_level + admin globais, membro ativo).
  const { data, error } = await createUserClient(request).rpc("eva_my_chip_management", {
    p_empresa_id: empresaId,
  });
  if (error || (data !== true && data !== "true")) {
    throw new HttpError(
      403,
      "salvy_c_level_required",
      "Aprovação Salvy restrita ao dono ou à Diretoria.",
    );
  }
}

async function finishAttempt(
  service: ReturnType<typeof createServiceClient>,
  requestId: string,
  attemptKey: string,
  outcome: "created" | "failed" | "unknown",
  providerResourceId: string | null,
  safeErrorCode: string | null,
) {
  const { data, error } = await service.rpc("eva_salvy_provision_finish", {
    p_request_id: requestId,
    p_attempt_key: attemptKey,
    p_status: outcome,
    p_provider_resource_id: providerResourceId,
    p_safe_error_code: safeErrorCode,
  });
  if (error)
    throw new HttpError(
      503,
      "salvy_provisioning_receipt_failed",
      "Recibo de provisionamento indisponível.",
    );
  return data;
}

Deno.serve(async (request) => {
  const preflight = handlePreflight(request);
  if (preflight) return preflight;
  try {
    requirePost(request);
    await requireUser(request);
    const raw = await request.json().catch(() => ({}));
    const parsed = inputSchema.safeParse(raw);
    if (!parsed.success) throw new HttpError(400, "invalid_payload", "Solicitação Salvy inválida.");
    const input = parsed.data;

    if (input.action === "area_codes") {
      await requireEmpresaCapability(request, input.empresaId, "integrations.read");
      const areaCodes = await listSalvyAvailableAreaCodes(fetch, requiredToken());
      return jsonResponse(request, 200, { areaCodes, externalEffects: false });
    }

    if (input.action === "request") {
      await requireEmpresaCapability(request, input.empresaId, "integrations.salvy.manage");
      const areaCodes = await listSalvyAvailableAreaCodes(fetch, requiredToken());
      const requests = input.requests.map((item) => ({
        ...item,
        customFields: cleanCustomFields(item.customFields),
      }));
      if (requests.some((item) => !areaCodes.includes(item.areaCode))) {
        throw new HttpError(
          409,
          "salvy_area_code_unavailable",
          "Um dos DDDs não está disponível na Salvy.",
        );
      }
      const { data, error } = await createUserClient(request).rpc("eva_salvy_provision_batch", {
        p_empresa_id: input.empresaId,
        p_product_id: input.productId,
        p_idempotency_key: input.idempotencyKey,
        p_reason: input.reason,
        p_requests: requests,
      });
      if (error)
        throw new HttpError(
          error.code === "42501" ? 403 : 409,
          "salvy_request_rejected",
          "Pedido Salvy não foi registrado.",
        );
      return jsonResponse(request, 202, { ...data, externalEffects: false });
    }

    await requireEmpresaCapability(request, input.empresaId, "integrations.salvy.manage");
    await requireCLevel(request, input.empresaId);

    if (input.action === "approve") {
      const { data, error } = await createUserClient(request).rpc(
        "eva_salvy_provision_batch_approve",
        {
          p_batch_id: input.batchId,
          p_reason: input.reason,
        },
      );
      if (error)
        throw new HttpError(
          error.code === "42501" ? 403 : 409,
          "salvy_approval_rejected",
          "Aprovação Salvy não foi registrada.",
        );
      return jsonResponse(request, 200, { ...data, externalEffects: false });
    }

    const service = createServiceClient();
    if (input.action === "dispatch") {
      if (
        !evaluateSalvyProvisioningGate({
          SALVY_PROVISIONING_ENABLED: Deno.env.get("SALVY_PROVISIONING_ENABLED"),
          EXTERNAL_EFFECTS: Deno.env.get("EXTERNAL_EFFECTS"),
          EVA_EXTERNAL_EFFECTS: Deno.env.get("EVA_EXTERNAL_EFFECTS"),
        })
      ) {
        throw new HttpError(
          423,
          "salvy_provisioning_disabled",
          "Provisionamento Salvy está desabilitado.",
        );
      }
      const token = requiredToken();
      const attemptKey = crypto.randomUUID();
      const { data: claim, error: claimError } = await service.rpc("eva_salvy_provision_claim", {
        p_request_id: input.requestId,
        p_attempt_key: attemptKey,
      });
      if (claimError || !claim)
        throw new HttpError(
          409,
          "salvy_request_not_dispatchable",
          "Pedido Salvy não está aprovado para execução.",
        );
      const claimed = claim as {
        areaCode: string;
        name: string | null;
        costCenter: string | null;
        employeeId: string | null;
        customFields: Record<string, string | number | boolean>;
        reconciliationMarker: string;
      };
      try {
        const receipt = await createSalvyVirtualPhoneAccount(fetch, token, {
          ...claimed,
          customFields: cleanCustomFields(claimed.customFields),
          reconciliationMarker: claimed.reconciliationMarker,
        });
        const result = await finishAttempt(
          service,
          input.requestId,
          attemptKey,
          "created",
          receipt.providerResourceId,
          null,
        );
        return jsonResponse(request, 200, {
          ...result,
          externalEffects: true,
          providerNetworkAttempted: true,
        });
      } catch (error) {
        const known = error instanceof SalvyProvisioningError ? error : null;
        const outcome = known?.outcome ?? "unknown";
        const safeErrorCode = known?.code ?? "salvy_provider_outcome_unknown";
        const result = await finishAttempt(
          service,
          input.requestId,
          attemptKey,
          outcome,
          null,
          safeErrorCode,
        );
        return jsonResponse(request, outcome === "unknown" ? 202 : 502, {
          ...result,
          status: outcome,
          safeErrorCode,
          externalEffects: outcome === "unknown" ? "unknown" : false,
          providerNetworkAttempted: true,
          automaticRetry: false,
        });
      }
    }

    let provisioningRequest: ProvisioningRequestState | null;
    try {
      provisioningRequest = await readProvisioningRequestState(service, input.requestId);
    } catch (error) {
      if (error instanceof SalvyStoreError)
        throw new HttpError(error.status, error.code, error.message);
      throw error;
    }
    if (!provisioningRequest)
      throw new HttpError(404, "salvy_request_not_found", "Pedido Salvy não encontrado.");
    if (!(["unknown", "dispatching"] as string[]).includes(provisioningRequest.status)) {
      throw new HttpError(
        409,
        "salvy_reconciliation_not_required",
        "Pedido Salvy não aguarda reconciliação.",
      );
    }
    const inventory = await salvyRequest("");
    const reconciled = reconcileSalvyVirtualPhoneAccount(
      inventory,
      provisioningRequest.reconciliation_marker,
    );
    const { data, error } = await service.rpc("eva_salvy_provision_reconciled", {
      p_request_id: input.requestId,
      p_status: reconciled.status,
      p_provider_resource_id:
        reconciled.status === "reconciled_created" ? reconciled.providerResourceId : null,
    });
    if (error)
      throw new HttpError(
        503,
        "salvy_reconciliation_failed",
        "Reconciliação Salvy não foi registrada.",
      );
    return jsonResponse(request, 200, { ...data, retryAllowed: false, externalEffects: false });
  } catch (error) {
    return errorResponse(request, error);
  }
});
