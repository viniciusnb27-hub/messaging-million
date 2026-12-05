import { failureLogger, prefixedReason } from "./failure-log.ts";

const fail = failureLogger("asaas-payment-inbox-worker");

export type AsaasInboxWorkerService = {
  rpc(
    name: string,
    parameters: Record<string, unknown>,
  ): PromiseLike<{ data: unknown; error: unknown }>;
};

export type AsaasInboxWorkerReceipt = {
  claimed: number;
  processed: number;
  held: number;
  externalEffects: false;
};

export const MOBIMEDICAL_ASAAS_INBOX_SCOPE = Object.freeze({
  empresaId: "8669ed16-61bf-41e1-a95a-35d27ea2972e",
  productId: "60b8234a-cc43-4976-81ed-2919b3fde541",
});

export type AsaasInboxWorkerScope = {
  empresaId: string;
  productId: string;
  accountRef: string;
};

export type AsaasInboxWorkerAuthorization =
  | { mode: "legacy" }
  | { mode: "scoped"; scope: AsaasInboxWorkerScope };

const SCOPED_AUTHORIZATION_MAX_BYTES = 4_096;

function isAccountRef(value: unknown): value is string {
  return (
    typeof value === "string" &&
    value.length > 0 &&
    value.length <= 255 &&
    !/\s|\p{Cc}/u.test(value)
  );
}

/**
 * An absent scoped authorization preserves the established global legacy
 * worker path. Once the variable is present, it must describe exactly the
 * fixed MobiMedical scope and match the server-resolved singleton account;
 * malformed or mismatched configuration can never fall back to legacy.
 */
export function resolveAsaasInboxWorkerAuthorization(
  rawAuthorization: string | undefined,
  resolveSingleProductionConnection: (
    empresaId: string,
  ) => { empresaId: string; accountRef: string } | null,
): AsaasInboxWorkerAuthorization {
  if (rawAuthorization === undefined) return { mode: "legacy" };

  const deny = () => new Error("asaas_inbox_scope_denied");
  if (new TextEncoder().encode(rawAuthorization).byteLength > SCOPED_AUTHORIZATION_MAX_BYTES)
    throw deny();

  let value: unknown;
  try {
    value = JSON.parse(rawAuthorization);
  } catch {
    throw deny();
  }
  if (!value || typeof value !== "object" || Array.isArray(value)) throw deny();

  const authorization = value as Record<string, unknown>;
  const expectedKeys = ["accountRef", "empresaId", "enabled", "productId"];
  if (
    Object.keys(authorization).length !== expectedKeys.length ||
    !expectedKeys.every((key) => Object.hasOwn(authorization, key)) ||
    authorization.enabled !== true ||
    authorization.empresaId !== MOBIMEDICAL_ASAAS_INBOX_SCOPE.empresaId ||
    authorization.productId !== MOBIMEDICAL_ASAAS_INBOX_SCOPE.productId ||
    !isAccountRef(authorization.accountRef)
  ) {
    throw deny();
  }

  let connection: { empresaId: string; accountRef: string } | null;
  try {
    connection = resolveSingleProductionConnection(MOBIMEDICAL_ASAAS_INBOX_SCOPE.empresaId);
  } catch {
    throw deny();
  }
  if (
    !connection ||
    connection.empresaId !== MOBIMEDICAL_ASAAS_INBOX_SCOPE.empresaId ||
    connection.accountRef !== authorization.accountRef
  ) {
    throw deny();
  }

  return {
    mode: "scoped",
    scope: {
      empresaId: MOBIMEDICAL_ASAAS_INBOX_SCOPE.empresaId,
      productId: MOBIMEDICAL_ASAAS_INBOX_SCOPE.productId,
      accountRef: connection.accountRef,
    },
  };
}

function isNonNegativeSafeInteger(value: unknown): value is number {
  return typeof value === "number" && Number.isSafeInteger(value) && value >= 0;
}

function assertLimit(limit: number) {
  if (!Number.isInteger(limit) || limit < 1 || limit > 100) {
    throw new TypeError("invalid_asaas_inbox_worker_limit");
  }
}

/** One RPC call and its allowlisted receipt, shared by the legacy and the scoped path. */
async function callInboxProcess(
  service: AsaasInboxWorkerService,
  name: string,
  parameters: Record<string, unknown>,
  mode: "legacy" | "scoped",
): Promise<AsaasInboxWorkerReceipt> {
  const { data, error } = await service.rpc(name, parameters);
  if (error || !data || typeof data !== "object" || Array.isArray(data)) {
    fail(
      "asaas_inbox_rpc_failed",
      error ? prefixedReason("rpc_error", error) : "rpc_receipt_invalid",
      { context: { mode } },
    );
    throw new Error("asaas_inbox_worker_unavailable");
  }
  const { claimed, processed, held, externalEffects } = data as Record<string, unknown>;
  if (
    !isNonNegativeSafeInteger(claimed) ||
    !isNonNegativeSafeInteger(processed) ||
    !isNonNegativeSafeInteger(held) ||
    externalEffects !== false
  ) {
    throw new Error("asaas_inbox_worker_unavailable");
  }
  return { claimed, processed, held, externalEffects: false };
}

/**
 * Service-only adapter for the database transaction.  It deliberately knows
 * neither Asaas credentials nor patient/provider APIs: the RPC owns locking,
 * posting, ledger evidence and entitlement activation in one transaction.
 */
export async function processAsaasPaymentInbox(
  service: AsaasInboxWorkerService,
  limit = 25,
): Promise<AsaasInboxWorkerReceipt> {
  assertLimit(limit);
  return await callInboxProcess(
    service,
    "eva_finance_asaas_payment_inbox_process",
    { p_limit: limit },
    "legacy",
  );
}

/** Explicitly scoped Finance V11 path; caller must provide server-resolved scope. */
export async function processAsaasPaymentInboxScoped(
  service: AsaasInboxWorkerService,
  scope: AsaasInboxWorkerScope,
  limit = 25,
): Promise<AsaasInboxWorkerReceipt> {
  assertLimit(limit);
  if (
    !scope ||
    scope.empresaId !== MOBIMEDICAL_ASAAS_INBOX_SCOPE.empresaId ||
    scope.productId !== MOBIMEDICAL_ASAAS_INBOX_SCOPE.productId ||
    !isAccountRef(scope.accountRef)
  ) {
    throw new Error("asaas_inbox_scope_denied");
  }
  return await callInboxProcess(
    service,
    "eva_finance_asaas_payment_inbox_process_scoped",
    {
      p_empresa_id: scope.empresaId,
      p_product_id: scope.productId,
      p_account_ref: scope.accountRef,
      p_limit: limit,
    },
    "scoped",
  );
}

/** Resolve the runtime mode before any RPC, then select exactly one path. */
export async function processAsaasPaymentInboxWithScopedAuthorization(
  service: AsaasInboxWorkerService,
  rawAuthorization: string | undefined,
  resolveSingleProductionConnection: (
    empresaId: string,
  ) => { empresaId: string; accountRef: string } | null,
  limit = 25,
): Promise<AsaasInboxWorkerReceipt> {
  const authorization = resolveAsaasInboxWorkerAuthorization(
    rawAuthorization,
    resolveSingleProductionConnection,
  );
  return authorization.mode === "scoped"
    ? await processAsaasPaymentInboxScoped(service, authorization.scope, limit)
    : await processAsaasPaymentInbox(service, limit);
}
