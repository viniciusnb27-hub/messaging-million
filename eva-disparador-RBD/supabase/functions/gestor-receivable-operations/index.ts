import { gestorServe } from "../_shared/gestor/serve.ts";
import { errorResponse, jsonResponse, requestId } from "../_shared/gestor/http.ts";
import { authenticatedClient, serviceClient } from "../_shared/gestor/supabase.ts";

/**
 * Operações sobre recebíveis do EVA Flow (Celomar):
 * cobrança avulsa, quitação antecipada (simulação, efetivação e cancelamento)
 * e renegociação. Segue o modelo de `asset-operations`: valida tenant e
 * módulo com service role e executa os comandos SQL com o JWT do usuário,
 * para que permissão (receivables.*), RLS e auditoria usem o operador real.
 *
 * Comandos: migration 202610170011_receivable_operations.sql.
 */

type ReceivableAction =
  | "create-standalone-charge"
  | "quote-early-payoff"
  | "execute-early-payoff"
  | "cancel-early-payoff"
  | "renegotiate-agreement";

const rpcByAction: Record<ReceivableAction, string> = {
  "create-standalone-charge": "command_create_standalone_charge",
  "quote-early-payoff": "command_quote_early_payoff",
  "execute-early-payoff": "command_execute_early_payoff",
  "cancel-early-payoff": "command_cancel_early_payoff",
  "renegotiate-agreement": "command_renegotiate_agreement",
};

const CHARGE_CATEGORIES = new Set([
  "TRAFFIC_FINE",
  "DAMAGE",
  "TRANSFER_FEE",
  "DOCUMENTATION",
  "MAINTENANCE",
  "DEPOSIT",
  "OTHER",
]);

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

function isAction(value: string): value is ReceivableAction {
  return Object.prototype.hasOwnProperty.call(rpcByAction, value);
}

function text(body: Record<string, unknown>, field: string): string {
  const value = body[field];
  return typeof value === "string" || typeof value === "number" ? String(value).trim() : "";
}

function requiredString(body: Record<string, unknown>, field: string, maxLength = 500): string {
  const value = text(body, field);
  if (!value) throw new Error(`${field} é obrigatório.`);
  if (value.length > maxLength) throw new Error(`${field} inválido.`);
  return value;
}

function optionalUuid(body: Record<string, unknown>, field: string): string {
  const value = text(body, field);
  if (value && !UUID.test(value)) throw new Error(`${field} inválido.`);
  return value;
}

function requiredUuid(body: Record<string, unknown>, field: string): string {
  const value = optionalUuid(body, field);
  if (!value) throw new Error(`${field} é obrigatório.`);
  return value;
}

function integerField(
  body: Record<string, unknown>,
  field: string,
  min: number,
  max: number,
  fallback?: number,
): number {
  const raw = body[field];
  if ((raw === undefined || raw === null || raw === "") && fallback !== undefined) return fallback;
  const value = typeof raw === "number" ? raw : Number(String(raw ?? ""));
  if (!Number.isSafeInteger(value) || value < min || value > max) {
    throw new Error(`${field} inválido.`);
  }
  return value;
}

/** Centavos como string de dígitos para não perder precisão no JSON. */
function centsField(body: Record<string, unknown>, field: string, required: boolean): string {
  const raw = text(body, field);
  if (!raw) {
    if (required) throw new Error(`${field} é obrigatório.`);
    return "";
  }
  if (!/^\d{1,12}$/.test(raw) || BigInt(raw) <= 0n) throw new Error(`${field} inválido.`);
  return raw;
}

function dateField(body: Record<string, unknown>, field: string, required: boolean): string {
  const value = text(body, field);
  if (!value && !required) return "";
  if (!/^\d{4}-\d{2}-\d{2}$/.test(value)) throw new Error(`${field} inválida.`);
  const parsed = new Date(`${value}T00:00:00.000Z`);
  if (Number.isNaN(parsed.getTime()) || parsed.toISOString().slice(0, 10) !== value) {
    throw new Error(`${field} inválida.`);
  }
  return value;
}

