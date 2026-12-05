// @vitest-environment node
import { createHmac } from "node:crypto";
import { describe, expect, it } from "vitest";
import {
  authenticateS2S,
  S2S_BODY_LIMIT_BYTES,
  S2S_PATH,
  S2SRequestError,
  type S2SAuthenticationOptions,
} from "../../supabase/functions/_shared/super-gestor-s2s.ts";

const SECRET = "s".repeat(32);
const NOW_SECONDS = 1_790_000_000;
const NONCE = "d4e86be2-6a96-4f8f-8f55-037513f1c851";
const payload = {
  tenant_slug: "eva-flow",
  organization_id: "c7600000-0000-4000-8000-000000000001",
};

function signature(timestamp: string, nonce: string, rawBody: string, secret = SECRET): string {
  return createHmac("sha256", secret)
    .update(["POST", S2S_PATH, timestamp, nonce, rawBody].join("\n"), "utf8")
    .digest("hex");
}

function makeRequest(
  rawBody: string,
  config: { timestamp?: string; nonce?: string; sig?: string; contentType?: string } = {},
) {
  const timestamp = config.timestamp ?? String(NOW_SECONDS);
  const nonce = config.nonce ?? NONCE;
  return new Request("https://eva.invalid/functions/v1/eva-public-data", {
    method: "POST",
    headers: {
      "content-type": config.contentType ?? "application/json",
      "x-yatta-timestamp": timestamp,
      "x-yatta-nonce": nonce,
      "x-yatta-signature": config.sig ?? signature(timestamp, nonce, rawBody),
    },
    body: rawBody,
  });
}

function dependencies(
  overrides: Partial<S2SAuthenticationOptions<unknown>> = {},
): S2SAuthenticationOptions<unknown> {
  const seen = new Set<string>();
  return {
    getSecret: () => SECRET,
    parseBody: (value) => value,
    consumeNonce: async (nonce) => {
      if (seen.has(nonce)) return false;
      seen.add(nonce);
      return true;
    },
    nowMs: () => NOW_SECONDS * 1000,
    ...overrides,
  };
}

