// Banco da Stark contra a interface BankingProvider, com fetch falso.
import { describe, expect, it, vi } from "vitest";
import {
  BankingCapabilityError,
  BankingIdempotencyConflictError,
  BankingInvalidRequestError,
  BankingUnavailableError,
  type BankingConnection,
  type PixOutInput,
} from "../../supabase/functions/_shared/payments/banking-provider.ts";
import type {
  PaglogJournalClaim,
  SettledMovement,
} from "../../supabase/functions/_shared/payments/paglog-banking-provider.ts";
import {
  StarkAmbiguousOperationError,
  StarkBankingProvider,
} from "../../supabase/functions/_shared/payments/stark-banking-provider.ts";
import { starkReference } from "../../supabase/functions/_shared/payments/stark-client.ts";
import { StarkBlockedError } from "../../supabase/functions/_shared/payments/stark-provider.ts";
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
const connection: BankingConnection = {
  empresaId: "empresa-1",
  providerCode: "stark",
  environment: "sandbox",
  credentialSecretName: "stark/ws-1",
};
const PIX_KEY = ["jon.snow", "example.invalid"].join("@");
const HOLDER = ["123", "456", "789", "09"].join("");

const dictKey = (over: Record<string, unknown> = {}) => ({
  key: {
    id: PIX_KEY,
    type: "email",
    status: "registered",
    name: "Jon Snow",
    taxId: "***.456.789-**",
    ownerType: "naturalPerson",
    ispb: "67372284",
    branchCode: "*cifrado-agencia",
    accountNumber: "*cifrado-conta",
    accountType: "checking",
    ...over,
  },
});

const transfer = (over: Record<string, unknown> = {}) => ({
  id: "5412038532661248",
  status: "created",
  amount: 5_000,
  fee: 0,
  name: "Jon Snow",
  taxId: "***.456.789-**",
  accountNumber: "*cifrado-conta",
  ...over,
});

function memoryJournal() {
  const rows = new Map<string, { fingerprint: string; movement?: SettledMovement }>();
  return {
    rows,
    async claim(key: string, fingerprint: string): Promise<PaglogJournalClaim> {
      const row = rows.get(key);
      if (row) {
        return {
          state: "EXISTING",
          fingerprint: row.fingerprint,
          ...(row.movement ? { movement: row.movement } : {}),
        };
      }
      rows.set(key, { fingerprint });
      return { state: "CLAIMED" };
    },
    async settle(key: string, movement: SettledMovement) {
      const row = rows.get(key);
      if (row) row.movement = movement;
    },
  };
}

function bank(routes: Parameters<typeof starkFakeApi>[0]) {
  const journal = memoryJournal();
  const api = starkFakeApi({ "GET /dict-key/:id": () => ok(dictKey()), ...routes });
  const provider = new StarkBankingProvider({
    connection,
    client: fakeClient(api.fetcher, keys.privatePem),
    workspaceId: OWN_WORKSPACE,
    journal,
    resolveToken: async (token) => (token === "token-titular" ? HOLDER : PIX_KEY),
    now: () => Date.parse("2026-11-06T12:00:00.000Z"),
  });
  return { api, provider, journal };
}

const pix = (over: Partial<PixOutInput> = {}): PixOutInput => ({
  idempotencyKey: "saida-1",
  sourceAccountId: OWN_WORKSPACE,
  amountCents: 5_000n,
  destination: { keyType: "EMAIL", keyToken: "token-chave", holderTaxIdToken: "token-titular" },
  metadata: {},
  ...over,
});

const withHolder = () => pix();

const posts = (api: ReturnType<typeof starkFakeApi>) =>
  api.calls.filter((call) => call.method === "POST");

