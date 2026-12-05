import { describe, expect, it, vi } from "vitest";
import {
  BankingCapabilityError,
  BankingIdempotencyConflictError,
  BankingInvalidRequestError,
  BankingUnavailableError,
  type PixOutInput,
} from "../../supabase/functions/_shared/payments/banking-provider.ts";
import {
  C6BankingProvider,
  C6_BANKING_CAPABILITIES,
  type C6BoletoInput,
  type C6JournalClaim,
  type C6MovementJournal,
} from "../../supabase/functions/_shared/payments/c6-banking-provider.ts";
import {
  C6BlockedError,
  C6Client,
  C6ResponseError,
  C6TransportUnavailableError,
  type C6Credentials,
  type C6TransportRequest,
  type C6TransportResponse,
} from "../../supabase/functions/_shared/payments/c6-client.ts";

const ACCOUNT = "conta-fixture";
const GROUP = "grupo-fixture";
const ITEM = "item-fixture";
const PIX_KEY = ["pagamento", "exemplo.test"].join("@");
const CPF_KEY = "1".repeat(11);
const BAR_CODE = "3".repeat(44);
const NOW = Date.UTC(2026, 10, 5, 12, 0, 0);
const CREDS: C6Credentials = {
  clientId: ["id", "fixture"].join("-"),
  clientSecret: ["valor", "fixture"].join("-"),
  certificate: "cert-fixture",
  privateKey: "key-fixture",
};

const connection = {
  empresaId: "11111111-1111-4111-8111-111111111111",
  providerCode: "c6",
  environment: "sandbox",
  credentialSecretName: "vault/c6",
} as const;

type Reply = C6TransportResponse | Error;

const json = (status: number, body: unknown): C6TransportResponse => ({
  status,
  text: JSON.stringify(body),
});
const auth = () => json(200, { access_token: "tok-fixture", expires_in: 600 });
const decoded = () => json(201, { group_id: GROUP });
const readData = (extra: Record<string, unknown> = {}) =>
  json(200, {
    items: [{ id: ITEM, status: "READ_DATA", amount: 12.34, product_type: "PIX", ...extra }],
  });
const submitted = () => ({ status: 204, text: "" });

/** Respostas por rota, na ordem; rota sem resposta falha o teste. */
function fakeC6(replies: Record<string, Reply[]>) {
  const sent: C6TransportRequest[] = [];
  const route = (request: C6TransportRequest) => `${request.method} ${request.path.split("?")[0]}`;
  const transport = {
    send: async (request: C6TransportRequest) => {
      sent.push(request);
      const reply = replies[route(request)]?.shift();
      if (!reply) throw new Error(`rota sem resposta: ${route(request)}`);
      if (reply instanceof Error) throw reply;
      return reply;
    },
  };
  const count = (key: string) => sent.filter((request) => route(request) === key).length;
  return { sent, transport, count };
}

function memoryJournal(): C6MovementJournal & { entries: Map<string, C6JournalClaim> } {
  const entries = new Map<string, C6JournalClaim>();
  return {
    entries,
    claim: async (key, fingerprint) => {
      const existing = entries.get(key);
      if (existing) return existing;
      entries.set(key, { state: "EXISTING", fingerprint });
      return { state: "CLAIMED" };
    },
    settle: async (key, movement) => {
      const existing = entries.get(key);
      if (existing?.state === "EXISTING") entries.set(key, { ...existing, movement });
    },
  };
}

function setup(replies: Record<string, Reply[]>, journal = memoryJournal()) {
  const api = fakeC6({ "POST /v1/auth/": [auth()], ...replies });
  const sleep = vi.fn(async () => undefined);
  const bank = new C6BankingProvider({
    connection,
    client: new C6Client({
      baseUrl: "https://c6.example.test",
      credentials: async () => CREDS,
      transport: api.transport,
    }),
    accountRef: ACCOUNT,
    journal,
    resolveToken: async (token) => token,
    uploaderName: "EVA fixture",
    now: () => NOW,
    sleep,
  });
  return { api, bank, journal, sleep };
}

