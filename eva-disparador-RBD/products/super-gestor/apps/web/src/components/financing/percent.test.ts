import { describe, expect, it } from "vitest";
import { formatBasisPointsAsPercent, parsePercentToBasisPoints } from "./percent";

describe("parsePercentToBasisPoints", () => {
  it.each([
    ["1,99", 199],
    ["2", 200],
    ["2,5", 250],
    ["0,5", 50],
    ["0,07", 7],
    ["0,10", 10],
    ["1.99", 199],
    [" 2,5 % ", 250],
    ["100", 10_000],
    ["0", 0],
    ["", 0],
    ["   ", 0],
  ])("converte %j para %i bp", (input, expected) => {
    expect(parsePercentToBasisPoints(input)).toBe(expected);
  });

  it("não usa ponto flutuante: 0,29 vira exatamente 29 bp (0.29 * 100 em float daria 28.999...)", () => {
    expect(parsePercentToBasisPoints("0,29")).toBe(29);
    expect(parsePercentToBasisPoints("1,15")).toBe(115);
    expect(parsePercentToBasisPoints("4,35")).toBe(435);
  });

  it.each(["1,999", "abc", "-1", "1,2,3", "1.000,00", ",5", "1,", "1e2"])(
    "rejeita %j com mensagem em português",
    (input) => {
      expect(() => parsePercentToBasisPoints(input, { label: "Multa" })).toThrow(
        /^Multa: informe um percentual válido/,
      );
    },
  );

  it("respeita o limite máximo", () => {
    expect(parsePercentToBasisPoints("20", { maxBasisPoints: 2_000 })).toBe(2_000);
    expect(() =>
      parsePercentToBasisPoints("20,01", { label: "Juros", maxBasisPoints: 2_000 }),
    ).toThrow("Juros: o máximo é 20%.");
  });
});

describe("formatBasisPointsAsPercent", () => {
  it.each([
    [199, "1,99"],
    [200, "2"],
    [50, "0,5"],
    [7, "0,07"],
    [0, "0"],
    [10_000, "100"],
  ])("formata %i bp como %j", (basisPoints, expected) => {
    expect(formatBasisPointsAsPercent(basisPoints)).toBe(expected);
  });

  it("faz ida e volta com o parser", () => {
    for (let basisPoints = 0; basisPoints <= 2_000; basisPoints += 1) {
      expect(parsePercentToBasisPoints(formatBasisPointsAsPercent(basisPoints))).toBe(basisPoints);
    }
  });

  it("rejeita valores não inteiros ou negativos", () => {
    expect(() => formatBasisPointsAsPercent(1.5)).toThrow();
    expect(() => formatBasisPointsAsPercent(-1)).toThrow();
  });
});
