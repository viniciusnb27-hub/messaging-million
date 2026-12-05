// Cobrança e webhook da Stark contra a interface PaymentProvider, com fetch falso.
import { beforeEach, describe, expect, it, vi } from "vitest";
import { BankingInvalidRequestError } from "../../supabase/functions/_shared/payments/banking-provider.ts";
import {
  createGatewayEventStore,
  type GatewayEventAdapter,
  processGatewayEvents,
} from "../../supabase/functions/_shared/payments/gateway-event-processor.ts";
import type { CreateChargeInput } from "../../supabase/functions/_shared/payments/payment-provider.ts";
import {
  StarkOutcomeUnknownError,
  starkPublicKeys,
  starkReference,
  StarkRejectedError,
} from "../../supabase/functions/_shared/payments/stark-client.ts";
import {
  StarkBlockedError,
  StarkProvider,
  StarkSignatureError,
  StarkUnhandledEventError,
  StarkWorkspaceMismatchError,
} from "../../supabase/functions/_shared/payments/stark-provider.ts";
import {
  createStarkEventAdapter,
  starkEventAdapter,
  starkPublicKeysByEnvironment,
} from "../../supabase/functions/_shared/payments/stark-webhook.ts";
import {
  fakeClient,
  newKeyPair,
  ok,
  OWN_WORKSPACE,
  refusal,
  starkFakeApi,
  timeoutError,
} from "./helpers/stark-fake-api.ts";

vi.mock(
  "https://esm.sh/@noble/curves@2.0.1/secp256k1.js",
  async () => await import("./helpers/stark-noble-shim.ts"),
);

const keys = newKeyPair();
const FAKE_DOCUMENT = ["123", "456", "789", "09"].join("");

const invoice = (over: Record<string, unknown> = {}) => ({
  id: "4600131349381120",
  status: "created",
  amount: 10_000,
  nominalAmount: 10_000,
  due: "2026-12-02T02:59:59.000000+00:00",
  link: "https://invoice.example.invalid/4600131349381120",
  brcode: "000201-fixture",
  name: "Cliente Teste",
  taxId: FAKE_DOCUMENT,
  tags: [],
  ...over,
});

const boleto = (over: Record<string, unknown> = {}) => ({
  id: "6655767935451136",
  status: "created",
  amount: 10_000,
  due: "2026-12-02T02:59:59.999999+00:00",
  barCode: "34191826100004000001091007175647307144464000",
  line: "34191.09107 07175.647309",
  name: "Cliente Teste",
  taxId: FAKE_DOCUMENT,
  ...over,
});

const chargeInput = (over: Partial<CreateChargeInput> = {}): CreateChargeInput => ({
  idempotencyKey: "cobranca-1",
  customerId: "cust-1",
  amountCents: 10_000n,
  method: "PIX",
  dueDate: "2026-12-01",
  allocations: [{ recipientCode: OWN_WORKSPACE, amountCents: 10_000n }],
  metadata: {},
  ...over,
});

async function connected(routes: Parameters<typeof starkFakeApi>[0], extra = {}) {
  const api = starkFakeApi({
    "GET /invoice": () => ok({ cursor: null, invoices: [] }),
    "GET /boleto": () => ok({ cursor: null, boletos: [] }),
    ...routes,
  });
  const provider = new StarkProvider({
    client: fakeClient(api.fetcher, keys.privatePem),
    workspaceId: OWN_WORKSPACE,
    resolveTaxId: async () => FAKE_DOCUMENT,
    ...extra,
  });
  const customer = await provider.createCustomer({
    idempotencyKey: "cliente-1",
    internalCustomerId: "cust-1",
    name: "Cliente Teste",
    cpfToken: "token-cpf",
    metadata: {},
  });
  return { api, provider, externalCustomerId: customer.externalId };
}

describe("sem conexão", () => {
  it("nada é chamado", async () => {
    const provider = new StarkProvider();
    await expect(provider.createCharge(chargeInput())).rejects.toThrow(StarkBlockedError);
    await expect(provider.getCharge("invoice/1")).rejects.toThrow(StarkBlockedError);
    await expect(
      provider.verifyWebhook({ headers: {}, rawBody: new Uint8Array() }),
    ).rejects.toThrow(StarkBlockedError);
  });
});

