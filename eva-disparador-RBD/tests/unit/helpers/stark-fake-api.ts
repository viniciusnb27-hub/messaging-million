// fetch simulado da Stark, nos formatos da doc oficial. Nenhuma chamada de rede.
// As chaves nascem em cada execução: nenhum PEM fica escrito no repositório.
import { generateKeyPairSync, sign as signBytes, verify as verifyBytes } from "node:crypto";
import { StarkClient } from "../../../supabase/functions/_shared/payments/stark-client.ts";

export const FAKE_ACCESS_ID = "project/5656565656565656";
export const OWN_WORKSPACE = "5083989094170624";

export function newKeyPair() {
  const { privateKey, publicKey } = generateKeyPairSync("ec", { namedCurve: "secp256k1" });
  return {
    privatePem: privateKey.export({ format: "pem", type: "sec1" }).toString(),
    publicPem: publicKey.export({ format: "pem", type: "spki" }).toString(),
    /** O que a Stark faz: assina os bytes do corpo com a chave dela. */
    sign: (content: string) =>
      signBytes("sha256", Buffer.from(content), privateKey).toString("base64"),
    verify: (content: string, signature: string) =>
      verifyBytes("sha256", Buffer.from(content), publicKey, Buffer.from(signature, "base64")),
  };
}

export interface FakeCall {
  method: string;
  path: string;
  query: URLSearchParams;
  headers: Record<string, string>;
  rawBody: string;
  body: Record<string, unknown>;
}

type Handler = (call: FakeCall) => Response | Promise<Response>;

export const ok = (body: unknown): Response => new Response(JSON.stringify(body), { status: 200 });

export const refusal = (code: string, message: string): Response =>
  new Response(JSON.stringify({ errors: [{ code, message }] }), { status: 400 });

export const timeoutError = (): Promise<Response> =>
  Promise.reject(new DOMException("Aborted", "AbortError"));

/** Responde por "METHOD /caminho" ou "METHOD /recurso/:id" e guarda cada chamada. */
export function starkFakeApi(routes: Record<string, Handler>) {
  const calls: FakeCall[] = [];
  const fetcher: typeof fetch = async (input, init) => {
    const url = new URL(String(input));
    const rawBody = typeof init?.body === "string" ? init.body : "";
    const call: FakeCall = {
      method: init?.method ?? "GET",
      path: decodeURIComponent(url.pathname.replace(/^\/v2/, "")),
      query: url.searchParams,
      headers: Object.fromEntries(new Headers(init?.headers).entries()),
      rawBody,
      body: rawBody ? (JSON.parse(rawBody) as Record<string, unknown>) : {},
    };
    calls.push(call);
    const route =
      routes[`${call.method} ${call.path}`] ??
      routes[`${call.method} ${call.path.replace(/\/[^/]+$/, "/:id")}`];
    if (!route) throw new Error(`Rota sem resposta: ${call.method} ${call.path}`);
    return await route(call);
  };
  return { calls, fetcher };
}

export function fakeClient(fetcher: typeof fetch, privatePem: string, timeoutMs?: number) {
  return new StarkClient({
    environment: "sandbox",
    credentials: async () => ({ accessId: FAKE_ACCESS_ID, privateKey: privatePem }),
    fetcher,
    now: () => 1_700_000_000_000,
    ...(timeoutMs ? { timeoutMs } : {}),
  });
}
