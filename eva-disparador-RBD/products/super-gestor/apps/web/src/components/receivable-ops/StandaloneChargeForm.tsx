import { useQueryClient } from "@tanstack/react-query";
import { LoaderCircle, Save } from "lucide-react";
import { useMemo, useState, type ChangeEvent, type FormEvent } from "react";
import { toast } from "sonner";
import { useTenantRuntime } from "../../config/TenantRuntime";
import { useAssetCustomers, useAssets } from "../../data/assets-platform-data";
import {
  chargeCategoryLabel,
  chargeCategoryOptions,
  type ChargeCategory,
} from "../../lib/receivable-operations";
import { tenantHasVehicles } from "../../lib/vehicle-content-guard";
import { formatCentsBRL } from "../financing/format";
import { Button, Field } from "../ui";
import {
  MAX_STANDALONE_INSTALLMENTS,
  defaultStandaloneDraft,
  resolveStandaloneCharge,
  type StandaloneChargeDraft,
} from "./drafts";
import { useIdempotencyKey, useReceivablePlans } from "./hooks";
import { createStandaloneCharge, type OperationResult } from "./service";
import { Notice, SchedulePreviewTable, errorMessage } from "./shared";

type TextField = Exclude<keyof StandaloneChargeDraft, "category" | "frequency">;

/** Textos do formulário: com veículos, os exemplos falam de multa e transferência. */
function formTexts(hasVehicles: boolean) {
  return hasVehicles
    ? {
        intro:
          "Multa de trânsito, avaria, taxa de transferência e outras cobranças fora do cronograma do contrato. Multa, mora e carência ficam gravadas nesta cobrança.",
        contractHint: "Vincula a cobrança a uma venda ou locação.",
        descriptionPlaceholder: "Multa de trânsito AIT 123456",
        referenceHint: "Auto de infração, orçamento, protocolo.",
      }
    : {
        intro:
          "Taxas, reembolsos, cauções e outras cobranças fora do cronograma do contrato. Multa, mora e carência ficam gravadas nesta cobrança.",
        contractHint: "Vincula a cobrança a um contrato do cliente.",
        descriptionPlaceholder: "Reembolso de despesa de manutenção",
        referenceHint: "Orçamento, nota fiscal, protocolo.",
      };
}

function initialDraft(hasVehicles: boolean): StandaloneChargeDraft {
  const draft = defaultStandaloneDraft();
  return hasVehicles ? draft : { ...draft, category: "OTHER" };
}

