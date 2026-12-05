import { useQueryClient } from "@tanstack/react-query";
import { LoaderCircle, RefreshCcw } from "lucide-react";
import { useMemo, useState, type ChangeEvent } from "react";
import { toast } from "sonner";
import { useTenantRuntime } from "../../config/TenantRuntime";
import type { ReceivablePlanSummary } from "../../lib/receivable-operations";
import { installmentStatusLabel } from "../../lib/status-labels";
import { formatCentsBRL, formatIsoDate } from "../financing/format";
import { StatusBadge } from "../StatusBadge";
import { Button, Field } from "../ui";
import {
  MAX_RENEGOTIATION_INSTALLMENTS,
  defaultRenegotiationDraft,
  resolveRenegotiation,
  type RenegotiationDraft,
} from "./drafts";
import { useIdempotencyKey, useReceivableInstallments, useReceivablePlans } from "./hooks";
import { renegotiateAgreement } from "./service";
import { Metric, Notice, PlanSelect, SchedulePreviewTable, errorMessage } from "./shared";

type TextField = Exclude<keyof RenegotiationDraft, "frequency">;

const OPEN = new Set(["PLANNED", "OPEN", "PARTIALLY_PAID", "OVERDUE"]);

/** Planos com cronograma fechado: vendas parceladas e cobranças avulsas. */
function renegotiable(plan: ReceivablePlanSummary): boolean {
  return (
    plan.installmentCount !== null &&
    plan.openInstallments > 0 &&
    (plan.scheduleType === "VEHICLE_SALE" || plan.scheduleType === "STANDALONE_CHARGE")
  );
}

