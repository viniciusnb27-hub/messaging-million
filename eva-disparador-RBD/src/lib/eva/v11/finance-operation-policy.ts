import { hasEvaV11Capability, type EvaV11RuntimeContext } from "@/lib/eva/v11/runtime";

/**
 * Presentation-level affordances for the Finance V11 operational queue.
 *
 * This deliberately consumes the same runtime capabilities issued by the
 * Context Engine. It never grants authority: financial RLS and V11 RPCs make
 * the final decision. The Marketing Manager scope is read-only in Finance:
 * reports and dashboards remain visible through finance.management.read, but
 * no financial movement is exposed by this operational queue.
 */
export type FinanceOperationAction = "REQUEST_ENTRY" | "APPROVE" | "EXECUTE" | "REVERSE";

const MARKETING_MANAGER_POSITION = "mcc_manager";

function isReadOnlyMarketingManager(context: EvaV11RuntimeContext | null | undefined) {
  return Boolean(context?.positionKeys.includes(MARKETING_MANAGER_POSITION));
}

function hasAnyCapability(
  context: EvaV11RuntimeContext | null | undefined,
  capabilities: readonly string[],
) {
  return capabilities.some((capability) => hasEvaV11Capability(context, capability));
}

export function canPerformFinanceOperation(
  context: EvaV11RuntimeContext | null | undefined,
  action: FinanceOperationAction,
) {
  if (!context) return false;

  // Marketing is an explicit deny scope for all financial mutations. This
  // takes precedence over broad UI capabilities; server-side Finance V11/RLS
  // remains the final authority.
  if (isReadOnlyMarketingManager(context)) return false;

  switch (action) {
    case "REQUEST_ENTRY":
      return hasAnyCapability(context, ["finance.payables.manage", "finance.management.manage"]);
    case "APPROVE":
      return hasAnyCapability(context, ["finance.management.manage", "finance.payout.manage"]);
    case "EXECUTE":
    case "REVERSE":
      return hasEvaV11Capability(context, "finance.payout.manage");
  }
}

export function getFinanceOperationPermissionSummary(
  context: EvaV11RuntimeContext | null | undefined,
) {
  return {
    canRequestEntry: canPerformFinanceOperation(context, "REQUEST_ENTRY"),
    canApprove: canPerformFinanceOperation(context, "APPROVE"),
    canExecute: canPerformFinanceOperation(context, "EXECUTE"),
    canReverse: canPerformFinanceOperation(context, "REVERSE"),
    readOnlyMarketingManager: isReadOnlyMarketingManager(context),
  };
}
