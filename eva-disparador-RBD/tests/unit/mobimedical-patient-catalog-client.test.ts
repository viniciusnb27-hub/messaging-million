import { beforeEach, describe, expect, it, vi } from "vitest";

const { invoke } = vi.hoisted(() => ({ invoke: vi.fn() }));
vi.mock("@/integrations/supabase/client", () => ({ supabase: { functions: { invoke } } }));

import { executeMobiMedicalPlanCommand } from "@/lib/eva/mobimedical-plan-offers";

const command = {
  action: "approve_patient_catalog" as const,
  offer_id: "offer-1",
  plan_code: "INDIVIDUAL" as const,
  idempotency_key: "key-1",
  reason: "aprovação C-Level",
};
const valid = {
  bindingCommandId: "11111111-1111-4111-8111-111111111111",
  providerPlanId: 203,
  catalogVersion: "mobimedical-20261007-v2",
  planCode: "INDIVIDUAL",
};

beforeEach(() => invoke.mockReset());

describe("MobiMedical patient catalog command transport", () => {
  it("accepts only the exact server receipt", async () => {
    invoke.mockResolvedValue({
      data: { ok: true, externalEffects: false, result: valid },
      error: null,
    });
    await expect(executeMobiMedicalPlanCommand("empresa-1", command)).resolves.toEqual(valid);
    expect(invoke).toHaveBeenCalledWith("eva-finance-mobimedical-plan-offers", {
      body: { ...command, empresa_id: "empresa-1" },
    });
  });
  it.each([
    null,
    { ...valid, providerPlanId: 206 },
    { ...valid, catalogVersion: "old-version" },
    { ...valid, planCode: "DUAL" },
  ])("rejects forged or incomplete receipt %#", async (result) => {
    invoke.mockResolvedValue({ data: { ok: true, externalEffects: false, result }, error: null });
    await expect(executeMobiMedicalPlanCommand("empresa-1", command)).rejects.toThrow(/Vínculo/);
  });
});
