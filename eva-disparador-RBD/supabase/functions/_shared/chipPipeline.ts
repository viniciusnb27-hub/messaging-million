// Pure rules of the chip pipeline ("Plano de chips"). No Deno, no network, no
// Supabase: the Edge Function chip-pipeline and the tests share this file.
//
// A run walks these steps in order. Each step is executed by one owner-triggered
// `advance` call; steps that depend on something outside Eva (a second C-Level
// approving the Salvy purchase, a person scanning the QR code, days of warm-up)
// answer "waiting" instead of failing.

export const CHIP_PIPELINE_STEPS = [
  "queued",
  "number_requested",
  "number_ready",
  "instance_created",
  "pairing",
  "connected",
  "warming",
  "assigned",
] as const;

export type ChipPipelineStep = (typeof CHIP_PIPELINE_STEPS)[number];
export type ChipPipelineStatus = ChipPipelineStep | "failed" | "cancelled";

export const TERMINAL_STATUSES: ReadonlySet<ChipPipelineStatus> = new Set([
  "assigned",
  "failed",
  "cancelled",
]);

/** Warm-up ramp (runbook Salvy/UAZAPI, section 5). Never the default 200. */
export const WARMUP_RAMP: ReadonlyArray<{ fromDay: number; dailyLimit: number }> = [
  { fromDay: 0, dailyLimit: 0 },
  { fromDay: 4, dailyLimit: 20 },
  { fromDay: 8, dailyLimit: 50 },
  { fromDay: 15, dailyLimit: 80 },
  { fromDay: 22, dailyLimit: 120 },
];

export const WARMUP_DAYS_BEFORE_ASSIGNED = 7;

export function rampDailyLimit(daysSinceConnected: number): number {
  const days = Number.isFinite(daysSinceConnected) ? Math.max(0, daysSinceConnected) : 0;
  let limit = 0;
  for (const phase of WARMUP_RAMP) if (days >= phase.fromDay) limit = phase.dailyLimit;
  return limit;
}

export function nextStep(status: ChipPipelineStatus): ChipPipelineStep | null {
  const index = CHIP_PIPELINE_STEPS.indexOf(status as ChipPipelineStep);
  if (index < 0 || index === CHIP_PIPELINE_STEPS.length - 1) return null;
  return CHIP_PIPELINE_STEPS[index + 1];
}

export type ChipBudget = {
  enabled: boolean;
  maxNumbersPerMonth: number;
  maxMonthlyCostCents: number;
  unitCostCents: number;
};

export type BudgetDecision =
  | { allowed: true; usedAfter: number; costAfterCents: number }
  | {
      allowed: false;
      code: "budget_disabled" | "budget_numbers_exceeded" | "budget_cost_exceeded";
    };

/** Mirrors eva_chip_pipeline_plan so the UI can explain a refusal before calling. */
export function evaluateChipBudget(
  budget: ChipBudget | null | undefined,
  usedThisMonth: number,
  count: number,
): BudgetDecision {
  if (!budget || budget.enabled !== true) return { allowed: false, code: "budget_disabled" };
  const usedAfter = Math.max(0, usedThisMonth) + Math.max(0, count);
  if (usedAfter > budget.maxNumbersPerMonth) {
    return { allowed: false, code: "budget_numbers_exceeded" };
  }
  const costAfterCents = usedAfter * Math.max(0, budget.unitCostCents);
  if (costAfterCents > budget.maxMonthlyCostCents) {
    return { allowed: false, code: "budget_cost_exceeded" };
  }
  return { allowed: true, usedAfter, costAfterCents };
}

/** What the governed Salvy request looks like from the pipeline's point of view. */
export type SalvyRequestView = {
  status: string | null;
  inventoryItemId: string | null;
};

export type NumberReadiness =
  | { ready: true; inventoryItemId: string }
  | {
      ready: false;
      waitingFor: "salvy_approval_dispatch" | "inventory_sync" | "salvy_reconciliation";
    }
  | { ready: false; failed: true; code: string };

export function evaluateNumberReadiness(view: SalvyRequestView): NumberReadiness {
  switch (view.status) {
    case "created":
    case "reconciled_created":
      return view.inventoryItemId
        ? { ready: true, inventoryItemId: view.inventoryItemId }
        : { ready: false, waitingFor: "inventory_sync" };
    case "unknown":
    case "dispatching":
      return { ready: false, waitingFor: "salvy_reconciliation" };
    case "failed":
    case "reconciled_absent":
    case "rejected":
      return { ready: false, failed: true, code: `salvy_request_${view.status}` };
    default:
      return { ready: false, waitingFor: "salvy_approval_dispatch" };
  }
}

export type PairingOutcome =
  | { state: "connected"; phone: string | null }
  | { state: "waiting"; qrCode: string | null; pairCode: string | null };

export function pairingOutcome(result: {
  status: "connected" | "connecting" | "disconnected";
  phone_number?: string | null;
  qr_code?: string | null;
  pair_code?: string | null;
}): PairingOutcome {
  if (result.status === "connected")
    return { state: "connected", phone: result.phone_number ?? null };
  return { state: "waiting", qrCode: result.qr_code ?? null, pairCode: result.pair_code ?? null };
}

export function daysBetween(from: string | Date | null | undefined, to: Date): number {
  if (!from) return 0;
  const start = from instanceof Date ? from : new Date(from);
  if (Number.isNaN(start.getTime())) return 0;
  return Math.floor((to.getTime() - start.getTime()) / 86_400_000);
}

/** Provider-facing steps run only with this flag; everything else is database only. */
export function providerStepsEnabled(env: { CHIP_PIPELINE_PROVIDER_ENABLED?: string }): boolean {
  return (env.CHIP_PIPELINE_PROVIDER_ENABLED ?? "").trim().toLowerCase() === "true";
}

export const PROVIDER_FACING_STEPS: ReadonlySet<ChipPipelineStatus> = new Set([
  "number_ready", // creates the UAZAPI instance
  "instance_created", // asks the provider for the QR / pair code
  "pairing", // reads provider status, configures the webhook
]);

export function slugifyInstanceName(displayName: string, suffix: string): string {
  const base =
    displayName
      .normalize("NFD")
      .replace(/[̀-ͯ]/g, "")
      .toLowerCase()
      .replace(/[^a-z0-9]+/g, "-")
      .replace(/^-+|-+$/g, "")
      .slice(0, 24) || "chip";
  return `${base}-${suffix}`;
}