const pix = (overrides: Partial<PixOutInput> = {}): PixOutInput => ({
  idempotencyKey: "chave-1",
  sourceAccountId: ACCOUNT,
  amountCents: 1234n,
  description: "Repasse",
  destination: { keyType: "EMAIL", keyToken: PIX_KEY },
  metadata: {},
  ...overrides,
});

const boleto = (overrides: Partial<C6BoletoInput> = {}): C6BoletoInput => ({
  idempotencyKey: "chave-boleto",
  sourceAccountId: ACCOUNT,
  amountCents: 1234n,
  barCode: BAR_CODE,
  metadata: {},
  ...overrides,
});

const DECODE = "POST /v1/schedule_payments/decode";
const ITEMS = `GET /v1/schedule_payments/${GROUP}/items`;
const SUBMIT = "POST /v1/schedule_payments/submit";

describe("C6 capacidades", () => {
  it("declara só o que a doc prova", async () => {
    const { bank, api } = setup({});
    expect([...C6_BANKING_CAPABILITIES]).toEqual(["BALANCE", "STATEMENT", "PIX_OUT"]);
    const move = { idempotencyKey: "k", sourceAccountId: ACCOUNT, amountCents: 1n, metadata: {} };
    await expect(
      bank.internalTransfer({ ...move, destinationAccountId: "outra" }),
    ).rejects.toBeInstanceOf(BankingCapabilityError);
    await expect(
      bank.split({ ...move, allocations: [{ destinationAccountId: "outra", amountCents: 1n }] }),
    ).rejects.toBeInstanceOf(BankingCapabilityError);
    await expect(bank.lookupOperation("k")).rejects.toBeInstanceOf(BankingCapabilityError);
    await expect(bank.getAccount(ACCOUNT)).rejects.toBeInstanceOf(BankingCapabilityError);
    expect(api.sent).toHaveLength(0);
  });

  it("sem transporte nada sai e a chave não é gasta", async () => {
    const journal = memoryJournal();
    const bank = new C6BankingProvider({
      connection,
      client: new C6Client({ baseUrl: "https://c6.example.test", credentials: async () => CREDS }),
      accountRef: ACCOUNT,
      journal,
      resolveToken: async (token) => token,
      uploaderName: "EVA fixture",
    });
    await expect(bank.getBalance(ACCOUNT)).rejects.toBeInstanceOf(C6TransportUnavailableError);
    await expect(bank.pixOut(pix())).rejects.toBeInstanceOf(C6TransportUnavailableError);
    expect(journal.entries.size).toBe(0);
  });
});

