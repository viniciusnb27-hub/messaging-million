import { createHash, createHmac } from "node:crypto";
import { describe, expect, it } from "vitest";
import { sha256 as gestorSha256 } from "../../supabase/functions/_shared/gestor/crypto";
import { constantTimeEqual, hmacSha256 } from "../../supabase/functions/_shared/gestor/hmac";
import {
  bytesToHex,
  hmacSha256Hex,
  sha256Hex,
  timingSafeEqualText,
} from "../../supabase/functions/_shared/hash";
import { constantTimeEqual as metaSocialEqual } from "../../supabase/functions/_shared/meta-social";

// Implementação que cada Edge carregava antes de existir _shared/hash.ts.
async function legacySha256Hex(value: string): Promise<string> {
  const digest = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(value));
  return [...new Uint8Array(digest)].map((byte) => byte.toString(16).padStart(2, "0")).join("");
}

describe("_shared/hash", () => {
  it("converte bytes em hexadecimal minúsculo com dois dígitos por byte", () => {
    expect(bytesToHex(new Uint8Array([0, 1, 15, 16, 255]))).toBe("00010f10ff");
    expect(bytesToHex(new Uint8Array([171, 205]).buffer)).toBe("abcd");
    expect(bytesToHex(new Uint8Array())).toBe("");
  });

  it("calcula o SHA-256 igual ao vetor conhecido e à implementação antiga", async () => {
    expect(await sha256Hex("abc")).toBe(
      "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",
    );
    for (const value of ["", "olá, açaí ✓", "11999990000", "x".repeat(5000)]) {
      expect(await sha256Hex(value)).toBe(await legacySha256Hex(value));
      expect(await sha256Hex(value)).toBe(createHash("sha256").update(value).digest("hex"));
    }
  });

  it("calcula o HMAC-SHA-256 igual ao vetor conhecido e ao node:crypto", async () => {
    expect(await hmacSha256Hex("key", "The quick brown fox jumps over the lazy dog")).toBe(
      "f7bc83f430538424b13298e6aa6fb143ef4d59a14946175997479dbc2d1a3cd8",
    );
    for (const [secret, message] of [
      ["segredo", "company.cnpj.lookup\n12345678000190"],
      ["ç".repeat(100), ""],
    ]) {
      expect(await hmacSha256Hex(secret, message)).toBe(
        createHmac("sha256", secret).update(message).digest("hex"),
      );
    }
  });

  it("mantém os nomes antigos de gestor/crypto e gestor/hmac com o mesmo resultado", async () => {
    expect(await gestorSha256("abc")).toBe(await sha256Hex("abc"));
    expect(await hmacSha256("segredo", new TextEncoder().encode("corpo"))).toBe(
      createHmac("sha256", "segredo").update("corpo").digest("hex"),
    );
  });

  it("compara textos igual a ===, inclusive tamanhos diferentes e acentos", () => {
    const samples = [
      "",
      "a",
      "abc",
      "abd",
      "abcd",
      "ç",
      "çã",
      "😀",
      "\u0000",
      "a\u0000",
      "sha256=ab",
    ];
    for (const left of samples) {
      for (const right of samples) {
        expect(timingSafeEqualText(left, right)).toBe(left === right);
      }
    }
  });

  it("dá o mesmo resultado das cópias antigas (code unit e UTF-8 com preenchimento)", () => {
    const legacyCodeUnit = (a: string, b: string) => {
      if (a.length !== b.length) return false;
      let diff = 0;
      for (let i = 0; i < a.length; i += 1) diff |= a.charCodeAt(i) ^ b.charCodeAt(i);
      return diff === 0;
    };
    const legacyUtf8 = (a: string, b: string) => {
      const x = new TextEncoder().encode(a);
      const y = new TextEncoder().encode(b);
      let diff = x.length ^ y.length;
      for (let i = 0; i < Math.max(x.length, y.length); i += 1) diff |= (x[i] ?? 0) ^ (y[i] ?? 0);
      return diff === 0;
    };
    const hex = "0123456789abcdef".repeat(4);
    const samples = ["", hex, hex.slice(1), `${hex}0`, hex.replace("0", "1"), "çã", "token-123"];
    for (const left of samples) {
      for (const right of samples) {
        const expected = timingSafeEqualText(left, right);
        expect(expected).toBe(legacyCodeUnit(left, right));
        expect(expected).toBe(legacyUtf8(left, right));
        expect(constantTimeEqual(left, right)).toBe(expected);
        expect(metaSocialEqual(left, right)).toBe(expected);
      }
    }
  });
});
