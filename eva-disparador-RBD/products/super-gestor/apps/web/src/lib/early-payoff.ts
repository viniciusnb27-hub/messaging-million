/**
 * Quitação antecipada de venda parcelada (CDC, art. 52, § 2º).
 *
 * Regra única, espelhada em SQL por `app.early_payoff_present_value_cents` e
 * `app.receivable_early_payoff_quote` (migration 202610170011):
 *
 * - Só entram parcelas em aberto com vencimento DEPOIS da data da quitação.
 *   Parcelas vencidas (vencimento na data ou antes) não são antecipadas: ficam
 *   listadas à parte e seguem a cobrança normal com multa e mora.
 * - Cada parcela antecipada vale o seu valor presente pela taxa mensal do
 *   contrato, com prazo em dias corridos / 30 (capitalização composta):
 *   VP = saldo / (1 + i) ^ (dias / 30).
 * - Arredondamento determinístico igual ao da Tabela Price em @yatta/domain:
 *   primeiro em micro-centavos, depois meio-para-cima em centavos.
 * - `TOTAL` antecipa todas as parcelas futuras; `LAST_N` antecipa as N
 *   últimas (maior sequência primeiro), como pede o CDC para amortização parcial.
 * - Sem juros no contrato (taxa 0), o valor presente é o próprio saldo.
 */

export type EarlyPayoffMode = "TOTAL" | "LAST_N";

export type InstallmentStatus =
  "PLANNED" | "OPEN" | "PARTIALLY_PAID" | "PAID" | "OVERDUE" | "CANCELLED" | "RENEGOTIATED";

export interface EarlyPayoffInstallment {
  id: string;
  sequence: number;
  /** yyyy-mm-dd */
  dueDate: string;
  /** Valor da parcela (original_amount_cents). */
  amountCents: bigint;
  paidCents: bigint;
  status: InstallmentStatus;
}

export interface EarlyPayoffInput {
  /** yyyy-mm-dd: data em que o cliente paga a quitação. */
  asOfDate: string;
  /** Taxa mensal do contrato em basis points (financing_monthly_rate_basis_points). */
  monthlyRateBasisPoints: number;
  installments: readonly EarlyPayoffInstallment[];
  mode: EarlyPayoffMode;
  /** Obrigatório em LAST_N. */
  installmentCount?: number;
}

export interface EarlyPayoffLine {
  installmentId: string;
  sequence: number;
  dueDate: string;
  daysAhead: number;
  balanceCents: bigint;
  presentValueCents: bigint;
  discountCents: bigint;
}

export interface OverdueLine {
  installmentId: string;
  sequence: number;
  dueDate: string;
  balanceCents: bigint;
}

export interface EarlyPayoffQuote {
  asOfDate: string;
  mode: EarlyPayoffMode;
  monthlyRateBasisPoints: number;
  lines: EarlyPayoffLine[];
  nominalCents: bigint;
  presentValueCents: bigint;
  discountCents: bigint;
  /** Parcelas futuras que continuam no cronograma depois da quitação. */
  remainingFutureInstallments: number;
  overdue: OverdueLine[];
  overdueBalanceCents: bigint;
}

const OPEN_STATUSES: ReadonlySet<InstallmentStatus> = new Set([
  "PLANNED",
  "OPEN",
  "PARTIALLY_PAID",
  "OVERDUE",
]);

const ISO_DATE = /^\d{4}-\d{2}-\d{2}$/;
const DAY_MS = 86_400_000;

function isoToUtcMs(value: string, label: string): number {
  if (!ISO_DATE.test(value)) throw new Error(`${label}: data inválida.`);
  const ms = Date.parse(`${value}T00:00:00Z`);
  if (Number.isNaN(ms) || new Date(ms).toISOString().slice(0, 10) !== value) {
    throw new Error(`${label}: data inválida.`);
  }
  return ms;
}