describe("C6 saldo", () => {
  it("lê disponível e bloqueado em centavos, com o token da autenticação", async () => {
    const { bank, api } = setup({
      "GET /v1/statement/balance": [
        json(200, { date: "2026-11-05", currency_code: "BRL", available: 1500.1, locked: 20 }),
      ],
    });
    await expect(bank.getBalance(ACCOUNT)).resolves.toEqual({
      externalAccountId: ACCOUNT,
      currency: "BRL",
      availableCents: 150010n,
      blockedCents: 2000n,
      asOf: "2026-11-05",
    });
    expect(api.sent[0].body).toBe(
      `client_id=${CREDS.clientId}&client_secret=${CREDS.clientSecret}&grant_type=client_credentials`,
    );
    expect(api.sent[1].headers?.Authorization).toBe("Bearer tok-fixture");
  });

  it("reaproveita o token e autentica de novo depois de um 401", async () => {
    const { bank, api } = setup({
      "POST /v1/auth/": [auth(), auth()],
      "GET /v1/statement/balance": [
        json(200, { currency_code: "BRL", available: 1, locked: 0 }),
        json(401, { title: "unauthorized" }),
        json(200, { currency_code: "BRL", available: 1, locked: 0 }),
      ],
    });
    await bank.getBalance(ACCOUNT);
    await bank.getBalance(ACCOUNT);
    expect(api.count("POST /v1/auth/")).toBe(2);
  });

  it("recusa conta de outra credencial, moeda estranha e valor ilegível", async () => {
    const { bank, api } = setup({
      "GET /v1/statement/balance": [
        json(200, { currency_code: "USD", available: 1, locked: 0 }),
        json(200, { currency_code: "BRL", available: 1.234, locked: 0 }),
        json(200, { currency_code: "BRL", available: 1 }),
      ],
    });
    await expect(bank.getBalance("outra")).rejects.toBeInstanceOf(C6BlockedError);
    expect(api.sent).toHaveLength(0);
    await expect(bank.getBalance(ACCOUNT)).rejects.toBeInstanceOf(C6ResponseError);
    await expect(bank.getBalance(ACCOUNT)).rejects.toBeInstanceOf(C6ResponseError);
    await expect(bank.getBalance(ACCOUNT)).rejects.toBeInstanceOf(C6ResponseError);
  });

  it("banco fora do ar lança erro repetível", async () => {
    const { bank } = setup({
      "GET /v1/statement/balance": [json(503, { title: "service_unavailable" })],
    });
    await expect(bank.getBalance(ACCOUNT)).rejects.toBeInstanceOf(BankingUnavailableError);
  });
});

describe("C6 extrato", () => {
  const range = { externalAccountId: ACCOUNT, from: "2026-10-10", to: "2026-11-05" };

  it("traduz lançamentos e usa `reference` como id estável", async () => {
    const { bank, api } = setup({
      "GET /v1/statement/": [
        json(200, {
          entries: [
            {
              reference: "ref-1",
              created_at: "2026-11-01T14:30:00",
              entry_date: "2026-11-01",
              amount: "1500.00",
              title: "Pix Recebido",
              description: "Pix de cliente",
              operation_type: "INCOMING",
              transaction_type: "CREDIT_PIX_PAYMENT_RECEIVED",
            },
            {
              reference: "ref-2",
              created_at: "2026-11-02T09:00:00",
              amount: "12.34",
              title: "Pix Enviado",
              operation_type: "OUTGOING",
              transaction_type: "DEBIT_PIX_PAYMENT_REALIZED",
            },
          ],
        }),
      ],
    });
    await expect(bank.getStatement(range)).resolves.toEqual({
      items: [
        {
          externalId: "ref-1",
          occurredAt: "2026-11-01T14:30:00",
          direction: "CREDIT",
          amountCents: 150000n,
          description: "Pix de cliente",
        },
        {
          externalId: "ref-2",
          occurredAt: "2026-11-02T09:00:00",
          direction: "DEBIT",
          amountCents: 1234n,
          description: "Pix Enviado",
        },
      ],
    });
    expect(api.sent[1].path).toBe("/v1/statement/?start_date=2026-10-10&end_date=2026-11-05");
  });

  it("recusa antes do envio período acima de 30 dias, invertido e cursor", async () => {
    const { bank, api } = setup({});
    const invalid = BankingInvalidRequestError;
    await expect(bank.getStatement({ ...range, from: "2026-10-05" })).rejects.toBeInstanceOf(
      invalid,
    );
    await expect(bank.getStatement({ ...range, to: "2026-10-01" })).rejects.toBeInstanceOf(invalid);
    await expect(bank.getStatement({ ...range, cursor: "x" })).rejects.toBeInstanceOf(invalid);
    await expect(bank.getStatement({ ...range, from: "ontem" })).rejects.toBeInstanceOf(invalid);
    expect(api.sent).toHaveLength(0);
  });

  it("lançamento fora do formato lança erro", async () => {
    const { bank } = setup({
      "GET /v1/statement/": [
        json(200, {
          entries: [{ reference: "r", created_at: "x", amount: "1.00", operation_type: "OTHER" }],
        }),
      ],
    });
    await expect(bank.getStatement(range)).rejects.toBeInstanceOf(C6ResponseError);
  });
});

