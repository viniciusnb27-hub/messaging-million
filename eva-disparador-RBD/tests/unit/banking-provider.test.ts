import { describe, expect, it } from "vitest";
import {
  BANKING_CAPABILITIES,
  BankingCapabilityError,
  BankingIdempotencyConflictError,
  BankingInvalidRequestError,
  BankingUnavailableError,
  isBankingMovementSettled,
  supportsBankingCapability,
  type BankingAddress,
  type BankingCapability,
  type BankingCompanyHolder,
  type BankingPersonHolder,
  type InternalTransferInput,
  type OpenBankingAccountInput,
  type PixOutInput,
} from "../../supabase/functions/_shared/payments/banking-provider.ts";
import { FakeBankingProvider } from "../../supabase/functions/_shared/payments/fake-banking-provider.ts";

const ADDRESS: BankingAddress = {
  street: "Rua Teste",
  number: "1",
  district: "Centro",
  city: "Curitiba",
  state: "PR",
  postalCode: "80000000",
};

const PF: BankingPersonHolder = {
  kind: "PF",
  fullName: "Vendedora Teste",
  taxIdToken: "tok_cpf",
  birthDate: "1990-01-01",
  address: ADDRESS,
};

const PJ: BankingCompanyHolder = {
  kind: "PJ",
  legalName: "Empresa Teste LTDA",
  taxIdToken: "tok_cnpj",
  address: ADDRESS,
  representatives: [{ fullName: "Socia Teste", taxIdToken: "tok_socia", birthDate: "1980-01-01" }],
};

const opening = (over: Partial<OpenBankingAccountInput> = {}): OpenBankingAccountInput => ({
  idempotencyKey: "abertura-1",
  holder: PF,
  kycDocuments: [{ documentType: "identidade", storageRef: "kyc/doc-1" }],
  metadata: {},
  ...over,
});

const everythingExcept = (...missing: BankingCapability[]) =>
  BANKING_CAPABILITIES.filter((capability) => !missing.includes(capability));

function setup(balanceCents = 10_000n) {
  const bank = new FakeBankingProvider();
  const yatta = bank.seedAccount({ balanceCents });
  const seller = bank.seedAccount();
  const transfer = (over: Partial<InternalTransferInput> = {}): InternalTransferInput => ({
    idempotencyKey: "comissao-1",
    sourceAccountId: yatta,
    destinationAccountId: seller,
    amountCents: 2_500n,
    metadata: { settlementId: "s-1" },
    ...over,
  });
  const pix = (over: Partial<PixOutInput> = {}): PixOutInput => ({
    idempotencyKey: "folha-1",
    sourceAccountId: yatta,
    amountCents: 2_500n,
    destination: { keyType: "EVP", keyToken: "tok_chave" },
    metadata: {},
    ...over,
  });
  const available = async (accountId: string) => (await bank.getBalance(accountId)).availableCents;
  const statementOf = async (accountId: string) =>
    (
      await bank.getStatement({
        externalAccountId: accountId,
        from: "2000-01-01T00:00:00.000Z",
        to: "2100-01-01T00:00:00.000Z",
      })
    ).items;
  return { bank, yatta, seller, transfer, pix, available, statementOf };
}

describe("capacidades por provedor", () => {
  it("recusa o que o provedor não declarou, sem mover dinheiro", async () => {
    const bank = new FakeBankingProvider({ capabilities: everythingExcept("PIX_OUT", "SPLIT") });
    const source = bank.seedAccount({ balanceCents: 1_000n });

    expect(supportsBankingCapability(bank, "PIX_OUT")).toBe(false);
    expect(supportsBankingCapability(bank, "INTERNAL_TRANSFER")).toBe(true);
    await expect(
      bank.pixOut({
        idempotencyKey: "k",
        sourceAccountId: source,
        amountCents: 100n,
        destination: { keyType: "EVP", keyToken: "tok" },
        metadata: {},
      }),
    ).rejects.toBeInstanceOf(BankingCapabilityError);
    expect((await bank.getBalance(source)).availableCents).toBe(1_000n);
  });

  it("separa abertura PF de abertura PJ", async () => {
    const bank = new FakeBankingProvider({ capabilities: everythingExcept("OPEN_ACCOUNT_PJ") });

    await expect(bank.openAccount(opening())).resolves.toMatchObject({ holderKind: "PF" });
    await expect(
      bank.openAccount(opening({ idempotencyKey: "abertura-2", holder: PJ })),
    ).rejects.toBeInstanceOf(BankingCapabilityError);
  });
});

