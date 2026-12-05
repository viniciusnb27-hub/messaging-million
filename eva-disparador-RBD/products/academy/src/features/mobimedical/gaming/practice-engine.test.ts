import { describe, expect, it } from "vitest";
import { evaluatePracticeAnswer, getCareerTitle } from "@/features/mobimedical/gaming/practice-engine";
import { getPracticeChallenges, practiceChallengeTotals } from "@/features/mobimedical/gaming/practice-content";

describe("Gaming practice engine", () => {
  it("mantém o catálogo mínimo de cinco, oito e três casos", () => {
    expect(getPracticeChallenges("duty")).toHaveLength(5);
    expect(getPracticeChallenges("arena")).toHaveLength(8);
    expect(getPracticeChallenges("laboratory")).toHaveLength(3);
    expect(practiceChallengeTotals).toEqual({ duty: 5, arena: 8, laboratory: 3 });
  });

  it("calcula a resposta no servidor a partir do catálogo", () => {
    const correct = evaluatePracticeAnswer("arena-nr1", "safe");
    const violation = evaluatePracticeAnswer("arena-nr1", "all");

    expect(correct).toMatchObject({ correct: true, score: 100, competency: "compliance" });
    expect(violation).toMatchObject({ correct: false, score: 0, competency: "compliance" });
  });

  it("não aceita uma escolha de outro desafio", () => {
    expect(() => evaluatePracticeAnswer("arena-nr1", "diagnose")).toThrow("Resposta inválida");
  });

  it("mapeia XP para títulos profissionais", () => {
    expect(getCareerTitle(0)).toBe("Observador da Operação");
    expect(getCareerTitle(350)).toBe("Consultor de Cuidado");
    expect(getCareerTitle(1_200)).toBe("Guardião da Confiança");
  });
});