describe("criação de cobrança", () => {
  it("Pix vira Invoice com multa e juros zerados, tag da chave e vencimento de Brasília", async () => {
    const { api, provider, externalCustomerId } = await connected({
      "POST /invoice": () => ok({ message: "ok", invoices: [invoice()] }),
    });
    const charge = await provider.createCharge(chargeInput({ externalCustomerId }));
    const reference = await starkReference("cobranca-1");

    expect(api.calls.map((call) => `${call.method} ${call.path}`)).toEqual([
      "GET /invoice",
      "POST /invoice",
    ]);
    expect(api.calls[0].query.get("tags")).toBe(reference);
    expect(api.calls[1].body).toEqual({
      invoices: [
        {
          amount: 10_000,
          name: "Cliente Teste",
          taxId: FAKE_DOCUMENT,
          fine: 0,
          interest: 0,
          tags: [reference],
          due: "2026-12-01T23:59:59.000000-03:00",
        },
      ],
    });
    expect(charge).toMatchObject({
      externalId: "invoice/4600131349381120",
      status: "PENDING",
      amountCents: 10_000n,
      method: "PIX",
      dueDate: "2026-12-01",
      pixCopyPaste: "000201-fixture",
      paymentUrl: "https://invoice.example.invalid/4600131349381120",
    });
    expect(JSON.stringify(charge.raw)).not.toContain(FAKE_DOCUMENT);
    expect(charge.raw).not.toHaveProperty("name");
  });

  it("repetir a chave acha a cobrança pela tag e não cria outra", async () => {
    const { api, provider, externalCustomerId } = await connected({
      "GET /invoice": () => ok({ cursor: null, invoices: [invoice()] }),
    });
    const charge = await provider.createCharge(chargeInput({ externalCustomerId }));
    expect(charge.externalId).toBe("invoice/4600131349381120");
    expect(api.calls.some((call) => call.method === "POST")).toBe(false);
  });

  it("boleto usa o endereço do pagador e o PDF público", async () => {
    const { api, provider, externalCustomerId } = await connected(
      { "POST /boleto": () => ok({ message: "ok", boletos: [boleto()] }) },
      {
        resolvePayerAddress: async () => ({
          street: "Av. Faria Lima",
          number: "1844",
          district: "Itaim Bibi",
          city: "São Paulo",
          state: "SP",
          postalCode: "01500-000",
        }),
      },
    );
    const charge = await provider.createCharge(
      chargeInput({ externalCustomerId, method: "BOLETO" }),
    );
    const [body] = api.calls.at(-1)?.body.boletos as Record<string, unknown>[];
    expect(body).toMatchObject({
      due: "2026-12-01",
      streetLine1: "Av. Faria Lima, 1844",
      streetLine2: "-",
      stateCode: "SP",
      zipCode: "01500-000",
      fine: 0,
      interest: 0,
    });
    expect(charge).toMatchObject({
      externalId: "boleto/6655767935451136",
      method: "BOLETO",
      dueDate: "2026-12-01",
      boletoBarcode: "34191826100004000001091007175647307144464000",
      paymentUrl: "https://sandbox.api.starkbank.com/v2/boleto/6655767935451136/pdf",
    });
  });

  it("boleto sem endereço fica bloqueado, e abaixo do mínimo é recusado, sem envio", async () => {
    const { api, provider, externalCustomerId } = await connected({});
    await expect(
      provider.createCharge(chargeInput({ externalCustomerId, method: "BOLETO" })),
    ).rejects.toThrow(StarkBlockedError);
    expect(api.calls).toHaveLength(0);

    const withAddress = await connected(
      {},
      {
        resolvePayerAddress: async () => {
          throw new Error("não deveria ler");
        },
      },
    );
    await expect(
      withAddress.provider.createCharge(
        chargeInput({
          externalCustomerId: withAddress.externalCustomerId,
          method: "BOLETO",
          amountCents: 199n,
          allocations: [{ recipientCode: OWN_WORKSPACE, amountCents: 199n }],
        }),
      ),
    ).rejects.toThrow(BankingInvalidRequestError);
  });

  it("divide por receiverId só o que não fica no workspace", async () => {
    const { api, provider, externalCustomerId } = await connected(
      { "POST /invoice": () => ok({ invoices: [invoice()] }) },
      { resolveSplitReceiver: async () => "5742447426535424" },
    );
    await provider.createCharge(
      chargeInput({
        externalCustomerId,
        allocations: [
          { recipientCode: OWN_WORKSPACE, amountCents: 7_000n },
          { recipientCode: "franquia", amountCents: 3_000n },
        ],
      }),
    );
    const [body] = api.calls.at(-1)?.body.invoices as Record<string, unknown>[];
    expect(body.splits).toEqual([{ receiverId: "5742447426535424", amount: 3_000 }]);
  });

  it("recusa split que não fecha, recebedor desconhecido e pagador de outra instância", async () => {
    const { api, provider, externalCustomerId } = await connected({});
    await expect(
      provider.createCharge(
        chargeInput({
          externalCustomerId,
          allocations: [{ recipientCode: OWN_WORKSPACE, amountCents: 1n }],
        }),
      ),
    ).rejects.toThrow(BankingInvalidRequestError);
    await expect(
      provider.createCharge(
        chargeInput({
          externalCustomerId,
          allocations: [{ recipientCode: "franquia", amountCents: 10_000n }],
        }),
      ),
    ).rejects.toThrow(BankingInvalidRequestError);
    await expect(
      provider.createCharge(chargeInput({ externalCustomerId: "outro" })),
    ).rejects.toThrow(BankingInvalidRequestError);
    expect(api.calls).toHaveLength(0);
  });

  it("400 é recusa firme; timeout e resposta estranha depois do envio são incerteza", async () => {
    const refused = await connected({
      "POST /invoice": () => refusal("invalidTaxId", "Documento inválido"),
    });
    await expect(
      refused.provider.createCharge(
        chargeInput({ externalCustomerId: refused.externalCustomerId }),
      ),
    ).rejects.toThrow(StarkRejectedError);

    for (const handler of [
      timeoutError,
      () => new Response("{}", { status: 500 }),
      () => ok({ invoices: [] }),
      () => ok({ invoices: [invoice({ status: "novo-status" })] }),
      () => ok({ invoices: [invoice({ amount: 1 })] }),
    ]) {
      const uncertain = await connected({ "POST /invoice": handler });
      await expect(
        uncertain.provider.createCharge(
          chargeInput({ externalCustomerId: uncertain.externalCustomerId }),
        ),
      ).rejects.toThrow(StarkOutcomeUnknownError);
    }
  });
});