/** Dias corridos entre duas datas ISO (b - a), como `date - date` no Postgres. */
export function daysBetween(fromIso: string, toIso: string): number {
  return Math.round((isoToUtcMs(toIso, "Vencimento") - isoToUtcMs(fromIso, "Data")) / DAY_MS);
}

function roundHalfUp(numerator: bigint, denominator: bigint): bigint {
  const quotient = numerator / denominator;
  const remainder = numerator % denominator;
  return remainder * 2n >= denominator ? quotient + 1n : quotient;
}

/**
 * Valor presente de um saldo `daysAhead` dias antes do vencimento.
 * Espelho exato de `app.early_payoff_present_value_cents(bigint, integer, integer)`.
 */
export function presentValueCents(
  balanceCents: bigint,
  monthlyRateBasisPoints: number,
  daysAhead: number,
): bigint {
  if (!Number.isSafeInteger(monthlyRateBasisPoints) || monthlyRateBasisPoints < 0) {
    throw new Error("Taxa do contrato inválida.");
  }
  if (!Number.isSafeInteger(daysAhead)) throw new Error("Prazo inválido.");
  if (balanceCents <= 0n) return 0n;
  if (monthlyRateBasisPoints === 0 || daysAhead <= 0) return balanceCents;
  const factor = Math.pow(1 + monthlyRateBasisPoints / 10_000, daysAhead / 30);
  const microCents = BigInt(Math.round((Number(balanceCents) / factor) * 1_000_000));
  return roundHalfUp(microCents, 1_000_000n);
}

export function calculateEarlyPayoff(input: EarlyPayoffInput): EarlyPayoffQuote {
  isoToUtcMs(input.asOfDate, "Data da quitação");
  const open = input.installments
    .filter((item) => OPEN_STATUSES.has(item.status))
    .map((item) => ({ item, balance: item.amountCents - item.paidCents }))
    .filter(({ balance }) => balance > 0n)
    .sort((a, b) => a.item.sequence - b.item.sequence);

  const future = open.filter(({ item }) => daysBetween(input.asOfDate, item.dueDate) > 0);
  const overdue = open.filter(({ item }) => daysBetween(input.asOfDate, item.dueDate) <= 0);

  if (future.length === 0) {
    throw new Error("Não há parcelas a vencer para antecipar.");
  }

  let selected = future;
  if (input.mode === "LAST_N") {
    const count = input.installmentCount ?? 0;
    if (!Number.isSafeInteger(count) || count < 1 || count > future.length) {
      throw new Error(`Informe de 1 a ${future.length} parcelas para antecipar.`);
    }
    selected = future.slice(future.length - count);
  } else if (input.mode !== "TOTAL") {
    throw new Error("Modo de quitação inválido.");
  }

  const lines: EarlyPayoffLine[] = selected.map(({ item, balance }) => {
    const daysAhead = daysBetween(input.asOfDate, item.dueDate);
    const pv = presentValueCents(balance, input.monthlyRateBasisPoints, daysAhead);
    return {
      installmentId: item.id,
      sequence: item.sequence,
      dueDate: item.dueDate,
      daysAhead,
      balanceCents: balance,
      presentValueCents: pv,
      discountCents: balance - pv,
    };
  });

  const sum = (values: bigint[]) => values.reduce((total, value) => total + value, 0n);
  const nominalCents = sum(lines.map((line) => line.balanceCents));
  const pvCents = sum(lines.map((line) => line.presentValueCents));
  const overdueLines = overdue.map(({ item, balance }) => ({
    installmentId: item.id,
    sequence: item.sequence,
    dueDate: item.dueDate,
    balanceCents: balance,
  }));

  return {
    asOfDate: input.asOfDate,
    mode: input.mode,
    monthlyRateBasisPoints: input.monthlyRateBasisPoints,
    lines,
    nominalCents,
    presentValueCents: pvCents,
    discountCents: nominalCents - pvCents,
    remainingFutureInstallments: future.length - selected.length,
    overdue: overdueLines,
    overdueBalanceCents: sum(overdueLines.map((line) => line.balanceCents)),
  };
}
