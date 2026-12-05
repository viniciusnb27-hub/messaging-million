import { asaasCustomerLock } from "../_shared/asaas-customer.ts";
import { liveSpecialtiesCache, sessionPackageSpecialtyName } from "../_shared/clinic-catalog.ts";
import * as mobmedical from "../_shared/mobmedical.ts";
import { failureLogger, failureReason, prefixedReason } from "../_shared/failure-log.ts";
import {
  asaasDefaultAccountToken,
  BILLING_ACCOUNT_REQUIRED_CODE,
  BILLING_ACCOUNT_REQUIRED_MESSAGE,
} from "../_shared/asaas-runtime-token.ts";
import { resolveSingleProductionAsaasConnection } from "../_shared/asaas-webhook-auth.ts";
import {
  type AsaasPaymentPix,
  issueAsaasPatientSubscription,
  isAsaasPatientSubscriptionExternalEffectPossible,
  readAsaasPaymentPixQrCode,
  reconcileAsaasPatientSubscription,
} from "../_shared/finance-patient-subscription.ts";
import { isCheckoutEffectsEnabled } from "../_shared/finance-sale-checkout-command.ts";
import { runContractChargeTask } from "../_shared/finance-contract-provider.ts";
import {
  createServiceClient,
  createUserClient,
  errorResponse,
  handlePreflight,
  HttpError,
  jsonResponse,
  logEvent,
  readValidatedJson,
  requirePost,
  requireUser,
  z,
} from "../_shared/request-security.ts";

const companySchema = z
  .object({
    cnpj: z.string().regex(/^\d{14}$/),
    name: z.string().trim().min(3).max(180),
  })
  .strict();
const selectionSchema = z
  .object({
    plan_code: z.enum([
      "INDIVIDUAL",
      "DUAL",
      "FAMILY",
      // Familiar + 1 or 2 extra people (up to 4 dependents); the database
      // still gates them behind the eva.patient_plan_family_extra flag.
      "FAMILY_PLUS_1",
      "FAMILY_PLUS_2",
      "COMPANY_1",
      "COMPANY_2",
      "COMPANY_3",
      "COMPANY_4",
    ]),
    dependent_cpfs: z.array(z.string().regex(/^\d{11}$/)).max(4),
    // Dependente exige celular (20261028520000): um por CPF, na mesma ordem. O banco
    // valida e normaliza; aqui só passa adiante.
    dependent_phones: z.array(z.string().max(30)).max(4).optional(),
    idempotency_key: z.string().uuid(),
    // Empresa 1–4 vidas: billed to the CNPJ; the database rechecks everything.
    company: companySchema.optional(),
    // Plano anual (20261024270600): one PIX for 12 months instead of the
    // monthly subscription; the value the portal showed goes along.
    billing: z.enum(["MONTHLY", "ANNUAL"]).optional(),
    expected_total_cents: z.number().int().positive().max(10_000_000).optional(),
    // Cartão recorrente pela fatura do Asaas (20261031236000, flag eva.pagamento_cartao).
    // Ausente = PIX, como sempre. O banco recusa o cartão com a flag desligada.
    payment_method: z.enum(["PIX", "CREDIT_CARD"]).optional(),
  })
  .strict()
  .refine((value) => !(value.payment_method === "CREDIT_CARD" && value.billing === "ANNUAL"))
  .refine((value) => value.plan_code.startsWith("COMPANY_") === (value.company !== undefined))
  .refine(
    (value) =>
      (value.billing === "ANNUAL") === (value.expected_total_cents !== undefined) &&
      !(value.billing === "ANNUAL" && value.plan_code.startsWith("COMPANY_")),
  );
// Upgrade com valor proporcional (migration 20261024270500): the database
// quotes and records it; this Edge only issues the prorated one-off PIX.
const upgradeSchema = z
  .object({
    upgrade_contract_id: z.string().uuid(),
    plan_code: z.enum(["DUAL", "FAMILY", "FAMILY_PLUS_1", "FAMILY_PLUS_2"]),
    expected_prorata_cents: z.number().int().positive().max(10_000_000),
    idempotency_key: z.string().uuid(),
  })
  .strict();
// Plano anual (migration 20261024270600): on a prepared draft (purchase) or
// on a paid monthly contract (renewal, optionally with more lives).
const annualSchema = z
  .object({
    annual_contract_id: z.string().uuid(),
    plan_code: z.enum(["INDIVIDUAL", "DUAL", "FAMILY", "FAMILY_PLUS_1", "FAMILY_PLUS_2"]),
    expected_total_cents: z.number().int().positive().max(10_000_000),
    idempotency_key: z.string().uuid(),
  })
  .strict();
