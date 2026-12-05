import type { MoneyCents } from "./payment-provider.ts";

// Fronteira de dinheiro da Paglog: a API fala reais em número (ou texto, no split e nos recebíveis)
// e a EVA fala bigint de centavos. A conversão passa por texto decimal, nunca por conta em float.

/** 15 dígitos: acima disso um double já não devolve o mesmo decimal na ida e na volta. */
const MAX_CENTS = 999_999_999_999_999n;

export class PaglogMoneyError extends Error {
  readonly retryable = false;
  constructor(message: string) {
    super(message);
    this.name = "PaglogMoneyError";
  }
}

/** "2.00", como `split_invoice.value`. */
export function centsToReaisText(cents: MoneyCents): string {
  if (typeof cents !== "bigint" || cents < 0n || cents > MAX_CENTS) {
    throw new PaglogMoneyError("Valor em centavos fora da faixa aceita pela Paglog.");
  }
  return `${cents / 100n}.${(cents % 100n).toString().padStart(2, "0")}`;
}

/** 1.58, como `value`. O JSON serializa o decimal mais curto, que é este mesmo. */
export const centsToReais = (cents: MoneyCents): number => Number(centsToReaisText(cents));

/** Recusa o que não for centavo exato: arredondar aqui esconderia diferença de dinheiro. */
export function reaisToCents(value: unknown): MoneyCents {
  const text = typeof value === "number" ? String(value) : value;
  const match = typeof text === "string" ? /^(-?)(\d+)(?:\.(\d+))?$/.exec(text.trim()) : null;
  if (!match) throw new PaglogMoneyError("Valor da Paglog não é um decimal legível.");

  const [, sign, whole, fraction = ""] = match;
  const significant = fraction.replace(/0+$/, "");
  if (significant.length > 2) throw new PaglogMoneyError("Valor da Paglog com fração de centavo.");

  const cents = BigInt(whole) * 100n + BigInt(significant.padEnd(2, "0"));
  if (cents > MAX_CENTS) throw new PaglogMoneyError("Valor da Paglog fora da faixa aceita.");
  return sign ? -cents : cents;
}
