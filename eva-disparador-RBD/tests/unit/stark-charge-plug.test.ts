// Stark e C6 no registro comum: cobrança, sincronização e recusa, com fetch falso e sem rede.
import { afterEach, describe, expect, it, vi } from "vitest";
import type { BankingConnection } from "../../supabase/functions/_shared/payments/banking-provider.ts";
import type { ChargeRoute } from "../../supabase/functions/_shared/payments/charge-routing.ts";
import { chargeSyncProviders } from "../../supabase/functions/_shared/payments/gateway-charge-sync.ts";
import {
  GATEWAY_CONNECTIONS,
  openStarkProvider,
  type StarkConnectionOpener,
} from "../../supabase/functions/_shared/payments/gateway-connections.ts";
import { paymentProviderFor } from "../../supabase/functions/_shared/payments/gateway-routing.ts";
import { StarkBlockedError } from "../../supabase/functions/_shared/payments/stark-provider.ts";
import {
  CHARGE_PROVIDERS,
  ChargeProviderRefusedError,
  ChargeProviderUncertainError,
  isProviderBlocked,
  openSubscriptionChargeProvider,
  starkChargeOpener,
} from "../../supabase/functions/_shared/payments/subscription-charge-provider.ts";
import {
  fakeClient,
  newKeyPair,
  ok,
  OWN_WORKSPACE,
  refusal,
  starkFakeApi,
  timeoutError,
} from "./helpers/stark-fake-api.ts";

const EMPRESA = "8669ed16-61bf-41e1-a95a-35d27ea2972e";
const ACCOUNT = "b7a00000-0000-4000-8000-000000000001";
const keys = newKeyPair();
const service = { rpc: vi.fn(async () => ({ data: null, error: null })) };

const route: ChargeRoute = {
  kind: "billing_account",
  reason: "active_account",
  receiverEmpresaId: EMPRESA,
  gateway: "stark",
  environment: "sandbox",
  billingAccountId: ACCOUNT,
  accountRef: OWN_WORKSPACE,
  ruleId: null,
};

const connection: BankingConnection = {
  empresaId: EMPRESA,
  providerCode: "stark",
  environment: "sandbox",
  credentialSecretName: "eva_gateway/stark/conta",
};

const charge = {
  externalReference: `EVA-MP-${"a".repeat(32)}`,
  amountCents: 9_990,
  dueDate: "2026-11-10",
  customer: { legalName: "Loja Sintetica Ltda", document: "12345678000190", phone: "11987654321" },
};

const invoice = {
  id: "5656",
  status: "created",
  amount: 9_990,
  due: "2026-11-11T02:59:59+00:00",
  link: "https://sandbox.example.test/invoice/5656",
  brcode: "000201",
};

function opener(
  routes: Parameters<typeof starkFakeApi>[0],
  over: Partial<BankingConnection> = {},
  workspaceId = OWN_WORKSPACE,
) {
  const api = starkFakeApi(routes);
  const open: StarkConnectionOpener = vi.fn(async () => ({
    client: fakeClient(api.fetcher, keys.privatePem),
    workspaceId,
    connection: { ...connection, ...over },
  }));
  return { api, open };
}

const openCharge = (open: StarkConnectionOpener) =>
  openSubscriptionChargeProvider(service, route, "sandbox", null, {
    ...CHARGE_PROVIDERS,
    stark: starkChargeOpener(open),
  });

afterEach(() => vi.unstubAllGlobals());

