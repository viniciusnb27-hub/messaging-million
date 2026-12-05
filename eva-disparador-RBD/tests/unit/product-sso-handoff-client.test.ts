import { describe, expect, it } from "vitest";
import {
  canLaunchCardapioDigital,
  isCardapioDigitalSsoTarget,
  requestCardapioDigitalSsoHandoff,
} from "@/lib/eva/product-sso-handoff";

const token = "a".repeat(43);
const targetUrl = `https://cardapio.yattatecnologia.com/auth/sso?handoff=${token}`;

describe("Cardápio Digital product SSO client", () => {
  it("keeps the launch action disabled unless product, operation, and capability are all explicit", () => {
    expect(canLaunchCardapioDigital("planned", "empresa-1", ["product.mobipedidos.launch"])).toBe(
      false,
    );
    expect(canLaunchCardapioDigital("active", undefined, ["product.mobipedidos.launch"])).toBe(
      false,
    );
    expect(canLaunchCardapioDigital("active", "empresa-1", [])).toBe(false);
    expect(canLaunchCardapioDigital("active", "empresa-1", ["product.mobipedidos.launch"])).toBe(
      true,
    );
  });

  it("accepts only the fixed Cardápio handoff target", () => {
    expect(isCardapioDigitalSsoTarget(targetUrl)).toBe(true);
    expect(isCardapioDigitalSsoTarget(`https://evil.example/auth/sso?handoff=${token}`)).toBe(
      false,
    );
    expect(
      isCardapioDigitalSsoTarget(
        `https://cardapio.yattatecnologia.com/auth/sso?handoff=${token}&next=/`,
      ),
    ).toBe(false);
    expect(
      isCardapioDigitalSsoTarget(`https://cardapio.yattatecnologia.com/auth/sso?handoff=short`),
    ).toBe(false);
  });

  it("requests the authenticated edge handoff for the selected operation", async () => {
    const calls: Array<{ name: string; options: unknown }> = [];
    const result = await requestCardapioDigitalSsoHandoff(
      {
        invoke: async (name, options) => {
          calls.push({ name, options });
          return { data: { targetUrl, expiresAt: "2026-08-30T12:00:00.000Z" }, error: null };
        },
      },
      "empresa-1",
    );

    expect(calls).toEqual([
      { name: "product-sso-handoff", options: { body: { empresaId: "empresa-1" } } },
    ]);
    expect(result.targetUrl).toBe(targetUrl);
  });

  it("rejects malformed function payloads before browser navigation", async () => {
    await expect(
      requestCardapioDigitalSsoHandoff(
        {
          invoke: async () => ({
            data: { targetUrl: "https://evil.example", expiresAt: "now" },
            error: null,
          }),
        },
        "empresa-1",
      ),
    ).rejects.toThrow("product_sso_unavailable");
  });
});
