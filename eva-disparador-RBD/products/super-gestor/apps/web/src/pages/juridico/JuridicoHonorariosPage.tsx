import { useMemo, useState, type FormEvent } from "react";
import { formatBRL } from "@yatta/domain";
import { Badge, Button, Card, EmptyState, Field, Skeleton } from "../../components/ui";
import { currencyToCents } from "../../lib/asset-operations";
import {
  useJuridicoContext,
  useJuridicoMutation,
  useLegalClients,
  useLegalFeeAgreements,
  useLegalInstallments,
  useLegalMatters,
  type LegalFeeAgreement,
  type LegalFeeInstallment,
  type NewFeeAgreementInput,
} from "./juridico-data";
import {
  ADJUSTMENT_INDEXES,
  FEE_TYPE_LABELS,
  agreementStatusLabel,
  basisPointsToPercent,
  canIssueCharge,
  paymentStatusLabel,
  paymentStatusTone,
  percentToBasisPoints,
  previewInstallments,
  successFeeCents,
  type LegalAdjustmentIndex,
  type LegalFeeType,
} from "./juridico-rules";

export interface FeeDraft {
  matterId: string;
  feeType: LegalFeeType;
  total: string;
  installmentCount: string;
  firstDueDate: string;
  successPercent: string;
  adjustmentIndex: LegalAdjustmentIndex | "";
}

const emptyDraft: FeeDraft = {
  matterId: "",
  feeType: "FIXED",
  total: "",
  installmentCount: "2",
  firstDueDate: "",
  successPercent: "",
  adjustmentIndex: "",
};

/** Converte o rascunho no comando; devolve a mensagem do primeiro problema. */
export function buildFeeAgreementInput(
  draft: FeeDraft,
): { input: NewFeeAgreementInput } | { error: string } {
  if (!draft.matterId) return { error: "Escolha o caso." };
  if (draft.feeType === "SUCCESS") {
    const successBasisPoints = percentToBasisPoints(draft.successPercent);
    if (successBasisPoints === null) return { error: "Informe o percentual de êxito (ex.: 20)." };
    return {
      input: {
        matterId: draft.matterId,
        feeType: "SUCCESS",
        successBasisPoints,
        adjustmentIndex: draft.adjustmentIndex,
      },
    };
  }
  let totalAmountCents: string;
  try {
    totalAmountCents = currencyToCents(draft.total);
  } catch {
    return { error: "Informe o valor dos honorários." };
  }
  if (BigInt(totalAmountCents) <= 0n) return { error: "Informe o valor dos honorários." };
  if (!/^\d{4}-\d{2}-\d{2}$/.test(draft.firstDueDate)) {
    return { error: "Informe o primeiro vencimento." };
  }
  const installmentCount = draft.feeType === "INSTALLMENTS" ? Number(draft.installmentCount) : 1;
  if (
    draft.feeType === "INSTALLMENTS" &&
    (!Number.isInteger(installmentCount) || installmentCount < 2 || installmentCount > 120)
  ) {
    return { error: "Parcelado: de 2 a 120 parcelas." };
  }
  return {
    input: {
      matterId: draft.matterId,
      feeType: draft.feeType,
      totalAmountCents,
      installmentCount,
      firstDueDate: draft.firstDueDate,
      adjustmentIndex: draft.adjustmentIndex,
    },
  };
}