describe("abertura de conta com KYC", () => {
  it("abre PF e PJ em análise e mostra a aprovação na consulta de status", async () => {
    const bank = new FakeBankingProvider();
    const pf = await bank.openAccount(opening());
    const pj = await bank.openAccount(opening({ idempotencyKey: "abertura-2", holder: PJ }));

    expect(pf).toMatchObject({ holderKind: "PF", status: "PENDING_KYC" });
    expect(pj).toMatchObject({ holderKind: "PJ", status: "PENDING_KYC" });

    bank.setAccountStatus(pf.externalAccountId, "ACTIVE");
    await expect(bank.getAccount(pf.externalAccountId)).resolves.toMatchObject({
      status: "ACTIVE",
    });
  });

  it("repetir a abertura com a mesma chave não abre outra conta", async () => {
    const bank = new FakeBankingProvider();
    const first = await bank.openAccount(opening());
    const second = await bank.openAccount(opening());

    expect(second.externalAccountId).toBe(first.externalAccountId);
    await expect(
      bank.openAccount(opening({ holder: { ...PF, fullName: "Outra Pessoa" } })),
    ).rejects.toBeInstanceOf(BankingIdempotencyConflictError);
  });

  it("recusa PJ sem representante", async () => {
    const bank = new FakeBankingProvider();

    await expect(
      bank.openAccount(opening({ holder: { ...PJ, representatives: [] } })),
    ).rejects.toBeInstanceOf(BankingInvalidRequestError);
  });

  it("conta em KYC não movimenta", async () => {
    const { bank, yatta, transfer, available } = setup();
    const pending = await bank.openAccount(opening());

    const result = await bank.internalTransfer(
      transfer({ destinationAccountId: pending.externalAccountId }),
    );

    expect(result).toMatchObject({ status: "REJECTED", rejectionReason: "ACCOUNT_NOT_ACTIVE" });
    expect(await available(yatta)).toBe(10_000n);
  });
});

describe("validação do movimento", () => {
  it.each([
    ["zero", 0n],
    ["negativo", -1n],
    ["number em vez de bigint", 100 as unknown as bigint],
  ])("recusa valor %s", async (_name, amountCents) => {
    const { bank, transfer } = setup();

    await expect(bank.internalTransfer(transfer({ amountCents }))).rejects.toBeInstanceOf(
      BankingInvalidRequestError,
    );
  });

  it("exige chave de idempotência", async () => {
    const { bank, transfer } = setup();

    await expect(bank.internalTransfer(transfer({ idempotencyKey: "  " }))).rejects.toBeInstanceOf(
      BankingInvalidRequestError,
    );
  });

  it("recusa transferência para a própria conta", async () => {
    const { bank, yatta, transfer } = setup();

    await expect(
      bank.internalTransfer(transfer({ destinationAccountId: yatta })),
    ).rejects.toBeInstanceOf(BankingInvalidRequestError);
  });

  it("recusa split cuja soma difere do total, com destino repetido ou de volta à origem", async () => {
    const { bank, yatta, seller } = setup();
    const base = { idempotencyKey: "split-1", sourceAccountId: yatta, metadata: {} };
    const allocation = (destinationAccountId: string, amountCents: bigint) => ({
      destinationAccountId,
      amountCents,
    });

    await expect(
      bank.split({ ...base, amountCents: 100n, allocations: [allocation(seller, 99n)] }),
    ).rejects.toBeInstanceOf(BankingInvalidRequestError);
    await expect(
      bank.split({
        ...base,
        amountCents: 100n,
        allocations: [allocation(seller, 50n), allocation(seller, 50n)],
      }),
    ).rejects.toBeInstanceOf(BankingInvalidRequestError);
    await expect(
      bank.split({ ...base, amountCents: 100n, allocations: [allocation(yatta, 100n)] }),
    ).rejects.toBeInstanceOf(BankingInvalidRequestError);
    await expect(
      bank.split({ ...base, amountCents: 100n, allocations: [] }),
    ).rejects.toBeInstanceOf(BankingInvalidRequestError);
  });
});