// Consulta com especialista paga (migration 20261027200000, flag eva.clinic_paid_consultation):
// o preço é o da tabela única do banco, conferido de novo no pedido.
const consultationSchema = z
  .object({
    consultation_request_id: z.string().uuid(),
    expected_cents: z.number().int().positive().max(1_000_000),
    idempotency_key: z.string().uuid(),
  })
  .strict();
// Carrinho de sessões de Saúde mental (migration 20261106160000, flag eva.clinic_session_package):
// um PIX só por N sessões, com um horário por sessão; o banco confere N × preço da tabela única.
const sessionPackageSlotSchema = z
  .object({
    beneficiaryClientId: z.string().uuid(),
    specialty: z.string().trim().min(1).max(160),
    date: z.string().regex(/^\d{4}-\d{2}-\d{2}$/),
    time: z.string().regex(/^\d{1,2}:\d{2}(:\d{2})?$/),
    doctor: z.string().trim().min(1).max(160).nullable(),
  })
  .strict();
const sessionPackageSchema = z
  .object({
    session_package_sessions: z.number().int().min(1).max(12),
    session_package_specialty: z.string().trim().min(1).max(160),
    session_package_slots: z.array(sessionPackageSlotSchema).min(1).max(12),
    expected_total_cents: z.number().int().positive().max(1_000_000),
    idempotency_key: z.string().uuid(),
  })
  .strict();
const schema = z.union([
  selectionSchema,
  z.object({ resume_contract_id: z.string().uuid() }).strict(),
  upgradeSchema,
  annualSchema,
  consultationSchema,
  sessionPackageSchema,
]);

function nativePatientProof(
  request: Request,
  userId: string,
): {
  nativeSessionId: string;
  nativeProof: string;
} {
  const authorization = request.headers.get("authorization") ?? "";
  const token = authorization.startsWith("Bearer ") ? authorization.slice(7) : "";
  const segments = token.split(".");
  let claims: unknown;
  try {
    if (segments.length !== 3) throw new Error("invalid_token");
    const encoded = segments[1].replace(/-/g, "+").replace(/_/g, "/");
    claims = JSON.parse(atob(encoded.padEnd(Math.ceil(encoded.length / 4) * 4, "=")));
  } catch {
    throw new HttpError(403, "patient_auth_required", "Desbloqueie seu acesso para continuar.");
  }
  if (!claims || typeof claims !== "object" || Array.isArray(claims))
    throw new HttpError(403, "patient_auth_required", "Desbloqueie seu acesso para continuar.");
  const value = claims as Record<string, unknown>;
  const nativeSessionId = value.session_id;
  const nativeProof = request.headers.get("x-eva-patient-proof") ?? "";
  if (
    value.sub !== userId ||
    typeof nativeSessionId !== "string" ||
    !/^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i.test(
      nativeSessionId,
    ) ||
    !/^[0-9a-f]{64}$/.test(nativeProof)
  )
    throw new HttpError(403, "patient_auth_required", "Desbloqueie seu acesso para continuar.");
  return { nativeSessionId, nativeProof };
}

type ProviderFailure = {
  code: string;
  externalEffectPossible: boolean;
  diagnostic: { httpStatus?: unknown; path?: unknown };
};

/** An AsaasPatientSubscriptionError, read by shape: only its stable code and diagnostic. */
function providerFailure(error: unknown): ProviderFailure | null {
  if (!error || typeof error !== "object") return null;
  const value = error as Record<string, unknown>;
  if (value.name !== "AsaasPatientSubscriptionError" || typeof value.code !== "string") return null;
  if (!/^[a-z0-9_]{1,60}$/.test(value.code)) return null;
  const diagnostic =
    value.diagnostic && typeof value.diagnostic === "object"
      ? (value.diagnostic as ProviderFailure["diagnostic"])
      : {};
  return {
    code: value.code,
    externalEffectPossible: value.externalEffectPossible === true,
    diagnostic,
  };
}

/**
 * Only the provider classification: stable code, HTTP status and the path
 * without query or ids. Never the token, CPF, phone, payload or response body.
 */
function logProviderFailure(error: unknown, reconciling: boolean) {
  const failure = providerFailure(error);
  const { httpStatus, path } = failure?.diagnostic ?? {};
  logEvent("patient_plan_checkout_provider_failure", {
    // Only a stable code: never token, CPF, phone, payload or provider body.
    code:
      error instanceof HttpError
        ? error.code
        : error instanceof Error && /^asaas_patient_subscription_[a-z_]{1,60}$/.test(error.message)
          ? error.message
          : "unexpected",
    provider_error_code: failure?.code ?? null,
    error_type: error instanceof Error ? error.name : typeof error,
    http_status: typeof httpStatus === "number" ? httpStatus : null,
    provider_path: typeof path === "string" && /^[A-Za-z/:]{1,120}$/.test(path) ? path : null,
    external_effect_possible: failure?.externalEffectPossible ?? false,
    reconciling,
  });
}

