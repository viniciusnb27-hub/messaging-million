import { describe, expect, it, vi } from "vitest";
import {
  AsaasInboxReceiptError,
  receiveAsaasPaymentEvent,
} from "../../supabase/functions/_shared/asaas-event-inbox";

const context = { empresaId: "11111111-1111-4111-8111-111111111111", accountRef: "account_test" };
const receipt = {
  id: "22222222-2222-4222-8222-222222222222",
  status: "PENDING_PROCESSING",
  duplicate: false,
  externalEffects: false,
};
const payload = () => ({
  id: "evt_test",
  event: "PAYMENT_RECEIVED",
  empresaId: "attacker-company",
  accountRef: "attacker-account",
  payment: {
    id: "pay_test",
    status: "RECEIVED",
    value: "19.90",
    customer: "private_customer",
    cpfCnpj: "private_document",
    description: "private_description",
  },
});

describe("Asaas event inbox", () => {
  it("uses only authenticated context and sends normalized allowlisted event fields", async () => {
    const rpc = vi
      .fn()
      .mockResolvedValue({ data: { ...receipt, privateExtra: "secret" }, error: null });
    expect(await receiveAsaasPaymentEvent({ rpc }, context, payload())).toEqual(receipt);
    expect(rpc).toHaveBeenCalledExactlyOnceWith("eva_finance_asaas_event_receive", {
      p_empresa_id: context.empresaId,
      p_account_ref: context.accountRef,
      p_event: {
        eventId: "evt_test",
        eventType: "PAYMENT_RECEIVED",
        paymentId: "pay_test",
        paymentStatus: "RECEIVED",
        grossAmountCents: 1990,
        netAmountCents: null,
        externalReference: null,
        paymentDate: null,
        category: "RECEIVED",
      },
    });
    expect(JSON.stringify(rpc.mock.calls)).not.toMatch(/private_|attacker/);
  });

  it.each(["PENDING_PROCESSING", "PROCESSING", "PROCESSED", "HELD", "IGNORED"])(
    "acknowledges a redelivered event stored as %s, never as a financial receipt",
    async (status) => {
      // Asaas delivers at least once: the worker may already have processed or
      // held the first copy. Refusing the copy pauses the account's queue.
      const rpc = vi
        .fn()
        .mockResolvedValue({ data: { ...receipt, status, duplicate: true }, error: null });
      expect(await receiveAsaasPaymentEvent({ rpc }, context, payload())).toEqual({
        ...receipt,
        status: "ALREADY_RECEIVED",
        duplicate: true,
      });
    },
  );

  it.each([
    { ...context, empresaId: "invalid" },
    { ...context, accountRef: "bad account" },
    { ...context, accountRef: "" },
    { ...context, accountRef: "bad\naccount" },
  ])("rejects invalid context without RPC", async (invalidContext) => {
    const rpc = vi.fn();
    await expect(receiveAsaasPaymentEvent({ rpc }, invalidContext, payload())).rejects.toThrow(
      "invalid_asaas_inbox_context",
    );
    expect(rpc).not.toHaveBeenCalled();
  });

  it("rejects invalid event without RPC", async () => {
    const rpc = vi.fn();
    await expect(
      receiveAsaasPaymentEvent({ rpc }, context, {
        ...payload(),
        payment: { ...payload().payment, value: -1 },
      }),
    ).rejects.toThrow("invalid_asaas_payment_event");
    expect(rpc).not.toHaveBeenCalled();
  });

  it.each([
    null,
    {},
    { ...receipt, id: "invalid" },
    { ...receipt, status: "PROCESSED" },
    { ...receipt, status: "UNKNOWN", duplicate: true },
    { ...receipt, duplicate: "true" },
    { ...receipt, externalEffects: true },
  ])("rejects malformed receipt %j", async (data) => {
    const rpc = vi.fn().mockResolvedValue({ data, error: null });
    await expect(receiveAsaasPaymentEvent({ rpc }, context, payload())).rejects.toThrow(
      "asaas_inbox_receipt_failed",
    );
  });

  it("does not acknowledge database failure or expose database error details", async () => {
    const rpc = vi
      .fn()
      .mockResolvedValue({ data: receipt, error: { message: "secret_database_detail" } });
    await expect(receiveAsaasPaymentEvent({ rpc }, context, payload())).rejects.toThrow(
      /^asaas_inbox_receipt_failed$/,
    );
    rpc.mockRejectedValue(new Error("secret_transport_detail"));
    await expect(receiveAsaasPaymentEvent({ rpc }, context, payload())).rejects.toThrow(
      /^asaas_inbox_receipt_failed$/,
    );
  });

  it.each([
    [{ code: "22023", message: "Invalid normalized Asaas event" }, "rpc_22023", false],
    [{ code: "23505", message: "Asaas event identity conflict" }, "rpc_23505", false],
    [{ code: "08006", message: "connection failure" }, "rpc_08006", true],
    [{ code: "57014", message: "statement timeout" }, "rpc_57014", true],
    [{ code: "42501", message: "Service role required" }, "rpc_42501", true],
    [{ code: "PGRST002", message: "schema cache" }, "rpc_pgrst002", true],
    [{ message: "no code" }, "rpc_unknown", true],
  ])("classifies database error %j as %s (retryable %s)", async (error, code, retryable) => {
    const rpc = vi.fn().mockResolvedValue({ data: null, error });
    const failure = await receiveAsaasPaymentEvent({ rpc }, context, payload()).catch((e) => e);
    expect(failure).toBeInstanceOf(AsaasInboxReceiptError);
    expect(failure).toMatchObject({ code, retryable, message: "asaas_inbox_receipt_failed" });
  });

  it("treats a thrown transport error and a malformed receipt as retryable", async () => {
    const rpc = vi.fn().mockRejectedValue(new Error("secret_transport_detail"));
    await expect(receiveAsaasPaymentEvent({ rpc }, context, payload())).rejects.toMatchObject({
      code: "transport_error",
      retryable: true,
    });
    rpc.mockResolvedValue({ data: {}, error: null });
    await expect(receiveAsaasPaymentEvent({ rpc }, context, payload())).rejects.toMatchObject({
      code: "receipt_invalid",
      retryable: true,
    });
  });
});
