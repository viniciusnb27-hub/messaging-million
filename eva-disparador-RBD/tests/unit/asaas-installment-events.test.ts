import { describe, expect, it, vi } from "vitest";
import { runAsaasInstallmentEvents } from "../../supabase/functions/_shared/asaas-installment-events";
import { createAsaasInboxWorkerHandler } from "../../supabase/functions/_shared/asaas-payment-inbox-worker-handler";

const empresaId = "8669ed16-61bf-41e1-a95a-35d27ea2972e";
const env = (mode?: string) => (name: string) =>
  name === "EVA_ASAAS_INSTALLMENT_EVENTS_MODE" ? mode : undefined;

describe("Asaas OVERDUE/DELETED installment step", () => {
  it("is off by default and never calls the database", async () => {
    const rpc = vi.fn();
    expect(await runAsaasInstallmentEvents({ service: { rpc }, env: env(), empresaId })).toEqual({
      enabled: false,
      externalEffects: false,
    });
    expect(rpc).not.toHaveBeenCalled();
  });
  it("reports an unknown mode without calling the database", async () => {
    const rpc = vi.fn();
    expect(
      await runAsaasInstallmentEvents({ service: { rpc }, env: env("repair"), empresaId }),
    ).toEqual({
      enabled: false,
      externalEffects: false,
      configError: "asaas_installment_events_mode_invalid",
    });
    expect(rpc).not.toHaveBeenCalled();
  });
  it("applies stored events for the fixed company with a bounded batch", async () => {
    const rpc = vi.fn(async () => ({
      data: { checked: 2, outcomes: { marked_overdue: 1, charge_deleted_review: 1 } },
      error: null,
    }));
    expect(
      await runAsaasInstallmentEvents({ service: { rpc }, env: env("apply"), empresaId }),
    ).toEqual({
      enabled: true,
      checked: 2,
      outcomes: { marked_overdue: 1, charge_deleted_review: 1 },
      externalEffects: false,
    });
    expect(rpc).toHaveBeenCalledWith("eva_finance_asaas_installment_events_apply", {
      p_empresa_id: empresaId,
      p_limit: 50,
    });
  });
  it.each([null, {}, { checked: -1, outcomes: {} }, { checked: 1, outcomes: { "x y": 1 } }])(
    "refuses a malformed receipt %j",
    async (data) => {
      const rpc = vi.fn(async () => ({ data, error: null }));
      await expect(
        runAsaasInstallmentEvents({ service: { rpc }, env: env("apply"), empresaId }),
      ).rejects.toThrow("asaas_installment_events_receipt_invalid");
    },
  );
});

describe("worker isolation of the installment step", () => {
  const request = () => new Request("https://fixture.invalid", { method: "POST" });
  const financial = { claimed: 0, processed: 0, held: 0, externalEffects: false as const };
  it("keeps the run at 200 when the step fails, after posting", async () => {
    const order: string[] = [];
    const log = vi.spyOn(console, "error").mockImplementation(() => {});
    const handle = createAsaasInboxWorkerHandler({
      authorize: () => true,
      process: async () => {
        order.push("process");
        return financial as never;
      },
      installmentEvents: async () => {
        order.push("installments");
        throw new Error("boom");
      },
    });
    const result = await handle(request());
    expect(result.status).toBe(200);
    expect(await result.json()).toMatchObject({
      asaasInstallmentEvents: { error: "installment_events_unavailable", externalEffects: false },
    });
    expect(order).toEqual(["process", "installments"]);
    log.mockRestore();
  });
});