describe("capacidades", () => {
  it("declara só o que a doc prova, e o resto recusa antes de chamar", async () => {
    const { api, provider } = bank({});
    expect([...provider.capabilities].sort()).toEqual([
      "BALANCE",
      "OPERATION_LOOKUP",
      "PIX_OUT",
      "STATEMENT",
    ]);
    await expect(provider.getAccount(OWN_WORKSPACE)).rejects.toThrow(BankingCapabilityError);
    await expect(
      provider.internalTransfer({
        idempotencyKey: "k",
        sourceAccountId: OWN_WORKSPACE,
        destinationAccountId: "outro",
        amountCents: 1n,
        metadata: {},
      }),
    ).rejects.toThrow(BankingCapabilityError);
    await expect(
      provider.split({
        idempotencyKey: "k",
        sourceAccountId: OWN_WORKSPACE,
        amountCents: 1n,
        allocations: [],
        metadata: {},
      }),
    ).rejects.toThrow(BankingCapabilityError);
    expect(api.calls).toHaveLength(0);
  });
});

describe("saldo e extrato", () => {
  it("lê o saldo em centavos", async () => {
    const { provider } = bank({
      "GET /balance": () =>
        ok({
          cursor: null,
          balances: [
            {
              id: "1",
              amount: 5_419_070_393,
              currency: "BRL",
              updated: "2026-11-06T11:00:00.000000+00:00",
            },
          ],
        }),
    });
    expect(await provider.getBalance(OWN_WORKSPACE)).toEqual({
      externalAccountId: OWN_WORKSPACE,
      currency: "BRL",
      availableCents: 5_419_070_393n,
      blockedCents: 0n,
      asOf: "2026-11-06T11:00:00.000000+00:00",
    });
  });

  it("recusa outra conta sem chamar", async () => {
    const { api, provider } = bank({});
    await expect(provider.getBalance("outro")).rejects.toThrow(StarkBlockedError);
    await expect(
      provider.getStatement({ externalAccountId: "outro", from: "2026-11-01", to: "2026-11-06" }),
    ).rejects.toThrow(StarkBlockedError);
    expect(api.calls).toHaveLength(0);
  });

  it("extrato separa sinal, pagina pelo cursor e mantém os filtros", async () => {
    const { api, provider } = bank({
      "GET /transaction": (call) =>
        ok({
          cursor: call.query.get("cursor") ? null : "cursor-opaco",
          transactions: [
            {
              id: "1",
              amount: -2_500,
              created: "2026-11-02T10:00:00.000000+00:00",
              description: "Saída",
            },
            { id: "2", amount: 900, created: "2026-11-02T11:00:00.000000+00:00" },
          ],
        }),
    });
    const input = { externalAccountId: OWN_WORKSPACE, from: "2026-11-01", to: "2026-11-06" };
    const first = await provider.getStatement(input);
    expect(first.items).toEqual([
      {
        externalId: "1",
        occurredAt: "2026-11-02T10:00:00.000000+00:00",
        direction: "DEBIT",
        amountCents: 2_500n,
        description: "Saída",
      },
      {
        externalId: "2",
        occurredAt: "2026-11-02T11:00:00.000000+00:00",
        direction: "CREDIT",
        amountCents: 900n,
      },
    ]);
    expect(first.nextCursor).toBe("cursor-opaco");
    const second = await provider.getStatement({ ...input, cursor: "cursor-opaco" });
    expect(second.nextCursor).toBeUndefined();
    expect(api.calls[1].query.get("after")).toBe("2026-11-01");
    expect(api.calls[1].query.get("before")).toBe("2026-11-06");
    expect(api.calls[1].query.get("cursor")).toBe("cursor-opaco");
  });
});

