import { describe, expect, it } from "vitest";
import {
  FAMILY_FALLBACK_MAX_LIVES,
  FAMILY_MIN_LIVES,
  clampLives,
  familyMaxLives,
  initialLives,
  stepLives,
} from "@/lib/eva/lives-counter";

describe("contador de vidas da proposta", () => {
  it("o mínimo do Familiar é 3 e o − não desce dele", () => {
    expect(FAMILY_MIN_LIVES).toBe(3);
    expect(stepLives(3, -1, 3, 5)).toBe(3);
    expect(stepLives(4, -1, 3, 5)).toBe(3);
  });

  it("o + soma 1 e para no máximo da regra do produto", () => {
    expect(stepLives(3, 1, 3, 5)).toBe(4);
    expect(stepLives(5, 1, 3, 5)).toBe(5);
  });

  it("o máximo vem da regra; sem regra vale o de reserva (10)", () => {
    expect(familyMaxLives(5)).toBe(5);
    expect(familyMaxLives(null)).toBe(FAMILY_FALLBACK_MAX_LIVES);
    expect(FAMILY_FALLBACK_MAX_LIVES).toBe(10);
  });

  it("começa nas vidas que a IA coletou, dentro dos limites", () => {
    expect(initialLives(4, 3, 5)).toBe(4);
    expect(initialLives(2, 3, 5)).toBe(3);
    expect(initialLives(9, 3, 5)).toBe(5);
    expect(initialLives(null, 3, 5)).toBe(3);
    expect(clampLives(Number.NaN, 1, 10)).toBe(1);
  });
});
