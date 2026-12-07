import { createHmac } from "node:crypto";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

const runtime = vi.hoisted(() => ({
  handler: null as ((request: Request) => Promise<Response>) | null,
  env: {} as Record<string, string>,
  createServiceClient: vi.fn(() => ({})),
}));

vi.mock("https://esm.sh/zod@4.4.3", async () => await import("zod"));
vi.mock("https://deno.land/std@0.168.0/http/server.ts", () => ({
  serve: (handler: (request: Request) => Promise<Response>) => {
    runtime.handler = handler;
  },
}));
vi.mock("../../supabase/functions/_shared/inbound.ts", () => ({
  dispatchInboundMessage: vi.fn(),
}));
vi.mock("../../supabase/functions/_shared/outbound-receipt.ts", () => ({
  receiptDecisionFromMessage: vi.fn(),
}));
vi.mock("../../supabase/functions/_shared/ads-credentials.ts", () => ({
  adsEnv: async () => ({ env: (name: string) => runtime.env[name] }),
}));
vi.mock("../../supabase/functions/_shared/request-security.ts", () => {
  class HttpError extends Error {
    constructor(
      public status: number,
      public code: string,
      message: string,
    ) {
      super(message);
    }
  }
  return {
    HttpError,
    createServiceClient: runtime.createServiceClient,
    logEvent: vi.fn(),
    readLimitedText: (request: Request) => request.text(),
    errorResponse: (_request: Request, error: unknown) =>
      new Response(JSON.stringify({ code: error instanceof HttpError ? error.code : "internal" }), {
        status: error instanceof HttpError ? error.status : 500,
      }),
  };
});

await import("../../supabase/functions/whatsapp-cloud-webhook/index");

const rawBody = '{ "object": "whatsapp_business_account", "entry": [] }';
const secret = "synthetic-app-secret";
const signature = `sha256=${createHmac("sha256", secret).update(rawBody).digest("hex")}`;

async function deliver(signed = true) {
  if (!runtime.handler) throw new Error("Webhook não registrado pelo teste.");
  return runtime.handler(
    new Request("https://eva.example.test/functions/v1/whatsapp-cloud-webhook", {
      method: "POST",
      headers: {
        "Content-Type": "application/json",
        "X-Hub-Signature-256": signed ? signature : "sha256=bad",
      },
      body: rawBody,
    }),
  );
}

describe("repasse do webhook ao Messaging Million", () => {
  beforeEach(() => {
    runtime.env = {
      WHATSAPP_CLOUD_APP_SECRET: secret,
      MESSAGING_MILLION_URL: "https://mm.example.test",
      MESSAGING_MILLION_API_KEY: "synthetic-key",
    };
    runtime.createServiceClient.mockClear();
    vi.stubGlobal("Deno", { env: { get: (name: string) => runtime.env[name] } });
  });
  afterEach(() => vi.unstubAllGlobals());

  it("só confirma depois do repasse, conservando os bytes e a assinatura", async () => {
    const fetchMock = vi.fn(async () => new Response("{}", { status: 200 }));
    vi.stubGlobal("fetch", fetchMock);
    expect((await deliver()).status).toBe(200);
    expect(fetchMock).toHaveBeenCalledWith(
      "https://mm.example.test/webhooks/whatsapp",
      expect.objectContaining({
        method: "POST",
        body: rawBody,
        headers: { "Content-Type": "application/json", "X-Hub-Signature-256": signature },
        redirect: "error",
      }),
    );
    expect(runtime.createServiceClient).toHaveBeenCalledOnce();
  });

  it.each(["http", "network"])(
    "devolve 503 e permite repetição se houver falha %s",
    async (failure) => {
      const fetchMock = vi.fn(async () => {
        if (failure === "network") throw new TypeError("synthetic network failure");
        return new Response("{}", { status: 503 });
      });
      vi.stubGlobal("fetch", fetchMock);
      const response = await deliver();
      expect(response.status).toBe(503);
      expect(await response.json()).toEqual({ code: "messaging_million_unavailable" });
      expect(runtime.createServiceClient).not.toHaveBeenCalled();

      fetchMock.mockResolvedValueOnce(new Response("{}", { status: 200 }));
      expect((await deliver()).status).toBe(200);
      expect(fetchMock).toHaveBeenCalledTimes(2);
    },
  );

  it("recusa assinatura inválida antes de repassar", async () => {
    const fetchMock = vi.fn();
    vi.stubGlobal("fetch", fetchMock);
    expect((await deliver(false)).status).toBe(401);
    expect(fetchMock).not.toHaveBeenCalled();
    expect(runtime.createServiceClient).not.toHaveBeenCalled();
  });

  it("preserva o webhook legado quando MM não foi configurado", async () => {
    delete runtime.env.MESSAGING_MILLION_URL;
    delete runtime.env.MESSAGING_MILLION_API_KEY;
    const fetchMock = vi.fn();
    vi.stubGlobal("fetch", fetchMock);
    expect((await deliver()).status).toBe(200);
    expect(fetchMock).not.toHaveBeenCalled();
  });

  it.each(["missing_key", "invalid_url"])(
    "não confirma uma configuração parcial: %s",
    async (failure) => {
      if (failure === "missing_key") delete runtime.env.MESSAGING_MILLION_API_KEY;
      else runtime.env.MESSAGING_MILLION_URL = "http://unsafe.example.test";
      const fetchMock = vi.fn();
      vi.stubGlobal("fetch", fetchMock);
      const response = await deliver();
      expect(response.status).toBe(503);
      expect(await response.json()).toEqual({ code: "messaging_million_not_configured" });
      expect(fetchMock).not.toHaveBeenCalled();
      expect(runtime.createServiceClient).not.toHaveBeenCalled();
    },
  );
});
