import { describe, expect, it } from "vitest";
import { clientIp } from "../../supabase/functions/_shared/lead-intake.ts";
import { requestIp } from "../../supabase/functions/gestor-public-payment-portal/portal-security.ts";

// O limite por IP das entradas públicas só pode confiar no cabeçalho que a
// borda (Cloudflare) sobrescreve. O x-forwarded-for é escolhido pelo cliente.
function req(headers: Record<string, string>): Request {
  return new Request("https://exemplo.test/", { method: "POST", headers });
}

describe("limite por IP das entradas públicas", () => {
  it("portal de pagamento usa o IP da borda mesmo com x-forwarded-for forjado", () => {
    const r = req({ "cf-connecting-ip": "203.0.113.7", "x-forwarded-for": "1.2.3.4" });
    expect(requestIp(r)).toBe("203.0.113.7");
  });

  it("portal de pagamento ignora x-forwarded-for sem o cabeçalho da borda", () => {
    expect(requestIp(req({ "x-forwarded-for": "1.2.3.4, 5.6.7.8" }))).toBe("unknown");
    expect(requestIp(req({ "x-forwarded-for": "9.9.9.9" }))).toBe("unknown");
  });

  it("trocar o x-forwarded-for não muda a chave do limite", () => {
    const a = requestIp(req({ "cf-connecting-ip": "203.0.113.7", "x-forwarded-for": "1.1.1.1" }));
    const b = requestIp(req({ "cf-connecting-ip": "203.0.113.7", "x-forwarded-for": "2.2.2.2" }));
    expect(a).toBe(b);
  });

  it("captação de leads usa só o IP da borda", () => {
    expect(clientIp(req({ "cf-connecting-ip": " 203.0.113.9 " }))).toBe("203.0.113.9");
    expect(clientIp(req({ "cf-connecting-ip": "203.0.113.9", "x-forwarded-for": "1.2.3.4" }))).toBe(
      "203.0.113.9",
    );
    expect(clientIp(req({ "x-forwarded-for": "1.2.3.4" }))).toBeNull();
    expect(clientIp(req({}))).toBeNull();
  });
});
