import { describe, expect, it } from "vitest";
import { readJson, requestIp } from "../../supabase/functions/_shared/patient-self-registration.ts";

describe("patient self-registration bounded request helpers", () => {
  it("parses a valid bounded JSON body", async () => {
    const request = new Request("https://unit.invalid", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ ok: true }),
    });

    await expect(readJson(request)).resolves.toEqual({ ok: true });
  });

  it("rejects a declared oversized body before consuming it", async () => {
    const body = new ReadableStream<Uint8Array>({
      pull(controller) {
        controller.enqueue(new Uint8Array([123]));
      },
    });
    const request = new Request("https://unit.invalid", {
      method: "POST",
      headers: { "Content-Length": "4097" },
      body,
      // Node's Fetch implementation requires this for streaming request bodies.
      duplex: "half",
    } as RequestInit & { duplex: "half" });

    await expect(readJson(request)).rejects.toThrow("payload_too_large");
  });

  it("cancels a chunked body as soon as it exceeds the bound", async () => {
    let cancelled = false;
    const body = new ReadableStream<Uint8Array>({
      start(controller) {
        controller.enqueue(new Uint8Array(3_000));
        controller.enqueue(new Uint8Array(2_000));
      },
      cancel() {
        cancelled = true;
      },
    });
    const request = new Request("https://unit.invalid", {
      method: "POST",
      body,
      duplex: "half",
    } as RequestInit & { duplex: "half" });

    await expect(readJson(request)).rejects.toThrow("payload_too_large");
    expect(cancelled).toBe(true);
  });

  it("uses the edge client-IP header and never trusts X-Forwarded-For", () => {
    expect(
      requestIp(
        new Request("https://unit.invalid", {
          headers: {
            "cf-connecting-ip": "203.0.113.15",
            "x-forwarded-for": "198.51.100.99",
          },
        }),
      ),
    ).toBe("203.0.113.15");
    expect(
      requestIp(
        new Request("https://unit.invalid", {
          headers: { "x-forwarded-for": "198.51.100.99" },
        }),
      ),
    ).toBe("unknown");
  });
});
