import { describe, expect, it } from "vitest";
import { FakePaglogProvider } from "../../supabase/functions/_shared/payments/fake-paglog.ts";
import {
  paymentProviderFor,
  resolveEmpresaGateway,
  type BillingAccountSummary,
} from "../../supabase/functions/_shared/payments/gateway-routing.ts";
import {
  PaglogBlockedError,
  PaglogProvider,
} from "../../supabase/functions/_shared/payments/paglog-provider.ts";

const MOBI = "8669ed16-61bf-41e1-a95a-35d27ea2972e";
const CELOMAR = "11111111-1111-4111-8111-111111111111";

const account = (over: Partial<BillingAccountSummary>): BillingAccountSummary => ({
  id: "acc-1",
  empresaId: CELOMAR,
  gateway: "asaas",
  environment: "production",
  status: "active",
  ...over,
});

describe("roteamento do gateway por empresa", () => {
  it("flag desligada: MobiMedical na conta padrão (dela), como hoje", () => {
    expect(
      resolveEmpresaGateway({
        empresaId: MOBI,
        environment: "production",
        flagEnabled: false,
        accounts: [account({})],
        enabledProviders: ["asaas"],
        defaultAccountOwnerEmpresaId: MOBI,
      }),
    ).toEqual({ kind: "default_account", reason: "flag_off" });
  });

  it("outra empresa sem conta própria nunca cobra pela conta da MobiMedical", () => {
    for (const flagEnabled of [false, true])
      expect(
        resolveEmpresaGateway({
          empresaId: CELOMAR,
          environment: "production",
          flagEnabled,
          accounts: [account({ status: "draft" })],
          enabledProviders: ["asaas"],
          defaultAccountOwnerEmpresaId: MOBI,
        }),
      ).toEqual({ kind: "billing_account_required" });
    expect(
      resolveEmpresaGateway({
        empresaId: MOBI,
        environment: "production",
        flagEnabled: true,
        accounts: [],
        enabledProviders: ["asaas"],
        defaultAccountOwnerEmpresaId: null,
      }),
    ).toEqual({ kind: "billing_account_required" });
  });

  it("MobiMedical sem conta própria ativa: conta padrão", () => {
    expect(
      resolveEmpresaGateway({
        empresaId: MOBI,
        environment: "production",
        flagEnabled: true,
        accounts: [
          account({}),
          account({ empresaId: MOBI, status: "draft" }),
          account({ empresaId: MOBI, environment: "sandbox" }),
        ],
        enabledProviders: ["asaas"],
        defaultAccountOwnerEmpresaId: MOBI,
      }),
    ).toEqual({ kind: "default_account", reason: "no_active_account" });
  });

  it("Paglog com provedor desligado nunca vence", () => {
    expect(
      resolveEmpresaGateway({
        empresaId: CELOMAR,
        environment: "production",
        flagEnabled: true,
        accounts: [account({ gateway: "paglog" })],
        enabledProviders: ["asaas"],
        defaultAccountOwnerEmpresaId: MOBI,
      }).kind,
    ).toBe("billing_account_required");
  });

  it("conta ativa da própria empresa: usa a conta", () => {
    expect(
      resolveEmpresaGateway({
        empresaId: CELOMAR,
        environment: "production",
        flagEnabled: true,
        accounts: [account({ id: "acc-celomar" })],
        enabledProviders: ["asaas"],
        defaultAccountOwnerEmpresaId: MOBI,
      }),
    ).toEqual({ kind: "billing_account", gateway: "asaas", billingAccountId: "acc-celomar" });
  });

  it("Asaas não passa pela interface nova; Paglog é o adapter bloqueado", () => {
    expect(paymentProviderFor("asaas")).toBeNull();
    expect(paymentProviderFor("paglog")).toBeInstanceOf(PaglogProvider);
  });
});

describe("Paglog bloqueada até o sandbox", () => {
  it("toda chamada real lança PaglogBlockedError", async () => {
    const provider = new PaglogProvider();
    await expect(provider.getCharge("x")).rejects.toBeInstanceOf(PaglogBlockedError);
    await expect(
      provider.verifyWebhook({ headers: {}, rawBody: new Uint8Array() }),
    ).rejects.toThrow(/sandbox/);
  });
});

describe("FakePaglogProvider", () => {
  it("cobrança idempotente, split conferido, webhook assinado", async () => {
    const fake = new FakePaglogProvider("segredo-de-teste");
    const input = {
      idempotencyKey: "k1",
      customerId: "c1",
      amountCents: 1000n,
      method: "PIX" as const,
      dueDate: "2026-11-05",
      allocations: [{ recipientCode: "r1", amountCents: 1000n }],
      metadata: {},
    };
    const charge = await fake.createCharge(input);
    expect(await fake.createCharge(input)).toBe(charge);
    expect(charge.pixCopyPaste).toContain("FAKE");
    await expect(
      fake.createCharge({ ...input, idempotencyKey: "k2", amountCents: 999n }),
    ).rejects.toThrow(/split/);

    const signed = await fake.signWebhook({
      id: "evt1",
      type: "PAYMENT_CONFIRMED",
      occurredAt: "2026-10-29T12:00:00Z",
      chargeId: charge.externalId,
      amountCents: "1000",
    });
    const event = await fake.verifyWebhook({
      headers: { "x-fake-paglog-signature": signed.signature },
      rawBody: signed.body,
    });
    expect(event).toMatchObject({ eventId: "evt1", amountCents: 1000n });
    await expect(
      fake.verifyWebhook({ headers: { "x-fake-paglog-signature": "00" }, rawBody: signed.body }),
    ).rejects.toThrow(/Invalid/);
  });
});
