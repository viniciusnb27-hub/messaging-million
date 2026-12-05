// Worker de pagamento pela Stark: banco por provedor, com fetch falso e sem rede.
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import {
  decideLookup,
  PAYOUT_RAILS,
  runBankPayoutWorker,
  starkPayoutRail,
} from "../../supabase/functions/_shared/payments/bank-payout-worker.ts";
import { starkReference } from "../../supabase/functions/_shared/payments/stark-client.ts";
import {
  FAKE_ACCESS_ID,
  newKeyPair,
  ok,
  OWN_WORKSPACE,
  refusal,
  starkFakeApi,
} from "./helpers/stark-fake-api.ts";

const EMPRESA = "empresa-1";
const SOURCE_ACCOUNT = "conta-stark";
const PIX_KEY = ["jon.snow", "example.invalid"].join("@");
const HOLDER = ["123", "456", "789", "09"].join("");
const keys = newKeyPair();

const dictKey = () => ({
  key: {
    id: PIX_KEY,
    type: "email",
    status: "registered",
    name: "Jon Snow",
    taxId: "***.456.789-**",
    ispb: "67372284",
    branchCode: "*cifrado-agencia",
    accountNumber: "*cifrado-conta",
    accountType: "checking",
  },
});

const transfer = (status: string) => ({ id: "5412038532661248", status, amount: 5_000, fee: 0 });

interface Order {
  id: string;
  status: string;
  key: string;
  outcome?: Record<string, unknown>;
}

function fakeDatabase(orders: Order[], scopeProvider = "stark") {
  const calls: { name: string; parameters: Record<string, unknown> }[] = [];
  const open = (order: Order) => ({
    payoutId: order.id,
    idempotencyKey: order.key,
    amountCents: "5000",
    processingStartedAt: new Date().toISOString(),
  });
  const handlers: Record<string, (p: Record<string, unknown>) => unknown> = {
    eva_bank_bridge_retry: () => ({ open: 0 }),
    eva_bank_payout_expire_overdue: () => ({ marked: 0 }),
    eva_bank_payout_scopes: (p) =>
      p.p_provider === scopeProvider
        ? [
            {
              empresaId: EMPRESA,
              environment: "sandbox",
              sourceAccountId: SOURCE_ACCOUNT,
              sourceWalletId: OWN_WORKSPACE,
            },
          ]
        : [],
    eva_bank_connection_resolve: () => ({
      billingAccountId: "cobranca-1",
      accountRef: OWN_WORKSPACE,
      credentialSecretName: "eva_gateway/stark/empresa-1",
    }),
    eva_billing_account_runtime_secret: () => ({
      gateway: "stark",
      empresaId: EMPRESA,
      accountRef: OWN_WORKSPACE,
      environment: "sandbox",
      apiKey: JSON.stringify({ privateKey: keys.privatePem, accessId: FAKE_ACCESS_ID }),
    }),
    eva_bank_payout_reconcile_list: () =>
      orders.filter((order) => order.status === "uncertain").map(open),
    eva_bank_payout_claim: () => {
      const order = orders.find((candidate) => candidate.status === "approved");
      if (!order) return null;
      order.status = "processing";
      return { ...open(order), destinationWalletId: "carteira-vendedor" };
    },
    eva_bank_payout_outcome: (p) => {
      const order = orders.find((candidate) => candidate.id === p.p_payout_id);
      if (order) {
        order.status = p.p_status as string;
        order.outcome = p;
      }
      return { recorded: true };
    },
    eva_bank_movement_claim: () => ({ state: "CLAIMED" }),
    eva_bank_movement_settle: () => null,
  };
  return {
    calls,
    names: () => calls.map((call) => call.name),
    service: {
      rpc: async (name: string, parameters: Record<string, unknown>) => {
        calls.push({ name, parameters });
        const handler = handlers[name];
        if (!handler) throw new Error(`RPC sem resposta: ${name}`);
        return { data: handler(parameters), error: null };
      },
    },
  };
}