function NewFeeAgreementForm({
  organizationId,
  matterOptions,
}: {
  organizationId: string;
  matterOptions: { id: string; label: string }[];
}) {
  const [draft, setDraft] = useState<FeeDraft>(emptyDraft);
  const [error, setError] = useState<string | null>(null);
  const create = useJuridicoMutation((repository, input: NewFeeAgreementInput) =>
    repository.createFeeAgreement(organizationId, input),
  );

  function update<K extends keyof FeeDraft>(key: K, value: FeeDraft[K]) {
    setDraft((current) => ({ ...current, [key]: value }));
  }

  const preview = useMemo(() => {
    if (draft.feeType === "SUCCESS") return [];
    try {
      return previewInstallments(
        BigInt(currencyToCents(draft.total)),
        draft.feeType === "INSTALLMENTS" ? Number(draft.installmentCount) : 1,
        draft.firstDueDate,
      );
    } catch {
      return [];
    }
  }, [draft.feeType, draft.total, draft.installmentCount, draft.firstDueDate]);

  function submit(event: FormEvent) {
    event.preventDefault();
    const built = buildFeeAgreementInput(draft);
    if ("error" in built) {
      setError(built.error);
      return;
    }
    setError(null);
    create.mutate(built.input, {
      onSuccess: () => setDraft(emptyDraft),
      onError: (failure) => setError(failure.message),
    });
  }

  return (
    <form onSubmit={submit} aria-label="Novo contrato de honorários">
      <div className="form-grid">
        <Field label="Caso">
          <select
            name="matterId"
            value={draft.matterId}
            onChange={(event) => update("matterId", event.target.value)}
          >
            <option value="">Escolha o caso</option>
            {matterOptions.map((option) => (
              <option key={option.id} value={option.id}>
                {option.label}
              </option>
            ))}
          </select>
        </Field>
        <Field label="Tipo">
          <select
            name="feeType"
            value={draft.feeType}
            onChange={(event) => update("feeType", event.target.value as LegalFeeType)}
          >
            {Object.entries(FEE_TYPE_LABELS).map(([value, label]) => (
              <option key={value} value={value}>
                {label}
              </option>
            ))}
          </select>
        </Field>
        {draft.feeType === "SUCCESS" ? (
          <Field label="Percentual de êxito (%)" hint="Cobrado quando o valor-base for informado.">
            <input
              name="successPercent"
              value={draft.successPercent}
              onChange={(event) => update("successPercent", event.target.value)}
              inputMode="decimal"
            />
          </Field>
        ) : (
          <>
            <Field label="Valor total (R$)">
              <input
                name="total"
                value={draft.total}
                onChange={(event) => update("total", event.target.value)}
                inputMode="decimal"
              />
            </Field>
            {draft.feeType === "INSTALLMENTS" && (
              <Field label="Parcelas">
                <input
                  name="installmentCount"
                  type="number"
                  min={2}
                  max={120}
                  value={draft.installmentCount}
                  onChange={(event) => update("installmentCount", event.target.value)}
                />
              </Field>
            )}
            <Field label="Primeiro vencimento">
              <input
                name="firstDueDate"
                type="date"
                value={draft.firstDueDate}
                onChange={(event) => update("firstDueDate", event.target.value)}
              />
            </Field>
          </>
        )}
        <Field label="Índice de reajuste (opcional)">
          <select
            name="adjustmentIndex"
            value={draft.adjustmentIndex}
            onChange={(event) =>
              update("adjustmentIndex", event.target.value as LegalAdjustmentIndex | "")
            }
          >
            <option value="">Sem reajuste</option>
            {ADJUSTMENT_INDEXES.map((index) => (
              <option key={index} value={index}>
                {index}
              </option>
            ))}
          </select>
        </Field>
      </div>
      {preview.length > 0 && (
        <p className="field-hint" data-testid="fee-preview">
          {preview.length === 1
            ? `Parcela única de ${formatBRL(preview[0]?.amountCents ?? 0n)}`
            : `${preview.length} parcelas: primeira de ${formatBRL(preview[0]?.amountCents ?? 0n)}, demais de ${formatBRL(preview[1]?.amountCents ?? 0n)}`}
        </p>
      )}
      {error && (
        <p className="field-error" role="alert">
          {error}
        </p>
      )}
      <div className="card-actions">
        <Button type="submit" disabled={create.isPending}>
          Criar contrato
        </Button>
      </div>
    </form>
  );
}

