import type {
  PortfolioAgreement,
  PortfolioCustomer,
  PortfolioReceivable,
} from "../data/vehicle-portfolio-mock-data";
import { digitsOnly } from "./portfolio-profile";

/**
 * Funções puras das telas de Clientes, Contratos e Financeiro da carteira de
 * veículos: busca, filtros e resumo dos recebíveis.
 */

/**
 * Compara dígitos digitados com um valor mascarado (CPF, CNPJ ou telefone).
 * Casa quando os dígitos visíveis contêm o termo ou quando o número completo
 * digitado termina com o último grupo visível.
 */
export function matchesMaskedDigits(term: string, masked: string): boolean {
  const digits = digitsOnly(term);
  if (!digits) return false;
  const visible = digitsOnly(masked);
  if (visible.includes(digits)) return true;
  const tail = /(\d+)\D*$/.exec(masked)?.[1] ?? "";
  return digits.length >= 8 && tail.length >= 2 && digits.endsWith(tail);
}

export function filterPortfolioCustomers(
  rows: readonly PortfolioCustomer[],
  search: string,
  status: string,
  documentType: string,
): PortfolioCustomer[] {
  const term = search.trim().toLocaleLowerCase("pt-BR");
  return rows.filter(
    (customer) =>
      (!term ||
        customer.name.toLocaleLowerCase("pt-BR").includes(term) ||
        matchesMaskedDigits(term, customer.document) ||
        matchesMaskedDigits(term, customer.phone)) &&
      (status === "TODOS" || customer.status === status) &&
      (documentType === "TODOS" || customer.documentType === documentType),
  );
}

export function filterPortfolioAgreements(
  rows: readonly PortfolioAgreement[],
  search: string,
  kind: string,
  status: string,
): PortfolioAgreement[] {
  const term = search.trim().toLocaleLowerCase("pt-BR");
  return rows.filter(
    (agreement) =>
      (!term ||
        [agreement.number, agreement.customer, agreement.asset]
          .join(" ")
          .toLocaleLowerCase("pt-BR")
          .includes(term)) &&
      (kind === "TODOS" || agreement.kind === kind) &&
      (status === "TODOS" || agreement.status === status),
  );
}

export interface ReceivablesSummary {
  openCents: bigint;
  openCount: number;
  overdueCents: bigint;
  overdueCount: number;
  dueSoonCents: bigint;
  dueSoonCount: number;
  salesOpenCents: bigint;
  rentalsOpenCents: bigint;
  overdueCustomers: number;
}

function addDays(iso: string, days: number): string {
  return new Date(Date.parse(`${iso}T00:00:00Z`) + days * 86_400_000).toISOString().slice(0, 10);
}

/** Resumo das parcelas em aberto (valores atualizados com multa e mora). */
export function summarizeReceivables(
  rows: readonly PortfolioReceivable[],
  today: string,
  dueSoonDays = 7,
): ReceivablesSummary {
  const limit = addDays(today, dueSoonDays);
  const overdueCustomers = new Set<string>();
  const summary: ReceivablesSummary = {
    openCents: 0n,
    openCount: 0,
    overdueCents: 0n,
    overdueCount: 0,
    dueSoonCents: 0n,
    dueSoonCount: 0,
    salesOpenCents: 0n,
    rentalsOpenCents: 0n,
    overdueCustomers: 0,
  };
  for (const row of rows) {
    summary.openCents += row.updatedCents;
    summary.openCount += 1;
    if (row.agreementType === "VEHICLE_SALE") summary.salesOpenCents += row.updatedCents;
    else summary.rentalsOpenCents += row.updatedCents;
    if (row.status === "OVERDUE" || row.dueDate < today) {
      summary.overdueCents += row.updatedCents;
      summary.overdueCount += 1;
      overdueCustomers.add(row.customer);
    } else if (row.dueDate <= limit) {
      summary.dueSoonCents += row.updatedCents;
      summary.dueSoonCount += 1;
    }
  }
  summary.overdueCustomers = overdueCustomers.size;
  return summary;
}

/** Parcelas que pedem ação: vencidas e as que vencem nos próximos dias. */
export function actionableReceivables(
  rows: readonly PortfolioReceivable[],
  today: string,
  horizonDays = 30,
): PortfolioReceivable[] {
  const limit = addDays(today, horizonDays);
  return rows.filter((row) => row.status === "OVERDUE" || row.dueDate <= limit);
}

export function formatIsoDate(iso: string): string {
  const [year, month, day] = iso.slice(0, 10).split("-");
  return year && month && day ? `${day}/${month}/${year}` : "—";
}

export function daysLateLabel(days: number): string {
  if (days <= 0) return "—";
  return days === 1 ? "1 dia" : `${days} dias`;
}
