import { describe, expect, it, vi } from "vitest";
import {
  MOBIMEDICAL_ASAAS_INBOX_SCOPE,
  processAsaasPaymentInbox,
  processAsaasPaymentInboxScoped,
  processAsaasPaymentInboxWithScopedAuthorization,
  resolveAsaasInboxWorkerAuthorization,
} from "../../supabase/functions/_shared/asaas-payment-inbox-worker.ts";

describe("Asaas PAYMENT_RECEIVED inbox worker", () => {
  it("uses the single service-only atomic RPC and returns no external-effect receipt", async () => {
    const rpc = vi.fn().mockResolvedValue({
      data: { claimed: 2, processed: 1, held: 1, externalEffects: false },
      error: null,
    });
    await expect(processAsaasPaymentInbox({ rpc }, 2)).resolves.toEqual({
      claimed: 2,
      processed: 1,
      held: 1,
      externalEffects: false,
    });
    expect(rpc).toHaveBeenCalledWith("eva_finance_asaas_payment_inbox_process", { p_limit: 2 });
  });

  it.each([0, 101, 1.5, Number.NaN])("rejects unsafe batch limit %s", async (limit) => {
    await expect(processAsaasPaymentInbox({ rpc: vi.fn() }, limit)).rejects.toThrow(
      "invalid_asaas_inbox_worker_limit",
    );
  });

  it("fails closed on malformed database output", async () => {
    await expect(
      processAsaasPaymentInbox({
        rpc: vi.fn().mockResolvedValue({ data: { claimed: 1 }, error: null }),
      }),
    ).rejects.toThrow("asaas_inbox_worker_unavailable");
  });

  it("keeps the explicit legacy path on the canonical unscoped RPC", async () => {
    const rpc = vi.fn().mockResolvedValue({
      data: { claimed: 1, processed: 1, held: 0, externalEffects: false },
      error: null,
    });
    await processAsaasPaymentInbox({ rpc });
    expect(rpc).toHaveBeenCalledWith("eva_finance_asaas_payment_inbox_process", {
      p_limit: 25,
    });
  });

  it("uses the scoped Finance V11 RPC with the fixed MobiMedical dimensions", async () => {
    const rpc = vi.fn().mockResolvedValue({
      data: { claimed: 2, processed: 2, held: 0, externalEffects: false },
      error: null,
    });
    const scope = {
      ...MOBIMEDICAL_ASAAS_INBOX_SCOPE,
      accountRef: "acct_mobimedical_prod",
    };
    await expect(processAsaasPaymentInboxScoped({ rpc }, scope, 7)).resolves.toEqual({
      claimed: 2,
      processed: 2,
      held: 0,
      externalEffects: false,
    });
    expect(rpc).toHaveBeenCalledWith("eva_finance_asaas_payment_inbox_process_scoped", {
      p_empresa_id: MOBIMEDICAL_ASAAS_INBOX_SCOPE.empresaId,
      p_product_id: MOBIMEDICAL_ASAAS_INBOX_SCOPE.productId,
      p_account_ref: "acct_mobimedical_prod",
      p_limit: 7,
    });
  });

  it.each([
    {
      empresaId: "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa",
      productId: MOBIMEDICAL_ASAAS_INBOX_SCOPE.productId,
      accountRef: "acct_mobimedical_prod",
    },
    {
      empresaId: MOBIMEDICAL_ASAAS_INBOX_SCOPE.empresaId,
      productId: "bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb",
      accountRef: "acct_mobimedical_prod",
    },
    {
      empresaId: MOBIMEDICAL_ASAAS_INBOX_SCOPE.empresaId,
      productId: MOBIMEDICAL_ASAAS_INBOX_SCOPE.productId,
      accountRef: "acct bad",
    },
  ])("rejects a mixed or malformed caller scope before RPC: %o", async (scope) => {
    const rpc = vi.fn();
    await expect(processAsaasPaymentInboxScoped({ rpc }, scope)).rejects.toThrow(
      "asaas_inbox_scope_denied",
    );
    expect(rpc).not.toHaveBeenCalled();
  });

  it("uses legacy mode only when the scoped authorization is absent", () => {
    const resolver = vi.fn();
    expect(resolveAsaasInboxWorkerAuthorization(undefined, resolver)).toEqual({ mode: "legacy" });
    expect(resolver).not.toHaveBeenCalled();
  });

  it("fails closed before RPC when the new scoped activation has no singleton account", async () => {
    const resolver = vi.fn().mockReturnValue(null);
    const authorization = JSON.stringify({
      enabled: true,
      ...MOBIMEDICAL_ASAAS_INBOX_SCOPE,
      accountRef: "acct_mobimedical_prod",
    });
    const rpc = vi.fn();

    await expect(
      processAsaasPaymentInboxWithScopedAuthorization({ rpc }, authorization, resolver),
    ).rejects.toThrow("asaas_inbox_scope_denied");
    expect(resolver).toHaveBeenCalledWith(MOBIMEDICAL_ASAAS_INBOX_SCOPE.empresaId);
    expect(rpc).not.toHaveBeenCalled();
  });

  it("fails closed before RPC when the scoped account differs from the server singleton", () => {
    const resolver = vi.fn().mockReturnValue({
      empresaId: MOBIMEDICAL_ASAAS_INBOX_SCOPE.empresaId,
      accountRef: "acct_other_prod",
    });
    const authorization = JSON.stringify({
      enabled: true,
      ...MOBIMEDICAL_ASAAS_INBOX_SCOPE,
      accountRef: "acct_mobimedical_prod",
    });

    expect(() => resolveAsaasInboxWorkerAuthorization(authorization, resolver)).toThrow(
      "asaas_inbox_scope_denied",
    );
  });

  it("uses only the server-resolved account for scoped processing", async () => {
    const resolver = vi.fn().mockReturnValue({
      empresaId: MOBIMEDICAL_ASAAS_INBOX_SCOPE.empresaId,
      accountRef: "acct_mobimedical_prod",
    });
    const rpc = vi.fn().mockResolvedValue({
      data: { claimed: 1, processed: 1, held: 0, externalEffects: false },
      error: null,
    });
    const authorization = JSON.stringify({
      enabled: true,
      ...MOBIMEDICAL_ASAAS_INBOX_SCOPE,
      accountRef: "acct_mobimedical_prod",
    });

    await processAsaasPaymentInboxWithScopedAuthorization({ rpc }, authorization, resolver);
    expect(resolver).toHaveBeenCalledWith(MOBIMEDICAL_ASAAS_INBOX_SCOPE.empresaId);
    expect(rpc).toHaveBeenCalledWith("eva_finance_asaas_payment_inbox_process_scoped", {
      p_empresa_id: MOBIMEDICAL_ASAAS_INBOX_SCOPE.empresaId,
      p_product_id: MOBIMEDICAL_ASAAS_INBOX_SCOPE.productId,
      p_account_ref: "acct_mobimedical_prod",
      p_limit: 25,
    });
  });

  it.each([
    "",
    "not-json",
    JSON.stringify({
      enabled: true,
      empresaId: "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa",
      productId: MOBIMEDICAL_ASAAS_INBOX_SCOPE.productId,
      accountRef: "acct_mobimedical_prod",
    }),
    JSON.stringify({
      enabled: true,
      ...MOBIMEDICAL_ASAAS_INBOX_SCOPE,
      accountRef: "acct_mobimedical_prod",
      callerScope: "browser",
    }),
  ])("does not fall back to legacy for malformed or mixed scoped authorization %j", (raw) => {
    const resolver = vi.fn();
    expect(() => resolveAsaasInboxWorkerAuthorization(raw, resolver)).toThrow(
      "asaas_inbox_scope_denied",
    );
    expect(resolver).not.toHaveBeenCalled();
  });
});
