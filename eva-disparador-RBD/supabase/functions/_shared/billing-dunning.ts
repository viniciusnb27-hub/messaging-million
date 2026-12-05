// Régua de cobrança pelo WhatsApp (migration 20261025150000). The database
// decides everything (which step, opt-out, chip capacity, send window,
// discount rules, rendered template text, history); this step only drives it:
//   1. plan: creates today's steps for open installments (D-3, D0, D+1, D+3,
//      warning before the coverage ends) and cancels steps of paid ones;
//   2. send: claims ready messages and hands each one to `send`, then records
//      SENT/FAILED. The outbox idempotency key is "billing-dunning:<id>", so a
//      retried claim never produces a second WhatsApp message.
// Off unless EVA_BILLING_DUNNING_MODE is "plan" or "send", and the database
// flag eva.billing_dunning is on for the company. Sends still pass the global
// WhatsApp effect gate of messageDelivery.

export type BillingDunningMode = "off" | "plan" | "send";

export type BillingDunningConfig = { mode: BillingDunningMode; batch: number };

export type BillingDunningItem = {
  id: string;
  claimToken: string;
  step: string;
  deviceId: string;
  conversationId: string;
  destination: string;
  body: string;
  idempotencyKey: string;
};

export type BillingDunningService = {
  rpc(
    name: string,
    parameters: Record<string, unknown>,
  ): PromiseLike<{ data: unknown; error: unknown }>;
};

export type BillingDunningDependencies = {
  service: BillingDunningService;
  env: (name: string) => string | undefined;
  empresaId: string;
  send?: (item: BillingDunningItem) => Promise<void>;
  now?: () => Date;
};

export type BillingDunningReceipt = {
  enabled: boolean;
  mode: BillingDunningMode;
  reason?: string;
  configError?: string;
  planned?: number;
  cancelled?: number;
  claimed?: number;
  sent?: number;
  failed?: number;
  skipped?: number;
  deferred?: number;
  externalEffects: boolean;
};

const DEFAULT_BATCH = 20;

export function readBillingDunningConfig(
  env: (name: string) => string | undefined,
): BillingDunningConfig & { error?: string } {
  const rawMode = (env("EVA_BILLING_DUNNING_MODE") ?? "off").trim().toLowerCase();
  const rawBatch = env("EVA_BILLING_DUNNING_BATCH")?.trim();
  if (!["off", "plan", "send"].includes(rawMode)) {
    return { mode: "off", batch: DEFAULT_BATCH, error: "billing_dunning_mode_invalid" };
  }
  let batch = DEFAULT_BATCH;
  if (rawBatch) {
    const parsed = Number(rawBatch);
    if (!Number.isInteger(parsed) || parsed < 1 || parsed > 200) {
      return { mode: "off", batch: DEFAULT_BATCH, error: "billing_dunning_batch_invalid" };
    }
    batch = parsed;
  }
  return { mode: rawMode as BillingDunningMode, batch };
}

function isItem(value: unknown): value is BillingDunningItem {
  if (!value || typeof value !== "object") return false;
  const item = value as Record<string, unknown>;
  return (
    ["id", "claimToken", "step", "deviceId", "conversationId", "destination", "body"].every(
      (key) => typeof item[key] === "string" && (item[key] as string).length > 0,
    ) &&
    typeof item.idempotencyKey === "string" &&
    item.idempotencyKey === `billing-dunning:${item.id}`
  );
}

/** Error code safe for the database contract (^[a-z0-9_]{1,80}$). */
export function billingSendErrorCode(error: unknown): string {
  const code = (error as { code?: unknown } | null)?.code;
  return typeof code === "string" && /^[a-z0-9_]{1,80}$/.test(code) ? code : "send_failed";
}

async function rpc(
  service: BillingDunningService,
  name: string,
  parameters: Record<string, unknown>,
): Promise<Record<string, unknown>> {
  const { data, error } = await service.rpc(name, parameters);
  if (error) throw new Error(`${name}_failed`);
  return (data ?? {}) as Record<string, unknown>;
}

export async function runBillingDunning(
  dependencies: BillingDunningDependencies,
): Promise<BillingDunningReceipt> {
  const config = readBillingDunningConfig(dependencies.env);
  if (config.error) {
    return { enabled: false, mode: "off", configError: config.error, externalEffects: false };
  }
  if (config.mode === "off") return { enabled: false, mode: "off", externalEffects: false };

  const at = (dependencies.now?.() ?? new Date()).toISOString();
  const plan = await rpc(dependencies.service, "eva_billing_dunning_plan", {
    p_empresa_id: dependencies.empresaId,
    p_at: at,
  });
  const receipt: BillingDunningReceipt = {
    enabled: true,
    mode: config.mode,
    planned: Number(plan.planned ?? 0),
    cancelled: Number(plan.cancelled ?? 0),
    externalEffects: false,
  };
  if (typeof plan.reason === "string") return { ...receipt, reason: plan.reason };
  if (config.mode !== "send") return receipt;
  if (!dependencies.send) return { ...receipt, reason: "sender_unavailable" };

  const claim = await rpc(dependencies.service, "eva_billing_dunning_claim", {
    p_empresa_id: dependencies.empresaId,
    p_limit: config.batch,
    p_at: at,
  });
  const items = Array.isArray(claim.items) ? claim.items : [];
  let sent = 0;
  let failed = 0;
  for (const item of items) {
    if (!isItem(item)) {
      failed += 1;
      continue;
    }
    let outcome: "SENT" | "FAILED" = "SENT";
    let errorCode: string | null = null;
    try {
      await dependencies.send(item);
    } catch (error) {
      outcome = "FAILED";
      errorCode = billingSendErrorCode(error);
    }
    await rpc(dependencies.service, "eva_billing_dunning_complete", {
      p_message_id: item.id,
      p_claim_token: item.claimToken,
      p_outcome: outcome,
      p_error_code: errorCode,
    });
    if (outcome === "SENT") sent += 1;
    else failed += 1;
  }
  return {
    ...receipt,
    ...(typeof claim.reason === "string" ? { reason: claim.reason } : {}),
    claimed: items.length,
    sent,
    failed,
    skipped: Number(claim.skipped ?? 0),
    deferred: Number(claim.deferred ?? 0),
    externalEffects: sent > 0,
  };
}
