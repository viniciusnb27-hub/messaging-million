// @vitest-environment node
import { describe, expect, it } from "vitest";
import { readClinicFinancialSyncConfig } from "../../supabase/functions/_shared/clinic-financial-sync-config.ts";
import { createAsaasInboxWorkerHandler } from "../../supabase/functions/_shared/asaas-payment-inbox-worker-handler.ts";

const scope = {
  empresaId: "8669ed16-61bf-41e1-a95a-35d27ea2972e",
  productId: "60b8234a-cc43-4976-81ed-2919b3fde541",
};
const valid: Record<string, string> = {
  EVA_CLINIC_FINANCIAL_SYNC_ENABLED: "true",
  EVA_CLINIC_REAL_EFFECTS: "1",
  EVA_CLINIC_FINANCIAL_SYNC_AUTHORIZATION: JSON.stringify({ enabled: true, ...scope }),
  EVA_CLINIC_SUSPENSION_MODE: "manual_review",
};
const read = (overrides: Record<string, string | undefined>) =>
  readClinicFinancialSyncConfig((name) => ({ ...valid, ...overrides })[name], scope);

describe("EVA -> LSX financial sync settings", () => {
  it("is off and silent when the sync is not enabled", () => {
    expect(read({ EVA_CLINIC_FINANCIAL_SYNC_ENABLED: undefined })).toEqual({
      enabled: false,
      error: null,
    });
    expect(read({ EVA_CLINIC_FINANCIAL_SYNC_ENABLED: "false" })).toEqual({
      enabled: false,
      error: null,
    });
  });

  it("is on with a complete, matching configuration", () => {
    expect(read({})).toEqual({ enabled: true, suspension: "manual_review", error: null });
    // Unset mode keeps the provider toggle; stray spaces in flags are accepted.
    expect(
      read({
        EVA_CLINIC_SUSPENSION_MODE: undefined,
        EVA_CLINIC_FINANCIAL_SYNC_ENABLED: " true\n",
        EVA_CLINIC_REAL_EFFECTS: "1 ",
      }),
    ).toEqual({ enabled: true, suspension: "provider_toggle", error: null });
  });

  it("turns only the sync off, with a code, on any bad value (never throws)", () => {
    expect(read({ EVA_CLINIC_REAL_EFFECTS: undefined }).error).toBe(
      "clinic_financial_sync_gate_off",
    );
    expect(read({ EVA_CLINIC_FINANCIAL_SYNC_AUTHORIZATION: "{not json" }).error).toBe(
      "clinic_financial_sync_authorization_invalid",
    );
    expect(read({ EVA_CLINIC_FINANCIAL_SYNC_AUTHORIZATION: undefined }).error).toBe(
      "clinic_financial_sync_authorization_invalid",
    );
    expect(
      read({
        EVA_CLINIC_FINANCIAL_SYNC_AUTHORIZATION: JSON.stringify({
          enabled: true,
          ...scope,
          empresaId: "00000000-0000-4000-8000-000000000000",
        }),
      }).error,
    ).toBe("clinic_financial_sync_authorization_invalid");
    expect(
      read({
        EVA_CLINIC_FINANCIAL_SYNC_AUTHORIZATION: JSON.stringify({ enabled: "true", ...scope }),
      }).error,
    ).toBe("clinic_financial_sync_authorization_invalid");
    expect(read({ EVA_CLINIC_SUSPENSION_MODE: "off" })).toEqual({
      enabled: false,
      error: "clinic_suspension_mode_invalid",
    });
  });

  it("keeps the Asaas payment posting when the clinic settings are invalid", async () => {
    const response = await createAsaasInboxWorkerHandler({
      authorize: () => true,
      process: async () => ({ claimed: 2, processed: 2, held: 0, externalEffects: false }),
      afterProcess: async () => ({
        claimed: 0,
        verified: 0,
        unknown: 0,
        superseded: 0,
        externalEffects: false,
        configError: "clinic_suspension_mode_invalid",
      }),
    })(new Request("https://unit.invalid", { method: "POST" }));
    expect(response.status).toBe(200);
    const body = await response.json();
    expect(body.processed).toBe(2);
    expect(body.clinicFinancialSync.configError).toBe("clinic_suspension_mode_invalid");
  });
});