function enumField<T extends string>(
  body: Record<string, unknown>,
  field: string,
  allowed: readonly T[],
  fallback: T,
): T {
  const value = text(body, field).toUpperCase() || fallback;
  if (!(allowed as readonly string[]).includes(value)) throw new Error(`${field} inválido.`);
  return value as T;
}

function recordValue(value: unknown): Record<string, unknown> {
  return value !== null && typeof value === "object" && !Array.isArray(value)
    ? (value as Record<string, unknown>)
    : {};
}

function withoutEmpty(input: Record<string, unknown>): Record<string, unknown> {
  return Object.fromEntries(
    Object.entries(input).filter(([, value]) => value !== "" && value !== undefined),
  );
}

/** Corpo do RPC montado campo a campo: nada do request passa sem validação. */
function rpcInput(
  action: ReceivableAction,
  body: Record<string, unknown>,
  organizationId: string,
  idempotencyKey: string,
): Record<string, unknown> {
  const plan = {
    receivablePlanId: optionalUuid(body, "receivablePlanId"),
    agreementId: optionalUuid(body, "agreementId"),
  };
  if (
    action !== "create-standalone-charge" &&
    action !== "cancel-early-payoff" &&
    !plan.receivablePlanId &&
    !plan.agreementId
  ) {
    throw new Error("receivablePlanId ou agreementId é obrigatório.");
  }

  switch (action) {
    case "create-standalone-charge": {
      const category = requiredString(body, "category", 40).toUpperCase();
      if (!CHARGE_CATEGORIES.has(category)) throw new Error("category inválida.");
      const metadata = recordValue(body.metadata);
      if (JSON.stringify(metadata).length > 8_000) throw new Error("metadata excede o limite.");
      return withoutEmpty({
        organizationId,
        idempotencyKey,
        counterpartyId: requiredUuid(body, "counterpartyId"),
        agreementId: plan.agreementId,
        assetId: optionalUuid(body, "assetId"),
        category,
        description: requiredString(body, "description", 500),
        reference: text(body, "reference").slice(0, 120),
        amountCents: centsField(body, "amountCents", true),
        dueDate: dateField(body, "dueDate", true),
        installmentCount: integerField(body, "installmentCount", 1, 24, 1),
        frequency: enumField(body, "frequency", ["ONCE", "WEEKLY", "MONTHLY"] as const, "MONTHLY"),
        lateFeeBasisPoints: integerField(body, "lateFeeBasisPoints", 0, 10_000, 0),
        lateInterestMonthlyBasisPoints: integerField(
          body,
          "lateInterestMonthlyBasisPoints",
          0,
          2_000,
          0,
        ),
        graceDays: integerField(body, "graceDays", 0, 90, 0),
        earlyPaymentDiscountBasisPoints: integerField(
          body,
          "earlyPaymentDiscountBasisPoints",
          0,
          10_000,
          0,
        ),
        metadata,
      });
    }
    case "quote-early-payoff":
    case "execute-early-payoff": {
      const mode = enumField(body, "mode", ["TOTAL", "LAST_N"] as const, "TOTAL");
      const base = withoutEmpty({
        organizationId,
        ...plan,
        asOfDate: dateField(body, "asOfDate", false),
        mode,
        installmentCount: mode === "LAST_N" ? integerField(body, "installmentCount", 1, 600) : "",
      });
      if (action === "quote-early-payoff") return base;
      const settlementMode = enumField(
        body,
        "settlementMode",
        ["CHARGE", "PAID_OFFLINE"] as const,
        "CHARGE",
      );
      return withoutEmpty({
        ...base,
        idempotencyKey,
        settlementMode,
        paymentMethod:
          settlementMode === "PAID_OFFLINE"
            ? enumField(
                body,
                "paymentMethod",
                ["PIX", "CASH", "TRANSFER", "CARD", "OTHER"] as const,
                "PIX",
              )
            : "",
        expectedPayoffCents: centsField(body, "expectedPayoffCents", false),
        reason: text(body, "reason").slice(0, 500),
      });
    }
    case "cancel-early-payoff":
      return {
        organizationId,
        idempotencyKey,
        payoffInstallmentId: requiredUuid(body, "payoffInstallmentId"),
        reason: requiredString(body, "reason", 500),
      };
    case "renegotiate-agreement": {
      const rate = integerField(body, "financingMonthlyRateBasisPoints", 0, 2_000, 0);
      return withoutEmpty({
        organizationId,
        idempotencyKey,
        ...plan,
        reason: requiredString(body, "reason", 500),
        asOfDate: dateField(body, "asOfDate", false),
        includeLateCharges: body.includeLateCharges === false ? false : true,
        principalCents: centsField(body, "principalCents", false),
        installmentCount: integerField(body, "installmentCount", 1, 120),
        firstDueDate: dateField(body, "firstDueDate", true),
        frequency: enumField(body, "frequency", ["ONCE", "WEEKLY", "MONTHLY"] as const, "MONTHLY"),
        financingMonthlyRateBasisPoints: rate,
        amortizationMethod: enumField(
          body,
          "amortizationMethod",
          ["PRICE", "LINEAR"] as const,
          rate > 0 ? "PRICE" : "LINEAR",
        ),
        lateFeeBasisPoints: integerField(body, "lateFeeBasisPoints", 0, 10_000, 0),
        lateInterestMonthlyBasisPoints: integerField(
          body,
          "lateInterestMonthlyBasisPoints",
          0,
          2_000,
          0,
        ),
        graceDays: integerField(body, "graceDays", 0, 90, 0),
        earlyPaymentDiscountBasisPoints: integerField(
          body,
          "earlyPaymentDiscountBasisPoints",
          0,
          10_000,
          0,
        ),
      });
    }
  }
}