describe("C6 Pix de saída", () => {
  it("cadastra, valida e submete: volta PROCESSING, nunca COMPLETED", async () => {
    const { bank, api, journal } = setup({
      [DECODE]: [decoded()],
      [ITEMS]: [readData()],
      [SUBMIT]: [submitted()],
    });
    const movement = await bank.pixOut(pix());
    expect(movement).toMatchObject({
      status: "PROCESSING",
      kind: "PIX_OUT",
      externalId: `${GROUP}/${ITEM}`,
      amountCents: 1234n,
    });
    const decode = JSON.parse(api.sent[1].body ?? "");
    expect(decode.items).toHaveLength(1);
    expect(decode.items[0]).toMatchObject({ content: PIX_KEY, amount: 12.34 });
    expect(decode.items[0].description).toMatch(/^EVA-[0-9a-f]{20} Repasse$/);
    expect(JSON.parse(api.sent[3].body ?? "")).toEqual({
      group_id: GROUP,
      uploader_name: "EVA fixture",
    });
    const stored = JSON.stringify([...journal.entries.values()], (_, value) =>
      typeof value === "bigint" ? value.toString() : value,
    );
    expect(stored).not.toContain(PIX_KEY);
    expect(journal.entries.get("chave-1")).toMatchObject({
      movement: { status: "PROCESSING", raw: {} },
    });
  });

  it("grava o grupo no diário antes de submeter", async () => {
    const journal = memoryJournal();
    const order: string[] = [];
    const settle = journal.settle;
    journal.settle = async (key, movement) => {
      order.push(`settle:${movement.status}`);
      await settle(key, movement);
    };
    const { bank, api } = setup(
      { [DECODE]: [decoded()], [ITEMS]: [readData()], [SUBMIT]: [submitted()] },
      journal,
    );
    await bank.pixOut(pix());
    expect(order).toEqual(["settle:PROCESSING"]);
    expect(api.count(SUBMIT)).toBe(1);
  });

  it("falha ao gravar o grupo não submete", async () => {
    const journal = memoryJournal();
    journal.settle = async () => {
      throw new Error("banco de dados fora");
    };
    const { bank, api } = setup({ [DECODE]: [decoded()], [ITEMS]: [readData()] }, journal);
    await expect(bank.pixOut(pix())).resolves.toMatchObject({
      status: "UNKNOWN",
      uncertainReason: "CONNECTION_LOST",
    });
    expect(api.count(SUBMIT)).toBe(0);
  });

  it("timeout no /decode volta UNKNOWN, não submete e repetir não reenvia", async () => {
    const { bank, api } = setup({ [DECODE]: [new Error("socket")] });
    await expect(bank.pixOut(pix())).resolves.toMatchObject({
      status: "UNKNOWN",
      uncertainReason: "CONNECTION_LOST",
    });
    await expect(bank.pixOut(pix())).resolves.toMatchObject({ status: "UNKNOWN" });
    expect(api.count(DECODE)).toBe(1);
    expect(api.count(SUBMIT)).toBe(0);
  });

  it("timeout no /submit volta UNKNOWN; repetir consulta o grupo e não submete de novo", async () => {
    const { bank, api } = setup({
      [DECODE]: [decoded()],
      [ITEMS]: [readData(), readData({ status: "PROCESSED" })],
      [SUBMIT]: [new Error("socket")],
    });
    await expect(bank.pixOut(pix())).resolves.toMatchObject({ status: "UNKNOWN" });
    await expect(bank.pixOut(pix())).resolves.toMatchObject({
      status: "COMPLETED",
      externalId: `${GROUP}/${ITEM}`,
    });
    expect(api.count(DECODE)).toBe(1);
    expect(api.count(SUBMIT)).toBe(1);
  });

  it.each([
    ["READ_DATA", "PROCESSING"],
    ["SCHEDULED", "PROCESSING"],
    ["PROCESSING", "PROCESSING"],
    ["PROCESSED", "COMPLETED"],
    ["ERROR", "REJECTED"],
    ["SCHEDULING_CANCELLED", "REJECTED"],
    ["STATUS_NOVO", "PROCESSING"],
  ])("repetir com item %s devolve %s", async (itemStatus, expected) => {
    const { bank } = setup({
      [DECODE]: [decoded()],
      [ITEMS]: [readData(), readData({ status: itemStatus })],
      [SUBMIT]: [submitted()],
    });
    await bank.pixOut(pix());
    await expect(bank.pixOut(pix())).resolves.toMatchObject({ status: expected });
  });

  it("resultado definitivo fica no diário e não consulta mais", async () => {
    const { bank, api } = setup({
      [DECODE]: [decoded()],
      [ITEMS]: [readData(), readData({ status: "PROCESSED" })],
      [SUBMIT]: [submitted()],
    });
    await bank.pixOut(pix());
    await bank.pixOut(pix());
    await expect(bank.pixOut(pix())).resolves.toMatchObject({ status: "COMPLETED" });
    expect(api.count(ITEMS)).toBe(2);
  });

  it("PROCESSED com valor diferente não vira COMPLETED", async () => {
    const { bank } = setup({
      [DECODE]: [decoded()],
      [ITEMS]: [readData(), readData({ status: "PROCESSED", amount: 99 })],
      [SUBMIT]: [submitted()],
    });
    await bank.pixOut(pix());
    await expect(bank.pixOut(pix())).resolves.toMatchObject({ status: "PROCESSING" });
  });

  it("leitura que falha ao repetir mantém PROCESSING, sem exceção", async () => {
    const { bank } = setup({
      [DECODE]: [decoded()],
      [ITEMS]: [readData(), new Error("socket")],
      [SUBMIT]: [submitted()],
    });
    await bank.pixOut(pix());
    await expect(bank.pixOut(pix())).resolves.toMatchObject({ status: "PROCESSING" });
  });

  it("mesma chave com pedido diferente é conflito, sem envio", async () => {
    const { bank, api } = setup({
      [DECODE]: [decoded()],
      [ITEMS]: [readData()],
      [SUBMIT]: [submitted()],
    });
    await bank.pixOut(pix());
    await expect(bank.pixOut(pix({ amountCents: 999n }))).rejects.toBeInstanceOf(
      BankingIdempotencyConflictError,
    );
    expect(api.count(DECODE)).toBe(1);
  });

  it("/decode recusado é REJECTED definitivo e guardado", async () => {
    const { bank, api } = setup({
      [DECODE]: [json(422, { title: `chave ${PIX_KEY} inválida` })],
    });
    const movement = await bank.pixOut(pix());
    expect(movement).toMatchObject({
      status: "REJECTED",
      rejectionReason: "PROVIDER_REJECTED",
      raw: { httpStatus: 422 },
    });
    expect(JSON.stringify(movement.raw)).not.toContain(PIX_KEY);
    await expect(bank.pixOut(pix())).resolves.toMatchObject({ status: "REJECTED" });
    expect(api.count(DECODE)).toBe(1);
  });

  it.each([429, 500, 503])("/decode com %i não é recusa firme: volta UNKNOWN", async (status) => {
    const { bank } = setup({ [DECODE]: [json(status, { title: "x" })] });
    await expect(bank.pixOut(pix())).resolves.toMatchObject({
      status: "UNKNOWN",
      uncertainReason: "UNREADABLE_RESPONSE",
    });
  });

  it("504 no /submit volta UNKNOWN", async () => {
    const { bank } = setup({
      [DECODE]: [decoded()],
      [ITEMS]: [readData()],
      [SUBMIT]: [json(504, { title: "gateway_timeout" })],
    });
    await expect(bank.pixOut(pix())).resolves.toMatchObject({
      status: "UNKNOWN",
      uncertainReason: "UNREADABLE_RESPONSE",
    });
  });

  it("/decode sem group_id volta UNKNOWN", async () => {
    const { bank } = setup({ [DECODE]: [json(201, {})] });
    await expect(bank.pixOut(pix())).resolves.toMatchObject({
      status: "UNKNOWN",
      uncertainReason: "UNREADABLE_RESPONSE",
    });
  });

  it("/submit recusado vira REJECTED por cima do PROCESSING guardado", async () => {
    const { bank, api } = setup({
      [DECODE]: [decoded()],
      [ITEMS]: [readData()],
      [SUBMIT]: [json(422, { title: "unprocessable_entity" })],
    });
    await expect(bank.pixOut(pix())).resolves.toMatchObject({ status: "REJECTED" });
    await expect(bank.pixOut(pix())).resolves.toMatchObject({ status: "REJECTED" });
    expect(api.count(SUBMIT)).toBe(1);
  });

  it("item com DECODE_ERROR não submete e não vaza a chave do error_message", async () => {
    const { bank, api } = setup({
      [DECODE]: [decoded()],
      [ITEMS]: [
        readData({
          status: "DECODE_ERROR",
          error_message: `It was not possible to find key: ${PIX_KEY}`,
        }),
      ],
    });
    const movement = await bank.pixOut(pix());
    expect(movement).toMatchObject({ status: "REJECTED", externalId: GROUP });
    expect(JSON.stringify(movement.raw)).not.toContain(PIX_KEY);
    expect(api.count(SUBMIT)).toBe(0);
  });

  it("valor, produto ou quantidade diferentes não vão à aprovação", async () => {
    const twoItems = json(200, {
      items: [
        { id: "a", status: "READ_DATA", amount: 12.34 },
        { id: "b", status: "READ_DATA", amount: 12.34 },
      ],
    });
    for (const reply of [
      readData({ amount: 12.35 }),
      readData({ product_type: "BOLETO" }),
      twoItems,
    ]) {
      const { bank, api } = setup({ [DECODE]: [decoded()], [ITEMS]: [reply] });
      await expect(bank.pixOut(pix())).resolves.toMatchObject({ status: "REJECTED" });
      expect(api.count(SUBMIT)).toBe(0);
    }
  });

  it("espera a validação do lote e só submete com READ_DATA", async () => {
    const { bank, api, sleep } = setup({
      [DECODE]: [decoded()],
      [ITEMS]: [json(200, { items: [] }), new Error("socket"), readData()],
      [SUBMIT]: [submitted()],
    });
    await expect(bank.pixOut(pix())).resolves.toMatchObject({ status: "PROCESSING" });
    expect(sleep).toHaveBeenCalledTimes(2);
    expect(api.count(SUBMIT)).toBe(1);
  });

  it("lote que não fica pronto não é submetido", async () => {
    const pending = () => json(200, { items: [] });
    const { bank, api } = setup({
      [DECODE]: [decoded()],
      [ITEMS]: [pending(), pending(), pending()],
    });
    await expect(bank.pixOut(pix())).resolves.toMatchObject({
      status: "REJECTED",
      raw: { reason: "item_not_ready" },
    });
    expect(api.count(SUBMIT)).toBe(0);
  });

  it("corta a descrição no limite de 100 caracteres da doc", async () => {
    const { bank, api } = setup({
      [DECODE]: [decoded()],
      [ITEMS]: [readData()],
      [SUBMIT]: [submitted()],
    });
    await bank.pixOut(pix({ description: "x".repeat(200) }));
    expect(JSON.parse(api.sent[1].body ?? "").items[0].description).toHaveLength(100);
  });

  it("valida antes de gastar a chave", async () => {
    const { bank, api, journal } = setup({});
    const invalid = BankingInvalidRequestError;
    await expect(
      bank.pixOut(pix({ amountCents: 100 as unknown as bigint })),
    ).rejects.toBeInstanceOf(invalid);
    await expect(bank.pixOut(pix({ idempotencyKey: " " }))).rejects.toBeInstanceOf(invalid);
    await expect(
      bank.pixOut(pix({ destination: { keyType: "CPF", keyToken: PIX_KEY } })),
    ).rejects.toBeInstanceOf(invalid);
    await expect(bank.pixOut(pix({ sourceAccountId: "outra" }))).rejects.toBeInstanceOf(
      C6BlockedError,
    );
    expect(api.sent).toHaveLength(0);
    expect(journal.entries.size).toBe(0);
  });

  it("titular: só compara chave CPF/CNPJ e recusa as outras", async () => {
    const { bank, api } = setup({});
    await expect(
      bank.pixOut(
        pix({
          destination: { keyType: "CPF", keyToken: CPF_KEY, holderTaxIdToken: "2".repeat(11) },
        }),
      ),
    ).rejects.toBeInstanceOf(BankingInvalidRequestError);
    await expect(
      bank.pixOut(
        pix({
          destination: { keyType: "EMAIL", keyToken: PIX_KEY, holderTaxIdToken: CPF_KEY },
        }),
      ),
    ).rejects.toBeInstanceOf(C6BlockedError);
    expect(api.sent).toHaveLength(0);
  });

  it("autenticação sem resposta falha antes do diário", async () => {
    const { bank, journal } = setup({ "POST /v1/auth/": [new Error("socket")] });
    await expect(bank.pixOut(pix())).rejects.toBeInstanceOf(BankingUnavailableError);
    expect(journal.entries.size).toBe(0);
  });
});

