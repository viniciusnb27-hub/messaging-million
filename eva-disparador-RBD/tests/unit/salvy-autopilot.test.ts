import { describe, expect, it } from "vitest";
import {
  decideActivationAutomation,
  mapSalvyLifecycle,
  normalizeSalvyAccounts,
} from "../../supabase/functions/_shared/salvyAutopilot";
import { evaluateSalvyActivationRuntimeGate } from "../../supabase/functions/_shared/salvyActivationCommand";

describe("Salvy autopilot contract", () => {
  it("normalizes the provider inventory without retaining secrets or OTP-like fields", () => {
    const result = normalizeSalvyAccounts([
      {
        id: "salvy-1",
        phoneNumber: "+5511999999999",
        status: "active",
        customFields: { region: "sp", apiToken: "must-not-survive", attempts: 2 },
      },
    ]);

    expect(result.accounts).toEqual([
      expect.objectContaining({
        providerResourceId: "salvy-1",
        e164: "+5511999999999",
        lifecycleStatus: "active",
        customFields: { region: "sp", attempts: 2 },
      }),
    ]);
  });

  it("normalizes the provider's labeled customFields array and preserves the provisioning marker", () => {
    const result = normalizeSalvyAccounts([
      {
        id: "salvy-1",
        status: "pending",
        customFields: [
          { label: "evaProvisioningRequestId", type: "text", value: "request-1" },
          { label: "apiToken", type: "text", value: "must-not-survive" },
        ],
      },
    ]);
    expect(result.accounts[0].customFields).toEqual({ evaProvisioningRequestId: "request-1" });
  });

  it("quarantines unknown provider states instead of assuming active", () => {
    expect(mapSalvyLifecycle("new-provider-state")).toBe("unknown");
  });

  it("detects duplicate remote identities", () => {
    const result = normalizeSalvyAccounts([
      { id: "salvy-1", status: "active" },
      { id: "salvy-1", status: "blocked" },
    ]);
    expect(result.duplicateProviderResourceIds).toEqual(["salvy-1"]);
  });

  it("never claims UAZAPI activation is complete without provider confirmation", () => {
    expect(
      decideActivationAutomation({
        externalEffectEnabled: true,
        numberLifecycle: "active",
        providerVerificationConfirmed: false,
      }),
    ).toEqual({ state: "requires_operator", reason: "provider_verification_adapter_unavailable" });
  });

  it("fails closed unless both runtime external-effect switches are explicitly enabled", () => {
    expect(
      evaluateSalvyActivationRuntimeGate({
        EXTERNAL_EFFECTS: "false",
        EVA_EXTERNAL_EFFECTS: "false",
      }),
    ).toEqual({
      allowed: false,
      code: "external_effect_disabled",
      externalEffects: false,
      providerNetworkAttempted: false,
    });
    expect(
      evaluateSalvyActivationRuntimeGate({
        EXTERNAL_EFFECTS: "true",
        EVA_EXTERNAL_EFFECTS: "true",
      }),
    ).toEqual({
      allowed: true,
      externalEffects: false,
      providerNetworkAttempted: false,
    });
  });
});
