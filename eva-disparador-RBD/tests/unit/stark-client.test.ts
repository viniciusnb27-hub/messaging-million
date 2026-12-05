// Transporte, assinatura e abertura da conexão da Stark, com fetch falso.
import { describe, expect, it, vi } from "vitest";
import {
  starkPublicKeys,
  StarkPublicKeyUnavailableError,
  starkReference,
  StarkRejectedError,
  verifyStarkSignature,
} from "../../supabase/functions/_shared/payments/stark-client.ts";
import { openStarkConnection } from "../../supabase/functions/_shared/payments/stark-connection.ts";
import {
  createStarkSigner,
  StarkKeyFormatError,
} from "../../supabase/functions/_shared/payments/stark-ecdsa.ts";
import {
  centsToStarkAmount,
  StarkMoneyError,
  starkAmountToCents,
} from "../../supabase/functions/_shared/payments/stark-money.ts";
import {
  FAKE_ACCESS_ID,
  fakeClient,
  newKeyPair,
  ok,
  refusal,
  starkFakeApi,
  timeoutError,
} from "./helpers/stark-fake-api.ts";

vi.mock(
  "https://esm.sh/@noble/curves@2.0.1/secp256k1.js",
  async () => await import("./helpers/stark-noble-shim.ts"),
);

const keys = newKeyPair();

describe("assinatura do pedido", () => {
  it("assina id:tempo:corpo no POST, com os cabeçalhos da doc", async () => {
    const api = starkFakeApi({ "POST /transfer": () => ok({ transfers: [] }) });
    await fakeClient(api.fetcher, keys.privatePem).write("POST", "/transfer", { a: 1 });
    const [call] = api.calls;
    expect(call.headers["access-id"]).toBe(FAKE_ACCESS_ID);
    expect(call.headers["access-time"]).toBe("1700000000");
    const message = `${FAKE_ACCESS_ID}:1700000000:${call.rawBody}`;
    expect(keys.verify(message, call.headers["access-signature"])).toBe(true);
  });

  it("assina corpo vazio no GET e no DELETE", async () => {
    const api = starkFakeApi({
      "GET /balance": () => ok({}),
      "DELETE /boleto/1": () => ok({}),
    });
    const client = fakeClient(api.fetcher, keys.privatePem);
    await client.read("/balance");
    await client.write("DELETE", "/boleto/1");
    for (const call of api.calls) {
      const message = `${FAKE_ACCESS_ID}:1700000000:`;
      expect(call.rawBody).toBe("");
      expect(keys.verify(message, call.headers["access-signature"])).toBe(true);
    }
  });

  it("recusa chave de outro formato sem enviar nada", async () => {
    expect(() => createStarkSigner("nao é pem")).toThrow(StarkKeyFormatError);
    const api = starkFakeApi({});
    await expect(fakeClient(api.fetcher, "nao é pem").authenticate()).rejects.toThrow(
      StarkKeyFormatError,
    );
    expect(api.calls).toHaveLength(0);
  });

  it("não deixa a chave privada aparecer no cliente serializado", async () => {
    const api = starkFakeApi({});
    const client = fakeClient(api.fetcher, keys.privatePem);
    await client.authenticate();
    expect(JSON.stringify(client)).not.toContain("PRIVATE");
  });
});

describe("classificação da resposta", () => {
  const write = async (handler: () => Response | Promise<Response>) => {
    const api = starkFakeApi({ "POST /transfer": handler });
    return await fakeClient(api.fetcher, keys.privatePem).write("POST", "/transfer", {});
  };

  it("400 com errors é recusa firme, com a mensagem sem dado pessoal", async () => {
    const outcome = await write(() => refusal("invalidEmail", "Conta a@b.com recusada"));
    expect(outcome).toEqual({
      kind: "rejected",
      httpStatus: 400,
      codes: ["invalidEmail"],
      message: "Conta [email] recusada",
    });
  });

  it("500, corpo ilegível e 400 sem errors são incerteza numa escrita", async () => {
    const uncertain = { kind: "uncertain", reason: "UNREADABLE_RESPONSE" };
    expect(await write(() => new Response("{}", { status: 500 }))).toEqual(uncertain);
    expect(await write(() => new Response("<html>", { status: 200 }))).toEqual(uncertain);
    expect(await write(() => new Response("{}", { status: 400 }))).toEqual(uncertain);
  });

  it("timeout e conexão perdida são incerteza, nunca exceção", async () => {
    const hanging: typeof fetch = (_input, init) =>
      new Promise((_resolve, reject) => {
        init?.signal?.addEventListener("abort", () => reject(new Error("abortado")));
      });
    const client = fakeClient(hanging, keys.privatePem, 5);
    expect(await client.write("POST", "/transfer", {})).toEqual({
      kind: "uncertain",
      reason: "TIMEOUT",
    });
    expect(await write(timeoutError)).toEqual({ kind: "uncertain", reason: "CONNECTION_LOST" });
  });

  it("leitura recusada vira erro firme", async () => {
    const api = starkFakeApi({ "GET /balance": () => refusal("invalidId", "Não existe") });
    await expect(fakeClient(api.fetcher, keys.privatePem).read("/balance")).rejects.toThrow(
      StarkRejectedError,
    );
  });
});

