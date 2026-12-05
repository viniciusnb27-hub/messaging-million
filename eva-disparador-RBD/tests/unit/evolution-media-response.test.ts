import { describe, expect, it } from "vitest";

import { decodeEvolutionMediaResponse } from "../../supabase/functions/_shared/evolution-media-response.ts";

const base64 = (value: string) => btoa(value);

describe("private Evolution media response decoder", () => {
  it("accepts bounded base64, normalizes MIME, and calculates a stable digest", async () => {
    const result = await decodeEvolutionMediaResponse(
      { base64: base64("voice"), mimetype: "audio/ogg; codecs=opus" },
      { declaredMimeType: "audio/ogg" },
    );

    expect(result).toMatchObject({
      status: "accepted",
      mimeType: "audio/ogg",
      byteLength: 5,
      sha256: "c57d7e92019708b614c90fa3685cd644f543a60153fb99ec9b67c381a245fb2a",
    });
    if (result.status === "accepted") expect(new TextDecoder().decode(result.bytes)).toBe("voice");
  });

  it("fails closed for URLs, whitespace, malformed or missing base64", async () => {
    for (const response of [
      {},
      { base64: "data:audio/ogg;base64,d m9pY2U=" },
      { base64: "d m9pY2U=" },
      { base64: "d29pY2U" },
      { base64: "d29pY2U!" },
    ]) {
      await expect(
        decodeEvolutionMediaResponse(response, { declaredMimeType: "audio/ogg" }),
      ).resolves.toMatchObject({ status: "rejected" });
    }
  });

  it("rejects unsupported or conflicting MIME declarations", async () => {
    await expect(
      decodeEvolutionMediaResponse({ base64: base64("voice") }, { declaredMimeType: "image/png" }),
    ).resolves.toEqual({ status: "rejected", reason: "unsupported_mime_type" });
    await expect(
      decodeEvolutionMediaResponse(
        { base64: base64("voice"), mimeType: "audio/mpeg" },
        { declaredMimeType: "audio/ogg" },
      ),
    ).resolves.toEqual({ status: "rejected", reason: "mime_type_mismatch" });
  });

  it("allows authenticated UAZAPI to refine between supported audio MIME types", async () => {
    await expect(
      decodeEvolutionMediaResponse(
        { base64: base64("voice"), mimeType: "audio/mpeg" },
        { declaredMimeType: "audio/ogg", allowSupportedAudioMimeCorrection: true },
      ),
    ).resolves.toMatchObject({ status: "accepted", mimeType: "audio/mpeg" });
  });

  it("bounds decoded bytes before allocation and validates a supplied digest", async () => {
    await expect(
      decodeEvolutionMediaResponse(
        { base64: base64("voice") },
        { declaredMimeType: "audio/ogg", maxBytes: 4 },
      ),
    ).resolves.toEqual({ status: "rejected", reason: "media_too_large" });
    await expect(
      decodeEvolutionMediaResponse(
        { base64: base64("voice") },
        { declaredMimeType: "audio/ogg", expectedSha256: "0".repeat(64) },
      ),
    ).resolves.toEqual({ status: "rejected", reason: "hash_mismatch" });
  });
});