export function RenegotiationPanel() {
  const { tenant } = useTenantRuntime();
  const queryClient = useQueryClient();
  const plans = useReceivablePlans();
  const candidates = useMemo(() => (plans.data ?? []).filter(renegotiable), [plans.data]);
  const [planId, setPlanId] = useState("");
  const [draft, setDraft] = useState<RenegotiationDraft | null>(null);
  const [submitting, setSubmitting] = useState(false);
  const idempotency = useIdempotencyKey("renegotiation");
  const installments = useReceivableInstallments(planId);
  const plan = candidates.find((item) => item.id === planId);

  const preview = useMemo(() => {
    if (!draft) return null;
    try {
      return { ok: true as const, value: resolveRenegotiation(draft) };
    } catch (error) {
      return { ok: false as const, message: errorMessage(error, "Condições inválidas.") };
    }
  }, [draft]);

  const openInstallments = (installments.data ?? []).filter((item) => OPEN.has(item.status));

  function selectPlan(id: string) {
    setPlanId(id);
    const selected = candidates.find((item) => item.id === id);
    setDraft(selected ? defaultRenegotiationDraft(selected) : null);
  }

  function update(field: TextField) {
    return (event: ChangeEvent<HTMLInputElement | HTMLTextAreaElement>) =>
      setDraft((current) => (current ? { ...current, [field]: event.target.value } : current));
  }

  async function confirm() {
    if (!draft || !preview?.ok || !plan) return;
    if (draft.reason.trim().length < 3) {
      toast.error("Informe o motivo da renegociação.");
      return;
    }
    setSubmitting(true);
    try {
      const payload = preview.value.payload;
      const result = await renegotiateAgreement(
        tenant.slug,
        plan.id,
        payload,
        idempotency.keyFor({ planId: plan.id, ...payload }),
      );
      idempotency.reset();
      toast.success(
        `Renegociação ${result.operationNumber} registrada. O cronograma anterior ficou no histórico.`,
      );
      setPlanId("");
      setDraft(null);
      await queryClient.invalidateQueries({ queryKey: ["receivable-operation-plans"] });
      await queryClient.invalidateQueries({ queryKey: ["receivable-operation-installments"] });
    } catch (error) {
      toast.error(errorMessage(error, "Não foi possível renegociar."));
    } finally {
      setSubmitting(false);
    }
  }

  return (
    <div className="grid gap-5">
      <p className="m-0 text-sm text-[var(--muted)]">
        As parcelas em aberto são substituídas por um novo cronograma com novos termos. O cronograma
        anterior e os termos originais ficam no histórico.
      </p>

      <div className="form-grid">
        <PlanSelect
          label="Contrato ou cobrança"
          plans={candidates}
          value={planId}
          onChange={selectPlan}
          emptyLabel={plans.isLoading ? "Carregando..." : "Nada em aberto para renegociar"}
        />
      </div>

      {plan && (
        <>
          <div className="grid grid-cols-1 gap-3 sm:grid-cols-3">
            <Metric
              label="Saldo em aberto"
              value={formatCentsBRL(plan.openBalanceCents)}
              hint={`${plan.openInstallments} parcela(s)`}
            />
            <Metric
              label="Saldo atualizado hoje"
              value={formatCentsBRL(plan.updatedBalanceCents)}
              hint={
                plan.overdueInstallments > 0
                  ? `${plan.overdueInstallments} em atraso, com multa e mora`
                  : "Sem atraso"
              }
            />
            <Metric
              label="Próximo vencimento"
              value={plan.nextDueDate ? formatIsoDate(plan.nextDueDate) : "—"}
            />
          </div>

          {openInstallments.length > 0 && (
            <div className="table-scroll">
              <table className="data-table">
                <caption className="sr-only">Parcelas que serão substituídas</caption>
                <thead>
                  <tr>
                    <th scope="col">Parcela</th>
                    <th scope="col">Vencimento</th>
                    <th scope="col">Valor</th>
                    <th scope="col">Pago</th>
                    <th scope="col">Status</th>
                  </tr>
                </thead>
                <tbody>
                  {openInstallments.map((item) => (
                    <tr key={item.id}>
                      <td>{item.sequence}</td>
                      <td>{formatIsoDate(item.dueDate)}</td>
                      <td>{formatCentsBRL(item.amountCents)}</td>
                      <td>{formatCentsBRL(item.paidCents)}</td>
                      <td>
                        <StatusBadge status={installmentStatusLabel(item.status)} />
                      </td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          )}
        </>
      )}

      {draft && plan && (
        <>
          <div className="form-grid">
            <Field
              label="Valor renegociado"
              hint="Pré-preenchido com o saldo atualizado. Ajuste para conceder desconto."
            >
              <input
                name="principal"
                inputMode="decimal"
                value={draft.principal}
                onChange={update("principal")}
              />
            </Field>
            <Field label="Parcelas">
              <input
                name="installmentCount"
                type="number"
                min={1}
                max={MAX_RENEGOTIATION_INSTALLMENTS}
                value={draft.installmentCount}
                onChange={update("installmentCount")}
              />
            </Field>
            <Field label="Primeiro vencimento">
              <input
                name="firstDueDate"
                type="date"
                value={draft.firstDueDate}
                onChange={update("firstDueDate")}
              />
            </Field>
            <Field label="Frequência">
              <select
                name="frequency"
                value={draft.frequency}
                onChange={(event) =>
                  setDraft((current) =>
                    current
                      ? {
                          ...current,
                          frequency: event.target.value as RenegotiationDraft["frequency"],
                        }
                      : current,
                  )
                }
              >
                <option value="MONTHLY">Mensal</option>
                <option value="WEEKLY">Semanal (sem juros)</option>
              </select>
            </Field>
            <Field
              label="Juros do parcelamento (% a.m.)"
              hint="0 = sem juros. Com juros, Tabela Price."
            >
              <input
                name="financingMonthlyRate"
                inputMode="decimal"
                value={draft.financingMonthlyRate}
                onChange={update("financingMonthlyRate")}
              />
            </Field>
            <Field label="Multa por atraso (%)">
              <input
                name="lateFee"
                inputMode="decimal"
                value={draft.lateFee}
                onChange={update("lateFee")}
              />
            </Field>
            <Field label="Juros de mora (% a.m.)">
              <input
                name="lateInterestMonthly"
                inputMode="decimal"
                value={draft.lateInterestMonthly}
                onChange={update("lateInterestMonthly")}
              />
            </Field>
            <Field label="Carência (dias)">
              <input
                name="graceDays"
                type="number"
                min={0}
                max={90}
                value={draft.graceDays}
                onChange={update("graceDays")}
              />
            </Field>
            <Field label="Desconto até o vencimento (%)">
              <input
                name="earlyPaymentDiscount"
                inputMode="decimal"
                value={draft.earlyPaymentDiscount}
                onChange={update("earlyPaymentDiscount")}
              />
            </Field>
            <Field label="Motivo" hint="Fica registrado no histórico e na auditoria.">
              <textarea
                name="reason"
                rows={2}
                maxLength={500}
                value={draft.reason}
                onChange={update("reason")}
              />
            </Field>
          </div>

          {preview && !preview.ok && <Notice title="Prévia indisponível">{preview.message}</Notice>}
          {preview?.ok && (
            <section
              className="grid gap-4"
              aria-label="Prévia do novo cronograma"
              aria-live="polite"
            >
              <div className="grid grid-cols-1 gap-3 sm:grid-cols-3">
                <Metric
                  label="Valor da parcela"
                  value={formatCentsBRL(
                    preview.value.schedule[1]?.amountCents ??
                      preview.value.schedule[0]?.amountCents ??
                      0n,
                  )}
                  hint={`${preview.value.schedule.length}x`}
                />
                <Metric label="Total a pagar" value={formatCentsBRL(preview.value.totalCents)} />
                <Metric
                  label="Juros do novo plano"
                  value={formatCentsBRL(preview.value.totalInterestCents)}
                  hint={
                    preview.value.terms.financingMonthlyRateBasisPoints > 0
                      ? "Tabela Price"
                      : "Sem juros"
                  }
                />
              </div>
              <SchedulePreviewTable schedule={preview.value.schedule} caption="Novo cronograma" />
            </section>
          )}

          <div className="card-actions">
            <Button disabled={submitting || !preview?.ok} onClick={() => void confirm()}>
              {submitting ? (
                <LoaderCircle className="animate-spin" size={16} />
              ) : (
                <RefreshCcw size={16} />
              )}
              {submitting ? "Renegociando..." : "Confirmar renegociação"}
            </Button>
          </div>
        </>
      )}
    </div>
  );
}