export function StandaloneChargeForm() {
  const { tenant, hasModule } = useTenantRuntime();
  const hasVehicles = tenantHasVehicles(hasModule);
  const texts = formTexts(hasVehicles);
  const categories = chargeCategoryOptions(hasVehicles);
  const queryClient = useQueryClient();
  const customers = useAssetCustomers();
  const assets = useAssets();
  const plans = useReceivablePlans();
  const [draft, setDraft] = useState<StandaloneChargeDraft>(() => initialDraft(hasVehicles));
  const [submitting, setSubmitting] = useState(false);
  const [result, setResult] = useState<OperationResult | null>(null);
  const idempotency = useIdempotencyKey("standalone");

  const resolved = useMemo(() => {
    try {
      return { ok: true as const, value: resolveStandaloneCharge(draft) };
    } catch (error) {
      return { ok: false as const, message: errorMessage(error, "Dados inválidos.") };
    }
  }, [draft]);

  const contracts = useMemo(
    () =>
      (plans.data ?? []).filter(
        (plan) =>
          plan.agreementId &&
          plan.scheduleType !== "STANDALONE_CHARGE" &&
          (!draft.counterpartyId || plan.counterpartyId === draft.counterpartyId),
      ),
    [plans.data, draft.counterpartyId],
  );
  const vehicles = useMemo(
    () => (hasVehicles ? (assets.data ?? []).filter((asset) => asset.type === "VEHICLE") : []),
    [assets.data, hasVehicles],
  );

  function update(field: TextField) {
    return (event: ChangeEvent<HTMLInputElement | HTMLSelectElement | HTMLTextAreaElement>) =>
      setDraft((current) => ({ ...current, [field]: event.target.value }));
  }

  function selectContract(agreementId: string) {
    const contract = contracts.find((plan) => plan.agreementId === agreementId);
    setDraft((current) => ({
      ...current,
      agreementId,
      assetId: contract?.assetId ?? current.assetId,
    }));
  }

  async function handleSubmit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    if (!resolved.ok) {
      toast.error(resolved.message);
      return;
    }
    setSubmitting(true);
    try {
      const payload = resolved.value.payload;
      const response = await createStandaloneCharge(
        tenant.slug,
        payload,
        idempotency.keyFor(payload),
      );
      idempotency.reset();
      setResult(response);
      toast.success(`Cobrança avulsa ${response.operationNumber} registrada.`);
      setDraft(initialDraft(hasVehicles));
      await queryClient.invalidateQueries({ queryKey: ["receivable-operation-plans"] });
    } catch (error) {
      toast.error(errorMessage(error, "Não foi possível registrar a cobrança."));
    } finally {
      setSubmitting(false);
    }
  }

  const installmentCount = Number.parseInt(draft.installmentCount, 10) || 1;

  return (
    <form className="grid gap-5" onSubmit={(event) => void handleSubmit(event)}>
      <p className="m-0 text-sm text-[var(--muted)]">{texts.intro}</p>

      <div className="form-grid">
        <Field label="Cliente">
          <select
            name="counterpartyId"
            required
            value={draft.counterpartyId}
            onChange={(event) =>
              setDraft((current) => ({
                ...current,
                counterpartyId: event.target.value,
                agreementId: "",
              }))
            }
          >
            <option value="">{customers.isLoading ? "Carregando..." : "Selecione"}</option>
            {(customers.data ?? []).map((customer) => (
              <option key={customer.id} value={customer.id}>
                {customer.name} · {customer.document}
              </option>
            ))}
          </select>
        </Field>
        <Field label="Contrato (opcional)" hint={texts.contractHint}>
          <select
            name="agreementId"
            value={draft.agreementId}
            onChange={(event) => selectContract(event.target.value)}
          >
            <option value="">Sem contrato</option>
            {contracts.map((plan) => (
              <option key={plan.id} value={plan.agreementId ?? ""}>
                {plan.agreementNumber} · {plan.assetName ?? plan.customer}
              </option>
            ))}
          </select>
        </Field>
        {hasVehicles && (
          <Field label="Veículo (opcional)">
            <select
              name="assetId"
              value={draft.assetId}
              disabled={Boolean(draft.agreementId)}
              onChange={update("assetId")}
            >
              <option value="">Sem veículo</option>
              {vehicles.map((asset) => (
                <option key={asset.id} value={asset.id}>
                  {asset.code} · {asset.name}
                </option>
              ))}
            </select>
          </Field>
        )}
        <Field label="Tipo de cobrança">
          <select
            name="category"
            value={draft.category}
            onChange={(event) =>
              setDraft((current) => ({
                ...current,
                category: event.target.value as ChargeCategory,
              }))
            }
          >
            {categories.map((code) => (
              <option key={code} value={code}>
                {chargeCategoryLabel(code, hasVehicles)}
              </option>
            ))}
          </select>
        </Field>
        <Field label="Descrição" hint="Aparece para o cliente na cobrança.">
          <input
            name="description"
            required
            maxLength={500}
            placeholder={texts.descriptionPlaceholder}
            value={draft.description}
            onChange={update("description")}
          />
        </Field>
        <Field label="Referência (opcional)" hint={texts.referenceHint}>
          <input
            name="reference"
            maxLength={120}
            value={draft.reference}
            onChange={update("reference")}
          />
        </Field>
        <Field label="Valor">
          <input
            name="amount"
            inputMode="decimal"
            required
            placeholder="293,47"
            value={draft.amount}
            onChange={update("amount")}
          />
        </Field>
        <Field label={installmentCount > 1 ? "Primeiro vencimento" : "Vencimento"}>
          <input
            name="dueDate"
            type="date"
            required
            value={draft.dueDate}
            onChange={update("dueDate")}
          />
        </Field>
        <Field label="Parcelas" hint="Sem juros de parcelamento.">
          <input
            name="installmentCount"
            type="number"
            min={1}
            max={MAX_STANDALONE_INSTALLMENTS}
            value={draft.installmentCount}
            onChange={update("installmentCount")}
          />
        </Field>
        {installmentCount > 1 && (
          <Field label="Frequência">
            <select
              name="frequency"
              value={draft.frequency}
              onChange={(event) =>
                setDraft((current) => ({
                  ...current,
                  frequency: event.target.value as StandaloneChargeDraft["frequency"],
                }))
              }
            >
              <option value="MONTHLY">Mensal</option>
              <option value="WEEKLY">Semanal</option>
            </select>
          </Field>
        )}
        <Field label="Multa por atraso (%)" hint="Cobrada uma vez, depois da carência.">
          <input
            name="lateFee"
            inputMode="decimal"
            value={draft.lateFee}
            onChange={update("lateFee")}
          />
        </Field>
        <Field label="Juros de mora (% a.m.)" hint="Proporcional aos dias de atraso.">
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
      </div>

      {resolved.ok && installmentCount > 1 && (
        <SchedulePreviewTable schedule={resolved.value.schedule} caption="Parcelas da cobrança" />
      )}
      {!resolved.ok && draft.amount && <Notice title="Revise os dados">{resolved.message}</Notice>}

      {result && (
        <Notice title={`Cobrança ${result.operationNumber} registrada`}>
          {typeof result.amountCents === "string" || typeof result.amountCents === "number"
            ? `Valor ${formatCentsBRL(BigInt(String(result.amountCents)))}. `
            : ""}
          A cobrança entra em Recebíveis e pode ser emitida pelo gateway do parceiro.
        </Notice>
      )}

      <div className="card-actions">
        <Button disabled={submitting || !resolved.ok} type="submit">
          {submitting ? <LoaderCircle className="animate-spin" size={16} /> : <Save size={16} />}
          {submitting ? "Registrando..." : "Registrar cobrança"}
        </Button>
      </div>
    </form>
  );
}
