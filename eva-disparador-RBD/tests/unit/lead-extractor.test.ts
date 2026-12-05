import { existsSync, readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";
import {
  detectAskedField,
  extractFromUserMessage,
  runHybridCapture,
} from "../../supabase/functions/_shared/leadExtractor";

describe("extrator de campos do lead (fonte única)", () => {
  it("o simulador usa a mesma cópia do servidor; não existe mais src/lib/leadExtractor.ts", () => {
    expect(existsSync("src/lib/leadExtractor.ts")).toBe(false);
    const simulator = readFileSync("src/pages/SimulatorPage.tsx", "utf8");
    expect(simulator).toContain("supabase/functions/_shared/leadExtractor");
    expect(simulator).not.toContain("@/lib/leadExtractor");
  });

  it("extrai CPF, e-mail, data e nome pelo contexto", () => {
    expect(extractFromUserMessage("meu cpf é 123.456.789-09")).toEqual({
      field: "cpf",
      value: "12345678909",
    });
    expect(extractFromUserMessage("Fulano@Exemplo.com")).toEqual({
      field: "email",
      value: "fulano@exemplo.com",
    });
    expect(extractFromUserMessage("nasci em 05/03/1980")).toEqual({
      field: "birth_date",
      value: "1980-03-05",
    });
    expect(extractFromUserMessage("Maria da Silva", "name")).toEqual({
      field: "name",
      value: "Maria da Silva",
    });
    expect(extractFromUserMessage("Maria da Silva")).toBeNull();
  });

  it("captura o campo pedido e pede ajuda do LLM só quando ainda falta algo já perguntado", () => {
    expect(detectAskedField("Qual o seu CPF?")).toBe("cpf");
    const history = [
      { role: "assistant", content: "Qual o seu CPF?" },
      { role: "user", content: "não sei" },
    ];
    const result = runHybridCapture(history, ["cpf"], {});
    expect(result.captured).toEqual({});
    expect(result.needsLLMFallback).toBe(true);
    const ok = runHybridCapture(
      [...history.slice(0, 1), { role: "user", content: "12345678909" }],
      ["cpf"],
      {},
    );
    expect(ok.captured).toEqual({ cpf: "12345678909" });
    expect(ok.needsLLMFallback).toBe(false);
  });
});