describe("referência e dinheiro", () => {
  it("referência é estável, url-safe e minúscula", async () => {
    const reference = await starkReference("Chave Com Espaço/1");
    expect(reference).toMatch(/^eva-[0-9a-f]{32}$/);
    expect(await starkReference("Chave Com Espaço/1")).toBe(reference);
  });

  it("só aceita inteiro exato de centavos", () => {
    expect(centsToStarkAmount(1234n)).toBe(1234);
    expect(starkAmountToCents(-1234)).toBe(-1234n);
    expect(() => centsToStarkAmount(0n)).toThrow(StarkMoneyError);
    expect(() => centsToStarkAmount(2n ** 53n)).toThrow(StarkMoneyError);
    expect(() => starkAmountToCents(1.5)).toThrow(StarkMoneyError);
    expect(() => starkAmountToCents("100")).toThrow(StarkMoneyError);
  });
});

describe("chave pública", () => {
  const route = (pem: string) => () =>
    ok({ cursor: null, publicKeys: [{ content: pem, created: "2020-03-27T03:31:00+00:00" }] });
  const content = new TextEncoder().encode("corpo");

  it("lê sem credencial, uma vez, no ambiente pedido", async () => {
    const api = starkFakeApi({ "GET /public-key": route(keys.publicPem) });
    const source = starkPublicKeys({ environment: "sandbox", fetcher: api.fetcher });
    const signature = keys.sign("corpo");
    expect(await verifyStarkSignature(content, signature, source)).toBe(true);
    expect(await verifyStarkSignature(content, signature, source)).toBe(true);
    expect(api.calls).toHaveLength(1);
    expect(api.calls[0].query.get("limit")).toBe("1");
    expect(api.calls[0].headers["access-signature"]).toBeUndefined();
  });

  it("depois de uma rotação confere de novo com a chave vigente", async () => {
    const next = newKeyPair();
    let pem = keys.publicPem;
    const api = starkFakeApi({ "GET /public-key": () => route(pem)() });
    const source = starkPublicKeys({ environment: "sandbox", fetcher: api.fetcher });
    await source.current();
    pem = next.publicPem;
    expect(await verifyStarkSignature(content, next.sign("corpo"), source)).toBe(true);
    expect(api.calls).toHaveLength(2);
  });

  it("resposta sem chave é indisponibilidade, não assinatura ruim", async () => {
    const api = starkFakeApi({ "GET /public-key": () => ok({ publicKeys: [] }) });
    const source = starkPublicKeys({ environment: "sandbox", fetcher: api.fetcher });
    await expect(source.current()).rejects.toThrow(StarkPublicKeyUnavailableError);
  });
});

describe("openStarkConnection", () => {
  const secret = JSON.stringify({ accessId: FAKE_ACCESS_ID, privateKey: keys.privatePem });
  const rpc = (overrides: Record<string, unknown> = {}) =>
    vi.fn(async (name: string) => {
      if (name === "eva_bank_connection_resolve") {
        return {
          data: {
            billingAccountId: "conta-1",
            accountRef: "ws-1",
            credentialSecretName: "stark/ws-1",
          },
          error: null,
        };
      }
      return {
        data: {
          gateway: "stark",
          empresaId: "empresa-1",
          accountRef: "ws-1",
          environment: "sandbox",
          apiKey: secret,
          ...overrides,
        },
        error: null,
      };
    });
  const scope = { empresaId: "empresa-1", environment: "sandbox" } as const;

  it("devolve cliente, workspace e conexão, sem a chave no retorno", async () => {
    const service = { rpc: rpc() };
    const opened = await openStarkConnection(service, scope);
    expect(opened.workspaceId).toBe("ws-1");
    expect(opened.connection).toEqual({
      empresaId: "empresa-1",
      providerCode: "stark",
      environment: "sandbox",
      credentialSecretName: "stark/ws-1",
    });
    expect(service.rpc).toHaveBeenCalledTimes(1);
    await opened.client.authenticate();
    expect(service.rpc).toHaveBeenCalledTimes(2);
    expect(JSON.stringify(opened)).not.toContain("PRIVATE");
  });

  it("segredo de outra empresa não vira credencial", async () => {
    const opened = await openStarkConnection({ rpc: rpc({ empresaId: "empresa-2" }) }, scope);
    await expect(opened.client.authenticate()).rejects.toThrow("indisponível");
  });

  it("segredo fora do formato não aparece na mensagem", async () => {
    const opened = await openStarkConnection({ rpc: rpc({ apiKey: "valor-do-cofre" }) }, scope);
    const error = await opened.client.authenticate().catch((failure: Error) => failure);
    expect(String(error)).toContain("formato");
    expect(String(error)).not.toContain("valor-do-cofre");
  });
});
