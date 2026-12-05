import { describe, expect, it, vi } from "vitest";

vi.mock("https://esm.sh/zod@4.4.3", async () => await import("zod"));

const { extractCtwaReferral } = await import("../../supabase/functions/_shared/whatsapp-ctwa");

describe("extractCtwaReferral", () => {
  it("reads the whatsmeow externalAdReply inside contextInfo", () => {
    const msg = {
      chatid: "5541999990000@s.whatsapp.net",
      content: {
        text: "Olá",
        contextInfo: {
          externalAdReply: {
            title: "MobiMedical",
            sourceType: "ad",
            sourceID: "120210000000001",
            sourceURL: "https://fb.me/abc",
            ctwaClid: "Afc-clid_123",
          },
        },
      },
    };
    expect(extractCtwaReferral(msg)).toEqual({
      adId: "120210000000001",
      sourceType: "ad",
      sourceUrl: "https://fb.me/abc",
      ctwaClid: "Afc-clid_123",
    });
  });

  it("accepts the camelCase variant without contextInfo", () => {
    expect(
      extractCtwaReferral({ externalAdReply: { sourceId: "987", sourceUrl: "http://x.example" } }),
    ).toEqual({ adId: "987", sourceType: null, sourceUrl: "http://x.example", ctwaClid: null });
  });

  it("reads the official API referral", () => {
    expect(
      extractCtwaReferral({
        message: {
          referral: {
            source_id: "555",
            source_type: "ad",
            source_url: "https://fb.me/z",
            ctwa_clid: "clid",
          },
        },
      }),
    ).toEqual({ adId: "555", sourceType: "ad", sourceUrl: "https://fb.me/z", ctwaClid: "clid" });
  });

  it("drops invalid optional fields but keeps the ad", () => {
    expect(
      extractCtwaReferral({
        externalAdReply: {
          sourceID: "42",
          sourceURL: "javascript:alert(1)",
          ctwaClid: "x".repeat(501),
          sourceType: 7,
        },
      }),
    ).toEqual({ adId: "42", sourceType: null, sourceUrl: null, ctwaClid: null });
  });

  it("returns null for garbage", () => {
    for (const value of [
      null,
      undefined,
      "texto",
      42,
      [],
      {},
      { externalAdReply: "x" },
      { externalAdReply: { title: "sem id" } },
      { externalAdReply: { sourceID: "id com espaço e ; drop" } },
      { externalAdReply: { sourceID: "1".repeat(101) } },
      { referral: { source_id: "" } },
    ]) {
      expect(extractCtwaReferral(value)).toBeNull();
    }
  });

  it("stops at depth 6", () => {
    const nest = (levels: number) => {
      let node: Record<string, unknown> = { externalAdReply: { sourceID: "77" } };
      for (let i = 0; i < levels; i++) node = { child: node };
      return node;
    };
    expect(extractCtwaReferral(nest(6))?.adId).toBe("77");
    expect(extractCtwaReferral(nest(7))).toBeNull();
  });

  it("never throws on hostile objects", () => {
    const hostile = {};
    Object.defineProperty(hostile, "externalAdReply", {
      enumerable: true,
      get() {
        throw new Error("boom");
      },
    });
    const cyclic: Record<string, unknown> = {};
    cyclic.self = cyclic;
    expect(extractCtwaReferral(hostile)).toBeNull();
    expect(extractCtwaReferral(cyclic)).toBeNull();
  });
});
