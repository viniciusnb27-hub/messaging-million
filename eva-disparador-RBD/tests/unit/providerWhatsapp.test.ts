import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import {
  ProviderError,
  createInstance,
  getInstanceStatus,
  sendText,
} from "../../supabase/functions/_shared/whatsappProvider";

const device = {
  provider: "uazapi" as const,
  api_url: "https://provider.example",
  admin_token: "admin-secret",
  instance_token: "instance-secret",
  instance_name: "eva-instance",
};

describe("whatsapp provider reliability", () => {
  beforeEach(() => {
    vi.restoreAllMocks();
  });

  afterEach(() => {
    vi.useRealTimers();
  });

  it("recovers duplicate uazapi create-instance responses without exposing tokens", async () => {
    vi.stubGlobal(
      "fetch",
      vi.fn().mockResolvedValue(
        new Response(
          JSON.stringify({
            message: "instance already exists",
            token: "fresh-instance-token",
            owner: "5511999999999",
          }),
          { status: 409, headers: { "Content-Type": "application/json" } },
        ),
      ),
    );

    const result = await createInstance(device);

    expect(result.instance_token).toBe("fresh-instance-token");
    expect(result.raw).toEqual({
      message: "instance already exists",
      token: "[redacted]",
      owner: "[redacted]",
    });
  });

  it("keeps campaign cadence out of provider delay while allowing presence delay explicitly", async () => {
    const fetchMock = vi
      .fn()
      .mockImplementation(
        async () => new Response(JSON.stringify({ messageid: "msg-1" }), { status: 200 }),
      );
    vi.stubGlobal("fetch", fetchMock);

    await sendText(device, "5511999999999", "hello", 45_000);
    await sendText(device, "5511999999999", "hello", { presenceDelayMs: 1_250 });

    const legacyBody = JSON.parse(String(fetchMock.mock.calls[0]?.[1]?.body));
    const explicitDelayBody = JSON.parse(String(fetchMock.mock.calls[1]?.[1]?.body));

    expect(legacyBody).toEqual({
      number: "5511999999999",
      text: "hello",
    });
    expect(explicitDelayBody).toEqual({
      number: "5511999999999",
      text: "hello",
      delay: 1250,
    });
  });

  it("turns provider timeouts into structured unknown failures", async () => {
    vi.useFakeTimers();
    vi.stubGlobal(
      "fetch",
      vi.fn((_url, init) => {
        const signal = init?.signal as AbortSignal | undefined;
        return new Promise((_resolve, reject) => {
          signal?.addEventListener("abort", () => {
            reject(new DOMException("This operation was aborted", "AbortError"));
          });
        });
      }),
    );

    const pending = sendText(device, "5511999999999", "hello", { requestTimeoutMs: 5 });
    const expectation = expect(pending).rejects.toMatchObject<Partial<ProviderError>>({
      status: 504,
      category: "timeout",
      outcome: "unknown",
    });
    await vi.advanceTimersByTimeAsync(10);
    await expectation;
  });

  it("normalizes health diagnostics and sanitizes provider status payloads", async () => {
    vi.stubGlobal(
      "fetch",
      vi.fn().mockResolvedValue(
        new Response(
          JSON.stringify({
            status: "disconnected",
            owner: "5511999999999",
            message: "device disconnected",
          }),
          { status: 200, headers: { "Content-Type": "application/json" } },
        ),
      ),
    );

    const result = await getInstanceStatus(device);

    expect(result.status).toBe("disconnected");
    expect(result.diagnostic).toEqual({
      state: "disconnected",
      category: "disconnected",
      canSend: false,
      providerStatus: "disconnected",
      message: "Provider is disconnected.",
    });
    expect(result.raw).toEqual({
      status: "disconnected",
      owner: "[redacted]",
      message: "device disconnected",
    });
  });
});
