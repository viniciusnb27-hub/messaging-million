import { useId, useMemo, type ChangeEvent } from "react";
import { Field } from "../ui";
import { InstallmentSchedulePreview } from "./InstallmentSchedulePreview";
import {
  MAX_DISCOUNT_BP,
  MAX_FINANCING_RATE_BP,
  MAX_GRACE_DAYS,
  MAX_INSTALLMENTS,
  MAX_LATE_FEE_BP,
  MAX_LATE_INTEREST_BP,
  buildInstallmentPreview,
  type PaymentConditionsDraft,
  type PaymentConditionsVariant,
  type PaymentMode,
} from "./payment-conditions";
import { parsePercentToBasisPoints } from "./percent";

function percentError(value: string, label: string, maxBasisPoints: number): string | undefined {
  try {
    parsePercentToBasisPoints(value, { label, maxBasisPoints });
    return undefined;
  } catch (error) {
    return error instanceof Error ? error.message : "Percentual inválido.";
  }
}

type TextField = Exclude<keyof PaymentConditionsDraft, "paymentMode">;

export interface PaymentConditionsSectionProps {
  variant: PaymentConditionsVariant;
  value: PaymentConditionsDraft;
  onChange: (next: PaymentConditionsDraft) => void;
  /** Preço total digitado no formulário da venda (formato "58.000,00"). Só para `sale`. */
  salePriceText?: string;
  /** Aviso de que os valores vieram das sugestões do tenant (são editáveis). */
  suggestionNote?: string;
}

/**
 * Seção "Condições de pagamento" reutilizada nos cadastros de venda e locação.
 * Na venda mostra forma, entrada, parcelas, juros do parcelamento e a prévia
 * ao vivo do cronograma; na locação mostra só multa, mora e carência.
 */
export function PaymentConditionsSection({
  variant,
  value,
  onChange,
  salePriceText = "",
  suggestionNote,
}: PaymentConditionsSectionProps) {
  const headingId = useId();
  const isSale = variant === "sale";
  const isInstallment = isSale && value.paymentMode === "INSTALLMENT";

  const preview = useMemo(
    () => (isSale ? buildInstallmentPreview(value, salePriceText) : null),
    [isSale, value, salePriceText],
  );

  function update(key: TextField) {
    return (event: ChangeEvent<HTMLInputElement>) =>
      onChange({ ...value, [key]: event.target.value });
  }

  return (
    <section
      className="mt-6 grid gap-4 border-t border-[var(--border)] pt-5"
      aria-labelledby={headingId}
    >
      <header className="grid gap-1">
        <h3 id={headingId} className="m-0 text-base font-bold text-[var(--navy)]">
          Condições de pagamento
        </h3>
        <p className="m-0 text-sm text-[var(--muted)]">
          {isSale
            ? "Juros e taxas ficam gravados no contrato no momento do cadastro e não mudam depois."
            : "Multa, mora e carência ficam gravadas no contrato. Locação não tem juros de parcelamento."}
        </p>
        {suggestionNote && (
          <p className="m-0 text-sm text-[var(--muted)]" data-testid="charge-terms-suggestion">
            {suggestionNote}
          </p>
        )}
      </header>

      <div className="form-grid">
        {isSale && (
          <Field label="Forma de pagamento">
            <select
              name="paymentMode"
              value={value.paymentMode}
              onChange={(event) =>
                onChange({ ...value, paymentMode: event.target.value as PaymentMode })
              }
            >
              <option value="INSTALLMENT">Parcelado</option>
              <option value="CASH">À vista</option>
            </select>
          </Field>
        )}
        {isInstallment && (
          <Field label="Entrada" hint="Opcional. O restante é parcelado.">
            <input
              name="downPayment"
              inputMode="decimal"
              placeholder="10.000,00"
              value={value.downPayment}
              onChange={update("downPayment")}
            />
          </Field>
        )}
        {isInstallment && (
          <Field label="Número de parcelas">
            <input
              name="installmentCount"
              type="number"
              min={1}
              max={MAX_INSTALLMENTS}
              required
              value={value.installmentCount}
              onChange={update("installmentCount")}
            />
          </Field>
        )}
        {isSale && (
          <Field label={isInstallment ? "Data da primeira parcela" : "Data do pagamento"}>
            <input
              name="firstDueDate"
              type="date"
              required
              value={value.firstDueDate}
              onChange={update("firstDueDate")}
            />
          </Field>
        )}
        {isInstallment && (
          <Field
            label="Juros do parcelamento (% a.m.)"
            hint="0 = sem juros. Com juros, usa Tabela Price."
            error={percentError(
              value.financingMonthlyRate,
              "Juros do parcelamento",
              MAX_FINANCING_RATE_BP,
            )}
          >
            <input
              name="financingMonthlyRate"
              inputMode="decimal"
              placeholder="1,99"
              value={value.financingMonthlyRate}
              onChange={update("financingMonthlyRate")}
            />
          </Field>
        )}
        <Field
          label="Multa por atraso (%)"
          hint="Cobrada uma vez, depois da carência."
          error={percentError(value.lateFee, "Multa", MAX_LATE_FEE_BP)}
        >
          <input
            name="lateFee"
            inputMode="decimal"
            placeholder="2"
            value={value.lateFee}
            onChange={update("lateFee")}
          />
        </Field>
        <Field
          label="Juros de mora (% a.m.)"
          hint="Proporcional aos dias de atraso."
          error={percentError(value.lateInterestMonthly, "Juros de mora", MAX_LATE_INTEREST_BP)}
        >
          <input
            name="lateInterestMonthly"
            inputMode="decimal"
            placeholder="1"
            value={value.lateInterestMonthly}
            onChange={update("lateInterestMonthly")}
          />
        </Field>
        <Field label="Carência (dias)" hint="Dias após o vencimento sem multa e mora.">
          <input
            name="graceDays"
            type="number"
            min={0}
            max={MAX_GRACE_DAYS}
            value={value.graceDays}
            onChange={update("graceDays")}
          />
        </Field>
        {isSale && (
          <Field
            label="Desconto até o vencimento (%)"
            hint="0 = sem desconto."
            error={percentError(
              value.earlyPaymentDiscount,
              "Desconto até o vencimento",
              MAX_DISCOUNT_BP,
            )}
          >
            <input
              name="earlyPaymentDiscount"
              inputMode="decimal"
              placeholder="0"
              value={value.earlyPaymentDiscount}
              onChange={update("earlyPaymentDiscount")}
            />
          </Field>
        )}
      </div>

      {preview && <InstallmentSchedulePreview preview={preview} />}
    </section>
  );
}
