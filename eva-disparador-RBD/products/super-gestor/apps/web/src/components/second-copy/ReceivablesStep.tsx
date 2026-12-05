import { Car, CheckCircle2, FileText, QrCode } from "lucide-react";
import {
  agreementLabel,
  describeVehicle,
  dueSituation,
  formatCents,
  formatDateBR,
  isVehicleAgreement,
  parseCents,
} from "./format";
import { Spinner } from "./Notice";
import { StepHeading } from "./StepHeading";
import type { PaymentMethod, PublicReceivable } from "./types";

export function receivablesState(receivables: readonly PublicReceivable[]) {
  return receivables.length === 0 ? "empty" : "ready";
}

function amountOf(item: PublicReceivable): string {
  return formatCents(parseCents(item.updatedAmountCents) ?? 0n);
}

function installmentLabel(item: PublicReceivable): string {
  return item.installmentCount
    ? `Parcela ${item.sequence} de ${item.installmentCount}`
    : `Parcela ${item.sequence}`;
}

export function ReceivableCard({
  item,
  selected,
  onSelect,
}: {
  item: PublicReceivable;
  selected: boolean;
  onSelect: () => void;
}) {
  const vehicle =
    isVehicleAgreement(item.agreementType) || item.vehiclePlate ? describeVehicle(item) : undefined;
  const situation = dueSituation(item);
  const amount = amountOf(item);
  const title = vehicle ? vehicle.model : item.assetName;
  const label = [
    `Selecionar parcela ${item.sequence}`,
    `contrato ${item.agreementNumber}`,
    vehicle ? `${vehicle.model}${vehicle.plate ? `, placa ${vehicle.plate}` : ""}` : item.assetName,
    `vencimento ${formatDateBR(item.dueDate)}`,
    situation.label,
    `valor atualizado ${amount}`,
  ].join(", ");

  return (
    <li>
      <button
        type="button"
        className={selected ? "sc-receivable is-selected" : "sc-receivable"}
        aria-pressed={selected}
        aria-label={label}
        onClick={onSelect}
      >
        <span className="sc-receivable-top">
          <span className="sc-receivable-kind">
            {vehicle && <Car size={16} aria-hidden />}
            {agreementLabel(item.agreementType)} · {item.agreementNumber}
          </span>
          <span className={`sc-chip is-${situation.tone}`}>{situation.label}</span>
        </span>
        <span className="sc-receivable-title">
          <strong>{title}</strong>
          {vehicle?.plate && <span className="sc-plate">{vehicle.plate}</span>}
        </span>
        <span className="sc-receivable-bottom">
          <span>
            {installmentLabel(item)}
            <br />
            Vencimento {formatDateBR(item.dueDate)}
          </span>
          <span className="sc-receivable-amount">
            <small>Valor atualizado</small>
            <strong>{amount}</strong>
          </span>
        </span>
        {selected && <CheckCircle2 className="sc-receivable-check" size={22} aria-hidden />}
      </button>
    </li>
  );
}

export function ReceivablesStep({
  receivables,
  selectedId,
  onSelect,
  onIssue,
  allowedMethods,
  loading,
  focusOnMount,
}: {
  receivables: readonly PublicReceivable[];
  selectedId?: string;
  onSelect: (item: PublicReceivable) => void;
  onIssue: (method: PaymentMethod) => void;
  allowedMethods: readonly PaymentMethod[];
  loading: PaymentMethod | null;
  focusOnMount?: boolean;
}) {
  const selected = receivables.find((item) => item.installmentId === selectedId);
  const empty = receivablesState(receivables) === "empty";

  return (
    <div className="sc-step">
      <StepHeading
        eyebrow="Parcelas em aberto"
        title={empty ? "Tudo em dia por aqui" : "Escolha uma parcela"}
        description={
          empty
            ? undefined
            : "Os valores vencidos já aparecem com multa e juros, conforme o contrato."
        }
        focusOnMount={focusOnMount}
      />

      {empty ? (
        <div className="sc-empty" role="status">
          <strong>Nenhum pagamento em aberto</strong>
          <p>
            Não encontramos parcelas para pagar. Se você pagou há pouco, a confirmação pode levar
            alguns minutos.
          </p>
        </div>
      ) : (
        <ul className="sc-receivable-list" aria-label="Parcelas em aberto">
          {receivables.map((item) => (
            <ReceivableCard
              key={item.installmentId}
              item={item}
              selected={item.installmentId === selectedId}
              onSelect={() => onSelect(item)}
            />
          ))}
        </ul>
      )}

      {selected && (
        <div className="sc-pay-bar" role="group" aria-label="Forma de pagamento">
          <p className="sc-pay-bar-summary">
            {installmentLabel(selected)} · <strong>{amountOf(selected)}</strong>
          </p>
          <div className="sc-pay-bar-actions">
            {allowedMethods.includes("PIX") && (
              <button
                type="button"
                className="sc-button sc-button-primary"
                disabled={loading !== null}
                onClick={() => onIssue("PIX")}
              >
                {loading === "PIX" ? <Spinner /> : <QrCode size={18} aria-hidden />}
                <span>{loading === "PIX" ? "Gerando Pix..." : "Emitir Pix"}</span>
              </button>
            )}
            {allowedMethods.includes("BOLETO") && (
              <button
                type="button"
                className="sc-button sc-button-secondary"
                disabled={loading !== null}
                onClick={() => onIssue("BOLETO")}
              >
                {loading === "BOLETO" ? <Spinner /> : <FileText size={18} aria-hidden />}
                <span>{loading === "BOLETO" ? "Gerando boleto..." : "Emitir boleto"}</span>
              </button>
            )}
          </div>
        </div>
      )}
    </div>
  );
}