async function resolveTenant(
  body: Record<string, unknown>,
  service: ReturnType<typeof serviceClient>,
): Promise<{ tenantId: string; organizationId: string }> {
  const tenantSlug = text(body, "tenantSlug");
  if (!tenantSlug) throw new Error("tenantSlug é obrigatório.");
  const { data, error } = await service
    .from("platform_tenants")
    .select("id, organization_id")
    .eq("slug", tenantSlug)
    .eq("status", "ACTIVE")
    .single();
  if (error || !data?.organization_id) throw new Error("Tenant não encontrado.");

  const explicit = text(body, "organizationId");
  if (explicit && explicit !== String(data.organization_id)) {
    throw new Error("Tenant e organização incompatíveis.");
  }
  return { tenantId: String(data.id), organizationId: String(data.organization_id) };
}

function moduleForSchedule(scheduleType: unknown): string {
  switch (String(scheduleType ?? "").toUpperCase()) {
    case "VEHICLE_SALE":
      return "vehicle_sales";
    case "VEHICLE_RENT":
      return "vehicle_rentals";
    case "PROPERTY_RENT":
      return "property_leases";
    case "STANDALONE_CHARGE":
      return "receivable_schedules";
    default:
      throw new Error("Permissão negada: tipo de recebível sem módulo operacional.");
  }
}

async function planScheduleType(
  service: ReturnType<typeof serviceClient>,
  organizationId: string,
  input: Record<string, unknown>,
): Promise<string> {
  let query = service
    .from("receivable_plans")
    .select("schedule_type")
    .eq("organization_id", organizationId);
  if (typeof input.receivablePlanId === "string" && input.receivablePlanId) {
    query = query.eq("id", input.receivablePlanId);
  } else {
    query = query
      .eq("agreement_id", String(input.agreementId ?? ""))
      .neq("schedule_type", "STANDALONE_CHARGE")
      .in("status", ["DRAFT", "ACTIVE", "SUSPENDED"]);
  }
  const { data, error } = await query.limit(1).maybeSingle();
  if (error) throw new Error("Não foi possível validar o módulo do recebível.");
  if (!data) throw new Error("Cronograma do recebível não encontrado.");
  return String(data.schedule_type);
}