describe("idempotência", () => {
  it("repetir a transferência devolve o mesmo resultado e debita uma vez só", async () => {
    const { bank, yatta, seller, transfer, available, statementOf } = setup();

    const first = await bank.internalTransfer(transfer());
    const second = await bank.internalTransfer(transfer());

    expect(first.status).toBe("COMPLETED");
    expect(second).toEqual(first);
    expect(await available(yatta)).toBe(7_500n);
    expect(await available(seller)).toBe(2_500n);
    expect(await statementOf(yatta)).toHaveLength(1);
    expect(await statementOf(seller)).toHaveLength(1);
  });

  it("chamadas simultâneas com a mesma chave debitam uma vez só", async () => {
    const { bank, yatta, transfer, available } = setup();

    const results = await Promise.all([
      bank.internalTransfer(transfer()),
      bank.internalTransfer(transfer()),
      bank.internalTransfer(transfer()),
    ]);

    expect(new Set(results.map((item) => item.status))).toEqual(new Set(["COMPLETED"]));
    expect(await available(yatta)).toBe(7_500n);
  });

  it("mesma chave com outro valor é conflito e não move nada", async () => {
    const { bank, yatta, transfer, available } = setup();
    await bank.internalTransfer(transfer());

    await expect(bank.internalTransfer(transfer({ amountCents: 2_501n }))).rejects.toBeInstanceOf(
      BankingIdempotencyConflictError,
    );
    expect(await available(yatta)).toBe(7_500n);
  });

  it("a chave vale entre tipos de movimento", async () => {
    const { bank, yatta, transfer, pix, available } = setup();
    await bank.internalTransfer(transfer());

    await expect(
      bank.pixOut(pix({ idempotencyKey: transfer().idempotencyKey })),
    ).rejects.toBeInstanceOf(BankingIdempotencyConflictError);
    expect(await available(yatta)).toBe(7_500n);
  });

  it("repete Pix e split sem mover duas vezes", async () => {
    const { bank, yatta, seller, pix, available } = setup();
    const other = bank.seedAccount();
    const split = {
      idempotencyKey: "split-1",
      sourceAccountId: yatta,
      amountCents: 1_000n,
      allocations: [
        { destinationAccountId: seller, amountCents: 700n },
        { destinationAccountId: other, amountCents: 300n },
      ],
      metadata: {},
    };

    await bank.pixOut(pix());
    await bank.pixOut(pix());
    await bank.split(split);
    await bank.split(split);

    expect(await available(yatta)).toBe(6_500n);
    expect(await available(seller)).toBe(700n);
    expect(await available(other)).toBe(300n);
  });
});

describe("saldo insuficiente", () => {
  it("rejeita sem tocar em saldo nem extrato", async () => {
    const { bank, yatta, seller, transfer, available, statementOf } = setup(1_000n);

    const result = await bank.internalTransfer(transfer());

    expect(result).toMatchObject({ status: "REJECTED", rejectionReason: "INSUFFICIENT_FUNDS" });
    expect(await available(yatta)).toBe(1_000n);
    expect(await available(seller)).toBe(0n);
    expect(await statementOf(yatta)).toHaveLength(0);
  });

  it("aceita gastar exatamente o saldo", async () => {
    const { bank, yatta, transfer, available } = setup(2_500n);

    await expect(bank.internalTransfer(transfer())).resolves.toMatchObject({
      status: "COMPLETED",
    });
    expect(await available(yatta)).toBe(0n);
  });

  it("a rejeição é definitiva para a chave: depois do depósito só uma chave nova move", async () => {
    const { bank, yatta, transfer, available } = setup(1_000n);
    await bank.internalTransfer(transfer());
    bank.deposit(yatta, 5_000n);

    await expect(bank.internalTransfer(transfer())).resolves.toMatchObject({
      status: "REJECTED",
    });
    expect(await available(yatta)).toBe(6_000n);

    await expect(
      bank.internalTransfer(transfer({ idempotencyKey: "comissao-1-b" })),
    ).resolves.toMatchObject({ status: "COMPLETED" });
    expect(await available(yatta)).toBe(3_500n);
  });

  it("split sem saldo não credita ninguém", async () => {
    const { bank, yatta, seller, available } = setup(100n);

    const result = await bank.split({
      idempotencyKey: "split-1",
      sourceAccountId: yatta,
      amountCents: 200n,
      allocations: [{ destinationAccountId: seller, amountCents: 200n }],
      metadata: {},
    });

    expect(result).toMatchObject({ status: "REJECTED", rejectionReason: "INSUFFICIENT_FUNDS" });
    expect(await available(seller)).toBe(0n);
  });

  it("split com um destino inexistente não credita os outros", async () => {
    const { bank, yatta, seller, available } = setup();

    const result = await bank.split({
      idempotencyKey: "split-1",
      sourceAccountId: yatta,
      amountCents: 200n,
      allocations: [
        { destinationAccountId: seller, amountCents: 100n },
        { destinationAccountId: "conta-que-nao-existe", amountCents: 100n },
      ],
      metadata: {},
    });

    expect(result).toMatchObject({ status: "REJECTED", rejectionReason: "DESTINATION_NOT_FOUND" });
    expect(await available(seller)).toBe(0n);
    expect(await available(yatta)).toBe(10_000n);
  });
});