describe("worker de pagamento pela Stark", () => {
  const resolvePix = vi.fn(async () => ({
    keyType: "EMAIL" as const,
    key: PIX_KEY,
    holderTaxId: HOLDER,
  }));
  let errorLog: ReturnType<typeof vi.spyOn>;

  beforeEach(() => {
    resolvePix.mockClear();
    vi.stubGlobal("Deno", { env: { get: () => undefined } });
    errorLog = vi.spyOn(console, "error").mockImplementation(() => undefined);
  });

  afterEach(() => {
    vi.unstubAllGlobals();
    vi.restoreAllMocks();
  });

  const useApi = (routes: Parameters<typeof starkFakeApi>[0]) => {
    const api = starkFakeApi(routes);
    vi.stubGlobal("fetch", api.fetcher);
    return api;
  };

  it("só Paglog e Stark entram no worker: o C6 nunca", () => {
    expect(Object.keys(PAYOUT_RAILS)).toEqual(["paglog", "stark"]);
  });

  it("registro padrão: sem origem da chave Pix, nenhuma ordem sai de approved", async () => {
    const api = useApi({});
    const orders = [{ id: "ordem-1", status: "approved", key: "chave-1" }];
    const db = fakeDatabase(orders);

    const receipt = await runBankPayoutWorker(db.service);

    expect(receipt).toMatchObject({ scopes: 1, scopeErrors: 0, claimed: 0 });
    expect(orders[0].status).toBe("approved");
    expect(db.names()).not.toContain("eva_bank_payout_claim");
    expect(api.calls).toEqual([]);
    expect(errorLog.mock.calls.flat().join("\n")).toContain("bank_payout_send_blocked");
  });

  it("com destino, paga por Pix e fica incerta até o banco concluir", async () => {
    const api = useApi({
      "GET /dict-key/:id": () => ok(dictKey()),
      "POST /transfer": () => ok({ transfers: [transfer("created")] }),
    });
    const orders = [{ id: "ordem-1", status: "approved", key: "chave-1" }];
    const db = fakeDatabase(orders);

    const receipt = await runBankPayoutWorker(db.service, { stark: starkPayoutRail(resolvePix) });

    expect(receipt).toMatchObject({ claimed: 1, uncertain: 1, paid: 0 });
    expect(api.calls.filter((call) => call.method === "POST")).toHaveLength(1);
    expect(resolvePix).toHaveBeenCalledTimes(1);
    expect(JSON.stringify(db.calls)).not.toContain(PIX_KEY);
    expect(errorLog.mock.calls.flat().join("\n")).not.toContain(PIX_KEY);
  });

  it("a Stark paga por PIX_OUT: a consulta aceita esse tipo e fecha a ordem", async () => {
    const reference = await starkReference("chave-1");
    useApi({
      "GET /transfer": (call) => {
        expect(call.query.get("tags")).toBe(reference);
        return ok({ cursor: null, transfers: [transfer("success")] });
      },
    });
    const orders = [{ id: "ordem-1", status: "uncertain", key: "chave-1" }];

    const receipt = await runBankPayoutWorker(fakeDatabase(orders).service);

    expect(receipt).toMatchObject({ paid: 1, needsReview: 0 });
    expect(orders[0].status).toBe("paid");
  });

  it("transferência repetida na consulta trava para pessoa, nunca reenvia", async () => {
    const api = useApi({
      "GET /transfer": () =>
        ok({ transfers: [transfer("success"), { ...transfer("success"), id: "2" }] }),
    });
    const orders = [{ id: "ordem-1", status: "uncertain", key: "chave-1" }];

    const receipt = await runBankPayoutWorker(fakeDatabase(orders).service);

    expect(receipt.needsReview).toBe(1);
    expect(orders[0].outcome?.p_failure_code).toBe("bank_lookup_ambiguous");
    expect(api.calls.some((call) => call.method === "POST")).toBe(false);
  });

  it("chave recusada na DICT falha sem envio e sem dinheiro", async () => {
    const api = useApi({ "GET /dict-key/:id": () => refusal("invalidKey", "Chave inválida") });
    const orders = [{ id: "ordem-1", status: "approved", key: "chave-1" }];

    const receipt = await runBankPayoutWorker(fakeDatabase(orders).service, {
      stark: starkPayoutRail(resolvePix),
    });

    expect(receipt).toMatchObject({ claimed: 1, failed: 1 });
    expect(orders[0].outcome?.p_provider_status).toBe("NOT_SENT");
    expect(api.calls.some((call) => call.method === "POST")).toBe(false);
  });

  it("destino sem titular falha sem envio", async () => {
    const api = useApi({});
    const orders = [{ id: "ordem-1", status: "approved", key: "chave-1" }];
    const noHolder = vi.fn(async () => ({ keyType: "EMAIL" as const, key: PIX_KEY }));

    const receipt = await runBankPayoutWorker(fakeDatabase(orders).service, {
      stark: starkPayoutRail(noHolder as never),
    });

    expect(receipt).toMatchObject({ claimed: 1, failed: 1 });
    expect(orders[0].outcome?.p_provider_status).toBe("NOT_SENT");
    expect(api.calls).toEqual([]);
  });

  it("workspace da credencial diferente da conta de origem não movimenta nada", async () => {
    const api = useApi({});
    const orders = [{ id: "ordem-1", status: "approved", key: "chave-1" }];
    const db = fakeDatabase(orders);
    const service = {
      rpc: async (name: string, parameters: Record<string, unknown>) => {
        const result = await db.service.rpc(name, parameters);
        return name === "eva_bank_connection_resolve"
          ? { ...result, data: { ...(result.data as object), accountRef: "outro-workspace" } }
          : result;
      },
    };

    const receipt = await runBankPayoutWorker(service, { stark: starkPayoutRail(resolvePix) });

    expect(receipt).toMatchObject({ scopeErrors: 1, claimed: 0 });
    expect(orders[0].status).toBe("approved");
    expect(api.calls).toEqual([]);
  });

  it("conta de um provedor nunca é paga pelo banco de outro", async () => {
    const api = useApi({});
    const orders = [{ id: "ordem-1", status: "approved", key: "chave-1" }];
    const db = fakeDatabase(orders, "c6");

    const receipt = await runBankPayoutWorker(db.service);

    expect(receipt).toMatchObject({ scopes: 0, claimed: 0 });
    expect(db.calls.filter((call) => call.name === "eva_bank_payout_scopes")).toEqual([
      { name: "eva_bank_payout_scopes", parameters: { p_provider: "paglog" } },
      { name: "eva_bank_payout_scopes", parameters: { p_provider: "stark" } },
    ]);
    expect(api.calls).toEqual([]);
  });

  it("consulta de outro tipo de movimento não fecha a ordem", () => {
    const order = {
      payoutId: "ordem-1",
      idempotencyKey: "chave-1",
      amountCents: 5_000n,
      processingStartedAt: new Date().toISOString(),
    };
    const lookup = {
      state: "FOUND" as const,
      movement: {
        idempotencyKey: "chave-1",
        kind: "PIX_OUT" as const,
        sourceAccountId: OWN_WORKSPACE,
        amountCents: 5_000n,
        status: "COMPLETED" as const,
        externalId: "1",
        raw: {},
      },
    };
    const now = Date.now();
    expect(decideLookup(order, lookup, OWN_WORKSPACE, now).status).toBe("review");
    expect(decideLookup(order, lookup, OWN_WORKSPACE, now, "PIX_OUT").status).toBe("paid");
  });
});