describe("C6 boleto", () => {
  const boletoItem = () => readData({ product_type: "BOLETO" });

  it("segue o mesmo fluxo com o código de barras e kind BOLETO", async () => {
    const { bank, api } = setup({
      [DECODE]: [decoded()],
      [ITEMS]: [boletoItem()],
      [SUBMIT]: [submitted()],
    });
    await expect(bank.payBoleto(boleto())).resolves.toMatchObject({
      status: "PROCESSING",
      kind: "BOLETO",
      externalId: `${GROUP}/${ITEM}`,
    });
    expect(JSON.parse(api.sent[1].body ?? "").items[0].content).toBe(BAR_CODE);
  });

  it("repetir a chave não cadastra outro boleto", async () => {
    const { bank, api } = setup({
      [DECODE]: [decoded()],
      [ITEMS]: [boletoItem(), readData({ status: "PROCESSED", product_type: "BOLETO" })],
      [SUBMIT]: [submitted()],
    });
    await bank.payBoleto(boleto());
    await expect(bank.payBoleto(boleto())).resolves.toMatchObject({ status: "COMPLETED" });
    expect(api.count(DECODE)).toBe(1);
  });

  it("boleto com valor diferente do pedido não vai à aprovação", async () => {
    const { bank, api } = setup({
      [DECODE]: [decoded()],
      [ITEMS]: [readData({ product_type: "BOLETO", amount: 20 })],
    });
    await expect(bank.payBoleto(boleto())).resolves.toMatchObject({ status: "REJECTED" });
    expect(api.count(SUBMIT)).toBe(0);
  });

  it("recusa código de barras fora de 44 dígitos e conta alheia", async () => {
    const { bank, api } = setup({});
    await expect(bank.payBoleto(boleto({ barCode: "123" }))).rejects.toBeInstanceOf(
      BankingInvalidRequestError,
    );
    await expect(bank.payBoleto(boleto({ sourceAccountId: "outra" }))).rejects.toBeInstanceOf(
      C6BlockedError,
    );
    expect(api.sent).toHaveLength(0);
  });
});
