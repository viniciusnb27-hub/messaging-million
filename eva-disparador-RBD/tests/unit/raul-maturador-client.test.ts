import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import {
  provisionRaulInstance,
  RaulMaturadorError,
  removeRaulInstance,
} from "../../supabase/functions/_shared/raulMaturador";

const baseEnv: Record<string, string> = {
  AUTOMIND_CONNECT_URL: "https://automind.example/webhook/create",
  AUTOMIND_DISCONNECT_URL: "https://automind.example/webhook/remove",
  AUTOMIND_BASIC_AUTH: "test-user:test-pass",
  EVOLUTION_URL: "https://evolution.example",
  UAZAPI_URL: "https://uazapi.example",
};

function stubEnv(overrides: Record<string, string | undefined> = {}) {
  const values: Record<string, string | undefined> = { ...baseEnv, ...overrides };
  vi.stubGlobal("Deno", {
    env: {
      get: (name: string) => values[name],
    },
  });
}

describe("Raul maturador client", () => {
  beforeEach(() => {
    vi.restoreAllMocks();
    stubEnv();
  });

  afterEach(() => {
    vi.useRealTimers();
    vi.unstubAllGlobals();
  });

  it("provisions with the documented required fields and server-side Basic Auth", async () => {
    const fetchMock = vi.fn().mockResolvedValue(
      new Response(JSON.stringify({ accepted: true, token: "must-not-be-returned" }), {
        status: 200,
        headers: { "Content-Type": "application/json" },
      }),
    );
    vi.stubGlobal("fetch", fetchMock);

    const receipt = await provisionRaulInstance({
      provider: "uazapi",
      instanceName: "instance-1",
      token: "provider-secret",
    });

    expect(receipt).toEqual({
      ok: true,
      operation: "provision",
      provider: "uazapi",
      status: 200,
      responseKind: "json",
    });
    expect(fetchMock).toHaveBeenCalledTimes(1);
    const [url, init] = fetchMock.mock.calls[0];
    expect(url).toBe(baseEnv.AUTOMIND_CONNECT_URL);
    expect(init.method).toBe("POST");
    expect(init.headers.Authorization).toBe(`Basic ${btoa(baseEnv.AUTOMIND_BASIC_AUTH)}`);
    expect(init.headers["Content-Type"]).toBe("application/json");
    expect(JSON.parse(String(init.body))).toEqual({
      provider: "uazapi",
      url: baseEnv.UAZAPI_URL,
      instancia: "instance-1",
      token: "provider-secret",
    });
  });

  it("fails closed before fetch when the server-side Basic credential is absent", async () => {
    stubEnv({ AUTOMIND_BASIC_AUTH: undefined });
    const fetchMock = vi.fn();
    vi.stubGlobal("fetch", fetchMock);

    await expect(
      provisionRaulInstance({ provider: "uazapi", instanceName: "instance-1", token: "x" }),
    ).rejects.toMatchObject<Partial<RaulMaturadorError>>({
      code: "raul_configuration_missing",
      category: "configuration",
    });
    expect(fetchMock).not.toHaveBeenCalled();
  });

  it("rejects malformed server-side Basic configuration without reaching the webhook", async () => {
    stubEnv({ AUTOMIND_BASIC_AUTH: "not-a-basic-credential" });
    const fetchMock = vi.fn();
    vi.stubGlobal("fetch", fetchMock);

    await expect(
      provisionRaulInstance({ provider: "uazapi", instanceName: "instance-1", token: "x" }),
    ).rejects.toMatchObject<Partial<RaulMaturadorError>>({
      code: "raul_basic_auth_invalid",
      category: "configuration",
    });
    expect(fetchMock).not.toHaveBeenCalled();
  });

  it("removes through the Automind remove webhook, never through the provider URL", async () => {
    const fetchMock = vi.fn().mockResolvedValue(new Response("ok", { status: 200 }));
    vi.stubGlobal("fetch", fetchMock);

    await removeRaulInstance({ provider: "evolution", instanceName: "sales-1" });

    const [url, init] = fetchMock.mock.calls[0];
    expect(url).toBe(baseEnv.AUTOMIND_DISCONNECT_URL);
    expect(url).not.toBe(baseEnv.EVOLUTION_URL);
    expect(JSON.parse(String(init.body))).toEqual({
      url: baseEnv.EVOLUTION_URL,
      instancia: "sales-1",
    });
    expect(String(init.body)).not.toContain("token");
    expect(String(init.body)).not.toContain('provider"');
  });

  it("fails closed when the canonical provider URL is absent", async () => {
    stubEnv({ UAZAPI_URL: undefined });
    const fetchMock = vi.fn();
    vi.stubGlobal("fetch", fetchMock);

    await expect(
      provisionRaulInstance({ provider: "uazapi", instanceName: "instance-1", token: "x" }),
    ).rejects.toMatchObject<Partial<RaulMaturadorError>>({
      code: "raul_configuration_missing",
      category: "configuration",
    });
    expect(fetchMock).not.toHaveBeenCalled();
  });

  it("rejects non-HTTPS provider configuration before any external effect", async () => {
    stubEnv({ EVOLUTION_URL: "http://evolution.internal" });
    const fetchMock = vi.fn();
    vi.stubGlobal("fetch", fetchMock);

    await expect(
      provisionRaulInstance({ provider: "evolution", instanceName: "instance-1", token: "x" }),
    ).rejects.toMatchObject<Partial<RaulMaturadorError>>({
      code: "raul_provider_url_invalid",
      category: "configuration",
    });
    expect(fetchMock).not.toHaveBeenCalled();
  });

  it("blocks WAHA until EVA owns a governed WAHA runtime", async () => {
    const fetchMock = vi.fn();
    vi.stubGlobal("fetch", fetchMock);

    await expect(
      provisionRaulInstance({ provider: "waha", instanceName: "instance-1", token: "x" }),
    ).rejects.toMatchObject<Partial<RaulMaturadorError>>({
      code: "raul_provider_not_supported",
      category: "validation",
    });
    expect(fetchMock).not.toHaveBeenCalled();
  });

  it("does not expose an upstream credential-bearing body when auth is rejected", async () => {
    vi.stubGlobal(
      "fetch",
      vi.fn().mockResolvedValue(
        new Response(JSON.stringify({ token: "upstream-secret", authorization: "secret" }), {
          status: 401,
          headers: { "Content-Type": "application/json" },
        }),
      ),
    );

    let thrown: unknown;
    try {
      await provisionRaulInstance({
        provider: "uazapi",
        instanceName: "instance-1",
        token: "provider-secret",
      });
    } catch (error) {
      thrown = error;
    }

    expect(thrown).toMatchObject<Partial<RaulMaturadorError>>({
      code: "raul_auth_rejected",
      category: "authentication",
      status: 401,
    });
    const serialized = JSON.stringify(thrown);
    expect(serialized).not.toContain("upstream-secret");
    expect(serialized).not.toContain("provider-secret");
  });

  it("normalizes timeout as an unknown external outcome without retrying", async () => {
    vi.useFakeTimers();
    const fetchMock = vi.fn((_url, init) => {
      const signal = init?.signal as AbortSignal | undefined;
      return new Promise<Response>((_resolve, reject) => {
        signal?.addEventListener("abort", () => reject(new DOMException("aborted", "AbortError")));
      });
    });
    vi.stubGlobal("fetch", fetchMock);

    const pending = provisionRaulInstance(
      { provider: "uazapi", instanceName: "instance-1", token: "provider-secret" },
      { timeoutMs: 5 },
    );
    const expectation = expect(pending).rejects.toMatchObject<Partial<RaulMaturadorError>>({
      code: "raul_upstream_timeout",
      category: "timeout",
      status: 504,
    });

    await vi.advanceTimersByTimeAsync(10);
    await expectation;
    expect(fetchMock).toHaveBeenCalledTimes(1);
  });
});
