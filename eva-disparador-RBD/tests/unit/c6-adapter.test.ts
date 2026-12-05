import { describe, expect, it, vi } from "vitest";
import { BankingUnavailableError } from "../../supabase/functions/_shared/payments/banking-provider.ts";
import {
  C6BlockedError,
  C6Client,
  C6ConfigError,
  C6RejectedError,
  C6ResponseError,
  C6TransportUnavailableError,
  c6BaseUrlFromEnv,
  type C6Credentials,
  type C6Transport,
  type C6TransportRequest,
  type C6TransportResponse,
} from "../../supabase/functions/_shared/payments/c6-client.ts";
import { openC6Connection } from "../../supabase/functions/_shared/payments/c6-connection.ts";
import {
  C6OutcomeUnknownError,
  C6Provider,
  c6Reference,
  type C6Payer,
} from "../../supabase/functions/_shared/payments/c6-provider.ts";
import {
  c6EventAdapter,
  createC6WebhookHandler,
} from "../../supabase/functions/_shared/payments/c6-webhook.ts";
import type { CreateChargeInput } from "../../supabase/functions/_shared/payments/payment-provider.ts";

const BASE = "https://c6.example.test";
const CREDS: C6Credentials = {
  clientId: "id-ficticio",
  clientSecret: "segredo-ficticio",
  certificate: "cert-fixture",
  privateKey: "key-fixture",
};
const TOKEN = "token-ficticio-de-teste";
const EMPRESA = "11111111-1111-4111-8111-111111111111";
const ACCOUNT = "22222222-2222-4222-8222-222222222222";
const NOW = Date.UTC(2026, 10, 6, 12, 0, 0);

const reply = (status: number, body?: unknown): C6TransportResponse => ({
  status,
  text: body === undefined ? "" : JSON.stringify(body),
});

interface Call {
  request: C6TransportRequest;
  json?: Record<string, unknown>;
}

/** Transporte falso: roteia por "METODO caminho" e guarda cada chamada. */
function fakeTransport(routes: Record<string, (call: Call) => C6TransportResponse | Error>) {
  const calls: Call[] = [];
  const transport: C6Transport = {
    send: async (request) => {
      const call: Call = {
        request,
        ...(request.body && request.headers?.["Content-Type"] === "application/json"
          ? { json: JSON.parse(request.body) as Record<string, unknown> }
          : {}),
      };
      calls.push(call);
      const route =
        request.path === "/v1/auth/"
          ? () => reply(200, { access_token: TOKEN, expires_in: 600, token_type: "Bearer" })
          : routes[`${request.method} ${request.path}`];
      if (!route) throw new Error(`rota sem resposta: ${request.method} ${request.path}`);
      const result = route(call);
      if (result instanceof Error) throw result;
      return result;
    },
  };
  return { transport, calls };
}

const clientWith = (transport?: C6Transport, extra: { now?: () => number } = {}) =>
  new C6Client({ baseUrl: BASE, credentials: async () => CREDS, transport, ...extra });

const payer: C6Payer = {
  name: "Pagador Ficticio",
  taxId: "00000000000",
  address: {
    address: "Rua Ficticia, 1",
    neighborhood: "Centro",
    city: "Sao Paulo",
    state: "SP",
    zipCode: "01000000",
  },
};

const providerWith = (transport: C6Transport) =>
  new C6Provider({
    client: clientWith(transport),
    environment: "sandbox",
    resolvePayer: async () => payer,
    pixKey: "chave-evp-ficticia",
    now: () => NOW,
  });

const chargeInput = (over: Partial<CreateChargeInput> = {}): CreateChargeInput => ({
  idempotencyKey: "cobranca-1",
  customerId: "cli-1",
  amountCents: 10925n,
  method: "BOLETO",
  dueDate: "2026-12-10",
  description: "Mensalidade",
  allocations: [],
  metadata: {},
  ...over,
});