function SuccessBaseForm({
  organizationId,
  agreement,
}: {
  organizationId: string;
  agreement: LegalFeeAgreement;
}) {
  const [base, setBase] = useState("");
  const [dueDate, setDueDate] = useState("");
  const [error, setError] = useState<string | null>(null);
  const save = useJuridicoMutation(
    (repository, input: { baseAmountCents: string; dueDate: string }) =>
      repository.setSuccessBase(organizationId, agreement.id, input.baseAmountCents, input.dueDate),
  );

  let fee: bigint | null = null;
  try {
    fee = successFeeCents(BigInt(currencyToCents(base)), agreement.successBasisPoints ?? 0);
  } catch {
    fee = null;
  }

  function submit(event: FormEvent) {
    event.preventDefault();
    if (!fee || fee <= 0n) {
      setError("Informe o valor-base (condenação, acordo ou proveito econômico).");
      return;
    }
    if (!/^\d{4}-\d{2}-\d{2}$/.test(dueDate)) {
      setError("Informe o vencimento da cobrança de êxito.");
      return;
    }
    setError(null);
    save.mutate(
      { baseAmountCents: currencyToCents(base), dueDate },
      { onError: (failure) => setError(failure.message) },
    );
  }

  return (
    <form onSubmit={submit} aria-label="Valor-base do êxito">
      <div className="form-grid">
        <Field label="Valor-base (R$)">
          <input
            name="successBase"
            value={base}
            onChange={(event) => setBase(event.target.value)}
            inputMode="decimal"
          />
        </Field>
        <Field label="Vencimento">
          <input
            name="successDueDate"
            type="date"
            value={dueDate}
            onChange={(event) => setDueDate(event.target.value)}
          />
        </Field>
      </div>
      {fee !== null && fee > 0n && (
        <p className="field-hint" data-testid="success-preview">
          Honorários de êxito ({basisPointsToPercent(agreement.successBasisPoints)}):{" "}
          {formatBRL(fee)}
        </p>
      )}
      {error && (
        <p className="field-error" role="alert">
          {error}
        </p>
      )}
      <div className="card-actions">
        <Button type="submit" disabled={save.isPending}>
          Informar valor-base e gerar cobrança
        </Button>
      </div>
    </form>
  );
}

function InstallmentsTable({
  organizationId,
  installments,
}: {
  organizationId: string;
  installments: LegalFeeInstallment[];
}) {
  const [error, setError] = useState<string | null>(null);
  const issue = useJuridicoMutation(
    (repository, input: { installment: LegalFeeInstallment; method: "PIX" | "BOLETO" }) =>
      repository.issueCharge(organizationId, input.installment, input.method),
  );

  return (
    <>
      <table className="data-table">
        <thead>
          <tr>
            <th>Parcela</th>
            <th>Vencimento</th>
            <th>Valor</th>
            <th>Pagamento</th>
            <th>Cobrança</th>
          </tr>
        </thead>
        <tbody>
          {installments.map((installment) => (
            <tr key={installment.id}>
              <td>{installment.kind === "SUCCESS" ? "Êxito" : `${installment.sequence}ª`}</td>
              <td>{installment.dueDate.split("-").reverse().join("/")}</td>
              <td>{formatBRL(installment.amountCents)}</td>
              <td>
                <Badge tone={paymentStatusTone(installment.paymentStatus)}>
                  {paymentStatusLabel(installment.paymentStatus)}
                </Badge>
              </td>
              <td>
                {canIssueCharge(installment.paymentStatus) ? (
                  <>
                    <Button
                      variant="secondary"
                      disabled={issue.isPending}
                      onClick={() =>
                        issue.mutate(
                          { installment, method: "PIX" },
                          { onError: (failure) => setError(failure.message) },
                        )
                      }
                    >
                      Pix
                    </Button>{" "}
                    <Button
                      variant="secondary"
                      disabled={issue.isPending}
                      onClick={() =>
                        issue.mutate(
                          { installment, method: "BOLETO" },
                          { onError: (failure) => setError(failure.message) },
                        )
                      }
                    >
                      Boleto
                    </Button>
                  </>
                ) : (
                  "—"
                )}
              </td>
            </tr>
          ))}
        </tbody>
      </table>
      {error && (
        <p className="field-error" role="alert">
          {error}
        </p>
      )}
    </>
  );
}

