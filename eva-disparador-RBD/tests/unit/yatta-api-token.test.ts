import { describe, expect, it, vi } from "vitest";
import {
  createTokenHandler,
  readBodyLimited,
  sha256Hex,
  type TokenDeps,
} from "../../supabase/functions/yatta-api-token/core";

const URL_TOKEN = "https://eva.example.test/functions/v1/yatta-api-token";
const VALID = "grant_type=client_credentials&client_id=yat_test_1&client_secret=abc";

function post(body: string, contentType = "application/x-www-form-urlencoded") {
  return new Request(URL_TOKEN, {
    method: "POST",
    headers: { "content-type": contentType },
    body,
  });
}

function deps(overrides: Partial<TokenDeps> = {}): TokenDeps {
  return {
    enabled: true,
    allow: () => true,
    log: () => undefined,
    issue: async () => ({ scopes: ["usage.read"], expires_in: 3600 }),
    ...overrides,
  };
}

describe("emissão de token da Yatta API", () => {
  it("nasce desligada", async () => {
    const res = await createTokenHandler(deps({ enabled: false }))(post(VALID));
    expect(res.status).toBe(503);
  });

  it("emite token sem cache e manda só hashes ao banco", async () => {
    const issue = vi.fn(deps().issue);
    const res = await createTokenHandler(deps({ issue }))(post(`${VALID}&scope=usage.read`));
    const body = await res.json();
    expect(res.status).toBe(200);
    expect(res.headers.get("cache-control")).toBe("no-store");
    expect(body).toMatchObject({ token_type: "Bearer", expires_in: 3600, scope: "usage.read" });
    expect(body.access_token).toMatch(/^yat_at_[0-9a-f]{64}$/);
    const input = issue.mock.calls[0][0];
    expect(input.secretHash).toBe(await sha256Hex("abc"));
    expect(input.tokenHash).toBe(await sha256Hex(body.access_token));
    expect(JSON.stringify(input)).not.toContain(body.access_token);
  });

  it("recusa credencial inválida e permissão fora da credencial", async () => {
    const invalid = createTokenHandler(deps({ issue: async () => ({ error: "invalid_client" }) }));
    expect((await invalid(post(VALID))).status).toBe(401);
    const scope = createTokenHandler(deps({ issue: async () => ({ error: "invalid_scope" }) }));
    expect((await scope(post(VALID))).status).toBe(400);
  });

  it("recusa outro grant, corpo errado e falta de segredo", async () => {
    const handler = createTokenHandler(deps());
    expect((await handler(post("grant_type=password"))).status).toBe(400);
    expect((await handler(post("{}", "application/json"))).status).toBe(400);
    expect((await handler(post("grant_type=client_credentials&client_id=x"))).status).toBe(401);
    expect((await handler(new Request(URL_TOKEN))).status).toBe(405);
  });

  it("limita tentativas por credencial", async () => {
    const res = await createTokenHandler(deps({ allow: () => false }))(post(VALID));
    expect(res.status).toBe(429);
    expect(res.headers.get("retry-after")).toBe("60");
  });

  it("não vaza erro do banco", async () => {
    const log = vi.fn();
    const handler = createTokenHandler(
      deps({
        log,
        issue: async () => {
          throw new Error("senha do banco");
        },
      }),
    );
    const res = await handler(post(VALID));
    expect(res.status).toBe(503);
    expect(await res.text()).not.toContain("senha");
    expect(JSON.stringify(log.mock.calls)).not.toContain("senha");
  });
});

describe("leitura do corpo com teto", () => {
  it("recusa pelo content-length sem ler o corpo", async () => {
    const request = new Request("https://x/token", {
      method: "POST",
      headers: { "content-length": "999999" },
      body: "a",
    });
    expect(await readBodyLimited(request, 4096)).toBeNull();
    expect(request.bodyUsed).toBe(false);
  });

  it("corta o stream quando passa do limite mesmo sem content-length", async () => {
    const big = new Uint8Array(5000);
    const stream = new ReadableStream<Uint8Array>({
      start(controller) {
        controller.enqueue(big.subarray(0, 3000));
        controller.enqueue(big.subarray(3000));
        controller.close();
      },
    });
    const request = new Request("https://x/token", {
      method: "POST",
      body: stream,
      // @ts-expect-error duplex é exigido para corpo em stream no runtime
      duplex: "half",
    });
    expect(await readBodyLimited(request, 4096)).toBeNull();
  });

  it("devolve o texto quando cabe no limite", async () => {
    const request = new Request("https://x/token", { method: "POST", body: "grant_type=x" });
    expect(await readBodyLimited(request, 4096)).toBe("grant_type=x");
  });
});