describe("Pix de saída", () => {
  it("lê a DICT e cria a Transfer com ISPB, externalId e tag da chave", async () => {
    const { api, provider, journal } = bank({
      "POST /transfer": () => ok({ message: "ok", transfers: [transfer()] }),
    });
    const movement = await provider.pixOut(pix({ description: "Comissão" }));
    const reference = await starkReference("saida-1");

    expect(api.calls[0].path).toBe(`/dict-key/${PIX_KEY}`);
    expect(posts(api)[0].body).toEqual({
      transfers: [
        {
          amount: 5_000,
          name: "Jon Snow",
          taxId: HOLDER,
          bankCode: "67372284",
          branchCode: "*cifrado-agencia",
          accountNumber: "*cifrado-conta",
          accountType: "checking",
          externalId: reference,
          tags: [reference],
          description: "Comissão",
        },
      ],
    });
    expect(movement).toMatchObject({
      status: "PROCESSING",
      kind: "PIX_OUT",
      externalId: "5412038532661248",
      amountCents: 5_000n,
    });
    expect(JSON.stringify(movement.raw)).not.toContain("Jon Snow");
    expect(JSON.stringify(movement.raw)).not.toContain("cifrado");
    expect(journal.rows.get("saida-1")?.movement).toMatchObject({ status: "PROCESSING" });
  });

  it("repetir a mesma chave devolve o resultado sem mover dinheiro de novo", async () => {
    const { api, provider } = bank({
      "POST /transfer": () => ok({ transfers: [transfer()] }),
    });
    const first = await provider.pixOut(pix());
    const again = await provider.pixOut(pix());
    expect(again).toEqual(first);
    expect(posts(api)).toHaveLength(1);
  });

  it("mesma chave com pedido diferente é conflito", async () => {
    const { api, provider } = bank({
      "POST /transfer": () => ok({ transfers: [transfer()] }),
    });
    await provider.pixOut(pix());
    await expect(provider.pixOut(pix({ amountCents: 6_000n }))).rejects.toThrow(
      BankingIdempotencyConflictError,
    );
    expect(posts(api)).toHaveLength(1);
  });

  it("timeout depois do envio volta UNKNOWN, e repetir consulta em vez de reenviar", async () => {
    let listed: unknown[] = [];
    const { api, provider } = bank({
      "POST /transfer": timeoutError,
      "GET /transfer": () => ok({ cursor: null, transfers: listed }),
    });
    expect(await provider.pixOut(pix())).toMatchObject({
      status: "UNKNOWN",
      uncertainReason: "CONNECTION_LOST",
    });
    expect(await provider.pixOut(pix())).toMatchObject({ status: "UNKNOWN" });
    listed = [transfer({ status: "success" })];
    expect(await provider.pixOut(pix())).toMatchObject({
      status: "COMPLETED",
      externalId: "5412038532661248",
    });
    expect(posts(api)).toHaveLength(1);
  });

  it.each([
    ["500", () => new Response("{}", { status: 500 })],
    ["corpo ilegível", () => new Response("<html>", { status: 200 })],
    ["valor diferente", () => ok({ transfers: [transfer({ amount: 1 })] })],
    ["status novo", () => ok({ transfers: [transfer({ status: "novo" })] })],
    ["lista vazia", () => ok({ transfers: [] })],
  ])("%s depois do envio volta UNKNOWN", async (_name, handler) => {
    const { provider } = bank({ "POST /transfer": handler });
    expect(await provider.pixOut(pix())).toMatchObject({
      status: "UNKNOWN",
      uncertainReason: "UNREADABLE_RESPONSE",
    });
  });

  it("400 é REJECTED definitivo, gravado no diário", async () => {
    const { api, provider, journal } = bank({
      "POST /transfer": () => refusal("invalidBalance", "Saldo insuficiente"),
    });
    const movement = await provider.pixOut(pix());
    expect(movement).toMatchObject({ status: "REJECTED", rejectionReason: "PROVIDER_REJECTED" });
    expect(journal.rows.get("saida-1")?.movement?.status).toBe("REJECTED");
    await provider.pixOut(pix());
    expect(posts(api)).toHaveLength(1);
  });

  it("falha da DICT lança erro, não grava a chave e não envia", async () => {
    const missing = bank({ "GET /dict-key/:id": () => refusal("invalidKey", "Chave não existe") });
    await expect(missing.provider.pixOut(pix())).rejects.toThrow(BankingInvalidRequestError);
    expect(missing.journal.rows.size).toBe(0);

    const down = bank({ "GET /dict-key/:id": timeoutError });
    await expect(down.provider.pixOut(pix())).rejects.toThrow(BankingUnavailableError);
    expect(down.journal.rows.size).toBe(0);
    expect(posts(down.api)).toHaveLength(0);
  });

  it.each([
    ["chave não registrada", { status: "canceled" }],
    ["tipo diferente do pedido", { type: "cpf" }],
    ["sem ISPB de 8 dígitos", { ispb: "341" }],
  ])("%s é recusada sem envio", async (_name, over) => {
    const { api, provider } = bank({ "GET /dict-key/:id": () => ok(dictKey(over)) });
    await expect(provider.pixOut(pix())).rejects.toThrow(BankingInvalidRequestError);
    expect(posts(api)).toHaveLength(0);
  });

  it("sem titular informado recusa antes de qualquer chamada", async () => {
    const { api, provider, journal } = bank({});
    await expect(
      provider.pixOut(pix({ destination: { keyType: "EMAIL", keyToken: "token-chave" } })),
    ).rejects.toThrow(BankingInvalidRequestError);
    expect(api.calls).toEqual([]);
    expect(journal.rows.size).toBe(0);
  });

  it("confere o titular na parte visível da DICT e usa o documento informado", async () => {
    const same = bank({ "POST /transfer": () => ok({ transfers: [transfer()] }) });
    await same.provider.pixOut(withHolder());
    const [body] = posts(same.api)[0].body.transfers as Record<string, unknown>[];
    expect(body.taxId).toBe(HOLDER);

    const other = bank({ "GET /dict-key/:id": () => ok(dictKey({ taxId: "***.999.999-**" })) });
    await expect(other.provider.pixOut(withHolder())).rejects.toThrow("outro titular");
    expect(posts(other.api)).toHaveLength(0);
  });

  it("valor inválido e outra conta são recusados antes de tudo", async () => {
    const { api, provider } = bank({});
    await expect(provider.pixOut(pix({ amountCents: 0n }))).rejects.toThrow(
      BankingInvalidRequestError,
    );
    await expect(provider.pixOut(pix({ sourceAccountId: "outro" }))).rejects.toThrow(
      StarkBlockedError,
    );
    expect(api.calls).toHaveLength(0);
  });
});