describe("C6 cliente", () => {
  it("autentica por client_credentials em form e reaproveita o token até vencer", async () => {
    let now = NOW;
    const { transport, calls } = fakeTransport({ "GET /x": () => reply(200, { ok: true }) });
    const c6 = clientWith(transport, { now: () => now });
    await c6.read("/x");
    await c6.read("/x");
    const auth = calls.filter((c) => c.request.path === "/v1/auth/");
    expect(auth).toHaveLength(1);
    expect(auth[0].request.headers?.["Content-Type"]).toBe("application/x-www-form-urlencoded");
    expect(new URLSearchParams(auth[0].request.body).get("grant_type")).toBe("client_credentials");
    expect(calls.at(-1)?.request.headers?.Authorization).toBe(`Bearer ${TOKEN}`);
    now += 600_000;
    await c6.read("/x");
    expect(calls.filter((c) => c.request.path === "/v1/auth/")).toHaveLength(2);
  });

  it("login sem access_token ou recusado falha com erro claro e sem segredo", async () => {
    const bad = new C6Client({
      baseUrl: BASE,
      credentials: async () => CREDS,
      transport: { send: async () => reply(200, { expires_in: 600 }) },
    });
    await expect(bad.authenticate()).rejects.toBeInstanceOf(C6ResponseError);
    const denied = new C6Client({
      baseUrl: BASE,
      credentials: async () => CREDS,
      transport: { send: async () => reply(401, { message: "cliente segredo-ficticio invalido" }) },
    });
    const error = await denied.authenticate().catch((e: unknown) => e);
    expect(error).toBeInstanceOf(C6RejectedError);
    expect(String((error as Error).message)).not.toContain("segredo-ficticio");
  });

  it("timeout depois do envio vira incerto, sem exceção e sem repetir", async () => {
    vi.useFakeTimers();
    const send = vi.fn(
      (request: { signal?: AbortSignal }) =>
        new Promise<never>((_, reject) => {
          request.signal?.addEventListener("abort", () => reject(new Error("abort")));
        }),
    );
    const c6 = new C6Client({
      baseUrl: BASE,
      credentials: async () => CREDS,
      transport: { send },
      timeoutMs: 50,
    });
    const pending = c6.sendOnce({ method: "POST", path: "/x" });
    await vi.advanceTimersByTimeAsync(60);
    await expect(pending).resolves.toEqual({ kind: "uncertain", reason: "TIMEOUT" });
    expect(send).toHaveBeenCalledTimes(1);
    vi.useRealTimers();
  });

  it("queda é incerta; sem transporte o erro sobe porque nada saiu", async () => {
    const lost = clientWith({
      send: async () => {
        throw new Error("boom");
      },
    });
    await expect(lost.sendOnce({ method: "GET", path: "/x" })).resolves.toEqual({
      kind: "uncertain",
      reason: "CONNECTION_LOST",
    });
    await expect(clientWith().sendOnce({ method: "GET", path: "/x" })).rejects.toBeInstanceOf(
      C6TransportUnavailableError,
    );
  });

  it("leitura sem resposta firme é indisponibilidade; 5xx não é recusa", async () => {
    const { transport } = fakeTransport({ "GET /x": () => reply(503) });
    await expect(clientWith(transport).read("/x")).rejects.toBeInstanceOf(BankingUnavailableError);
  });

  it("base exige https e vem do ambiente, sem padrão", () => {
    expect(
      () => new C6Client({ baseUrl: "http://x.test", credentials: async () => CREDS }),
    ).toThrow(C6ConfigError);
    expect(() => c6BaseUrlFromEnv(() => undefined)).toThrow(C6ConfigError);
  });
});