describe("Stark no registro de cobrança", () => {
  it("cobra por Pix avulso na conta da rota, sem split e sem endereço", async () => {
    const { api, open } = opener({
      "GET /invoice": () => ok({ invoices: [] }),
      "POST /invoice": () => ok({ invoices: [invoice] }),
    });
    const provider = await openCharge(open);

    const receipt = await provider?.chargeOnce?.({ ...charge, method: "PIX" });

    expect(receipt).toMatchObject({ chargeId: "invoice/5656", pixCopyPaste: "000201" });
    expect(open).toHaveBeenCalledWith(service, {
      empresaId: EMPRESA,
      environment: "sandbox",
      billingAccountId: ACCOUNT,
    });
    const [sent] = (api.calls.at(-1)?.body.invoices ?? []) as Record<string, unknown>[];
    expect(sent).toMatchObject({ taxId: charge.customer.document, fine: 0, interest: 0 });
    expect(sent.splits).toBeUndefined();
  });

  it("boleto fica bloqueado sem endereço: nada sai e nada é inventado", async () => {
    const { api, open } = opener({});
    const provider = await openCharge(open);

    const refused = await provider?.chargeOnce?.({ ...charge, method: "BOLETO" }).catch((e) => e);

    expect(refused).toBeInstanceOf(StarkBlockedError);
    expect(isProviderBlocked(refused)).toBe(true);
    expect(api.calls).toEqual([]);
  });

  it("recusa firme não deixa cobrança; timeout fica incerto", async () => {
    const refusedApi = opener({
      "GET /invoice": () => ok({ invoices: [] }),
      "POST /invoice": () => refusal("invalidTaxId", "Documento inválido"),
    });
    await expect(
      (await openCharge(refusedApi.open))?.chargeOnce?.({ ...charge, method: "PIX" }),
    ).rejects.toBeInstanceOf(ChargeProviderRefusedError);

    const uncertainApi = opener({
      "GET /invoice": () => ok({ invoices: [] }),
      "POST /invoice": timeoutError,
    });
    await expect(
      (await openCharge(uncertainApi.open))?.chargeOnce?.({ ...charge, method: "PIX" }),
    ).rejects.toBeInstanceOf(ChargeProviderUncertainError);
  });

  it("sem recorrência: a assinatura é recusada com o erro da própria Stark", async () => {
    const { api, open } = opener({});
    const provider = await openCharge(open);

    expect(provider?.supportsRecurrence).toBe(false);
    await expect(provider?.issue({ ...charge, storeId: "loja" })).rejects.toBeInstanceOf(
      StarkBlockedError,
    );
    expect(api.calls).toEqual([]);
  });

  it("conexão de outra empresa, ambiente, provedor ou workspace nunca cobra", async () => {
    for (const { over, workspace } of [
      { over: { empresaId: "outra" }, workspace: OWN_WORKSPACE },
      { over: { environment: "production" as const }, workspace: OWN_WORKSPACE },
      { over: { providerCode: "paglog" }, workspace: OWN_WORKSPACE },
      { over: {}, workspace: "outro-workspace" },
    ]) {
      const { api, open } = opener({}, over, workspace);
      await expect(openCharge(open)).resolves.toBeNull();
      expect(api.calls).toEqual([]);
    }
  });

  it("conexão que não abre devolve null, sem detalhe e sem outro provedor", async () => {
    const open: StarkConnectionOpener = vi.fn(async () => {
      throw new Error("credencial");
    });
    await expect(openCharge(open)).resolves.toBeNull();
    await expect(
      openStarkProvider(open, service, {
        empresaId: EMPRESA,
        environment: "sandbox",
        accountRef: OWN_WORKSPACE,
      }),
    ).resolves.toBeNull();
  });

  it("sem conexão o adapter fica bloqueado", async () => {
    await expect(paymentProviderFor("stark")?.getCharge("invoice/1")).rejects.toBeInstanceOf(
      StarkBlockedError,
    );
  });
});

describe("Stark na sincronização", () => {
  const item = {
    chargeId: "cobranca",
    empresaId: EMPRESA,
    environment: "sandbox" as const,
    billingAccountId: ACCOUNT,
    accountRef: OWN_WORKSPACE,
    externalChargeId: "invoice/5656",
  };

  it("entra na rodada e lê a cobrança de conta suspensa", async () => {
    const { open } = opener({ "GET /invoice/:id": () => ok({ invoice }) });
    const [provider] = chargeSyncProviders(service, { stark: open });

    const reader = await provider?.openReader(item);

    expect(provider?.providerKey).toBe("stark");
    expect(open).toHaveBeenCalledWith(service, {
      empresaId: EMPRESA,
      environment: "sandbox",
      billingAccountId: ACCOUNT,
      allowSuspended: true,
    });
    await expect(reader?.getCharge("invoice/5656")).resolves.toMatchObject({ status: "PENDING" });
  });

  it("sem a conta do evento o evento assinado espera, sem baixa", async () => {
    const { open } = opener({});
    const [provider] = chargeSyncProviders(service, { stark: open });
    const refused = await provider?.adapter.provider
      .verifyWebhook({ headers: {}, rawBody: new Uint8Array() })
      .catch((error: unknown) => error);
    expect(refused).toBeInstanceOf(StarkBlockedError);
    expect(provider?.adapter.isBlocked(refused)).toBe(true);
  });
});

describe("C6 no registro", () => {
  it("tem conexão, lê a base do ambiente e não cobra", async () => {
    vi.stubGlobal("Deno", { env: { get: () => "https://c6.example.test" } });
    const rpc = vi.fn(async () => ({ data: null, error: null }));

    await expect(
      GATEWAY_CONNECTIONS.c6?.({ rpc }, { empresaId: EMPRESA, environment: "sandbox" }),
    ).rejects.toThrow(/sem conta de cobrança ativa/);
    await expect(
      openSubscriptionChargeProvider({ rpc }, { ...route, gateway: "c6" }, "sandbox"),
    ).resolves.toBeNull();
    expect(paymentProviderFor("c6")).toBeNull();
    expect(chargeSyncProviders({ rpc }, { c6: GATEWAY_CONNECTIONS.c6 })).toEqual([]);
  });
});
