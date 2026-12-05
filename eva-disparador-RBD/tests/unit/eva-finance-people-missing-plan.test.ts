import { describe, expect, it } from "vitest";
import { isMissingCompensationPlanError } from "@/lib/eva/v11/finance-people";

describe("Financeiro > Pessoas: prévia de comissão sem plano vigente", () => {
  it("trata a resposta do banco sem plano ativo como estado vazio", () => {
    expect(
      isMissingCompensationPlanError(new Error("Plano de compensacao ativo inexistente")),
    ).toBe(true);
    expect(
      isMissingCompensationPlanError(new Error("Plano de compensação ativo inexistente")),
    ).toBe(true);
  });

  it("continua tratando qualquer outro erro como erro de verdade", () => {
    expect(isMissingCompensationPlanError(new Error("Sem acesso ao DRE corporativo"))).toBe(false);
    expect(isMissingCompensationPlanError(null)).toBe(false);
    expect(isMissingCompensationPlanError(undefined)).toBe(false);
  });
});