describe("C6 cobrança", () => {
  it("emite boleto com id derivado da chave, valor em reais e carteira de sandbox", async () => {
    const reference = await c6Reference("BOLETO:cobranca-1");
    expect(reference).toMatch(/^[A-Z2-7]{26}$/);
    const { transport, calls } = fakeTransport({
      "POST /v2/bank_slips": (call) =>
        reply(201, {
          id: "01HVSBSTN8CCTCTEQT6MC7TD4B",
          external_reference_id: call.json?.external_reference_id,
          amount: call.json?.amount,
          due_date: call.json?.due_date,
          payment_method: {
            bank_slip: { bar_code: "00000000000000000000000000000000000000000000" },
          },
        }),
    });
    const charge = await providerWith(transport).createCharge(chargeInput());
    const sent = calls.find((c) => c.request.path === "/v2/bank_slips")?.json;
    expect(sent?.external_reference_id).toBe(reference);
    expect(sent?.amount).toBe(109.25);
    expect(sent?.payment_method).toEqual({ bank_slip: { billing_scheme: "21" } });
    expect(charge).toMatchObject({
      externalId: `BOLETO:${reference}`,
      status: "PENDING",
      amountCents: 10925n,
      method: "BOLETO",
    });
  });

  it("recusa de id repetido devolve a cobrança já existente com o mesmo valor", async () => {
    const reference = await c6Reference("BOLETO:cobranca-1");
    const existing = {
      external_reference_id: reference,
      amount: 109.25,
      due_date: "2026-12-10",
      status: "CREATED",
    };
    const { transport } = fakeTransport({
      "POST /v2/bank_slips": () => reply(409, { message: "duplicado" }),
      [`GET /v2/bank_slips/${reference}`]: () => reply(200, existing),
    });
    await expect(providerWith(transport).createCharge(chargeInput())).resolves.toMatchObject({
      externalId: `BOLETO:${reference}`,
      amountCents: 10925n,
    });
    const other = fakeTransport({
      "POST /v2/bank_slips": () => reply(409),
      [`GET /v2/bank_slips/${reference}`]: () => reply(200, { ...existing, amount: 1 }),
    });
    await expect(providerWith(other.transport).createCharge(chargeInput())).rejects.toBeInstanceOf(
      C6ResponseError,
    );
  });

  it("timeout na emissão não repete o POST: lê pelo id e, sem achar, devolve incerto", async () => {
    const reference = await c6Reference("BOLETO:cobranca-1");
    const { transport, calls } = fakeTransport({
      "POST /v2/bank_slips": () => new Error("sem resposta"),
      [`GET /v2/bank_slips/${reference}`]: () => reply(404),
    });
    await expect(providerWith(transport).createCharge(chargeInput())).rejects.toBeInstanceOf(
      C6OutcomeUnknownError,
    );
    expect(
      calls.filter((c) => c.request.method === "POST" && c.request.path === "/v2/bank_slips"),
    ).toHaveLength(1);
  });

  it("timeout na emissão com a cobrança já criada devolve o mesmo resultado", async () => {
    const reference = await c6Reference("BOLETO:cobranca-1");
    const { transport } = fakeTransport({
      "POST /v2/bank_slips": () => new Error("sem resposta"),
      [`GET /v2/bank_slips/${reference}`]: () =>
        reply(200, {
          external_reference_id: reference,
          amount: 109.25,
          due_date: "2026-12-10",
          status: "CREATED",
        }),
    });
    await expect(providerWith(transport).createCharge(chargeInput())).resolves.toMatchObject({
      status: "PENDING",
    });
  });

  it("emite Pix imediato por PUT com txid, valor em texto e expiração em segundos", async () => {
    const txid = await c6Reference("PIX:cobranca-1");
    const { transport, calls } = fakeTransport({
      [`PUT /v2/pix/cob/${txid}`]: (call) =>
        reply(201, {
          txid,
          calendario: {
            criacao: "2026-11-06T12:00:00Z",
            expiracao: call.json && (call.json.calendario as { expiracao: number }).expiracao,
          },
          valor: call.json?.valor,
          chave: call.json?.chave,
          pixCopiaECola: "000201fixture",
          location: "pix.example.test/qr/abc",
        }),
    });
    const charge = await providerWith(transport).createCharge(chargeInput({ method: "PIX" }));
    const sent = calls.find((c) => c.request.method === "PUT")?.json;
    expect(sent?.valor).toEqual({ original: "109.25" });
    expect(typeof (sent?.calendario as { expiracao: number }).expiracao).toBe("number");
    expect(charge).toMatchObject({
      externalId: `PIX:${txid}`,
      status: "PENDING",
      amountCents: 10925n,
      pixCopyPaste: "000201fixture",
      paymentUrl: "https://pix.example.test/qr/abc",
    });
  });

  it("consulta mapeia só status documentados e recusa os desconhecidos", async () => {
    const read = (status: string) =>
      providerWith(
        fakeTransport({
          "GET /v2/bank_slips/REF": () =>
            reply(200, {
              external_reference_id: "REF",
              amount: 10,
              due_date: "2026-12-10",
              status,
            }),
        }).transport,
      ).getCharge("BOLETO:REF");
    await expect(read("PAID")).resolves.toMatchObject({ status: "PAID" });
    await expect(read("CANCELED")).resolves.toMatchObject({ status: "CANCELLED" });
    await expect(read("WAITING_CONFIRMATION")).resolves.toMatchObject({ status: "PENDING" });
    await expect(read("INVENTADO")).rejects.toBeInstanceOf(C6ResponseError);
    const pix = providerWith(
      fakeTransport({
        "GET /v2/pix/cob/TX": () =>
          reply(200, {
            txid: "TX",
            status: "CONCLUIDA",
            valor: { original: "10.00" },
            calendario: { criacao: "2026-11-06T12:00:00Z", expiracao: 86400 },
          }),
      }).transport,
    );
    await expect(pix.getCharge("PIX:TX")).resolves.toMatchObject({
      status: "PAID",
      amountCents: 1000n,
    });
  });

  it("cancela boleto por PUT e confirma lendo; cancelar Pix fica bloqueado", async () => {
    const { transport, calls } = fakeTransport({
      "PUT /v2/bank_slips/REF/cancel": () => reply(204),
      "GET /v2/bank_slips/REF": () =>
        reply(200, {
          external_reference_id: "REF",
          amount: 10,
          due_date: "2026-12-10",
          status: "CANCELED",
        }),
    });
    const provider = providerWith(transport);
    await expect(provider.cancelCharge("BOLETO:REF", "k")).resolves.toMatchObject({
      status: "CANCELLED",
    });
    expect(calls.some((c) => c.request.method === "PUT")).toBe(true);
    await expect(provider.cancelCharge("PIX:TX", "k")).rejects.toBeInstanceOf(C6BlockedError);
  });

  it("split, estorno, recebíveis e destinatário ficam bloqueados; cliente é local", async () => {
    const provider = providerWith(fakeTransport({}).transport);
    await expect(
      provider.createCharge(
        chargeInput({ allocations: [{ recipientCode: "r", amountCents: 1n }] }),
      ),
    ).rejects.toBeInstanceOf(C6BlockedError);
    await expect(
      provider.refundCharge({
        idempotencyKey: "k",
        externalChargeId: "BOLETO:R",
        amountCents: 1n,
        reason: "x",
      }),
    ).rejects.toBeInstanceOf(C6BlockedError);
    await expect(
      provider.getSettlements({ from: "2026-01-01", to: "2026-01-02" }),
    ).rejects.toBeInstanceOf(C6BlockedError);
    await expect(
      provider.createCustomer({
        idempotencyKey: "k",
        internalCustomerId: "cli-1",
        name: "n",
        cpfToken: "t",
        metadata: {},
      }),
    ).resolves.toEqual({ externalId: "cli-1", status: "ACTIVE" });
  });

  it("valor que não é bigint de centavos positivo é pedido inválido, sem envio", async () => {
    const { transport, calls } = fakeTransport({});
    await expect(
      providerWith(transport).createCharge(chargeInput({ amountCents: 100 as unknown as bigint })),
    ).rejects.toThrow(/bigint/);
    expect(calls).toHaveLength(0);
  });
});