describe("consulta e cancelamento", () => {
  it.each([
    ["created", "PENDING"],
    ["overdue", "PENDING"],
    ["paid", "PAID"],
    ["canceled", "CANCELLED"],
    ["expired", "EXPIRED"],
  ])("Invoice %s vira %s", async (status, expected) => {
    const { provider } = await connected({
      "GET /invoice/:id": () => ok({ invoice: invoice({ status }) }),
    });
    expect((await provider.getCharge("invoice/4600131349381120")).status).toBe(expected);
  });

  it("status fora da doc lança erro, e id fora do formato não vai à rede", async () => {
    const { api, provider } = await connected({
      "GET /invoice/:id": () => ok({ invoice: invoice({ status: "voided" }) }),
    });
    await expect(provider.getCharge("invoice/1")).rejects.toThrow("não documentado");
    const before = api.calls.length;
    await expect(provider.getCharge("invoice/../balance")).rejects.toThrow(
      BankingInvalidRequestError,
    );
    await expect(provider.getCharge("1")).rejects.toThrow(BankingInvalidRequestError);
    expect(api.calls).toHaveLength(before);
  });

  it("cancela Invoice por PATCH e boleto por DELETE", async () => {
    const { api, provider } = await connected({
      "GET /invoice/:id": () => ok({ invoice: invoice() }),
      "PATCH /invoice/:id": () => ok({ invoice: invoice({ status: "canceled" }) }),
      "GET /boleto/:id": () => ok({ boleto: boleto() }),
      "DELETE /boleto/:id": () => ok({ message: "ok", boleto: boleto() }),
    });
    const first = await provider.cancelCharge("invoice/4600131349381120", "k1");
    const second = await provider.cancelCharge("boleto/6655767935451136", "k2");
    expect([first.status, second.status]).toEqual(["CANCELLED", "CANCELLED"]);
    expect(api.calls.find((call) => call.method === "PATCH")?.body).toEqual({
      status: "canceled",
    });
    expect(api.calls.some((call) => call.method === "DELETE")).toBe(true);
  });

  it("cobrança paga não cancela, e a já cancelada não envia nada", async () => {
    const paid = await connected({
      "GET /invoice/:id": () => ok({ invoice: invoice({ status: "paid" }) }),
    });
    await expect(paid.provider.cancelCharge("invoice/1", "k")).rejects.toThrow("não paga");

    const canceled = await connected({
      "GET /invoice/:id": () => ok({ invoice: invoice({ status: "canceled" }) }),
    });
    await canceled.provider.cancelCharge("invoice/1", "k");
    expect(canceled.api.calls.some((call) => call.method === "PATCH")).toBe(false);
  });

  it("estorno, recebedor e liquidação continuam bloqueados", async () => {
    const { api, provider } = await connected({});
    await expect(
      provider.refundCharge({
        idempotencyKey: "k",
        externalChargeId: "invoice/1",
        amountCents: 1n,
        reason: "teste",
      }),
    ).rejects.toThrow(StarkBlockedError);
    await expect(
      provider.createRecipient({
        idempotencyKey: "k",
        recipientCode: "r",
        legalName: "n",
        taxIdToken: "t",
        metadata: {},
      }),
    ).rejects.toThrow(StarkBlockedError);
    await expect(provider.getSettlements({ from: "a", to: "b" })).rejects.toThrow(
      StarkBlockedError,
    );
    expect(api.calls).toHaveLength(0);
  });
});

