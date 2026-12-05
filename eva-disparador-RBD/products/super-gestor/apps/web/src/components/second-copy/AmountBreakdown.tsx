import { formatCents } from "./format";
import type { AmountBreakdownCents } from "./types";

interface Line {
  key: string;
  label: string;
  value: string;
  tone?: "discount" | "charge";
}

/** Linhas da discriminação, na ordem em que aparecem para o cliente. */
export function breakdownLines(amounts: AmountBreakdownCents): Line[] {
  const lines: Line[] = [
    { key: "original", label: "Valor original", value: formatCents(amounts.originalCents) },
  ];
  if (amounts.paidCents && amounts.paidCents > 0n) {
    lines.push({
      key: "paid",
      label: "Já pago",
      value: `− ${formatCents(amounts.paidCents)}`,
      tone: "discount",
    });
  }
  lines.push(
    {
      key: "discount",
      label: "Desconto",
      value:
        amounts.discountCents > 0n ? `− ${formatCents(amounts.discountCents)}` : formatCents(0n),
      tone: "discount",
    },
    {
      key: "lateFee",
      label: "Multa por atraso",
      value: amounts.lateFeeCents > 0n ? `+ ${formatCents(amounts.lateFeeCents)}` : formatCents(0n),
      tone: "charge",
    },
    {
      key: "lateInterest",
      label: "Juros de mora",
      value:
        amounts.lateInterestCents > 0n
          ? `+ ${formatCents(amounts.lateInterestCents)}`
          : formatCents(0n),
      tone: "charge",
    },
  );
  if (amounts.correctionCents && amounts.correctionCents > 0n) {
    lines.push({
      key: "correction",
      label: "Correção",
      value: `+ ${formatCents(amounts.correctionCents)}`,
      tone: "charge",
    });
  }
  return lines;
}

export function AmountBreakdown({
  amounts,
  title = "Como chegamos a este valor",
}: {
  amounts: AmountBreakdownCents;
  title?: string;
}) {
  return (
    <section className="sc-breakdown" aria-labelledby="sc-breakdown-title">
      <h2 id="sc-breakdown-title" className="sc-section-title">
        {title}
      </h2>
      <dl>
        {breakdownLines(amounts).map((line) => (
          <div
            key={line.key}
            data-line={line.key}
            className={line.tone && line.value !== formatCents(0n) ? `is-${line.tone}` : undefined}
          >
            <dt>{line.label}</dt>
            <dd>{line.value}</dd>
          </div>
        ))}
        <div data-line="total" className="sc-breakdown-total">
          <dt>Total a pagar</dt>
          <dd>{formatCents(amounts.totalCents)}</dd>
        </div>
      </dl>
    </section>
  );
}