describe("C6 webhook", () => {
  it("verifyWebhook fica bloqueado: o webhook do C6 não é autenticado", async () => {
    const provider = new C6Provider();
    await expect(
      provider.verifyWebhook({ headers: {}, rawBody: new Uint8Array() }),
    ).rejects.toThrow(/não é autenticado/);
    expect(c6EventAdapter.isBlocked(new C6BlockedError("x"))).toBe(true);
  });

  it("repassa o token da URL ao cabeçalho do tratador e o tira da URL", async () => {
    const rpc = vi.fn(async () => ({ data: { accepted: true }, error: null }));
    const handler = createC6WebhookHandler({ service: { rpc } as never });
    const token = "a".repeat(40);
    const response = await handler(
      new Request(`https://edge.example.test/eva-c6-webhook?conta=conta-1&token=${token}`, {
        method: "POST",
        body: JSON.stringify({ service: "BANK_SLIP", status: "PAID" }),
      }),
    );
    expect(response.status).toBe(200);
    const [, args] = rpc.mock.calls[0] as unknown as [string, Record<string, unknown>];
    expect(args.p_provider_key).toBe("c6");
    expect(args.p_account_ref).toBe("conta-1");
    expect(args.p_token_sha256).toMatch(/^[0-9a-f]{64}$/);
    expect(JSON.stringify(args.p_request_headers)).not.toContain(token);
  });

  it("a URL com token não sobra em cabeçalho guardado", async () => {
    const rpc = vi.fn(async () => ({ data: { accepted: true }, error: null }));
    const handler = createC6WebhookHandler({ service: { rpc } as never });
    const token = "b".repeat(40);
    await handler(
      new Request(`https://edge.example.test/eva-c6-webhook?conta=conta-1&token=${token}`, {
        method: "POST",
        headers: { "x-original-url": `/eva-c6-webhook?conta=conta-1&token=${token}` },
        body: "{}",
      }),
    );
    const [, args] = rpc.mock.calls[0] as unknown as [string, Record<string, unknown>];
    expect(args.p_token_sha256).toMatch(/^[0-9a-f]{64}$/);
    expect(JSON.stringify(args)).not.toContain(token);
  });
});

