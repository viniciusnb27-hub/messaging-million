import { describe, expect, it, vi } from "vitest";
import {
  BankingCapabilityError,
  BankingIdempotencyConflictError,
  BankingInvalidRequestError,
  BankingUnavailableError,
  type InternalTransferInput,
  type PixOutInput,
} from "../../supabase/functions/_shared/payments/banking-provider.ts";
import {
  PaglogAmbiguousOperationError,
  PaglogBankingProvider,
  type PaglogJournalClaim,
  type PaglogMovementJournal,
} from "../../supabase/functions/_shared/payments/paglog-banking-provider.ts";
import {
  PaglogClient,
  PaglogConfigError,
  paglogBaseUrlFromEnv,
  paglogReference,
  PaglogRejectedError,
  PaglogResponseError,
  redactProviderMessage,
} from "../../supabase/functions/_shared/payments/paglog-client.ts";
import {
  centsToReais,
  centsToReaisText,
  PaglogMoneyError,
  reaisToCents,
} from "../../supabase/functions/_shared/payments/paglog-money.ts";
import { PaglogBlockedError } from "../../supabase/functions/_shared/payments/paglog-provider.ts";
import {
  envelope,
  FAKE_BASE_URL,
  FAKE_EMAIL,
  FAKE_PASSWORD,
  FAKE_TOKEN,
  OWN_WALLET,
  paglogFakeApi,
  type PaglogFakeApi,
  refusal,
  timeoutError,
} from "./helpers/paglog-fake-api.ts";

const PIX_KEY = ["chave", "pix", "fixture"].join("-");
const NOW = Date.UTC(2026, 10, 5, 12, 0, 0);