function AgreementDetail({
  organizationId,
  agreement,
  installments,
}: {
  organizationId: string;
  agreement: LegalFeeAgreement;
  installments: LegalFeeInstallment[];
}) {
  const [error, setError] = useState<string | null>(null);
  const generate = useJuridicoMutation((repository, feeAgreementId: string) =>
    repository.generateInstallments(organizationId, feeAgreementId),
  );

  return (
    <Card
      title={`Contrato ${agreement.number}`}
      description={`${FEE_TYPE_LABELS[agreement.feeType]} · ${agreementStatusLabel(agreement.status)}${
        agreement.adjustmentIndex ? ` · reajuste ${agreement.adjustmentIndex}` : ""
      }`}
    >
      {installments.length > 0 ? (
        <InstallmentsTable organizationId={organizationId} installments={installments} />
      ) : agreement.feeType === "SUCCESS" ? (
        <SuccessBaseForm organizationId={organizationId} agreement={agreement} />
      ) : (
        <div className="card-actions">
          <Button
            disabled={generate.isPending}
            onClick={() =>
              generate.mutate(agreement.id, { onError: (failure) => setError(failure.message) })
            }
          >
            Gerar parcelas
          </Button>
        </div>
      )}
      {error && (
        <p className="field-error" role="alert">
          {error}
        </p>
      )}
    </Card>
  );
}

export function JuridicoHonorariosPage() {
  const { organizationId, organization } = useJuridicoContext();
  const clients = useLegalClients(organizationId);
  const matters = useLegalMatters(organizationId);
  const fees = useLegalFeeAgreements(organizationId);
  const installments = useLegalInstallments(organizationId);
  const [selectedId, setSelectedId] = useState<string | null>(null);

  const clientNames = useMemo(
    () => new Map((clients.data ?? []).map((client) => [client.id, client.displayName])),
    [clients.data],
  );
  const matterById = useMemo(
    () => new Map((matters.data ?? []).map((matter) => [matter.id, matter])),
    [matters.data],
  );
  const matterOptions = useMemo(
    () =>
      (matters.data ?? [])
        .filter((matter) => matter.status !== "CLOSED")
        .map((matter) => ({
          id: matter.id,
          label: `${matter.number} — ${matter.title} (${clientNames.get(matter.clientId) ?? "cliente"})`,
        })),
    [matters.data, clientNames],
  );

  const selected = (fees.data ?? []).find((fee) => fee.id === selectedId) ?? null;
  const selectedInstallments = (installments.data ?? [])
    .filter((installment) => installment.feeAgreementId === selectedId)
    .sort((a, b) => a.sequence - b.sequence);

  if (organization.isError) {
    return (
      <div className="page-stack" role="alert">
        Não foi possível identificar o escritório.
      </div>
    );
  }

  return (
    <div className="page-stack">
      <Card
        title="Contratos de honorários"
        description="Fixo, parcelado ou êxito. A cobrança sai pela conta de pagamento do escritório."
      >
        {fees.isLoading || !organizationId ? (
          <Skeleton />
        ) : fees.isError ? (
          <p role="alert">Seu cargo não tem acesso aos honorários.</p>
        ) : (fees.data ?? []).length === 0 ? (
          <EmptyState
            title="Nenhum contrato de honorários"
            description="Crie o primeiro contrato a partir de um caso."
          />
        ) : (
          <table className="data-table">
            <thead>
              <tr>
                <th>Contrato</th>
                <th>Caso</th>
                <th>Tipo</th>
                <th>Valor</th>
                <th>Situação</th>
              </tr>
            </thead>
            <tbody>
              {(fees.data ?? []).map((fee) => {
                const matter = matterById.get(fee.matterId);
                return (
                  <tr key={fee.id}>
                    <td>
                      <button
                        type="button"
                        className="text-link"
                        onClick={() => setSelectedId(fee.id)}
                      >
                        {fee.number}
                      </button>
                    </td>
                    <td>{matter ? `${matter.number} — ${matter.title}` : "—"}</td>
                    <td>{FEE_TYPE_LABELS[fee.feeType]}</td>
                    <td>
                      {fee.feeType === "SUCCESS"
                        ? basisPointsToPercent(fee.successBasisPoints)
                        : formatBRL(fee.totalAmountCents ?? 0n)}
                    </td>
                    <td>{agreementStatusLabel(fee.status)}</td>
                  </tr>
                );
              })}
            </tbody>
          </table>
        )}
        {organizationId && (
          <NewFeeAgreementForm organizationId={organizationId} matterOptions={matterOptions} />
        )}
      </Card>

      {selected && organizationId && (
        <AgreementDetail
          organizationId={organizationId}
          agreement={selected}
          installments={selectedInstallments}
        />
      )}
    </div>
  );
}