const fail = failureLogger("eva-patient-plan-checkout");

/**
 * Forma de pagamento gravada na assinatura (20261031236000). Sem o campo = PIX, como sempre
 * foi; qualquer outro valor é recusado (null).
 */
function storedBillingType(value: unknown): "PIX" | "CREDIT_CARD" | null {
  if (value === undefined || value === null) return "PIX";
  return value === "PIX" || value === "CREDIT_CARD" ? value : null;
}

/** QR code + "copia e cola" are a convenience: any failure returns null, never an error. */
async function readPix(token: string, paymentId: unknown): Promise<AsaasPaymentPix | null> {
  if (typeof paymentId !== "string") return null;
  try {
    return await readAsaasPaymentPixQrCode({ token, paymentId });
  } catch (error) {
    fail("patient_plan_checkout_pix_unavailable", prefixedReason("pix_read", error));
    return null;
  }
}

type RpcClient = {
  rpc: (
    fn: string,
    args?: Record<string, unknown>,
  ) => PromiseLike<{ data: unknown; error: unknown }>;
};

const PLAN_CHARGES = {
  upgrade: {
    requestRpc: "eva_patient_plan_upgrade_request",
    claimRpc: "eva_patient_plan_upgrade_charge_claim",
    idKey: "upgradeId",
    amountKey: "prorataCents",
    unavailable: "patient_plan_upgrade_unavailable",
  },
  annual: {
    requestRpc: "eva_patient_plan_annual_request",
    claimRpc: "eva_patient_plan_annual_charge_claim",
    idKey: "annualId",
    amountKey: "totalCents",
    unavailable: "patient_plan_annual_unavailable",
  },
  consultation: {
    requestRpc: "eva_clinic_paid_consultation_request",
    claimRpc: "eva_clinic_paid_consultation_charge_claim",
    idKey: "consultationId",
    amountKey: "amountCents",
    unavailable: "patient_consultation_unavailable",
  },
  sessionPackage: {
    requestRpc: "eva_clinic_session_package_request",
    claimRpc: "eva_clinic_session_package_charge_claim",
    idKey: "packageId",
    amountKey: "totalCents",
    unavailable: "patient_session_package_unavailable",
  },
} as const;

/**
 * Carrinho de sessões: o preço do pacote vem do nome da especialidade, mas os horários carregam o
 * id dela na LSX. Antes de qualquer PIX, o nome desse id é lido no catálogo vivo da LSX (a mesma
 * fonte do portão da consulta) e precisa ser o nome que o paciente escolheu; horários de ids
 * diferentes ou LSX fora do ar recusam sem cobrar.
 */
async function sessionPackageSpecialtyFromLsx(
  userClient: RpcClient,
  service: ReturnType<typeof createServiceClient>,
  input: {
    session_package_specialty: string;
    session_package_slots: Array<{ specialty: string }>;
  },
): Promise<string> {
  const mismatch = () =>
    new HttpError(
      409,
      "patient_session_package_specialty_mismatch",
      "Os horários não são da especialidade escolhida. Monte o carrinho de novo.",
    );
  if (new Set(input.session_package_slots.map((slot) => slot.specialty.trim())).size !== 1)
    throw mismatch();
  const { data: context, error: contextError } = await userClient.rpc(
    "eva_clinic_session_package_context",
    { p_specialty_name: input.session_package_specialty },
  );
  const scope = (context ?? null) as { empresaId?: unknown; productId?: unknown } | null;
  if (contextError || typeof scope?.empresaId !== "string" || typeof scope.productId !== "string")
    throw new HttpError(
      409,
      "patient_session_package_disabled",
      "A compra de sessões não está disponível.",
    );
  const { data: provider, error: providerError } = await service
    .from("eva_clinic_product_config")
    .select("provider_key,enabled,base_url")
    .eq("empresa_id", scope.empresaId)
    .eq("product_id", scope.productId)
    .eq("provider_key", "MOBIMEDICAL")
    .maybeSingle();
  const baseUrl = (provider as { enabled?: unknown; base_url?: unknown } | null)?.base_url;
  if (providerError || provider?.enabled !== true || typeof baseUrl !== "string" || !baseUrl)
    throw new HttpError(409, "clinic_provider_not_ready", "Catálogo clínico indisponível.");
  let specialties: Awaited<ReturnType<typeof liveSpecialtiesCache.get>>;
  try {
    const cfg = mobmedical.getMedicalConfigFromEnv(baseUrl);
    specialties = await liveSpecialtiesCache.get(cfg.base, () => mobmedical.listSpecialties(cfg));
  } catch {
    throw new HttpError(503, "clinic_catalog_unavailable", "Tente de novo em instantes.");
  }
  const name = sessionPackageSpecialtyName(
    specialties,
    input.session_package_slots,
    input.session_package_specialty,
  );
  if (!name) throw mismatch();
  return name;
}