describe("verifyWebhook", () => {
  const eventBody = (subscription: string, type: string, entity: Record<string, unknown>) =>
    JSON.stringify({
      event: {
        id: "4537025176797184",
        subscription,
        isDelivered: false,
        created: "2026-11-05T17:49:00.201602+00:00",
        workspaceId: OWN_WORKSPACE,
        log: {
          id: "5662318377566208",
          type,
          errors: [],
          created: "2026-11-05T17:49:09.751122+00:00",
          [subscription]: entity,
        },
      },
    });

  const api = starkFakeApi({
    "GET /public-key": () => ok({ cursor: null, publicKeys: [{ content: keys.publicPem }] }),
  });
  const source = starkPublicKeys({ environment: "sandbox", fetcher: api.fetcher });
  const provider = new StarkProvider(undefined, () => source);
  const encode = (text: string) => new TextEncoder().encode(text);
  const account = { accountRef: OWN_WORKSPACE, environment: "sandbox" as const };
  const signed = (body: string) => ({
    headers: { "digital-signature": keys.sign(body) },
    rawBody: encode(body),
    account,
  });

  beforeEach(() => {
    api.calls.length = 0;
  });

  it.each([
    ["invoice", "paid", "PAYMENT_CONFIRMED"],
    ["invoice", "credited", "PAYMENT_SETTLED"],
    ["invoice", "canceled", "CHARGE_CANCELLED"],
    ["invoice", "expired", "CHARGE_EXPIRED"],
    ["invoice", "reversed", "REFUND_CONFIRMED"],
    ["boleto", "paid", "PAYMENT_CONFIRMED"],
    ["boleto", "credited", "PAYMENT_SETTLED"],
    ["boleto", "registered", "CHARGE_PENDING"],
  ])("%s %s vira %s", async (subscription, type, expected) => {
    const body = eventBody(subscription, type, { id: "77", amount: 10_000, taxId: FAKE_DOCUMENT });
    const event = await provider.verifyWebhook(signed(body));
    expect(event).toMatchObject({
      eventId: "4537025176797184",
      eventType: expected,
      externalChargeId: `${subscription}/77`,
      amountCents: 10_000n,
      occurredAt: "2026-11-05T17:49:09.751122+00:00",
    });
    expect(JSON.stringify(event.payload)).not.toContain(FAKE_DOCUMENT);
  });

  it("recusa sem assinatura, com outra chave, com corpo alterado e com lixo", async () => {
    const body = eventBody("invoice", "paid", { id: "77", amount: 10_000 });
    const other = newKeyPair();
    const attempts = [
      { headers: {}, rawBody: encode(body) },
      { headers: { "Digital-Signature": other.sign(body) }, rawBody: encode(body) },
      {
        headers: { "digital-signature": keys.sign(body) },
        rawBody: encode(body.replace("10000", "99999")),
      },
      { headers: { "digital-signature": "nao-e-base64-@@" }, rawBody: encode(body) },
    ];
    for (const attempt of attempts) {
      await expect(provider.verifyWebhook({ ...attempt, account })).rejects.toThrow(
        StarkSignatureError,
      );
    }
  });

  it("assinatura válida de evento sem tratamento não vira evento", async () => {
    await expect(
      provider.verifyWebhook(signed(eventBody("transfer", "success", { id: "1" }))),
    ).rejects.toThrow(StarkUnhandledEventError);
    await expect(
      provider.verifyWebhook(signed(eventBody("invoice", "updated", { id: "1" }))),
    ).rejects.toThrow(StarkUnhandledEventError);
  });

  it("no processador: bloqueado espera, assinatura ruim morre, válida dá baixa", async () => {
    const body = eventBody("invoice", "paid", { id: "77", amount: 10_000 });
    const run = async (adapter: GatewayEventAdapter, headers: Record<string, string>) => {
      const finish = vi.fn(async (_input: { status: string; effect: string | null }) => ({
        status: "PROCESSED" as const,
        settled: false,
      }));
      await processGatewayEvents({
        providerKey: "stark",
        adapter,
        store: {
          claim: async () => [{ id: "e1", rawBody: encode(body), headers, account }],
          finish,
        },
      });
      return finish.mock.calls[0][0];
    };
    const good = { "digital-signature": keys.sign(body) };
    const adapter = { ...createStarkEventAdapter(), provider };
    const forged = { "digital-signature": newKeyPair().sign(body) };
    expect((await run(adapter, forged)).status).toBe("DEAD");
    expect(await run(adapter, good)).toMatchObject({
      status: "PROCESSED",
      effect: "charge_settlement",
    });
  });

  it("sem a conta do evento fica esperando, sem baixa", async () => {
    const { account: _account, ...anonymous } = signed(eventBody("invoice", "paid", { id: "1" }));
    const error = await starkEventAdapter.provider
      .verifyWebhook(anonymous)
      .catch((failure: unknown) => failure);
    expect(starkEventAdapter.isBlocked(error)).toBe(true);
  });

  it("workspace de outra conta, ou ausente, é recusado mesmo bem assinado", async () => {
    const body = eventBody("invoice", "paid", { id: "1", amount: 100 });
    const adapter = { ...createStarkEventAdapter(), provider };
    const error = await provider
      .verifyWebhook({ ...signed(body), account: { ...account, accountRef: "outro-workspace" } })
      .catch((failure: unknown) => failure);
    expect(error).toBeInstanceOf(StarkWorkspaceMismatchError);
    expect(adapter.isBlocked(error)).toBe(false);

    const parsed = JSON.parse(body) as { event: Record<string, unknown> };
    delete parsed.event.workspaceId;
    await expect(provider.verifyWebhook(signed(JSON.stringify(parsed)))).rejects.toThrow(
      StarkWorkspaceMismatchError,
    );
  });

  it("o ambiente da conta escolhe a chave pública", async () => {
    const publicKeysFor = vi.fn(() => source);
    const scoped = new StarkProvider(undefined, publicKeysFor);
    await scoped.verifyWebhook({
      ...signed(eventBody("invoice", "paid", { id: "1", amount: 100, status: "paid" })),
      account: { ...account, environment: "production" },
    });
    expect(publicKeysFor).toHaveBeenCalledWith("production");

    const fetcher = vi.fn<typeof fetch>(async () =>
      ok({ publicKeys: [{ content: keys.publicPem }] }),
    );
    const byEnvironment = starkPublicKeysByEnvironment(fetcher);
    expect(byEnvironment("sandbox")).toBe(byEnvironment("sandbox"));
    await byEnvironment("sandbox").current();
    await byEnvironment("production").current();
    expect(fetcher.mock.calls.map(([url]) => new URL(String(url)).host)).toEqual([
      "sandbox.api.starkbank.com",
      "api.starkbank.com",
    ]);
  });

  it("a leitura da caixa entrega a conta ao verificador", async () => {
    const store = createGatewayEventStore({
      rpc: async () => ({
        data: {
          events: [
            {
              id: "e1",
              rawBodyBase64: "e30=",
              headers: {},
              accountRef: OWN_WORKSPACE,
              environment: "sandbox",
            },
            { id: "e2", rawBodyBase64: "e30=", headers: {}, accountRef: "x", environment: "outro" },
          ],
        },
        error: null,
      }),
    });
    const [known, unknown] = await store.claim("stark", 2);
    expect(known.account).toEqual(account);
    expect(unknown.account).toBeUndefined();
  });

  it("chave pública fora do ar deixa o evento esperando", async () => {
    const adapter = createStarkEventAdapter();
    const offline = new StarkProvider(undefined, () =>
      starkPublicKeys({ environment: "sandbox", fetcher: timeoutError }),
    );
    const error = await offline
      .verifyWebhook(signed(eventBody("invoice", "paid", { id: "1" })))
      .catch((failure: unknown) => failure);
    expect(adapter.isBlocked(error)).toBe(true);
  });
});