describe("C6 conexão", () => {
  function rpcFake(secret: unknown = JSON.stringify(CREDS)) {
    return {
      rpc: vi.fn(async (name: string) =>
        name.startsWith("eva_bank_connection_resolve")
          ? {
              error: null,
              data: {
                billingAccountId: ACCOUNT,
                empresaId: EMPRESA,
                accountRef: "ref-1",
                credentialSecretName: "vault/c6",
              },
            }
          : {
              error: null,
              data: {
                gateway: "c6",
                empresaId: EMPRESA,
                accountRef: "ref-1",
                environment: "sandbox",
                apiKey: secret,
              },
            },
      ),
    };
  }

  it("resolve a conta e lê o segredo só no uso", async () => {
    const service = rpcFake();
    const opened = await openC6Connection(service, {
      empresaId: EMPRESA,
      environment: "sandbox",
      readEnv: () => BASE,
    });
    expect(opened.accountRef).toBe("ref-1");
    expect(opened.connection).toEqual({
      empresaId: EMPRESA,
      providerCode: "c6",
      environment: "sandbox",
      credentialSecretName: "vault/c6",
    });
    expect(service.rpc).toHaveBeenCalledTimes(1);
    await expect(opened.client.credentials()).resolves.toEqual(CREDS);
  });

  it("segredo malformado ou conta de outra empresa não vaza conteúdo", async () => {
    const opened = await openC6Connection(rpcFake("{ruim"), {
      empresaId: EMPRESA,
      environment: "sandbox",
      readEnv: () => BASE,
    });
    const error = await opened.client.credentials().catch((e: unknown) => e);
    expect(error).toBeInstanceOf(C6ConfigError);
    expect(String((error as Error).message)).not.toContain("ruim");
    await expect(
      openC6Connection(rpcFake(), {
        empresaId: EMPRESA,
        environment: "sandbox",
        billingAccountId: ACCOUNT,
        readEnv: () => undefined,
      }),
    ).rejects.toBeInstanceOf(C6ConfigError);
  });
});
