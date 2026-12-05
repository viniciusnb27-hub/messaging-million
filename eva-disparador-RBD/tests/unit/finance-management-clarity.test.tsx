import { render, screen } from "@testing-library/react";
import { describe, expect, it } from "vitest";
import { PageHeader } from "@/components/eva";
import {
  financeOverdueAlert,
  hasVisibleFinanceManagementValue,
} from "@/pages/v11/finance-workspace/FinanceManagementV11Page";
import { formatPercent } from "@/lib/eva/v11/format";

describe("finance management clarity", () => {
  it("never says there is no overdue item next to an overdue amount", () => {
    expect(financeOverdueAlert({ payablesOverdueCents: 50_150 })).toEqual({
      tone: "warning",
      label: "Há contas a pagar vencidas",
    });
    expect(financeOverdueAlert({ receivablesOverdueCents: 1 }).label).toBe(
      "Há recebíveis em atraso",
    );
    expect(financeOverdueAlert({ payablesOverdueCents: 1, receivablesOverdueCents: 1 }).label).toBe(
      "Há contas a pagar e a receber em atraso",
    );
    expect(financeOverdueAlert({})).toEqual({ tone: "success", label: "Sem atraso apontado" });
  });

  it("shows percentages with the Brazilian decimal comma", () => {
    expect(formatPercent(0)).toBe("0,0%");
    expect(formatPercent(12.345)).toBe("12,3%");
    expect(formatPercent(undefined)).toBe("0,0%");
    expect(formatPercent(Number.NaN)).toBe("0,0%");
  });

  it("separates page-header meta labels from their values", () => {
    render(
      <PageHeader
        title="Financeiro"
        meta={[{ label: "Período", value: "2026-08-01 a 2026-08-31", tone: "info" }]}
      />,
    );

    const label = screen.getByText("Período");
    const value = screen.getByText("2026-08-01 a 2026-08-31");
    expect(label.parentElement).toHaveClass("inline-flex", "gap-1.5");
    expect(value).toHaveClass("normal-case", "font-medium");
  });

  it("does not mistake offsetting finance values for an empty summary", () => {
    expect(
      hasVisibleFinanceManagementValue(
        {
          netRevenueCents: 0,
          grossRevenueCents: 10_000,
          contributionMarginCents: 0,
          managementEbitdaCents: 0,
          financialResultCents: -10_000,
          managementResultCents: 0,
          operatingExpensesCents: 0,
        },
        {},
      ),
    ).toBe(true);
  });

  it("identifies an all-zero visible summary without inventing missing data", () => {
    expect(
      hasVisibleFinanceManagementValue(
        {
          netRevenueCents: 0,
          grossRevenueCents: 0,
          contributionMarginCents: 0,
          managementEbitdaCents: 0,
          financialResultCents: 0,
          managementResultCents: 0,
          operatingExpensesCents: 0,
        },
        {
          payablesPendingCents: 0,
          payablesOverdueCents: 0,
          receivablesAvailableCents: 0,
          receivablesOverdueCents: 0,
          debtBalanceCents: 0,
        },
      ),
    ).toBe(false);
  });
});