/**
 * Upgrade (20261024270500), annual plan (20261024270600) and paid specialist
 * consultation (20261027200000): the holder's own
 * RPC records the request (price decided by the database, refused if it
 * differs from what the portal showed); then, behind the same checkout effect
 * permit, the single PIX is issued once through the contract charge queue.
 * Anything ambiguous stays for the worker to reconcile by GET; nothing here
 * is ever retried as a blind POST.
 */
async function planChargeCheckout(
  request: Request,
  kind: keyof typeof PLAN_CHARGES,
  requestArgs: Record<string, unknown>,
  actorId: string,
  patientProof: { nativeSessionId: string; nativeProof: string },
  userClient: RpcClient,
  service: RpcClient,
): Promise<Response> {
  const spec = PLAN_CHARGES[kind];
  const { data, error } = await userClient.rpc(spec.requestRpc, requestArgs);
  if (error || !data || typeof data !== "object") {
    const code = (error as { message?: unknown } | null)?.message;
    throw new HttpError(
      409,
      typeof code === "string" && /^patient_[a-z0-9_]{3,80}$/.test(code) ? code : spec.unavailable,
      "Não foi possível gerar o PIX. Confira o valor e tente novamente.",
    );
  }
  const requested = data as Record<string, unknown>;
  const requestId = requested[spec.idKey];
  if (
    typeof requestId !== "string" ||
    typeof requested.empresaId !== "string" ||
    typeof requested[spec.amountKey] !== "number"
  )
    throw new HttpError(503, spec.unavailable, "Pagamento indisponível.");
  const answer = (status: string, paymentUrl: unknown = null, pix: AsaasPaymentPix | null = null) =>
    jsonResponse(request, status === "CREATED" || status === "DRAFT_PREPARED" ? 200 : 202, {
      status,
      [spec.idKey]: requestId,
      [spec.amountKey]: requested[spec.amountKey],
      paymentUrl: status === "CREATED" && typeof paymentUrl === "string" ? paymentUrl : null,
      pix,
      benefitActivated: false,
      externalEffects: false,
    });
  if (!isCheckoutEffectsEnabled(Deno.env.toObject(), requested.empresaId, "MOBIMEDICAL"))
    return answer("DRAFT_PREPARED");
  const connection = resolveSingleProductionAsaasConnection(requested.empresaId);
  if (!connection)
    throw new HttpError(
      409,
      "patient_plan_provider_unavailable",
      "Pagamento aguardando configuração operacional.",
    );
  const {
    data: tokenData,
    error: tokenError,
    refused,
  } = await asaasDefaultAccountToken(service, requested.empresaId);
  if (refused)
    throw new HttpError(409, BILLING_ACCOUNT_REQUIRED_CODE, BILLING_ACCOUNT_REQUIRED_MESSAGE);
  const token = !tokenError && typeof tokenData === "string" ? tokenData.trim() : "";
  if (!token)
    throw new HttpError(
      503,
      "patient_plan_provider_unavailable",
      "Pagamento temporariamente indisponível.",
    );
  const claim = async (readOnly = false) => {
    const { data: claimed, error: claimError } = await service.rpc(spec.claimRpc, {
      p_actor_user_id: actorId,
      p_input: {
        [spec.idKey]: requestId,
        accountRef: connection.accountRef,
        readOnly,
        ...patientProof,
      },
    });
    if (claimError || !claimed || typeof claimed !== "object") {
      // Never blind: keep the PostgREST/SQL code (42501 access denied, etc.).
      fail(
        "patient_plan_checkout_unavailable",
        claimError ? prefixedReason(readOnly ? "claim_read" : "claim", claimError) : "claim_empty",
        {
          status: 503,
          message:
            "A consulta da cobrança do plano falhou no banco. Veja o código do erro no motivo e tente de novo; se a cobrança já foi criada, ela aparece na próxima abertura.",
          context: { kind: spec.idKey, read_only: readOnly },
        },
      );
      throw new HttpError(503, "patient_plan_checkout_unavailable", "Pagamento indisponível.");
    }
    return claimed as Record<string, unknown>;
  };
  let claimed = await claim();
  if (claimed.status === "DISPATCH" || claimed.status === "RECONCILE") {
    let created: { paymentId: string; paymentUrl: string } | null = null;
    try {
      created = (await runContractChargeTask(claimed.task, token, service)).created;
    } catch (failure) {
      // The lease expires and the worker reconciles by GET; never a second POST here.
      logProviderFailure(failure, claimed.status === "RECONCILE");
      return answer("UNKNOWN");
    }
    // Read the outcome only: another lease here would just wait five minutes.
    // The PIX already exists here: if the read fails (the holder's proof
    // expired meanwhile, a transient RPC error), answer with the charge the
    // database just stored instead of a 503 for a payment that was made.
    try {
      claimed = await claim(true);
    } catch (readFailure) {
      if (!created) throw readFailure;
      claimed = { status: "CREATED", paymentUrl: created.paymentUrl, paymentId: created.paymentId };
    }
  }
  if (claimed.status !== "CREATED")
    return answer(
      ["IN_PROGRESS", "REVIEW", "UNKNOWN"].includes(String(claimed.status))
        ? String(claimed.status)
        : "UNKNOWN",
    );
  return answer("CREATED", claimed.paymentUrl, await readPix(token, claimed.paymentId));
}