async function requiredModules(
  action: ReceivableAction,
  service: ReturnType<typeof serviceClient>,
  organizationId: string,
  input: Record<string, unknown>,
): Promise<string[]> {
  if (action === "create-standalone-charge") return ["receivable_schedules"];
  if (action === "cancel-early-payoff") {
    const { data, error } = await service
      .from("receivable_installments")
      .select("receivable_plan_id")
      .eq("id", String(input.payoffInstallmentId))
      .eq("organization_id", organizationId)
      .maybeSingle();
    if (error) throw new Error("Não foi possível validar o módulo do recebível.");
    if (!data) throw new Error("Parcela de quitação não encontrada.");
    return [
      moduleForSchedule(
        await planScheduleType(service, organizationId, {
          receivablePlanId: String(data.receivable_plan_id),
        }),
      ),
    ];
  }
  return [moduleForSchedule(await planScheduleType(service, organizationId, input))];
}

async function assertModules(
  service: ReturnType<typeof serviceClient>,
  tenantId: string,
  organizationId: string,
  modules: string[],
): Promise<void> {
  const { data, error } = await service
    .from("tenant_module_entitlements")
    .select("module_code")
    .eq("tenant_id", tenantId)
    .eq("organization_id", organizationId)
    .eq("enabled", true)
    .in("module_code", modules);
  if (error) throw new Error("Não foi possível validar os módulos deste tenant.");
  if ((data?.length ?? 0) < modules.length) {
    throw new Error("Permissão negada: módulo não habilitado para este tenant.");
  }
}

/** Mensagens dos comandos SQL traduzidas para o operador. */
const sqlMessages: Array<[RegExp, string]> = [
  [/permission required/i, "Permissão negada para operar recebíveis."],
  [
    /idempotency key reused/i,
    "Chave de idempotência reutilizada com outros dados. Atualize a tela.",
  ],
  [/active counterparty not found/i, "Cliente ativo não encontrado."],
  [/agreement not found/i, "Contrato não encontrado."],
  [/receivable plan not found/i, "Cronograma do recebível não encontrado."],
  [/asset not found/i, "Veículo não encontrado."],
  [/counterparty does not belong/i, "O cliente informado não pertence ao contrato."],
  [/asset does not belong/i, "O veículo informado não pertence ao contrato."],
  [/agreement does not accept charges/i, "Este contrato não aceita novas cobranças."],
  [/invalid charge category/i, "Tipo de cobrança inválido."],
  [/description must have/i, "Descreva a cobrança com 3 a 500 caracteres."],
  [/invalid charge amount/i, "Valor da cobrança inválido."],
  [/early payoff is only available/i, "Quitação antecipada só vale para venda parcelada."],
  [/receivable plan is not active/i, "O cronograma não está ativo."],
  [/no future installments/i, "Não há parcelas a vencer para antecipar."],
  [/installmentCount must be between 1 and (\d+)/i, "Informe de 1 a $1 parcelas."],
  [
    /overdue installments must be settled/i,
    "Há parcelas vencidas: cobre-as antes da quitação total.",
  ],
  [/pending early payoff/i, "Já existe uma quitação aguardando pagamento neste contrato."],
  [/amount changed; simulate again/i, "O valor da quitação mudou. Simule novamente."],
  [
    /cancel issued charges|cancel the issued charge/i,
    "Cancele as cobranças já emitidas dessas parcelas antes de continuar.",
  ],
  [/asOfDate cannot be in the past/i, "A data não pode estar no passado."],
  [/asOfDate must be within 60 days/i, "A quitação deve ser em até 60 dias."],
  [
    /offline settlement must be dated today/i,
    "Pagamento recebido fora do gateway deve ser registrado com a data de hoje.",
  ],
  [/paymentMethod is required/i, "Informe a forma de pagamento recebida."],
  [/early payoff installment not found/i, "Parcela de quitação não encontrada."],
  [/early payoff already paid or closed/i, "A quitação já foi paga ou encerrada."],
  [/reason is required/i, "Informe o motivo."],
  [
    /cannot be renegotiated from current status/i,
    "Este cronograma não pode ser renegociado no status atual.",
  ],
  [
    /recurring plans cannot be renegotiated/i,
    "Locação recorrente não é renegociada: registre a dívida como cobrança avulsa.",
  ],
  [
    /firstDueDate must be on or after/i,
    "O primeiro vencimento deve ser igual ou posterior à data da renegociação.",
  ],
  [
    /financing interest requires an installment sale plan/i,
    "Juros de parcelamento só valem para venda parcelada.",
  ],
  [
    /financing interest requires/i,
    "Juros de parcelamento exigem Tabela Price e frequência mensal.",
  ],
  [/no open installments to renegotiate/i, "Não há parcelas em aberto para renegociar."],
  [/invalid renegotiated principal/i, "Valor renegociado inválido."],
  [
    /Tenant vertical module is not enabled/i,
    "Permissão negada: módulo não habilitado para este tenant.",
  ],
  [/must be between 0 and/i, "Percentual ou prazo fora do limite permitido."],
];

