import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { createBankMovementJournal } from "../../supabase/functions/_shared/payments/bank-movement-journal.ts";
import {
  decideMovement,
  runBankPayoutWorker,
} from "../../supabase/functions/_shared/payments/bank-payout-worker.ts";
import {
  PaglogConfigError,
  paglogReference,
} from "../../supabase/functions/_shared/payments/paglog-client.ts";
import { openPaglogConnection } from "../../supabase/functions/_shared/payments/paglog-connection.ts";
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

const NOW = Date.UTC(2026, 10, 6, 12, 0, 0);
const HOUR = 60 * 60 * 1000;
const EMPRESA = "empresa-1";
const SOURCE_ACCOUNT = "conta-origem";
const SELLER_WALLET = "carteira-vendedor";
const SECRET_NAME = ["eva_gateway", "paglog", "empresa-1"].join("/");

interface FakeOrder {
  id: string;
  status: string;
  key: string;
  amount: string;
  startedAt?: string;
  providerPayoutId?: string | null;
  providerStatus?: string | null;
  failureCode?: string | null;
  failureReason?: string | null;
}

type Result = { data: unknown; error: unknown };

/** Banco simulado: só o contrato das RPCs, com as regras que o worker precisa respeitar. */
function fakeDatabase(orders: FakeOrder[]) {
  const calls: { name: string; parameters: Record<string, unknown> }[] = [];
  const journal = new Map<string, { fingerprint: string; movement?: Record<string, unknown> }>();
  const failing = new Set<string>();
  const state = {
    secret: JSON.stringify({ email: FAKE_EMAIL, password: FAKE_PASSWORD }) as string,
    accountRef: OWN_WALLET,
    sourceWallet: OWN_WALLET,
    bridgeOpen: 0,
    overdueMarked: 0,
  };

  const open = (order: FakeOrder) => ({
    payoutId: order.id,
    idempotencyKey: order.key,
    amountCents: order.amount,
    providerPayoutId: order.providerPayoutId ?? null,
    processingStartedAt: order.startedAt,
  });

  const handlers: Record<string, (p: Record<string, unknown>) => unknown> = {
    eva_bank_bridge_retry: () => ({ tried: 1, open: state.bridgeOpen }),
    eva_bank_payout_expire_overdue: () => ({ marked: state.overdueMarked }),
    eva_bank_payout_scopes: (p) =>
      p.p_provider === "paglog"
        ? [
            {
              empresaId: EMPRESA,
              environment: "sandbox",
              sourceAccountId: SOURCE_ACCOUNT,
              sourceWalletId: state.sourceWallet,
            },
          ]
        : [],
    eva_bank_connection_resolve: () => ({
      billingAccountId: "cobranca-1",
      accountRef: state.accountRef,
      credentialSecretName: SECRET_NAME,
    }),
    eva_billing_account_runtime_secret: () => ({
      gateway: "paglog",
      empresaId: EMPRESA,
      accountRef: state.accountRef,
      environment: "sandbox",
      apiKey: state.secret,
    }),
    eva_bank_payout_reconcile_list: () =>
      orders.filter((order) => order.status === "uncertain" && !order.failureCode).map(open),
    eva_bank_payout_claim: () => {
      const order = orders.find((candidate) => candidate.status === "approved");
      if (!order) return null;
      order.status = "processing";
      order.startedAt = new Date(Date.now()).toISOString();
      return { ...open(order), destinationWalletId: SELLER_WALLET };
    },
    eva_bank_payout_outcome: (p) => {
      const order = orders.find((candidate) => candidate.id === p.p_payout_id);
      if (!order || order.status !== p.p_expected_status || order.failureCode) {
        return { recorded: false, status: order?.status };
      }
      order.status = String(p.p_status);
      order.providerPayoutId = (p.p_provider_payout_id as string | null) ?? order.providerPayoutId;
      order.providerStatus = p.p_provider_status as string | null;
      order.failureCode = p.p_failure_code as string | null;
      order.failureReason = p.p_failure_reason as string | null;
      return { recorded: true, status: order.status };
    },
    eva_bank_movement_claim: (p) => {
      const key = String(p.p_idempotency_key);
      const existing = journal.get(key);
      if (existing) return { state: "EXISTING", ...existing };
      journal.set(key, { fingerprint: String(p.p_fingerprint) });
      return { state: "CLAIMED" };
    },
    eva_bank_movement_settle: (p) => {
      const entry = journal.get(String(p.p_idempotency_key));
      if (!entry) throw new Error("bank_movement_not_claimed");
      entry.movement = p.p_movement as Record<string, unknown>;
      return { settled: true };
    },
  };

  return {
    calls,
    journal,
    failing,
    state,
    callsTo: (name: string) => calls.filter((call) => call.name === name),
    service: {
      rpc: async (name: string, parameters: Record<string, unknown>): Promise<Result> => {
        calls.push({ name, parameters });
        if (failing.has(name)) return { data: null, error: { code: "XX000" } };
        return { data: handlers[name](parameters), error: null };
      },
    },
  };
}