Deno.serve(async (request) => {
  const preflight = handlePreflight(request);
  if (preflight) return preflight;
  try {
    requirePost(request);
    const actor = await requireUser(request);
    const patientProof = nativePatientProof(request, actor.id);
    const input = await readValidatedJson(request, schema);
    const userClient = createUserClient(request);
    const service = createServiceClient();
    if ("upgrade_contract_id" in input)
      return await planChargeCheckout(
        request,
        "upgrade",
        {
          p_contract_id: input.upgrade_contract_id,
          p_plan_code: input.plan_code,
          p_expected_prorata_cents: input.expected_prorata_cents,
          p_idempotency_key: input.idempotency_key,
        },
        actor.id,
        patientProof,
        userClient,
        service,
      );
    if ("session_package_sessions" in input)
      return await planChargeCheckout(
        request,
        "sessionPackage",
        {
          p_sessions: input.session_package_sessions,
          p_expected_total_cents: input.expected_total_cents,
          p_idempotency_key: input.idempotency_key,
          // Nome conferido na LSX para o id dos horários, nunca o do navegador.
          p_specialty_name: await sessionPackageSpecialtyFromLsx(userClient, service, input),
          p_slots: input.session_package_slots,
        },
        actor.id,
        patientProof,
        userClient,
        service,
      );
    if ("consultation_request_id" in input)
      return await planChargeCheckout(
        request,
        "consultation",
        {
          p_request_id: input.consultation_request_id,
          p_expected_cents: input.expected_cents,
          p_idempotency_key: input.idempotency_key,
        },
        actor.id,
        patientProof,
        userClient,
        service,
      );
    if ("annual_contract_id" in input)
      return await planChargeCheckout(
        request,
        "annual",
        {
          p_contract_id: input.annual_contract_id,
          p_plan_code: input.plan_code,
          p_expected_total_cents: input.expected_total_cents,
          p_idempotency_key: input.idempotency_key,
        },
        actor.id,
        patientProof,
        userClient,
        service,
      );
    const { data: prepared, error: preparationError } = await userClient.rpc(
      "resume_contract_id" in input ? "eva_patient_plan_resume" : "eva_patient_plan_prepare",
      "resume_contract_id" in input
        ? { p_contract_id: input.resume_contract_id }
        : {
            p_input: Object.fromEntries(
              Object.entries(input).filter(
                ([key]) =>
                  key !== "billing" && key !== "expected_total_cents" && key !== "payment_method",
              ),
            ),
          },
    );
    if (preparationError || !prepared || typeof prepared !== "object") {
      // The database refuses with a stable business code ("raise exception
      // 'patient_plan_existing_coverage'"). Pass that code on so the portal
      // can say what to do instead of "tente novamente" for every refusal.
      const code = preparationError?.message;
      fail(
        "patient_plan_checkout_preparation_refused",
        preparationError
          ? prefixedReason("prepare_error", preparationError)
          : "prepare_empty_context",
        { status: 409, context: { resume: "resume_contract_id" in input } },
      );
      throw new HttpError(
        409,
        typeof code === "string" && /^patient_[a-z0-9_]{3,80}$/.test(code)
          ? code
          : "patient_plan_not_available",
        "Não foi possível preparar o plano. Confira seu cadastro e tente novamente.",
      );
    }
    const context = prepared as Record<string, unknown>;
    if (
      typeof context.empresaId !== "string" ||
      typeof context.contractId !== "string" ||
      typeof context.installmentId !== "string" ||
      context.productCode !== "MOBIMEDICAL" ||
      context.benefitActivated !== false
    ) {
      fail(
        "patient_plan_checkout_context_invalid",
        context.productCode !== "MOBIMEDICAL"
          ? "context_product_mismatch"
          : context.benefitActivated !== false
            ? "context_benefit_already_active"
            : "context_ids_missing",
        { status: 503 },
      );
      throw new HttpError(503, "patient_plan_context_unavailable", "Plano indisponível.");
    }
    // Annual purchase: no monthly subscription now; the annual PIX instead.
    if ("billing" in input && input.billing === "ANNUAL")
      return await planChargeCheckout(
        request,
        "annual",
        {
          p_contract_id: context.contractId,
          p_plan_code: input.plan_code,
          p_expected_total_cents: input.expected_total_cents,
          p_idempotency_key: input.idempotency_key,
        },
        actor.id,
        patientProof,
        userClient,
        service,
      );
    const effectsEnabled = isCheckoutEffectsEnabled(
      Deno.env.toObject(),
      context.empresaId,
      "MOBIMEDICAL",
    );
    const empresaId = context.empresaId;
    // eva.checkout_cobranca_vencida: a failed read counts as off, the portal keeps today's behavior.
    const overdueRecoveryEnabled = async (): Promise<boolean> => {
      try {
        const { data, error } = await service.rpc("eva_patient_plan_checkout_overdue_enabled", {
          p_empresa_id: empresaId,
        });
        return !error && data === true;
      } catch {
        return false;
      }
    };
    const reconcileSubscription = async (
      input: Parameters<typeof reconcileAsaasPatientSubscription>[0],
    ) =>
      (await overdueRecoveryEnabled())
        ? reconcileAsaasPatientSubscription(input, fetch, {
            unissuableIsUnknown: true,
            overdueIsIssuable: true,
          })
        : reconcileAsaasPatientSubscription(input);
    const command = async (action: string, payload: Record<string, unknown>) => {
      const { data, error } = await service.rpc("eva_patient_plan_subscription_command", {
        p_actor_user_id: actor.id,
        p_action: action,
        p_input: { ...payload, ...patientProof },
      });
      if (error || !data || typeof data !== "object") {
        fail(
          "patient_plan_checkout_command_failed",
          error ? prefixedReason("command_error", error) : "command_empty",
          { status: 503, context: { action } },
        );
        throw new HttpError(
          503,
          "patient_plan_checkout_unavailable",
          "Não foi possível confirmar o estado do pagamento.",
        );
      }
      return data as Record<string, unknown>;
    };
    const providerToken = async () => {
      const { data, error, refused } = await asaasDefaultAccountToken(service, empresaId);
      if (refused)
        throw new HttpError(409, BILLING_ACCOUNT_REQUIRED_CODE, BILLING_ACCOUNT_REQUIRED_MESSAGE);
      if (error || typeof data !== "string" || !data.trim()) {
        fail(
          "patient_plan_checkout_provider_token_unavailable",
          error ? prefixedReason("token_error", error) : "token_empty",
        );
        return null;
      }
      return data.trim();
    };
    // No patient-readable surface keeps the first payment id: the caller's own
    // claim/context (service RPC with the native proof) gives the subscription,
    // and read-only Asaas GETs give the payment whose invoice is this checkout.
    const replayPix = async (
      claimed: Record<string, unknown>,
      token: string,
      paymentUrl: unknown,
    ): Promise<AsaasPaymentPix | null> => {
      try {
        const connection = resolveSingleProductionAsaasConnection(empresaId);
        if (
          !connection ||
          claimed.status !== "CREATED" ||
          typeof claimed.intentId !== "string" ||
          typeof claimed.subscriptionId !== "string" ||
          typeof paymentUrl !== "string"
        )
          return null;
        const dispatch = await command("context", { intentId: claimed.intentId });
        const customer = dispatch.customer as Record<string, unknown> | undefined;
        if (
          !customer ||
          typeof customer.legalName !== "string" ||
          typeof customer.document !== "string" ||
          typeof customer.phone !== "string" ||
          typeof dispatch.externalReference !== "string" ||
          typeof dispatch.amountCents !== "number" ||
          typeof dispatch.dueDate !== "string" ||
          !storedBillingType(dispatch.billingType) ||
          dispatch.subscriptionId !== claimed.subscriptionId ||
          (dispatch.accountRef != null && dispatch.accountRef !== connection.accountRef)
        )
          return null;
        const receipt = await reconcileSubscription({
          token,
          externalReference: dispatch.externalReference,
          amountCents: dispatch.amountCents,
          dueDate: dispatch.dueDate,
          customer: {
            legalName: customer.legalName,
            document: customer.document,
            phone: customer.phone,
          },
          subscriptionId: claimed.subscriptionId,
          ...(storedBillingType(dispatch.billingType) === "CREDIT_CARD"
            ? { billingType: "CREDIT_CARD" as const }
            : {}),
        });
        if (receipt?.status !== "CREATED" || receipt.payment.invoiceUrl !== paymentUrl) {
          fail("patient_plan_checkout_pix_replay_skipped", "replay_receipt_mismatch");
          return null;
        }
        // Cartão: o paciente paga na fatura do Asaas; não existe PIX para mostrar.
        if (storedBillingType(dispatch.billingType) !== "PIX") return null;
        return await readPix(token, receipt.payment.paymentId);
      } catch (error) {
        fail("patient_plan_checkout_pix_replay_skipped", prefixedReason("replay", error));
        return null;
      }
    };
    if (["CREATED", "IN_PROGRESS"].includes(String(context.checkoutStatus))) {
      const created = context.checkoutStatus === "CREATED";
      let pix: AsaasPaymentPix | null = null;
      if (created && effectsEnabled) {
        const token = await providerToken();
        if (token) {
          try {
            const claimed = await command("claim", {
              contractId: context.contractId,
              installmentId: context.installmentId,
            });
            pix = await replayPix(claimed, token, context.paymentUrl);
          } catch (error) {
            fail("patient_plan_checkout_pix_replay_skipped", prefixedReason("claim", error));
            pix = null;
          }
        }
      }
      return jsonResponse(request, created ? 200 : 202, {
        status: context.checkoutStatus,
        paymentUrl: created ? context.paymentUrl : null,
        pix,
        subscriptionId: context.subscriptionId ?? null,
        benefitActivated: false,
        blindRetryAllowed: false,
        externalEffects: false,
      });
    }
    // An enabled provider is not inferred from a draft, an accepted sale or a
    // client-selected plan. Preserve the existing tenant/product effect permit.
    if (!effectsEnabled) {
      const unknown = context.checkoutStatus === "UNKNOWN";
      return jsonResponse(request, unknown ? 202 : 200, {
        status: unknown ? "UNKNOWN" : "DRAFT_PREPARED",
        subscriptionId: context.subscriptionId ?? null,
        paymentUrl: null,
        pix: null,
        benefitActivated: false,
        blindRetryAllowed: false,
        externalEffects: false,
      });
    }
    const connection = resolveSingleProductionAsaasConnection(context.empresaId);
    if (!connection)
      throw new HttpError(
        409,
        "patient_plan_provider_unavailable",
        "Pagamento aguardando configuração operacional.",
      );
    const token = await providerToken();
    if (!token)
      throw new HttpError(
        503,
        "patient_plan_provider_unavailable",
        "Pagamento temporariamente indisponível.",
      );
    const claim = await command("claim", {
      contractId: context.contractId,
      installmentId: context.installmentId,
      ...("payment_method" in input && input.payment_method === "CREDIT_CARD"
        ? { billingType: "CREDIT_CARD" }
        : {}),
    });
    if (["CREATED", "IN_PROGRESS"].includes(String(claim.status))) {
      return jsonResponse(request, claim.status === "CREATED" ? 200 : 202, {
        status: claim.status,
        paymentUrl: claim.status === "CREATED" ? claim.paymentUrl : null,
        pix: claim.status === "CREATED" ? await replayPix(claim, token, claim.paymentUrl) : null,
        subscriptionId: claim.subscriptionId ?? null,
        benefitActivated: false,
        blindRetryAllowed: false,
        externalEffects: false,
      });
    }
    if (
      !["CLAIMED", "UNKNOWN"].includes(String(claim.status)) ||
      typeof claim.intentId !== "string"
    ) {
      fail(
        "patient_plan_checkout_claim_invalid",
        `claim_${failureReason(claim.status, "status_missing")}`,
        { status: 503 },
      );
      throw new HttpError(503, "patient_plan_checkout_unavailable", "Pagamento indisponível.");
    }
    const reconciling = claim.status === "UNKNOWN";
    let externalEffectPossible = false;
    try {
      const dispatch = await command("context", { intentId: claim.intentId });
      const customer = dispatch.customer as Record<string, unknown> | undefined;
      if (
        !customer ||
        typeof customer.legalName !== "string" ||
        typeof customer.document !== "string" ||
        typeof customer.phone !== "string" ||
        typeof dispatch.externalReference !== "string" ||
        typeof dispatch.amountCents !== "number" ||
        typeof dispatch.dueDate !== "string"
      )
        throw new HttpError(503, "patient_plan_context_unavailable", "Pagamento indisponível.");
      const billingType = storedBillingType(dispatch.billingType);
      if (!billingType)
        throw new HttpError(503, "patient_plan_context_unavailable", "Pagamento indisponível.");
      if (dispatch.status != null && reconciling && dispatch.status !== "UNKNOWN")
        throw new HttpError(503, "patient_plan_context_unavailable", "Pagamento indisponível.");
      if (dispatch.accountRef != null && dispatch.accountRef !== connection.accountRef)
        throw new HttpError(503, "patient_plan_context_unavailable", "Pagamento indisponível.");
      const providerInput = {
        token,
        externalReference: dispatch.externalReference,
        amountCents: dispatch.amountCents,
        dueDate: dispatch.dueDate,
        customer: {
          legalName: customer.legalName,
          document: customer.document,
          phone: customer.phone,
        },
        // PIX segue sem o campo, exatamente como antes; o cartão vai explícito.
        ...(billingType === "CREDIT_CARD" ? { billingType } : {}),
      };
      const receipt = reconciling
        ? await reconcileSubscription({
            ...providerInput,
            subscriptionId:
              typeof dispatch.subscriptionId === "string" ? dispatch.subscriptionId : undefined,
          })
        : await issueAsaasPatientSubscription(
            providerInput,
            fetch,
            // One Asaas customer per CPF/CNPJ, even for two checkouts at once.
            asaasCustomerLock(service, token, customer.document),
          );
      externalEffectPossible = !reconciling;
      if (!receipt) {
        fail("patient_plan_checkout_outcome_unknown", "provider_receipt_missing", {
          status: 202,
          context: { reconciling },
        });
        await command("unknown", { intentId: claim.intentId });
        return jsonResponse(request, 202, {
          status: "UNKNOWN",
          subscriptionId: dispatch.subscriptionId ?? null,
          paymentUrl: null,
          benefitActivated: false,
          blindRetryAllowed: false,
          externalEffects: !reconciling,
        });
      }
      const finishInput = {
        intentId: claim.intentId,
        accountRef: connection.accountRef,
        subscriptionId: receipt.subscriptionId,
        customerId: receipt.customerId,
        externalReference: dispatch.externalReference,
        amountCents: dispatch.amountCents,
        dueDate: dispatch.dueDate,
        cycle: "MONTHLY",
        billingType,
        firstPayment:
          receipt.status === "CREATED"
            ? {
                paymentId: receipt.payment.paymentId,
                invoiceUrl: receipt.payment.invoiceUrl,
                amountCents: receipt.payment.amountCents,
                dueDate: receipt.payment.dueDate,
                externalReference: receipt.payment.externalReference,
                customerId: receipt.payment.customerId,
                subscriptionId: receipt.payment.subscriptionId,
              }
            : null,
      };
      const finished = await command(reconciling ? "reconcile" : "finish", finishInput);
      const hasFirstPayment = receipt.status === "CREATED";
      if (
        finished.status !== (hasFirstPayment ? "CREATED" : "UNKNOWN") ||
        finished.benefitActivated !== false ||
        (hasFirstPayment && finished.paymentUrl !== receipt.payment.invoiceUrl)
      )
        throw new HttpError(
          503,
          "patient_plan_receipt_unavailable",
          "Confirmação do pagamento pendente.",
        );
      // The receipt is recorded: readPix never throws into the UNKNOWN/FAILED
      // bookkeeping below.
      const pix =
        hasFirstPayment && billingType === "PIX"
          ? await readPix(token, receipt.payment.paymentId)
          : null;
      return jsonResponse(request, hasFirstPayment ? 200 : 202, {
        status: hasFirstPayment ? "CREATED" : "UNKNOWN",
        ...(billingType === "CREDIT_CARD" ? { billingType } : {}),
        subscriptionId: finished.subscriptionId ?? receipt.subscriptionId,
        paymentUrl: hasFirstPayment ? finished.paymentUrl : null,
        pix,
        benefitActivated: false,
        blindRetryAllowed: false,
        externalEffects: !reconciling,
      });
    } catch (error) {
      logProviderFailure(error, reconciling);
      const uncertain =
        reconciling ||
        externalEffectPossible ||
        isAsaasPatientSubscriptionExternalEffectPossible(error);
      try {
        await command(uncertain ? "unknown" : "failed", { intentId: claim.intentId });
      } catch (bookkeepingError) {
        // The persisted DISPATCHING lease remains reconciliation-only, never
        // an excuse for another provider POST after losing a receipt.
        fail(
          "patient_plan_checkout_outcome_unknown",
          prefixedReason(uncertain ? "unknown_record" : "failed_record", bookkeepingError),
          { status: 202, context: { reconciling } },
        );
        return jsonResponse(request, 202, {
          status: "UNKNOWN",
          subscriptionId: null,
          paymentUrl: null,
          benefitActivated: false,
          blindRetryAllowed: false,
          externalEffects: uncertain,
        });
      }
      if (uncertain) {
        fail("patient_plan_checkout_outcome_unknown", prefixedReason("provider", error), {
          status: 202,
          context: { reconciling, external_effect_possible: externalEffectPossible },
        });
        return jsonResponse(request, 202, {
          status: "UNKNOWN",
          subscriptionId: null,
          paymentUrl: null,
          benefitActivated: false,
          blindRetryAllowed: false,
          externalEffects: uncertain,
        });
      }
      // Nothing reached Asaas: a provider refusal is a business answer the
      // portal can show ("patient_plan_provider_<code>"), not a 5xx.
      const failure = providerFailure(error);
      if (failure)
        throw new HttpError(
          409,
          `patient_plan_provider_${failure.code}`,
          "Pagamento não enviado. Tente novamente em instantes ou fale com a equipe.",
        );
      throw new HttpError(
        503,
        "patient_plan_checkout_unavailable",
        "Pagamento não enviado. Tente novamente.",
      );
    }
  } catch (error) {
    return errorResponse(request, error);
  }
});