/**
 * Validações de termos de cobrança de gestor_private.resolve_charge_terms (202610170003)
 * já vêm em português e sem dados sensíveis ("<campo> inválido: ...",
 * "<campo> incompatível com ..."): repassadas ao operador como estão.
 */
const passthroughSqlMessages: RegExp[] = [/^\w+ inválid[oa]: /, /^\w+ incompatível com /];

function translate(message: string): string {
  for (const [pattern, replacement] of sqlMessages) {
    const match = pattern.exec(message);
    if (match) return replacement.replace("$1", match[1] ?? "");
  }
  return message;
}

function isPassthroughSqlMessage(message: string): boolean {
  return passthroughSqlMessages.some((pattern) => pattern.test(message));
}

function statusFor(message: string): number {
  if (message.includes("Sessão")) return 401;
  if (message.includes("Permissão") || message.includes("permiss")) return 403;
  if (message.includes("não encontr")) return 404;
  return 422;
}

async function executeRpc(
  request: Request,
  functionName: string,
  input: Record<string, unknown>,
): Promise<unknown> {
  const client = authenticatedClient(request);
  const { data: authData, error: authError } = await client.auth.getUser();
  if (authError || !authData.user) throw new Error("Sessão inválida.");

  const { data, error } = await client.rpc(functionName, { input });
  if (error) {
    const translated = translate(error.message);
    // Erro de banco sem tradução não vaza detalhes para o cliente.
    if (translated === error.message && !isPassthroughSqlMessage(error.message)) {
      console.error(JSON.stringify({ rpc: functionName, error: error.message }));
      throw Object.assign(new Error("Falha ao executar a operação."), { status: 500 });
    }
    throw new Error(translated);
  }
  return data;
}

gestorServe(async (request) => {
  const id = requestId(request);
  if (request.method === "OPTIONS") return jsonResponse({}, 204);
  if (request.method !== "POST") return jsonResponse({ error: "Method not allowed." }, 405);

  try {
    const body = recordValue(await request.json());
    const action = text(body, "action");
    if (!isAction(action)) return jsonResponse({ error: "Ação inválida." }, 422);

    const idempotencyKey = text(body, "idempotencyKey") || crypto.randomUUID();
    if (idempotencyKey.length < 8 || idempotencyKey.length > 120) {
      throw new Error("idempotencyKey inválida.");
    }

    const service = serviceClient();
    const { tenantId, organizationId } = await resolveTenant(body, service);
    const input = rpcInput(action, body, organizationId, idempotencyKey);
    await assertModules(
      service,
      tenantId,
      organizationId,
      await requiredModules(action, service, organizationId, input),
    );

    const result = await executeRpc(request, rpcByAction[action], input);
    const status =
      action === "create-standalone-charge" || action === "renegotiate-agreement" ? 201 : 200;
    return jsonResponse({ ok: true, result, requestId: id }, status);
  } catch (error) {
    const explicitStatus =
      error !== null && typeof error === "object" && "status" in error
        ? Number((error as { status: unknown }).status)
        : undefined;
    const message = error instanceof Error ? error.message : "Falha inesperada.";
    return errorResponse(error, id, explicitStatus ?? statusFor(message));
  }
});
