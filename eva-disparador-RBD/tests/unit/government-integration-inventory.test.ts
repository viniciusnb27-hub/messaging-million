import { describe, expect, it } from "vitest";
import {
  assertGovernmentIntegrationInventory,
  governmentIntegrationInventory,
} from "@/lib/eva/integrations/government-integration-inventory";

describe("government integration inventory", () => {
  it("lists every recommended public-data and security integration", () => {
    expect(governmentIntegrationInventory.map((item) => item.id)).toEqual([
      "rfb-incremental",
      "cnpj-cofre",
      "brasilapi-reference",
      "ibge-territorial",
      "transparencia",
      "dados-gov",
      "siorg-servicos",
      "criminal-background",
      "agro",
    ]);
  });

  it("never claims runtime integration from build-time evidence", () => {
    expect(governmentIntegrationInventory.every((item) => item.integrated === false)).toBe(true);
    expect(governmentIntegrationInventory.every((item) => item.persisted === false)).toBe(true);
    expect(governmentIntegrationInventory.every((item) => item.runtimeProven === false)).toBe(true);
    expect(() =>
      assertGovernmentIntegrationInventory(governmentIntegrationInventory),
    ).not.toThrow();
  });

  it("keeps CNPJ authority unique and criminal screening human-gated", () => {
    const cnpj = governmentIntegrationInventory.find((item) => item.id === "cnpj-cofre");
    const criminal = governmentIntegrationInventory.find(
      (item) => item.id === "criminal-background",
    );

    expect(cnpj?.authority).toContain("YATTA_COFRE_CNPJ");
    expect(criminal).toMatchObject({
      state: "prepared_not_authorized",
      integrated: false,
    });
    expect(criminal?.purpose).toContain("revisão humana");
    expect(JSON.stringify(criminal)).not.toMatch(/cpf|filiação|data de nascimento|certidão bruta/i);
  });

  it("rejects duplicate ids and any unproven integrated state", () => {
    const first = governmentIntegrationInventory[0];
    expect(() => assertGovernmentIntegrationInventory([first, first])).toThrow(/Duplicate/);
    expect(() => assertGovernmentIntegrationInventory([{ ...first, integrated: true }])).toThrow(
      /runtime proof is required/,
    );
  });
});
