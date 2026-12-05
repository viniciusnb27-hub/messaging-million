import { describe, expect, it } from "vitest";
import { EMPRESA_OPERADORA_ID, rotuloEmpresa } from "@/lib/eva/empresa-rotulo";

describe("rotuloEmpresa", () => {
  it("mostra EVA para a empresa operadora", () => {
    expect(rotuloEmpresa(EMPRESA_OPERADORA_ID, "MobiMedical")).toBe("EVA");
  });

  it("mantém o nome das demais empresas", () => {
    expect(rotuloEmpresa("outra", "Celomar Automóveis")).toBe("Celomar Automóveis");
    expect(rotuloEmpresa(null, undefined)).toBeUndefined();
  });
});
