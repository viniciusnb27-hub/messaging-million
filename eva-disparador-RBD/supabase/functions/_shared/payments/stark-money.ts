import type { MoneyCents } from "./payment-provider.ts";

// Fronteira de dinheiro da Stark: a API fala inteiro em centavos, em número de JSON, e a EVA fala
// bigint. Só a faixa exata de um double passa: acima dela o número já chegaria arredondado.

const MAX_CENTS = BigInt(Number.MAX_SAFE_INTEGER);

export class StarkMoneyError extends Error {
  readonly retryable = false;
  constructor(message: string) {
    super(message);
    this.name = "StarkMoneyError";
  }
}

/** `amount` de pedido: inteiro positivo em centavos. */
export function centsToStarkAmount(cents: MoneyCents): number {
  if (typeof cents !== "bigint" || cents <= 0n || cents > MAX_CENTS) {
    throw new StarkMoneyError("Valor em centavos fora da faixa aceita pela Stark.");
  }
  return Number(cents);
}

/** `amount` de resposta. Saldo e extrato podem ser negativos: o sinal fica para quem lê. */
export function starkAmountToCents(value: unknown): MoneyCents {
  if (typeof value !== "number" || !Number.isSafeInteger(value)) {
    throw new StarkMoneyError("Valor da Stark não é um inteiro exato de centavos.");
  }
  return BigInt(value);
}
