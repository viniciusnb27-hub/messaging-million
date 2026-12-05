import { describe, expect, it } from "vitest";
import { PROCESS_IDS } from "../../src/lib/eva/unified/processes/contracts";
import { transitionProcess } from "../../src/lib/eva/unified/processes/transition-engine";

describe("EVA unified process transition engine", () => {
  it("advances only one sequential state at a time", () => {
    const start = { processId: PROCESS_IDS.customerLifecycle, state: "lead" } as const;
    expect(transitionProcess(start, "active_customer")).toEqual({
      allowed: false,
      reason: "non_sequential_transition",
    });
    expect(transitionProcess(start, "sale")).toEqual({
      allowed: true,
      process: { ...start, state: "sale" },
    });
  });

  it("requires approval before payment and payment before reconciliation", () => {
    const account = { processId: PROCESS_IDS.accountReconciliation, state: "account" } as const;
    expect(transitionProcess(account, "approval")).toEqual({
      allowed: true,
      process: { ...account, state: "approval" },
    });
    const approved = transitionProcess(account, "approval", { approved: true });
    expect(approved.allowed).toBe(true);
    expect(transitionProcess({ ...account, state: "approval" }, "payment")).toEqual({
      allowed: false,
      reason: "approval_required",
    });
    expect(
      transitionProcess({ ...account, state: "approval" }, "payment", { approved: true }).allowed,
    ).toBe(true);
    expect(transitionProcess({ ...account, state: "payment" }, "reconciliation")).toEqual({
      allowed: false,
      reason: "payment_required",
    });
    expect(
      transitionProcess({ ...account, state: "payment" }, "reconciliation", { paid: true }).allowed,
    ).toBe(true);
  });

  it("keeps closed processes immutable and does not mutate the input", () => {
    const process = { processId: PROCESS_IDS.sellerCompensation, state: "payment" } as const;
    const closed = transitionProcess(process, "closed");
    expect(closed).toEqual({ allowed: true, process: { ...process, state: "closed" } });
    expect(transitionProcess(closed.allowed ? closed.process : process, "payment")).toEqual({
      allowed: false,
      reason: "closed_process_is_immutable",
    });
    expect(process.state).toBe("payment");
  });
});