const approved = (id = "ordem-1", amount = "12345"): FakeOrder => ({
  id,
  status: "approved",
  key: `eva-payout:${id}`,
  amount,
});

const uncertain = (overrides: Partial<FakeOrder> = {}): FakeOrder => ({
  id: "ordem-1",
  status: "uncertain",
  key: "eva-payout:ordem-1",
  amount: "12345",
  startedAt: new Date(NOW - HOUR).toISOString(),
  ...overrides,
});

const line = async (key: string, overrides: Record<string, unknown> = {}) => ({
  datetime: "2026-11-06T09:00:00",
  value: 123.45,
  description: await paglogReference(key),
  type: "IMMEDIATE_TRANSFER",
  operation_type: "DEBIT",
  status: "PAID",
  from_wallet: OWN_WALLET,
  transfer_id: "transfer-77",
  ...overrides,
});

describe("worker bancário", () => {
  let api: PaglogFakeApi;
  let errorLog: ReturnType<typeof vi.spyOn>;
  const env: Record<string, string | undefined> = {};

  beforeEach(() => {
    vi.useFakeTimers({ toFake: ["Date"], now: NOW });
    api = paglogFakeApi();
    env.PAGLOG_BASE_URL = FAKE_BASE_URL;
    vi.stubGlobal("Deno", { env: { get: (name: string) => env[name] } });
    vi.stubGlobal("fetch", api.fetcher);
    errorLog = vi.spyOn(console, "error").mockImplementation(() => undefined);
  });

  afterEach(() => {
    vi.useRealTimers();
    vi.unstubAllGlobals();
    vi.restoreAllMocks();
  });

  const logged = () => errorLog.mock.calls.flat().join("\n");

  describe("rotinas do banco", () => {
    const order = (db: ReturnType<typeof fakeDatabase>) => db.calls.map((call) => call.name);

    it("repete a ponte antes das contas e marca o vencido depois delas", async () => {
      const db = fakeDatabase([uncertain()]);
      db.state.bridgeOpen = 2;
      db.state.overdueMarked = 3;

      const receipt = await runBankPayoutWorker(db.service);

      const names = order(db);
      expect(names[0]).toBe("eva_bank_bridge_retry");
      expect(names.at(-1)).toBe("eva_bank_payout_expire_overdue");
      expect(names.indexOf("eva_bank_payout_reconcile_list")).toBeLessThan(names.length - 1);
      expect(receipt).toMatchObject({ bridgeFailuresOpen: 2, overdueMarked: 3 });
    });

    it("senha trocada não impede a marcação por tempo", async () => {
      api.overrides.set("POST /user/login", () => refusal(401, "Unauthorized"));
      const db = fakeDatabase([uncertain()]);

      const receipt = await runBankPayoutWorker(db.service);

      expect(receipt.scopeErrors).toBe(1);
      expect(db.callsTo("eva_bank_payout_expire_overdue")).toHaveLength(1);
    });

    it("sem escopo legível a marcação roda e o erro continua subindo", async () => {
      const db = fakeDatabase([]);
      db.failing.add("eva_bank_payout_scopes");

      await expect(runBankPayoutWorker(db.service)).rejects.toThrow(
        "bank_payout_scopes_unavailable",
      );
      expect(db.callsTo("eva_bank_payout_expire_overdue")).toHaveLength(1);
    });

    it("falha da rotina vira log e não para o pagamento", async () => {
      const orders = [approved()];
      const db = fakeDatabase(orders);
      db.failing.add("eva_bank_bridge_retry");
      db.failing.add("eva_bank_payout_expire_overdue");

      const receipt = await runBankPayoutWorker(db.service);

      expect(receipt.claimed).toBe(1);
      expect(logged()).toContain("bank_payout_housekeeping_failed");
    });
  });

  describe("conexão", () => {
    const input = { empresaId: EMPRESA, environment: "sandbox" as const };

    it("abre pela conta de cobrança exata, sem olhar a conta ativa do momento", async () => {
      const db = fakeDatabase([]);
      const rpc = vi.fn(db.service.rpc);
      rpc.mockImplementationOnce(async () => ({
        data: {
          billingAccountId: "cobranca-suspensa",
          empresaId: EMPRESA,
          accountRef: OWN_WALLET,
          credentialSecretName: SECRET_NAME,
        },
        error: null,
      }));

      await openPaglogConnection(
        { rpc },
        { ...input, billingAccountId: "cobranca-suspensa", allowSuspended: true },
      );

      expect(rpc).toHaveBeenCalledWith("eva_bank_connection_resolve_account", {
        p_billing_account_id: "cobranca-suspensa",
        p_provider: "paglog",
        p_environment: "sandbox",
        p_allow_suspended: true,
      });
    });

    it("conta de cobrança de outra empresa não abre", async () => {
      const rpc = vi.fn(async () => ({
        data: {
          billingAccountId: "cobranca-1",
          empresaId: "outra-empresa",
          accountRef: OWN_WALLET,
          credentialSecretName: SECRET_NAME,
        },
        error: null,
      }));
      await expect(
        openPaglogConnection({ rpc }, { ...input, billingAccountId: "cobranca-1" }),
      ).rejects.toThrow(PaglogConfigError);
    });

    it("conta suspensa lê o segredo pela rota de leitura; a conta ativa segue na de sempre", async () => {
      const account = {
        billingAccountId: "cobranca-1",
        empresaId: EMPRESA,
        accountRef: OWN_WALLET,
        credentialSecretName: SECRET_NAME,
      };
      const secret = {
        gateway: "paglog",
        empresaId: EMPRESA,
        accountRef: OWN_WALLET,
        environment: "sandbox",
        apiKey: JSON.stringify({ email: FAKE_EMAIL, password: FAKE_PASSWORD }),
      };
      const rpc = vi.fn(async (name: string) => ({
        data: name.startsWith("eva_bank_connection") ? account : secret,
        error: null,
      }));

      const reader = await openPaglogConnection(
        { rpc },
        { ...input, billingAccountId: "cobranca-1", allowSuspended: true },
      );
      await reader.client.authenticate();
      expect(rpc).toHaveBeenCalledWith("eva_billing_account_read_secret", expect.anything());

      rpc.mockClear();
      const writer = await openPaglogConnection(
        { rpc },
        { ...input, billingAccountId: "cobranca-1" },
      );
      await writer.client.authenticate();
      expect(rpc).toHaveBeenCalledWith("eva_billing_account_runtime_secret", expect.anything());
      expect(rpc).not.toHaveBeenCalledWith("eva_billing_account_read_secret", expect.anything());
    });

    it("exige PAGLOG_BASE_URL e não tem base padrão", async () => {
      delete env.PAGLOG_BASE_URL;
      await expect(openPaglogConnection(fakeDatabase([]).service, input)).rejects.toThrow(
        PaglogConfigError,
      );
      expect(api.calls).toHaveLength(0);
    });

    it("recusa empresa sem conta de cobrança ativa", async () => {
      const db = fakeDatabase([]);
      db.failing.add("eva_bank_connection_resolve");
      await expect(openPaglogConnection(db.service, input)).rejects.toThrow(PaglogConfigError);
    });

    it("devolve carteira e conexão só com o nome do segredo, sem ler o cofre antes do login", async () => {
      const db = fakeDatabase([]);
      const { walletId, connection } = await openPaglogConnection(db.service, input);
      expect(walletId).toBe(OWN_WALLET);
      expect(connection).toEqual({
        empresaId: EMPRESA,
        providerCode: "paglog",
        environment: "sandbox",
        credentialSecretName: SECRET_NAME,
      });
      expect(db.callsTo("eva_billing_account_runtime_secret")).toHaveLength(0);
    });

    it("loga com o JSON do segredo e reaproveita o token até perto de vencer", async () => {
      const db = fakeDatabase([]);
      const { client } = await openPaglogConnection(db.service, input);
      expect(await client.authenticate()).toBe(FAKE_TOKEN);
      expect(api.callsTo("POST /user/login")[0].body).toEqual({
        email: FAKE_EMAIL,
        password: FAKE_PASSWORD,
      });

      vi.setSystemTime(NOW + 28 * 60 * 1000);
      await client.authenticate();
      expect(api.callsTo("POST /user/login")).toHaveLength(1);

      vi.setSystemTime(NOW + 29 * 60 * 1000 + 1);
      await client.authenticate();
      expect(api.callsTo("POST /user/login")).toHaveLength(2);
    });

    it("segredo fora do formato não vaza o conteúdo no erro", async () => {
      const db = fakeDatabase([]);
      db.state.secret = `não é json ${FAKE_PASSWORD}`;
      const { client } = await openPaglogConnection(db.service, input);
      const error = await client.authenticate().catch((caught: Error) => caught);
      expect(error).toBeInstanceOf(PaglogConfigError);
      expect(String((error as Error).message)).not.toContain(FAKE_PASSWORD);
      expect(api.calls).toHaveLength(0);
    });

    it("recusa segredo de outra conta", async () => {
      const db = fakeDatabase([]);
      const { client } = await openPaglogConnection(db.service, input);
      db.state.accountRef = "outra-carteira";
      await expect(client.authenticate()).rejects.toThrow(PaglogConfigError);
      expect(api.calls).toHaveLength(0);
    });
  });

  describe("diário", () => {
    const connection = {
      empresaId: EMPRESA,
      providerCode: "paglog" as const,
      environment: "sandbox" as const,
      credentialSecretName: SECRET_NAME,
    };

    it("grava valor como texto, sem raw, e devolve bigint", async () => {
      const db = fakeDatabase([]);
      const journal = createBankMovementJournal(db.service, connection);
      const fingerprint = "a".repeat(64);
      expect(await journal.claim("chave-1", fingerprint)).toEqual({ state: "CLAIMED" });

      await journal.settle("chave-1", {
        idempotencyKey: "chave-1",
        kind: "INTERNAL_TRANSFER",
        status: "PROCESSING",
        externalId: "transfer-1",
        sourceAccountId: OWN_WALLET,
        amountCents: 12345n,
        raw: { eco: "dado do destino" },
      });
      const sent = db.callsTo("eva_bank_movement_settle")[0].parameters.p_movement;
      expect(sent).toMatchObject({ amountCents: "12345", raw: {} });
      expect(() => JSON.stringify(sent)).not.toThrow();

      const again = await journal.claim("chave-1", fingerprint);
      expect(again).toMatchObject({
        state: "EXISTING",
        fingerprint,
        movement: { status: "PROCESSING", amountCents: 12345n },
      });
    });

    it("falha do banco de dados no claim sobe como erro", async () => {
      const db = fakeDatabase([]);
      db.failing.add("eva_bank_movement_claim");
      const journal = createBankMovementJournal(db.service, connection);
      await expect(journal.claim("chave-1", "a".repeat(64))).rejects.toThrow("indisponível");
    });
  });

  describe("envio", () => {
    it("transfere uma vez para a carteira do vendedor e aguarda o extrato", async () => {
      const orders = [approved()];
      const db = fakeDatabase(orders);

      const receipt = await runBankPayoutWorker(db.service);

      const transfers = api.callsTo("POST /transfer/");
      expect(transfers).toHaveLength(1);
      expect(transfers[0].body).toMatchObject({ value: 123.45, wallet_id: SELLER_WALLET });
      expect(receipt).toMatchObject({ claimed: 1, uncertain: 1, paid: 0 });
      expect(orders[0]).toMatchObject({
        status: "uncertain",
        providerStatus: "PROCESSING",
        providerPayoutId: "transfer-1",
      });
    });

    it("aceite do banco não vira pago; só a consulta seguinte confirma, sem novo envio", async () => {
      const orders = [approved()];
      const db = fakeDatabase(orders);
      await runBankPayoutWorker(db.service);

      const receipt = await runBankPayoutWorker(db.service);

      expect(api.callsTo("POST /transfer/")).toHaveLength(1);
      expect(receipt).toMatchObject({ claimed: 0, paid: 1 });
      expect(orders[0]).toMatchObject({ status: "paid", providerPayoutId: "transfer-1" });
      expect(db.journal.get(orders[0].key)?.movement).toMatchObject({ status: "COMPLETED" });
    });

    it("recusa firme grava failed", async () => {
      api.overrides.set("POST /transfer/", () => refusal(400, "Saldo insuficiente"));
      const orders = [approved()];
      const receipt = await runBankPayoutWorker(fakeDatabase(orders).service);
      expect(receipt).toMatchObject({ failed: 1 });
      expect(orders[0]).toMatchObject({ status: "failed", failureCode: "bank_rejected" });
    });

    it("recusa do banco para a conta: a falta de saldo não queima as ordens seguintes", async () => {
      api.overrides.set("POST /transfer/", () => refusal(400, "Saldo insuficiente"));
      const orders = [approved("ordem-1"), approved("ordem-2"), approved("ordem-3")];

      const receipt = await runBankPayoutWorker(fakeDatabase(orders).service);

      expect(api.callsTo("POST /transfer/")).toHaveLength(1);
      expect(receipt).toMatchObject({ claimed: 1, failed: 1 });
      expect(orders.map((order) => order.status)).toEqual(["failed", "approved", "approved"]);
    });

    it("provedor que informa falta de saldo grava o motivo próprio", () => {
      expect(
        decideMovement({
          idempotencyKey: "chave-1",
          kind: "INTERNAL_TRANSFER",
          sourceAccountId: OWN_WALLET,
          amountCents: 100n,
          raw: {},
          status: "REJECTED",
          rejectionReason: "INSUFFICIENT_FUNDS",
        }),
      ).toMatchObject({ status: "failed", failureCode: "bank_insufficient_funds" });
    });

    it("timeout grava uncertain e não repete", async () => {
      api.overrides.set("POST /transfer/", () => timeoutError());
      const orders = [approved()];
      const db = fakeDatabase(orders);

      await runBankPayoutWorker(db.service);
      await runBankPayoutWorker(db.service);

      expect(api.callsTo("POST /transfer/")).toHaveLength(1);
      expect(orders[0].status).toBe("uncertain");
    });

    it("resposta ilegível depois do envio grava uncertain", async () => {
      api.overrides.set("POST /transfer/", () => new Response("<html>", { status: 502 }));
      const orders = [approved()];
      await runBankPayoutWorker(fakeDatabase(orders).service);
      expect(orders[0]).toMatchObject({
        status: "uncertain",
        providerStatus: "UNKNOWN:UNREADABLE_RESPONSE",
      });
    });

    it("erro inesperado no envio vira uncertain e para a conta", async () => {
      const orders = [approved("ordem-1"), approved("ordem-2")];
      const db = fakeDatabase(orders);
      db.failing.add("eva_bank_movement_claim");

      await runBankPayoutWorker(db.service);

      expect(orders[0]).toMatchObject({ status: "uncertain", providerStatus: "SEND_INTERRUPTED" });
      expect(orders[1].status).toBe("approved");
      expect(api.callsTo("POST /transfer/")).toHaveLength(0);
    });

    it("chave já usada em outro pedido trava para pessoa e não envia", async () => {
      const orders = [approved()];
      const db = fakeDatabase(orders);
      db.journal.set(orders[0].key, { fingerprint: "b".repeat(64) });

      const receipt = await runBankPayoutWorker(db.service);

      expect(api.callsTo("POST /transfer/")).toHaveLength(0);
      expect(receipt.needsReview).toBe(1);
      expect(orders[0]).toMatchObject({
        status: "uncertain",
        failureCode: "bank_idempotency_conflict",
      });
    });

    it("falha ao gravar o resultado não reenvia", async () => {
      const orders = [approved()];
      const db = fakeDatabase(orders);
      db.failing.add("eva_bank_payout_outcome");

      const receipt = await runBankPayoutWorker(db.service);

      expect(receipt).toMatchObject({ claimed: 1, recordErrors: 1 });
      expect(orders[0].status).toBe("processing");
      expect(api.callsTo("POST /transfer/")).toHaveLength(1);
    });

    it("limita o lote a 10 ordens por execução", async () => {
      const orders = Array.from({ length: 12 }, (_, index) => approved(`ordem-${index}`));
      const receipt = await runBankPayoutWorker(fakeDatabase(orders).service);
      expect(receipt.claimed).toBe(10);
      expect(orders.filter((order) => order.status === "approved")).toHaveLength(2);
    });

    it("para de pegar ordens quando o tempo da execução acaba", async () => {
      const orders = [approved("ordem-1"), approved("ordem-2")];
      api.overrides.set("POST /transfer/", () => {
        vi.setSystemTime(NOW + 91_000);
        return envelope({ transfer_id: "transfer-1", message: "ok" });
      });
      const receipt = await runBankPayoutWorker(fakeDatabase(orders).service);
      expect(receipt.claimed).toBe(1);
      expect(orders[1].status).toBe("approved");
    });

    it("sem credencial válida nenhuma ordem sai de approved", async () => {
      api.overrides.set("POST /user/login", () => refusal(401, "Unauthorized"));
      const orders = [approved()];
      const db = fakeDatabase(orders);

      const receipt = await runBankPayoutWorker(db.service);

      expect(receipt).toMatchObject({ scopeErrors: 1, claimed: 0 });
      expect(db.callsTo("eva_bank_payout_claim")).toHaveLength(0);
      expect(orders[0].status).toBe("approved");
    });

    it("carteira da credencial diferente da conta de origem não movimenta nada", async () => {
      const orders = [approved()];
      const db = fakeDatabase(orders);
      db.state.sourceWallet = "carteira-de-outra-empresa";

      const receipt = await runBankPayoutWorker(db.service);

      expect(receipt).toMatchObject({ scopeErrors: 1, claimed: 0 });
      expect(api.calls).toHaveLength(0);
    });

    it("sem escopo com flag ligada não fala com o banco", async () => {
      const db = fakeDatabase([]);
      vi.spyOn(db.service, "rpc").mockResolvedValue({ data: [], error: null });
      expect(await runBankPayoutWorker(db.service)).toMatchObject({ scopes: 0, claimed: 0 });
      expect(api.calls).toHaveLength(0);
    });

    it("não escreve token, senha nem e-mail em log", async () => {
      api.overrides.set("POST /user/login", () => refusal(401, FAKE_EMAIL));
      await runBankPayoutWorker(fakeDatabase([approved()]).service);
      expect(logged()).toContain("bank_payout_scope_failed");
      for (const secret of [FAKE_EMAIL, FAKE_PASSWORD, FAKE_TOKEN]) {
        expect(logged()).not.toContain(secret);
      }
    });
  });

  describe("reconciliação", () => {
    const run = async (order: FakeOrder) => {
      const db = fakeDatabase([order]);
      db.journal.set(order.key, { fingerprint: "c".repeat(64) });
      const receipt = await runBankPayoutWorker(db.service);
      expect(api.callsTo("POST /transfer/")).toHaveLength(0);
      return { receipt, db };
    };

    it("extrato confirma e a ordem vira paid", async () => {
      const order = uncertain();
      api.statement.push(await line(order.key));
      const { receipt } = await run(order);
      expect(receipt.paid).toBe(1);
      expect(order).toMatchObject({ status: "paid", providerPayoutId: "transfer-77" });
    });

    it("lançamento ainda em andamento segue uncertain, guardando o id", async () => {
      const order = uncertain();
      api.statement.push(await line(order.key, { status: "CREATED" }));
      await run(order);
      expect(order).toMatchObject({
        status: "uncertain",
        providerStatus: "PROCESSING",
        providerPayoutId: "transfer-77",
        failureCode: null,
      });
    });

    it("NOT_FOUND nunca vira failed nem reenvia", async () => {
      const order = uncertain();
      await run(order);
      expect(order).toMatchObject({ status: "uncertain", providerStatus: "LOOKUP_NOT_FOUND" });
      expect(order.failureCode ?? null).toBeNull();
    });

    it("NOT_FOUND depois do prazo trava para pessoa", async () => {
      const order = uncertain({ startedAt: new Date(NOW - 73 * HOUR).toISOString() });
      const { receipt } = await run(order);
      expect(receipt.needsReview).toBe(1);
      expect(order).toMatchObject({ status: "uncertain", failureCode: "bank_lookup_expired" });
      expect(logged()).toContain("bank_payout_review_required");
    });

    it("dois lançamentos com a mesma referência travam para pessoa", async () => {
      const order = uncertain();
      api.statement.push(await line(order.key));
      api.statement.push(await line(order.key, { transfer_id: "transfer-78" }));
      const { receipt } = await run(order);
      expect(receipt.needsReview).toBe(1);
      expect(order).toMatchObject({ status: "uncertain", failureCode: "bank_lookup_ambiguous" });
    });

    it("ordem travada não é consultada de novo", async () => {
      const order = uncertain();
      api.statement.push(await line(order.key));
      api.statement.push(await line(order.key, { transfer_id: "transfer-78" }));
      const { db } = await run(order);
      api.calls.length = 0;

      await runBankPayoutWorker(db.service);

      expect(api.callsTo("GET /statement")).toHaveLength(0);
      expect(order.status).toBe("uncertain");
    });

    it.each([
      ["valor", { value: 99.99 }],
      ["carteira de origem", { from_wallet: "outra-carteira" }],
      ["tipo", { type: "PIX_OUT" }],
    ])("lançamento com %s diferente trava para pessoa", async (_label, overrides) => {
      const order = uncertain();
      api.statement.push(await line(order.key, overrides));
      await run(order);
      expect(order).toMatchObject({ status: "uncertain", failureCode: "bank_lookup_mismatch" });
    });

    it("id do lançamento diferente do id aceito trava para pessoa", async () => {
      const order = uncertain({ providerPayoutId: "transfer-1" });
      api.statement.push(await line(order.key));
      await run(order);
      expect(order).toMatchObject({ status: "uncertain", failureCode: "bank_lookup_mismatch" });
    });

    it("banco fora do ar deixa a ordem na fila", async () => {
      api.overrides.set("GET /statement", () => timeoutError());
      const order = uncertain();
      await run(order);
      expect(order).toMatchObject({ status: "uncertain", providerStatus: "LOOKUP_UNAVAILABLE" });
      expect(order.failureCode ?? null).toBeNull();
    });

    it("status fora da doc não vira resultado firme", async () => {
      const order = uncertain();
      api.statement.push(await line(order.key, { status: "DESCONHECIDO" }));
      await run(order);
      expect(order).toMatchObject({ status: "uncertain", providerStatus: "LOOKUP_UNAVAILABLE" });
    });
  });
});