describe("Super Gestor S2S request authentication", () => {
  it("verifies HMAC over the exact raw body and accepts the five-minute boundary", async () => {
    const rawBody =
      '{ "tenant_slug": "eva-flow", "organization_id": "c7600000-0000-4000-8000-000000000001" }\n';
    const timestamp = String(NOW_SECONDS - 300);
    const result = await authenticateS2S(makeRequest(rawBody, { timestamp }), dependencies());

    expect(result?.body).toEqual(payload);
  });

  it("rejects a signature computed over a reserialized body", async () => {
    const signedBody = JSON.stringify(payload);
    const transmittedBody = JSON.stringify(payload, null, 2);
    let consumed = false;
    const deps = dependencies({
      consumeNonce: async () => {
        consumed = true;
        return true;
      },
    });

    await expect(
      authenticateS2S(
        makeRequest(transmittedBody, {
          sig: signature(String(NOW_SECONDS), NONCE, signedBody),
        }),
        deps,
      ),
    ).rejects.toMatchObject({ status: 401, code: "invalid_signature" });
    expect(consumed).toBe(false);
  });

  it.each([-301, 301])(
    "rejects timestamps outside the ±300-second window (%i seconds)",
    async (offset) => {
      const body = JSON.stringify(payload);
      const timestamp = String(NOW_SECONDS + offset);

      await expect(
        authenticateS2S(makeRequest(body, { timestamp }), dependencies()),
      ).rejects.toMatchObject({ status: 401, code: "stale_signature" });
    },
  );

  it("rejects an invalid UUID nonce before consulting the replay guard", async () => {
    let consumed = false;

    await expect(
      authenticateS2S(
        makeRequest(JSON.stringify(payload), { nonce: "not-a-uuid" }),
        dependencies({
          consumeNonce: async () => {
            consumed = true;
            return true;
          },
        }),
      ),
    ).rejects.toMatchObject({ status: 401, code: "invalid_signature" });
    expect(consumed).toBe(false);
  });

  it("uses the replay guard and rejects a repeated nonce", async () => {
    const body = JSON.stringify(payload);
    const deps = dependencies();
    await authenticateS2S(makeRequest(body), deps);

    await expect(authenticateS2S(makeRequest(body), deps)).rejects.toMatchObject({
      status: 409,
      code: "replayed_request",
    });
  });

  it("caps streamed bodies at 16 KiB without relying on Content-Length", async () => {
    const body = new Uint8Array(S2S_BODY_LIMIT_BYTES + 1).fill(0x20);
    const stream = new ReadableStream<Uint8Array>({
      start(controller) {
        controller.enqueue(body);
        controller.close();
      },
    });
    const oversized = new Request("https://eva.invalid/functions/v1/eva-public-data", {
      method: "POST",
      headers: {
        "content-type": "application/json",
        "x-yatta-timestamp": String(NOW_SECONDS),
        "x-yatta-nonce": NONCE,
        "x-yatta-signature": "0".repeat(64),
      },
      body: stream,
      duplex: "half",
    } as RequestInit & { duplex: "half" });

    expect(oversized.headers.has("content-length")).toBe(false);
    await expect(authenticateS2S(oversized, dependencies())).rejects.toMatchObject({
      status: 413,
      code: "payload_too_large",
    });
  });

  it("leaves non-S2S requests to the authenticated user path", async () => {
    let secretRead = false;
    const plain = new Request("https://eva.invalid/functions/v1/eva-public-data", {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify(payload),
    });
    const result = await authenticateS2S(
      plain,
      dependencies({
        getSecret: () => {
          secretRead = true;
          return SECRET;
        },
      }),
    );

    expect(result).toBeNull();
    expect(secretRead).toBe(false);
  });

  it("rejects unsupported content types before reading the signed body", async () => {
    await expect(
      authenticateS2S(makeRequest("{}", { contentType: "text/plain" }), dependencies()),
    ).rejects.toMatchObject({ status: 415, code: "unsupported_media_type" });
  });

  it("rejects malformed UTF-8 before attempting HMAC verification", async () => {
    const invalidBody = new Uint8Array([0xff]);
    const malformed = new Request("https://eva.invalid/functions/v1/eva-public-data", {
      method: "POST",
      headers: {
        "content-type": "application/json",
        "x-yatta-timestamp": String(NOW_SECONDS),
        "x-yatta-nonce": NONCE,
        "x-yatta-signature": "0".repeat(64),
      },
      body: invalidBody,
    });
    let secretRead = false;

    await expect(
      authenticateS2S(
        malformed,
        dependencies({
          getSecret: () => {
            secretRead = true;
            return SECRET;
          },
        }),
      ),
    ).rejects.toMatchObject({ status: 400, code: "invalid_encoding" });
    expect(secretRead).toBe(false);
  });

  it("rejects invalid JSON after a valid signature and consumes its nonce", async () => {
    const rawBody = "{";
    let consumed = false;

    await expect(
      authenticateS2S(
        makeRequest(rawBody),
        dependencies({
          consumeNonce: async () => {
            consumed = true;
            return true;
          },
        }),
      ),
    ).rejects.toMatchObject({ status: 400, code: "invalid_json" });
    expect(consumed).toBe(true);
  });

  it("fails closed when the configured HMAC secret is too short", async () => {
    const rawBody = JSON.stringify(payload);
    const shortSecret = "short";

    await expect(
      authenticateS2S(
        makeRequest(rawBody, {
          sig: signature(String(NOW_SECONDS), NONCE, rawBody, shortSecret),
        }),
        dependencies({ getSecret: () => shortSecret }),
      ),
    ).rejects.toMatchObject({ status: 503, code: "s2s_not_configured" });
  });

  it("surfaces replay-store failures as service errors", async () => {
    await expect(
      authenticateS2S(
        makeRequest(JSON.stringify(payload)),
        dependencies({
          consumeNonce: async () => {
            throw new S2SRequestError(
              503,
              "replay_guard_unavailable",
              "Não foi possível validar a solicitação.",
            );
          },
        }),
      ),
    ).rejects.toMatchObject({ status: 503, code: "replay_guard_unavailable" });
  });

  it("preserves client payload validation errors", async () => {
    await expect(
      authenticateS2S(
        makeRequest("{}"),
        dependencies({
          parseBody: () => {
            throw new S2SRequestError(400, "invalid_payload", "Payload S2S inválido.");
          },
        }),
      ),
    ).rejects.toMatchObject({ status: 400, code: "invalid_payload" });
  });
});