describe("resultado incerto", () => {
  it("timeout depois de executar: volta UNKNOWN, a consulta acha e repetir não debita de novo", async () => {
    const { bank, yatta, seller, transfer, available } = setup();
    bank.simulateTimeout("AFTER_APPLY");

    const uncertain = await bank.internalTransfer(transfer());

    expect(uncertain).toMatchObject({ status: "UNKNOWN", uncertainReason: "TIMEOUT" });
    expect(uncertain).not.toHaveProperty("externalId");
    expect(await available(yatta)).toBe(7_500n);

    const lookup = await bank.lookupOperation("comissao-1");
    expect(lookup).toMatchObject({ state: "FOUND", movement: { status: "COMPLETED" } });

    await expect(bank.internalTransfer(transfer())).resolves.toMatchObject({
      status: "COMPLETED",
    });
    expect(await available(yatta)).toBe(7_500n);
    expect(await available(seller)).toBe(2_500n);
  });

  it("timeout antes de executar: a consulta não acha e repetir a mesma chave executa uma vez", async () => {
    const { bank, yatta, transfer, available } = setup();
    bank.simulateTimeout("BEFORE_APPLY");

    await expect(bank.internalTransfer(transfer())).resolves.toMatchObject({ status: "UNKNOWN" });
    expect(await available(yatta)).toBe(10_000n);
    await expect(bank.lookupOperation("comissao-1")).resolves.toMatchObject({
      state: "NOT_FOUND",
    });

    await expect(bank.internalTransfer(transfer())).resolves.toMatchObject({
      status: "COMPLETED",
    });
    await bank.internalTransfer(transfer());
    expect(await available(yatta)).toBe(7_500n);
  });

  it("timeout em movimento que o banco recusou resolve para REJECTED", async () => {
    const { bank, transfer } = setup(100n);
    bank.simulateTimeout("AFTER_APPLY");

    await expect(bank.internalTransfer(transfer())).resolves.toMatchObject({ status: "UNKNOWN" });
    await expect(bank.lookupOperation("comissao-1")).resolves.toMatchObject({
      state: "FOUND",
      movement: { status: "REJECTED", rejectionReason: "INSUFFICIENT_FUNDS" },
    });
  });

  it("Pix sem resposta segue a mesma regra", async () => {
    const { bank, yatta, pix, available } = setup();
    bank.simulateTimeout("AFTER_APPLY");

    await expect(bank.pixOut(pix())).resolves.toMatchObject({ status: "UNKNOWN", kind: "PIX_OUT" });
    await expect(bank.pixOut(pix())).resolves.toMatchObject({ status: "COMPLETED" });
    expect(await available(yatta)).toBe(7_500n);
  });

  it("consulta com o provedor fora do ar lança erro repetível, nunca NOT_FOUND", async () => {
    const { bank, transfer } = setup();
    bank.simulateTimeout("AFTER_APPLY");
    await bank.internalTransfer(transfer());
    bank.simulateLookupDown();

    const failure = await bank.lookupOperation("comissao-1").catch((error: unknown) => error);

    expect(failure).toBeInstanceOf(BankingUnavailableError);
    expect((failure as BankingUnavailableError).retryable).toBe(true);
    await expect(bank.lookupOperation("comissao-1")).resolves.toMatchObject({ state: "FOUND" });
  });

  it("provedor sem consulta declara isso e a chamada falha sem inventar resposta", async () => {
    const bank = new FakeBankingProvider({ capabilities: everythingExcept("OPERATION_LOOKUP") });

    await expect(bank.lookupOperation("qualquer")).rejects.toBeInstanceOf(BankingCapabilityError);
  });

  it("UNKNOWN e PROCESSING não contam como encerrados", () => {
    expect(isBankingMovementSettled("UNKNOWN")).toBe(false);
    expect(isBankingMovementSettled("PROCESSING")).toBe(false);
    expect(isBankingMovementSettled("COMPLETED")).toBe(true);
    expect(isBankingMovementSettled("REJECTED")).toBe(true);
    expect(isBankingMovementSettled("REVERSED")).toBe(true);
  });
});
