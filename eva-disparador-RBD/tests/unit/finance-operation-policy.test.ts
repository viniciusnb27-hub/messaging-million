import { describe, expect, it } from "vitest";
import {
  canPerformFinanceOperation,
  getFinanceOperationPermissionSummary,
} from "@/lib/eva/v11/finance-operation-policy";
import type { EvaV11RuntimeContext } from "@/lib/eva/v11/runtime";

function runtime(capabilities: string[], positionKeys: string[] = []): EvaV11RuntimeContext {
  return {
    userId: "user",
    empresaId: "empresa",
    roles: ["c_level"],
    positionKeys,
    capabilities,
    businessUnitIds: [],
    primaryBusinessUnitId: null,
    featureFlags: { "eva.finance_management": true },
  };
}

describe("Finance V11 operational permissions", () => {
  it("keeps Michael-style marketing access read-only even with broad UI capability", () => {
    const michael = runtime(["*", "finance.management.read"], ["mcc_manager"]);

    expect(canPerformFinanceOperation(michael, "REQUEST_ENTRY")).toBe(false);
    expect(canPerformFinanceOperation(michael, "APPROVE")).toBe(false);
    expect(canPerformFinanceOperation(michael, "EXECUTE")).toBe(false);
    expect(canPerformFinanceOperation(michael, "REVERSE")).toBe(false);
  });

  it("allows Daniel-style daily finance approval only with a policy capability", () => {
    const daniel = runtime(["finance.management.manage"]);

    expect(getFinanceOperationPermissionSummary(daniel)).toMatchObject({
      canRequestEntry: true,
      canApprove: true,
      canExecute: false,
      canReverse: false,
    });
  });

  it("keeps Ederson-style critical payment actions behind payout capability", () => {
    const ederson = runtime(["finance.management.manage", "finance.payout.manage"]);

    expect(getFinanceOperationPermissionSummary(ederson)).toMatchObject({
      canRequestEntry: true,
      canApprove: true,
      canExecute: true,
      canReverse: true,
    });
  });

  it("does not infer financial authority from a read capability", () => {
    const viewer = runtime(["finance.management.read"]);

    expect(getFinanceOperationPermissionSummary(viewer)).toMatchObject({
      canRequestEntry: false,
      canApprove: false,
      canExecute: false,
      canReverse: false,
    });
  });

  it("keeps a marketing manager read-only with the finance read capability", () => {
    const marketingManager = runtime(["finance.management.read"], ["mcc_manager"]);

    expect(getFinanceOperationPermissionSummary(marketingManager)).toMatchObject({
      canRequestEntry: false,
      canApprove: false,
      canExecute: false,
      canReverse: false,
      readOnlyMarketingManager: true,
    });
  });
});
