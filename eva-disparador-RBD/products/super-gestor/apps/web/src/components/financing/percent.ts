/**
 * Conversão de percentuais digitados no formato brasileiro ("1,99") para
 * basis points inteiros (100 bp = 1%) sem passar por ponto flutuante.
 */

export interface PercentParseOptions {
  /** Nome do campo usado nas mensagens de erro. */
  label?: string;
  /** Limite superior em basis points (inclusivo). */
  maxBasisPoints?: number;
}

const PERCENT_PATTERN = /^(\d{1,5})(?:[,.](\d{1,2}))?$/;

export function parsePercentToBasisPoints(
  input: string,
  options: PercentParseOptions = {},
): number {
  const label = options.label ?? "Percentual";
  const normalized = input.replace(/\s/g, "").replace(/%$/, "");
  if (!normalized) return 0;

  const match = PERCENT_PATTERN.exec(normalized);
  if (!match) {
    throw new Error(`${label}: informe um percentual válido, por exemplo 1,99.`);
  }

  const integerPart = match[1] ?? "0";
  const decimalPart = (match[2] ?? "").padEnd(2, "0");
  const basisPoints = Number.parseInt(integerPart, 10) * 100 + Number.parseInt(decimalPart, 10);

  if (options.maxBasisPoints !== undefined && basisPoints > options.maxBasisPoints) {
    throw new Error(`${label}: o máximo é ${formatBasisPointsAsPercent(options.maxBasisPoints)}%.`);
  }
  return basisPoints;
}

/** 199 -> "1,99"; 200 -> "2"; 50 -> "0,5". */
export function formatBasisPointsAsPercent(basisPoints: number): string {
  if (!Number.isSafeInteger(basisPoints) || basisPoints < 0) {
    throw new Error("Basis points devem ser um inteiro não negativo.");
  }
  const integerPart = Math.trunc(basisPoints / 100);
  const decimalPart = basisPoints % 100;
  if (decimalPart === 0) return String(integerPart);
  return `${integerPart},${String(decimalPart).padStart(2, "0").replace(/0$/, "")}`;
}
