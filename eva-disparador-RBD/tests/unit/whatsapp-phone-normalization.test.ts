import { describe, expect, it } from "vitest";
import { normalizeBrazilianWhatsAppPhone } from "../../src/lib/whatsapp-phone";

describe("normalizeBrazilianWhatsAppPhone", () => {
  it("returns canonical digits only for accepted Brazilian mobile inputs", () => {
    expect(normalizeBrazilianWhatsAppPhone("41992345678")).toEqual({
      ok: true,
      canonical: "5541992345678",
    });
    expect(normalizeBrazilianWhatsAppPhone("+55 (41) 99995-5316@s.whatsapp.net")).toEqual({
      ok: true,
      canonical: "5541999955316",
    });
  });

  it("does not silently invent a ninth digit or substitute digits", () => {
    expect(normalizeBrazilianWhatsAppPhone("554199955316")).toEqual({
      ok: false,
      error: "Número com +55 sem o nono dígito; revise antes de importar.",
    });
    expect(normalizeBrazilianWhatsAppPhone("41998987423")).toEqual({
      ok: true,
      canonical: "5541998987423",
    });
    expect(normalizeBrazilianWhatsAppPhone("41996987423")).toEqual({
      ok: true,
      canonical: "5541996987423",
    });
  });

  it("rejects non-mobile or malformed input", () => {
    expect(normalizeBrazilianWhatsAppPhone("123")).toEqual({
      ok: false,
      error: "Informe um celular brasileiro válido com DDD.",
    });
  });
});