describe("lookupOperation", () => {
  const lookup = (transfers: unknown) =>
    bank({ "GET /transfer": () => ok({ cursor: null, transfers }) });

  it("busca pela tag da chave", async () => {
    const { api, provider } = lookup([transfer({ status: "success" })]);
    const result = await provider.lookupOperation("saida-1");
    expect(api.calls[0].query.get("tags")).toBe(await starkReference("saida-1"));
    expect(result).toMatchObject({
      state: "FOUND",
      movement: { status: "COMPLETED", amountCents: 5_000n, kind: "PIX_OUT" },
    });
  });

  it.each([
    ["created", "PROCESSING"],
    ["processing", "PROCESSING"],
    ["confirmed", "PROCESSING"],
    ["success", "COMPLETED"],
    ["failed", "REJECTED"],
    ["canceled", "REJECTED"],
  ])("Transfer %s vira %s", async (status, expected) => {
    const result = await lookup([transfer({ status })]).provider.lookupOperation("k");
    expect(result).toMatchObject({ state: "FOUND", movement: { status: expected } });
  });

  it("NOT_FOUND traz o momento da consulta", async () => {
    expect(await lookup([]).provider.lookupOperation("k")).toEqual({
      state: "NOT_FOUND",
      checkedAt: "2026-11-06T12:00:00.000Z",
    });
  });

  it("duas transferências com a mesma tag é ambiguidade", async () => {
    await expect(
      lookup([transfer({ id: "1" }), transfer({ id: "2" })]).provider.lookupOperation("k"),
    ).rejects.toThrow(StarkAmbiguousOperationError);
  });

  it("status fora da doc e banco fora do ar lançam erro", async () => {
    await expect(
      lookup([transfer({ status: "novo" })]).provider.lookupOperation("k"),
    ).rejects.toThrow("não documentado");
    await expect(
      bank({ "GET /transfer": timeoutError }).provider.lookupOperation("k"),
    ).rejects.toThrow(BankingUnavailableError);
  });
});