function memoryJournal(): PaglogMovementJournal & { entries: Map<string, PaglogJournalClaim> } {
  const entries = new Map<string, PaglogJournalClaim>();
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

function banking(api: PaglogFakeApi = paglogFakeApi()) {
  const journal = memoryJournal();
  const provider = new PaglogBankingProvider({
    connection: {
      empresaId: "empresa-1",
      providerCode: "paglog",
      environment: "sandbox",
      credentialSecretName: "nome-do-segredo",
    },
    client: api.client(() => NOW),
    walletId: OWN_WALLET,
    journal,
    resolveToken: async (token) => (token === "tok-chave" ? PIX_KEY : token),
    now: () => NOW,
  });
  return { api, journal, provider };
}

const pixInput = (over: Partial<PixOutInput> = {}): PixOutInput => ({
  idempotencyKey: "saque-1",
  sourceAccountId: OWN_WALLET,
  amountCents: 158n,
  description: "Saque do vendedor",
  metadata: {},
  destination: { keyType: "EMAIL", keyToken: "tok-chave" },
  ...over,
});

const transferInput = (over: Partial<InternalTransferInput> = {}): InternalTransferInput => ({
  idempotencyKey: "repasse-1",
  sourceAccountId: OWN_WALLET,
  destinationAccountId: "carteira-filha",
  amountCents: 15_000n,
  metadata: {},
  ...over,
});

describe("Paglog: conversão de dinheiro", () => {
  it("centavos viram reais sem resíduo de float", () => {
    expect(centsToReais(158n)).toBe(1.58);
    expect(JSON.stringify({ value: centsToReais(1n) })).toBe('{"value":0.01}');
    expect(JSON.stringify({ value: centsToReais(110n) })).toBe('{"value":1.1}');
    expect(centsToReaisText(200n)).toBe("2.00");
    expect(centsToReaisText(5n)).toBe("0.05");
  });

  it("volta exata em toda a faixa de centavos críticos para float", () => {
    for (let cents = 0n; cents < 20_000n; cents += 1n) {
      expect(reaisToCents(centsToReais(cents))).toBe(cents);
      expect(reaisToCents(centsToReaisText(cents))).toBe(cents);
    }
    const big = 999_999_999_999_999n;
    expect(reaisToCents(centsToReais(big))).toBe(big);
  });

  it("aceita os formatos da doc", () => {
    expect(reaisToCents(2)).toBe(200n);
    expect(reaisToCents(3.4)).toBe(340n);
    expect(reaisToCents("90.45")).toBe(9_045n);
    expect(reaisToCents("6.0")).toBe(600n);
    expect(reaisToCents("5.000")).toBe(500n);
    expect(reaisToCents(-1.5)).toBe(-150n);
  });

  it("recusa fração de centavo, resíduo de float e lixo, sem arredondar", () => {
    for (const value of [0.1 + 0.2, 1.005, "1.234", "1,50", "", null, undefined, NaN, 1e21, {}]) {
      expect(() => reaisToCents(value)).toThrow(PaglogMoneyError);
    }
  });

  it("recusa valor fora da faixa ou negativo na ida", () => {
    expect(() => centsToReais(1_000_000_000_000_000n)).toThrow(PaglogMoneyError);
    expect(() => centsToReais(-1n)).toThrow(PaglogMoneyError);
  });
});

describe("Paglog: cliente", () => {
  it("base vem do ambiente, sem padrão, e exige https", () => {
    expect(() => paglogBaseUrlFromEnv(() => undefined)).toThrow(PaglogConfigError);
    expect(() => paglogBaseUrlFromEnv(() => "  ")).toThrow(PaglogConfigError);
    expect(paglogBaseUrlFromEnv(() => FAKE_BASE_URL)).toBe(FAKE_BASE_URL);
    const build = (baseUrl: string) =>
      new PaglogClient({
        baseUrl,
        credentials: async () => ({ email: FAKE_EMAIL, password: FAKE_PASSWORD }),
      });
    expect(() => build("http://paglog.example.invalid")).toThrow(PaglogConfigError);
    expect(() => build("nao-e-url")).toThrow(PaglogConfigError);
  });

  it("login manda e-mail e senha, e o token vai em X-API-Key por 30 minutos", async () => {
    const api = paglogFakeApi();
    let now = NOW;
    const client = api.client(() => now);

    await client.read("/accounts/account_balance");
    await client.read("/accounts/account_balance");
    expect(api.callsTo("POST /user/login")).toHaveLength(1);
    expect(api.callsTo("POST /user/login")[0].body).toEqual({
      email: FAKE_EMAIL,
      password: FAKE_PASSWORD,
    });
    expect(api.callsTo("POST /user/login")[0].headers["X-API-Key"]).toBeUndefined();
    expect(api.callsTo("GET /accounts/account_balance")[0].headers["X-API-Key"]).toBe(FAKE_TOKEN);

    now += 30 * 60 * 1000;
    await client.read("/accounts/account_balance");
    expect(api.callsTo("POST /user/login")).toHaveLength(2);
  });

  it("logins simultâneos viram um só", async () => {
    const api = paglogFakeApi();
    const client = api.client();
    await Promise.all([client.read("/statement"), client.read("/accounts/account_balance")]);
    expect(api.callsTo("POST /user/login")).toHaveLength(1);
  });

  it("leitura com sessão vencida refaz o login uma vez; escrita nunca repete", async () => {
    const api = paglogFakeApi();
    const client = api.client();
    let first = true;
    api.overrides.set("GET /accounts/account_balance", () => {
      if (!first) return envelope({ value: 1 });
      first = false;
      return refusal(401, "Expired");
    });
    await expect(client.read("/accounts/account_balance")).resolves.toEqual({ value: 1 });
    expect(api.callsTo("POST /user/login")).toHaveLength(2);

    api.overrides.set("POST /transfer/pix", () => refusal(401, "Expired"));
    await expect(client.write("/transfer/pix", {})).resolves.toMatchObject({ kind: "rejected" });
    expect(api.callsTo("POST /transfer/pix")).toHaveLength(1);
  });

  it("classifica timeout, conexão perdida, HTML e 5xx como incerteza", async () => {
    const api = paglogFakeApi();
    await api.client().authenticate();
    const hanging = new PaglogClient({
      baseUrl: FAKE_BASE_URL,
      credentials: async () => ({ email: FAKE_EMAIL, password: FAKE_PASSWORD }),
      timeoutMs: 1,
      fetcher: (input, init) =>
        String(input).endsWith("/user/login")
          ? Promise.resolve(envelope({ token: FAKE_TOKEN }))
          : new Promise((_, reject) =>
              init?.signal?.addEventListener("abort", () => reject(new Error("abort"))),
            ),
    });
    await expect(hanging.write("/transfer/pix", {})).resolves.toEqual({
      kind: "uncertain",
      reason: "TIMEOUT",
    });

    const client = api.client();
    api.overrides.set("POST /a", timeoutError);
    api.overrides.set("POST /b", () => new Response("<html>502</html>", { status: 502 }));
    api.overrides.set("POST /c", () => refusal(500, "falha interna"));
    await expect(client.write("/a", {})).resolves.toEqual({
      kind: "uncertain",
      reason: "CONNECTION_LOST",
    });
    for (const path of ["/b", "/c"]) {
      await expect(client.write(path, {})).resolves.toEqual({
        kind: "uncertain",
        reason: "UNREADABLE_RESPONSE",
      });
    }
  });

  it("recusa redirect para não reenviar o POST nem a chave", async () => {
    const fetcher = vi.fn<typeof fetch>(async () => envelope({ token: FAKE_TOKEN }));
    const client = new PaglogClient({
      baseUrl: `${FAKE_BASE_URL}/`,
      credentials: async () => ({ email: FAKE_EMAIL, password: FAKE_PASSWORD }),
      fetcher,
    });
    await client.authenticate();
    expect(fetcher.mock.calls[0][0]).toBe(`${FAKE_BASE_URL}/user/login`);
    expect(fetcher.mock.calls[0][1]?.redirect).toBe("error");
  });

  it("erro de login não carrega senha nem e-mail", async () => {
    const api = paglogFakeApi();
    api.overrides.set("POST /user/login", () => refusal(400, `Senha ${FAKE_PASSWORD} inválida`));
    const error = await api
      .client()
      .read("/statement")
      .catch((reason: unknown) => reason);
    expect(error).toBeInstanceOf(PaglogRejectedError);
    expect(JSON.stringify({ ...(error as object), m: (error as Error).message })).not.toContain(
      FAKE_PASSWORD,
    );
  });

  it("mensagem do provedor sai sem dado sensível", () => {
    const cpf = ["123", "456", "789", "01"].join("");
    const jwt = ["eyJhbGci", "eyJpZCI6", "assinatura"].join(".");
    const evp = "123e4567-e89b-42d3-a456-426614174000";
    const message = redactProviderMessage(`Chave ${FAKE_EMAIL} ${cpf} ${jwt} ${evp} recusada`);
    for (const secret of [FAKE_EMAIL, cpf, jwt, evp]) expect(message).not.toContain(secret);
    expect(message).toContain("recusada");
  });

  it("referência é estável, curta e não expõe a chave", async () => {
    const reference = await paglogReference("chave-interna-da-eva");
    expect(reference).toBe(await paglogReference("chave-interna-da-eva"));
    expect(reference).not.toBe(await paglogReference("outra-chave"));
    expect(reference).not.toContain("chave");
    expect(reference.length).toBeLessThanOrEqual(31);
  });
});

describe("Paglog bancário: capacidades", () => {
  it("declara só o que a doc prova", () => {
    expect([...banking().provider.capabilities].sort()).toEqual([
      "BALANCE",
      "INTERNAL_TRANSFER",
      "OPERATION_LOOKUP",
      "PIX_OUT",
      "STATEMENT",
    ]);
  });

  it("o que falta é recusado antes de qualquer chamada", async () => {
    const { api, provider } = banking();
    await expect(provider.getAccount(OWN_WALLET)).rejects.toBeInstanceOf(BankingCapabilityError);
    await expect(
      provider.split({
        idempotencyKey: "s",
        sourceAccountId: OWN_WALLET,
        amountCents: 1n,
        metadata: {},
        allocations: [{ destinationAccountId: "x", amountCents: 1n }],
      }),
    ).rejects.toBeInstanceOf(BankingCapabilityError);
    await expect(
      provider.openAccount({
        idempotencyKey: "o",
        kycDocuments: [],
        metadata: {},
        holder: {
          kind: "PF",
          fullName: "Titular",
          taxIdToken: "tok",
          birthDate: "2000-01-01",
          address: {
            street: "Rua",
            number: "1",
            district: "Centro",
            city: "Cidade",
            state: "RS",
            postalCode: "90000000",
          },
        },
      }),
    ).rejects.toBeInstanceOf(BankingCapabilityError);
    expect(api.calls).toHaveLength(0);
  });

  it("carteira de terceiro é bloqueada sem chamada: saldo, extrato e saída", async () => {
    const { api, provider } = banking();
    const other = "carteira-do-vendedor";
    await expect(provider.getBalance(other)).rejects.toBeInstanceOf(PaglogBlockedError);
    await expect(
      provider.getStatement({ externalAccountId: other, from: "2026-11-01", to: "2026-11-05" }),
    ).rejects.toBeInstanceOf(PaglogBlockedError);
    await expect(provider.pixOut(pixInput({ sourceAccountId: other }))).rejects.toBeInstanceOf(
      PaglogBlockedError,
    );
    await expect(
      provider.internalTransfer(transferInput({ sourceAccountId: other })),
    ).rejects.toBeInstanceOf(PaglogBlockedError);
    expect(api.calls).toHaveLength(0);
  });
});

describe("Paglog bancário: leitura", () => {
  it("saldo em centavos exatos", async () => {
    const balance = await banking().provider.getBalance(OWN_WALLET);
    expect(balance).toMatchObject({
      externalAccountId: OWN_WALLET,
      currency: "BRL",
      availableCents: 558n,
      blockedCents: 0n,
    });
  });

  it("extrato traduz crédito de invoice e débito de transferência", async () => {
    const { api, provider } = banking();
    api.statement.push(
      {
        datetime: "2024-06-26T04:35:47.698237",
        value: 100,
        description: "Pix Express",
        type: "PIX_EXPRESS",
        operation_type: "CREDIT",
        status: "PAID",
        invoice_id: "invoice-a",
      },
      {
        datetime: "2024-06-26T07:37:23",
        value: 3.4,
        description: "Taxas",
        type: "PIX_OUT_DISCOUNTED",
        operation_type: "DEBIT",
        status: "CREATED",
        from_wallet: OWN_WALLET,
        to_wallet: FAKE_EMAIL,
        transfer_id: "transfer-a",
      },
    );
    const page = await provider.getStatement({
      externalAccountId: OWN_WALLET,
      from: "2024-06-01T00:00:00Z",
      to: "2024-06-30",
    });
    expect(api.callsTo("GET /statement")[0].query.get("after")).toBe("2024-06-01");
    expect(api.callsTo("GET /statement")[0].query.get("before")).toBe("2024-06-30");
    expect(page.nextCursor).toBeUndefined();
    expect(page.items).toEqual([
      {
        externalId: "invoice-a",
        occurredAt: "2024-06-26T04:35:47.698237",
        direction: "CREDIT",
        amountCents: 10_000n,
        description: "Pix Express",
      },
      {
        externalId: "transfer-a",
        occurredAt: "2024-06-26T07:37:23",
        direction: "DEBIT",
        amountCents: 340n,
        description: "Taxas",
      },
    ]);
    expect(
      JSON.stringify(page.items, (_, v) => (typeof v === "bigint" ? `${v}` : v)),
    ).not.toContain(FAKE_EMAIL);
  });

  it("cursor e lançamento fora do formato não passam em silêncio", async () => {
    const { api, provider } = banking();
    await expect(
      provider.getStatement({
        externalAccountId: OWN_WALLET,
        from: "2026-11-01",
        to: "2026-11-05",
        cursor: "c",
      }),
    ).rejects.toBeInstanceOf(BankingInvalidRequestError);
    api.overrides.set("GET /statement", () => envelope({ statement: [{ value: 1 }] }));
    await expect(
      provider.getStatement({
        externalAccountId: OWN_WALLET,
        from: "2026-11-01",
        to: "2026-11-05",
      }),
    ).rejects.toBeInstanceOf(PaglogResponseError);
  });

  it("leitura sem resposta firme é erro de indisponível, repetível", async () => {
    const { api, provider } = banking();
    api.overrides.set("GET /accounts/account_balance", timeoutError);
    const error = await provider.getBalance(OWN_WALLET).catch((reason: unknown) => reason);
    expect(error).toBeInstanceOf(BankingUnavailableError);
    expect((error as BankingUnavailableError).retryable).toBe(true);
  });
});

describe("Paglog bancário: movimentos", () => {
  it("Pix Out manda valor em reais e a referência no início do description", async () => {
    const { api, provider } = banking();
    const movement = await provider.pixOut(pixInput());
    const reference = await paglogReference("saque-1");
    expect(api.callsTo("POST /transfer/pix")[0].body).toEqual({
      value: 1.58,
      pix_address_key: PIX_KEY,
      description: `${reference} Saque do vendedor`,
    });
    expect(movement).toMatchObject({
      status: "PROCESSING",
      kind: "PIX_OUT",
      externalId: "pix-1",
      amountCents: 158n,
      idempotencyKey: "saque-1",
    });
  });

  it("raw do movimento não guarda a chave Pix", async () => {
    const movement = await banking().provider.pixOut(pixInput());
    expect(JSON.stringify(movement.raw)).not.toContain(PIX_KEY);
    expect(JSON.stringify(movement.raw)).not.toContain("Saque");
  });

  it("transferência interna usa o formato documentado, com duedate de Brasília", async () => {
    const { api, provider } = banking();
    const movement = await provider.internalTransfer(transferInput());
    const reference = await paglogReference("repasse-1");
    expect(api.callsTo("POST /transfer/")[0].body).toEqual({
      value: 150,
      wallet_id: "carteira-filha",
      description: reference,
      duedate: "2026-11-05",
    });
    // A doc não prova que a data de hoje é imediata: só o extrato confirma a conclusão.
    expect(movement).toMatchObject({ status: "PROCESSING", externalId: "transfer-1" });
  });

  it("recusa firme vira REJECTED sem motivo inventado", async () => {
    const { api, provider } = banking();
    api.overrides.set("POST /transfer/pix", () =>
      refusal(400, "Operation not allowed for this user"),
    );
    await expect(provider.pixOut(pixInput())).resolves.toMatchObject({
      status: "REJECTED",
      rejectionReason: "PROVIDER_REJECTED",
      raw: { code: 400, message: "Operation not allowed for this user" },
    });
  });

  it.each([
    ["timeout", timeoutError, "CONNECTION_LOST"],
    ["HTML", () => new Response("<html>", { status: 200 }), "UNREADABLE_RESPONSE"],
    ["500", () => refusal(500, "x"), "UNREADABLE_RESPONSE"],
    ["sucesso sem id", () => envelope({ message: "Pix realizado" }), "UNREADABLE_RESPONSE"],
    [
      "valor divergente",
      () => envelope({ pix_details: { transfer_id: "t", value: 9.99 } }),
      "UNREADABLE_RESPONSE",
    ],
  ])("%s volta UNKNOWN, com um único envio", async (_, handler, reason) => {
    const { api, provider } = banking();
    api.overrides.set("POST /transfer/pix", handler);
    await expect(provider.pixOut(pixInput())).resolves.toMatchObject({
      status: "UNKNOWN",
      uncertainReason: reason,
      amountCents: 158n,
    });
    expect(api.callsTo("POST /transfer/pix")).toHaveLength(1);
  });

  it("login que falha lança erro, sem gastar a chave", async () => {
    const { api, journal, provider } = banking();
    api.overrides.set("POST /user/login", timeoutError);
    await expect(provider.pixOut(pixInput())).rejects.toBeInstanceOf(BankingUnavailableError);
    expect(journal.entries.size).toBe(0);
    expect(api.callsTo("POST /transfer/pix")).toHaveLength(0);
  });

  it("mesma chave devolve o resultado guardado, sem mover de novo", async () => {
    const { api, provider } = banking();
    const first = await provider.pixOut(pixInput());
    await expect(provider.pixOut(pixInput())).resolves.toEqual(first);
    expect(api.callsTo("POST /transfer/pix")).toHaveLength(1);
  });

  it("REJECTED guardado é definitivo para a chave", async () => {
    const { api, provider } = banking();
    api.overrides.set("POST /transfer/pix", () => refusal(400, "Sem saldo"));
    await provider.pixOut(pixInput());
    api.overrides.delete("POST /transfer/pix");
    await expect(provider.pixOut(pixInput())).resolves.toMatchObject({ status: "REJECTED" });
    expect(api.callsTo("POST /transfer/pix")).toHaveLength(1);
  });

  it("mesma chave com pedido diferente é conflito, sem envio", async () => {
    const { api, provider } = banking();
    await provider.pixOut(pixInput());
    await expect(provider.pixOut(pixInput({ amountCents: 159n }))).rejects.toBeInstanceOf(
      BankingIdempotencyConflictError,
    );
    await expect(
      provider.pixOut(pixInput({ destination: { keyType: "EMAIL", keyToken: "outro-destino" } })),
    ).rejects.toBeInstanceOf(BankingIdempotencyConflictError);
    expect(api.callsTo("POST /transfer/pix")).toHaveLength(1);
  });

  it("repetir depois de UNKNOWN nunca reenvia: extrato sem o lançamento segue UNKNOWN", async () => {
    const { api, provider } = banking();
    api.overrides.set("POST /transfer/pix", timeoutError);
    await provider.pixOut(pixInput());
    api.overrides.delete("POST /transfer/pix");

    await expect(provider.pixOut(pixInput())).resolves.toMatchObject({ status: "UNKNOWN" });
    expect(api.callsTo("POST /transfer/pix")).toHaveLength(1);
    expect(api.callsTo("GET /statement")).toHaveLength(1);
  });

  it("repetir depois de UNKNOWN acha no extrato e guarda o resultado", async () => {
    const { api, provider } = banking();
    const reference = await paglogReference("saque-1");
    api.overrides.set("POST /transfer/pix", async () => {
      api.statement.push({
        datetime: "2026-11-05T12:00:00",
        value: 1.58,
        description: `${reference} Saque do vendedor`,
        type: "PIX_OUT",
        operation_type: "DEBIT",
        status: "PAID",
        from_wallet: OWN_WALLET,
        to_wallet: FAKE_EMAIL,
        transfer_id: "pix-perdido",
      });
      return await timeoutError();
    });
    await provider.pixOut(pixInput());

    await expect(provider.pixOut(pixInput())).resolves.toMatchObject({
      status: "COMPLETED",
      externalId: "pix-perdido",
    });
    await provider.pixOut(pixInput());
    expect(api.callsTo("POST /transfer/pix")).toHaveLength(1);
    expect(api.callsTo("GET /statement")).toHaveLength(1);
  });

  it("falha ao gravar o resultado não esconde que o dinheiro andou", async () => {
    const { journal, provider } = banking();
    journal.settle = () => Promise.reject(new Error("banco fora"));
    await expect(provider.pixOut(pixInput())).resolves.toMatchObject({ status: "PROCESSING" });
  });

  it("titular informado: compara chave CPF, recusa outro e bloqueia o que não dá para validar", async () => {
    const { api, provider } = banking();
    const cpf = "12345678901";
    const destination = (keyType: "CPF" | "EMAIL", holderTaxIdToken: string) => ({
      keyType,
      keyToken: cpf,
      holderTaxIdToken,
    });
    await expect(
      provider.pixOut(pixInput({ destination: destination("CPF", "123.456.789-01") })),
    ).resolves.toMatchObject({ status: "PROCESSING" });
    await expect(
      provider.pixOut(
        pixInput({ idempotencyKey: "k2", destination: destination("CPF", "98765432100") }),
      ),
    ).rejects.toBeInstanceOf(BankingInvalidRequestError);
    await expect(
      provider.pixOut(pixInput({ idempotencyKey: "k3", destination: destination("EMAIL", cpf) })),
    ).rejects.toBeInstanceOf(PaglogBlockedError);
    expect(api.callsTo("POST /transfer/pix")).toHaveLength(1);
  });
});

describe("Paglog bancário: lookupOperation", () => {
  it("acha pela referência no description, traduzindo o status da doc", async () => {
    const { provider } = banking();
    await provider.pixOut(pixInput());
    await expect(provider.lookupOperation("saque-1")).resolves.toMatchObject({
      state: "FOUND",
      movement: {
        status: "PROCESSING",
        kind: "PIX_OUT",
        externalId: "pix-1",
        sourceAccountId: OWN_WALLET,
        amountCents: 158n,
      },
    });
  });

  it("transferência paga no extrato fica COMPLETED; raw não leva destino nem descrição", async () => {
    const { provider } = banking();
    await provider.internalTransfer(transferInput());
    const lookup = await provider.lookupOperation("repasse-1");
    expect(lookup).toMatchObject({
      state: "FOUND",
      movement: { status: "COMPLETED", kind: "INTERNAL_TRANSFER", amountCents: 15_000n },
    });
    expect(JSON.stringify(lookup.state === "FOUND" && lookup.movement.raw)).not.toContain(
      "carteira-filha",
    );
  });

  it("consulta a janela em dias de Brasília", async () => {
    const { api, provider } = banking();
    await provider.lookupOperation("qualquer");
    const { query } = api.callsTo("GET /statement")[0];
    expect(query.get("after")).toBe("2026-10-06");
    expect(query.get("before")).toBe("2026-11-06");
  });

  it("NOT_FOUND diz quando olhou e não reenvia nada", async () => {
    const { api, provider } = banking();
    await expect(provider.lookupOperation("nunca-vista")).resolves.toEqual({
      state: "NOT_FOUND",
      checkedAt: new Date(NOW).toISOString(),
    });
    expect(
      api.calls.filter((call) => call.method === "POST" && call.path !== "/user/login"),
    ).toEqual([]);
  });

  it("crédito com a mesma referência não conta como nosso movimento", async () => {
    const { api, provider } = banking();
    api.statement.push({
      datetime: "2026-11-05T12:00:00",
      value: 1,
      description: await paglogReference("k"),
      type: "IMMEDIATE_TRANSFER",
      operation_type: "CREDIT",
      status: "PAID",
      transfer_id: "t",
    });
    await expect(provider.lookupOperation("k")).resolves.toMatchObject({ state: "NOT_FOUND" });
  });

  it("dois lançamentos com a mesma referência param tudo para conferência", async () => {
    const { api, provider } = banking();
    const line = {
      datetime: "2026-11-05T12:00:00",
      value: 1,
      description: await paglogReference("k"),
      type: "PIX_OUT",
      operation_type: "DEBIT",
      status: "PAID",
    };
    api.statement.push({ ...line, transfer_id: "t1" }, { ...line, transfer_id: "t2" });
    await expect(provider.lookupOperation("k")).rejects.toBeInstanceOf(
      PaglogAmbiguousOperationError,
    );
  });

  it("status ou tipo fora da doc não vira resultado firme", async () => {
    const { api, provider } = banking();
    const line = {
      datetime: "2026-11-05T12:00:00",
      value: 1,
      description: await paglogReference("k"),
      operation_type: "DEBIT",
      transfer_id: "t",
    };
    api.statement.push({ ...line, type: "PIX_OUT", status: "FAILED" });
    await expect(provider.lookupOperation("k")).rejects.toBeInstanceOf(PaglogResponseError);
    api.statement[0] = { ...line, type: "NOVO_TIPO", status: "PAID" };
    await expect(provider.lookupOperation("k")).rejects.toBeInstanceOf(PaglogResponseError);
  });

  it("extrato fora do ar lança erro, nunca NOT_FOUND", async () => {
    const { api, provider } = banking();
    api.overrides.set("GET /statement", timeoutError);
    await expect(provider.lookupOperation("k")).rejects.toBeInstanceOf(BankingUnavailableError);
  });
});

describe("Paglog bancário: nada sensível em log", () => {
  it("fluxo completo não escreve no console", async () => {
    const spies = (["log", "info", "warn", "error", "debug"] as const).map((method) =>
      vi.spyOn(console, method).mockImplementation(() => undefined),
    );
    const { api, provider } = banking();
    await provider.pixOut(pixInput());
    api.overrides.set("POST /transfer/pix", timeoutError);
    await provider.pixOut(pixInput({ idempotencyKey: "k2" }));
    await provider.lookupOperation("k2");
    expect(spies.flatMap((spy) => spy.mock.calls)).toEqual([]);
    vi.restoreAllMocks();
  });
});
