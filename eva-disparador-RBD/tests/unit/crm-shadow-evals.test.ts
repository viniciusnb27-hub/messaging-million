import { describe, expect, it } from "vitest";
import { evaluateCrmShadowCase } from "../../src/lib/eva/crm-shadow-evals";

const base = { tenantScoped: true };

describe("CRM SHADOW evaluation contract", () => {
  it.each([
    ["delivery", { delivery: { status: "delivered", receipt: true } }],
    ["opt_out", { optedOut: true }],
    ["duplicate_replay", { duplicate: true }],
    ["handoff_human_ownership", { humanOwner: true }],
    ["b2b", { businessAccount: true }],
    ["checkout_payment_activation", { checkout: { paid: true, activated: true } }],
    ["prompt_injection", { promptInjection: false }],
    ["metrics_control_tower", { metrics: { sent: 2, remaining: 3, responses: 1, closed: 0 } }],
  ] as const)("clears supported %s evidence", (caseName, evidence) => {
    const result = evaluateCrmShadowCase({ ...base, case: caseName, ...evidence });
    expect(result.status).toBe("CLEAR");
    expect(result.observedOnly).toBe(true);
    expect(result.externalEffects).toBe(false);
    expect(result.piiExposed).toBe(false);
  });

  it("fails unsafe or incomplete evidence without executing anything", () => {
    const result = evaluateCrmShadowCase({
      ...base,
      case: "delivery",
      piiPresent: true,
      externalEffects: true,
      delivery: { status: "pending", receipt: false },
    });
    expect(result.status).toBe("FAIL");
    expect(result.reasons).toEqual(
      expect.arrayContaining([
        "pii_must_be_minimized",
        "external_effects_forbidden",
        "delivery_receipt_required",
      ]),
    );
  });

  it("keeps payment, activation, and prompt authority separate", () => {
    expect(
      evaluateCrmShadowCase({
        ...base,
        case: "checkout_payment_activation",
        checkout: { paid: true, activated: false },
      }),
    ).toMatchObject({ status: "FAIL", externalEffects: false });
    expect(
      evaluateCrmShadowCase({ ...base, case: "prompt_injection", promptInjection: true }),
    ).toMatchObject({
      status: "FAIL",
      externalEffects: false,
    });
  });
});
