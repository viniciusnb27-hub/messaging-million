import { formatBRL } from "@yatta/domain";
import { humanizeStatusCode, type StatusLabel, type StatusTone } from "../../lib/status-labels";

function label(
  map: Record<string, [string, StatusTone]>,
  code: string | null | undefined,
): StatusLabel {
  const entry = map[String(code ?? "")];
  return entry
    ? { label: entry[0], tone: entry[1] }
    : { label: humanizeStatusCode(code), tone: "neutral" };
}

const chargeKinds: Record<string, [string, StatusTone]> = {
  RENT: ["Aluguel", "info"],
  SECURITY_DEPOSIT: ["Caução", "neutral"],
  EXCESS_MILEAGE: ["Excedente de km", "warning"],
  TRAFFIC_FINE: ["Multa de trânsito", "danger"],
  DAMAGE: ["Avaria", "warning"],
  FUEL: ["Combustível", "warning"],
  CLEANING: ["Limpeza", "neutral"],
  OTHER: ["Outros", "neutral"],
};

const operationalStatuses: Record<string, [string, StatusTone]> = {
  AWAITING_DELIVERY: ["Aguardando entrega", "warning"],
  ON_RENT: ["Em uso", "success"],
  SETTLEMENT_PENDING: ["Acerto pendente", "warning"],
  CLOSED: ["Encerrada", "neutral"],
};

const inspectionKinds: Record<string, [string, StatusTone]> = {
  DELIVERY: ["Entrega", "info"],
  RETURN: ["Devolução", "info"],
  SWAP_OUT: ["Saída na troca", "neutral"],
  SWAP_IN: ["Entrada na troca", "neutral"],
  PERIODIC: ["Periódica", "neutral"],
};

const depositStatuses: Record<string, [string, StatusTone]> = {
  NONE: ["Sem caução", "neutral"],
  NOT_CHARGED: ["Não cobrada", "warning"],
  CHARGED: ["Cobrada", "info"],
  SETTLED: ["Acertada", "success"],
  CANCELLED: ["Cancelada", "neutral"],
};

const fineStatuses: Record<string, [string, StatusTone]> = {
  REGISTERED: ["Registrada", "neutral"],
  CHARGED: ["Repassada", "warning"],
  OWNER_RESPONSIBILITY: ["Por conta da locadora", "neutral"],
  CONTESTED: ["Em recurso", "info"],
  CANCELLED: ["Cancelada", "neutral"],
};

const installmentStatuses: Record<string, [string, StatusTone]> = {
  PLANNED: ["Prevista", "neutral"],
  OPEN: ["Em aberto", "info"],
  PARTIALLY_PAID: ["Paga em parte", "warning"],
  PAID: ["Paga", "success"],
  OVERDUE: ["Vencida", "danger"],
  CANCELLED: ["Cancelada", "neutral"],
  RENEGOTIATED: ["Renegociada", "neutral"],
};

const timelineTypes: Record<string, [string, StatusTone]> = {
  OPERATION_STARTED: ["Contrato", "info"],
  DELIVERED: ["Entrega", "success"],
  INSPECTION: ["Vistoria", "neutral"],
  MILEAGE: ["Km", "neutral"],
  RENT_SCHEDULED: ["Aluguel", "info"],
  CHARGE_ADDED: ["Cobrança", "warning"],
  DEPOSIT_CHARGED: ["Caução", "info"],
  DEPOSIT_REFUNDED: ["Caução", "success"],
  EXCESS_MILEAGE: ["Excedente", "warning"],
  TRAFFIC_FINE: ["Multa", "danger"],
  TRAFFIC_FINE_STATUS: ["Multa", "neutral"],
  VEHICLE_SWAPPED: ["Troca", "info"],
  BLOCKED: ["Bloqueio", "danger"],
  UNBLOCKED: ["Desbloqueio", "success"],
  SETTINGS_UPDATED: ["Regras", "neutral"],
  RETURNED: ["Devolução", "info"],
  REOPENED: ["Reabertura", "warning"],
  CLOSED: ["Encerramento", "success"],
  PAYMENT: ["Pagamento", "success"],
};

export const rentalChargeKindLabel = (code: string | null | undefined) => label(chargeKinds, code);
export const rentalOperationalStatusLabel = (code: string | null | undefined) =>
  label(operationalStatuses, code);
export const rentalInspectionKindLabel = (code: string | null | undefined) =>
  label(inspectionKinds, code);
export const rentalDepositStatusLabel = (code: string | null | undefined) =>
  label(depositStatuses, code);
export const rentalFineStatusLabel = (code: string | null | undefined) => label(fineStatuses, code);
export const rentalInstallmentStatusLabel = (code: string | null | undefined) =>
  label(installmentStatuses, code);
export const rentalTimelineTypeLabel = (code: string | null | undefined) =>
  label(timelineTypes, code);

export const excessModeLabel = (mode: string) =>
  mode === "PER_PERIOD" ? "Cobrado a cada leitura semanal" : "Cobrado na devolução";

export function brl(value: bigint | null | undefined): string {
  return value == null ? "—" : formatBRL(value);
}

export function km(value: number | null | undefined): string {
  return value == null ? "—" : `${value.toLocaleString("pt-BR")} km`;
}

export function fuel(eighths: number): string {
  if (eighths === 8) return "Cheio (8/8)";
  if (eighths === 0) return "Vazio (0/8)";
  return `${eighths}/8`;
}

export function dateBR(value: string | null | undefined): string {
  if (!value) return "—";
  const [year, month, day] = value.slice(0, 10).split("-");
  return year && month && day ? `${day}/${month}/${year}` : value;
}

export function dateTimeBR(value: string | null | undefined): string {
  if (!value) return "—";
  const parsed = new Date(value);
  if (Number.isNaN(parsed.getTime())) return value;
  return parsed.toLocaleString("pt-BR", {
    day: "2-digit",
    month: "2-digit",
    year: "numeric",
    hour: "2-digit",
    minute: "2-digit",
  });
}
