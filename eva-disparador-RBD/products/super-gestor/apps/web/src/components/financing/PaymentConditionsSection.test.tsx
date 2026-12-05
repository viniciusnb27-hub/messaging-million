// @vitest-environment jsdom
import { act, useState } from "react";
import { createRoot, type Root } from "react-dom/client";
import { afterEach, beforeAll, beforeEach, describe, expect, it } from "vitest";
import { buildInstallmentSchedule } from "@yatta/domain";
import { formatCentsBRL } from "./format";
import { PaymentConditionsSection } from "./PaymentConditionsSection";
import {
  defaultPaymentConditions,
  type PaymentConditionsDraft,
  type PaymentConditionsVariant,
} from "./payment-conditions";

function Harness({
  variant,
  initial,
  salePriceText,
}: {
  variant: PaymentConditionsVariant;
  initial: PaymentConditionsDraft;
  salePriceText?: string;
}) {
  const [value, setValue] = useState(initial);
  return (
    <PaymentConditionsSection
      variant={variant}
      value={value}
      onChange={setValue}
      salePriceText={salePriceText}
    />
  );
}

function changeValue(element: HTMLInputElement | HTMLSelectElement, next: string) {
  const prototype =
    element instanceof HTMLSelectElement ? HTMLSelectElement.prototype : HTMLInputElement.prototype;
  // O setter nativo é necessário para o React perceber a mudança em campo controlado.
  // eslint-disable-next-line @typescript-eslint/unbound-method
  const setter = Object.getOwnPropertyDescriptor(prototype, "value")?.set;
  setter?.call(element, next);
  element.dispatchEvent(
    new Event(element instanceof HTMLSelectElement ? "change" : "input", { bubbles: true }),
  );
}

describe("PaymentConditionsSection", () => {
  let container: HTMLDivElement;
  let root: Root;

  beforeAll(() => {
    (globalThis as { IS_REACT_ACT_ENVIRONMENT?: boolean }).IS_REACT_ACT_ENVIRONMENT = true;
  });

  beforeEach(() => {
    container = document.createElement("div");
    document.body.append(container);
    root = createRoot(container);
  });

  afterEach(async () => {
    await act(async () => root.unmount());
    container.remove();
  });

  const saleDraft: PaymentConditionsDraft = {
    ...defaultPaymentConditions("sale"),
    downPayment: "2.000,00",
    installmentCount: "12",
    firstDueDate: "2026-11-10",
    financingMonthlyRate: "1,99",
  };

  it("mostra a prévia ao vivo com o cronograma de buildInstallmentSchedule", async () => {
    await act(async () => {
      root.render(<Harness variant="sale" initial={saleDraft} salePriceText="12.000,00" />);
    });

    const expected = buildInstallmentSchedule({
      principalCents: 1_000_000n,
      installmentCount: 12,
      firstDueDate: "2026-11-10",
      frequency: "MONTHLY",
      financingMonthlyRateBasisPoints: 199,
      amortizationMethod: "PRICE",
    });
    const totalInstallments = expected.reduce((sum, item) => sum + item.amountCents, 0n);
    const totalInterest = expected.reduce((sum, item) => sum + item.interestCents, 0n);

    expect(container.textContent).toContain("Condições de pagamento");
    expect(container.textContent).toContain("Juros do parcelamento (% a.m.)");

    const installment = container.querySelector('[data-testid="preview-installment"]');
    expect(installment?.textContent).toContain(formatCentsBRL(expected[1].amountCents));
    expect(installment?.textContent).toContain("12x de");

    const totalPaid = container.querySelector('[data-testid="preview-total-paid"]');
    expect(totalPaid?.textContent).toContain(formatCentsBRL(200_000n + totalInstallments));

    const interest = container.querySelector('[data-testid="preview-total-interest"]');
    expect(interest?.textContent).toContain(formatCentsBRL(totalInterest));

    const rows = container.querySelectorAll("tbody tr");
    expect(rows).toHaveLength(12);
    const firstCells = Array.from(rows[0].querySelectorAll("td:not(.fin-toggle-cell)")).map(
      (cell) => cell.textContent,
    );
    expect(firstCells).toEqual([
      "1/12",
      "10/11/2026",
      formatCentsBRL(expected[0].amountCents),
      formatCentsBRL(expected[0].interestCents),
      formatCentsBRL(expected[0].principalCents),
      formatCentsBRL(expected[0].balanceAfterCents),
    ]);
    const lastCells = Array.from(rows[11].querySelectorAll("td:not(.fin-toggle-cell)")).map(
      (cell) => cell.textContent,
    );
    expect(lastCells[1]).toBe("10/10/2027");
    expect(lastCells[5]).toBe("R$ 0,00");
  });

  it("recalcula ao mudar o número de parcelas e ao trocar para à vista", async () => {
    await act(async () => {
      root.render(<Harness variant="sale" initial={saleDraft} salePriceText="12.000,00" />);
    });

    const count = container.querySelector<HTMLInputElement>('input[name="installmentCount"]')!;
    await act(async () => changeValue(count, "6"));
    expect(container.querySelectorAll("tbody tr")).toHaveLength(6);

    const mode = container.querySelector<HTMLSelectElement>('select[name="paymentMode"]')!;
    await act(async () => changeValue(mode, "CASH"));
    expect(container.textContent).toContain("Data do pagamento");
    expect(container.textContent).not.toContain("Juros do parcelamento");
    expect(container.querySelector('input[name="downPayment"]')).toBeNull();
    const rows = container.querySelectorAll("tbody tr");
    expect(rows).toHaveLength(1);
    expect(rows[0].querySelectorAll("td:not(.fin-toggle-cell)")[2].textContent).toBe(
      "R$ 12.000,00",
    );
    expect(
      container.querySelector('[data-testid="preview-total-interest"]')?.textContent,
    ).toContain("R$ 0,00");
  });

  it("explica por que a prévia não aparece quando falta o preço", async () => {
    await act(async () => {
      root.render(<Harness variant="sale" initial={saleDraft} salePriceText="" />);
    });
    expect(container.textContent).toContain("Informe o preço da venda.");
    expect(container.querySelector("table")).toBeNull();
  });

  it("mostra erro de percentual inválido no campo", async () => {
    await act(async () => {
      root.render(
        <Harness
          variant="sale"
          initial={{ ...saleDraft, lateFee: "2,555" }}
          salePriceText="12.000,00"
        />,
      );
    });
    expect(container.querySelector(".field-error")?.textContent).toBe(
      "Multa: informe um percentual válido, por exemplo 1,99.",
    );
  });

  it("na locação mostra só multa, mora e carência, sem juros de parcelamento nem prévia", async () => {
    await act(async () => {
      root.render(<Harness variant="rental" initial={defaultPaymentConditions("rental")} />);
    });
    expect(container.textContent).toContain("Multa por atraso (%)");
    expect(container.textContent).toContain("Juros de mora (% a.m.)");
    expect(container.textContent).toContain("Carência (dias)");
    expect(container.textContent).not.toContain("Juros do parcelamento");
    expect(container.textContent).not.toContain("Desconto até o vencimento");
    expect(container.querySelector('select[name="paymentMode"]')).toBeNull();
    expect(container.querySelector("table")).toBeNull();
  });
});
