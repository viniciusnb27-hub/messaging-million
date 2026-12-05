/**
 * Cálculos do painel de veículos (frente 16).
 *
 * Espelham as views de supabase/migrations/202610170016_vehicle_dashboard_views.sql
 * para que o modo de demonstração (env.useMocks) mostre os mesmos números que o
 * banco mostraria. Valores em centavos são sempre bigint; datas são "yyyy-mm-dd".
 */

export type AgingBucketCode = "1-15" | "16-30" | "31-60" | "61-90" | "90+";

export interface AgingBucketDefinition {
  code: AgingBucketCode;
  label: string;
  minDays: number;
  maxDays: number | null;
}

export const AGING_BUCKETS: readonly AgingBucketDefinition[] = [
  { code: "1-15", label: "1 a 15 dias", minDays: 1, maxDays: 15 },
  { code: "16-30", label: "16 a 30 dias", minDays: 16, maxDays: 30 },
  { code: "31-60", label: "31 a 60 dias", minDays: 31, maxDays: 60 },
  { code: "61-90", label: "61 a 90 dias", minDays: 61, maxDays: 90 },
  { code: "90+", label: "Mais de 90 dias", minDays: 91, maxDays: null },
];

/** Mesma regra de app.vehicle_dashboard_aging_bucket: nulo quando não há atraso. */
export function agingBucketFor(daysLate: number): AgingBucketCode | null {
  if (!Number.isFinite(daysLate) || daysLate < 1) return null;
  if (daysLate <= 15) return "1-15";
  if (daysLate <= 30) return "16-30";
  if (daysLate <= 60) return "31-60";
  if (daysLate <= 90) return "61-90";
  return "90+";
}

export function isAgingBucketCode(value: unknown): value is AgingBucketCode {
  return AGING_BUCKETS.some((bucket) => bucket.code === value);
}

const DAY_MS = 86_400_000;

function isoToUtcMs(iso: string): number {
  const [year, month, day] = iso.slice(0, 10).split("-").map(Number);
  if (!year || !month || !day) throw new Error(`Data inválida: ${iso}`);
  return Date.UTC(year, month - 1, day);
}

/** Dias corridos de `fromIso` até `toIso` (positivo quando `toIso` é depois). */
export function daysBetween(fromIso: string, toIso: string): number {
  return Math.round((isoToUtcMs(toIso) - isoToUtcMs(fromIso)) / DAY_MS);
}

export function addDays(iso: string, days: number): string {
  return new Date(isoToUtcMs(iso) + days * DAY_MS).toISOString().slice(0, 10);
}

/** "Hoje" no fuso da organização, como `timezone(o.timezone, now())::date`. */
export function todayIn(timeZone = "America/Sao_Paulo", now = new Date()): string {
  return new Intl.DateTimeFormat("en-CA", {
    timeZone,
    year: "numeric",
    month: "2-digit",
    day: "2-digit",
  }).format(now);
}

export type VehicleScheduleType = "VEHICLE_SALE" | "VEHICLE_RENT";

export interface OpenVehicleInstallment {
  id: string;
  scheduleType: VehicleScheduleType;
  frequency: "ONCE" | "DAILY" | "WEEKLY" | "MONTHLY";
  agreementId: string;
  agreementNumber: string;
  counterpartyId: string;
  customerAccountId: string | null;
  customer: string;
  asset: string;
  sequence: number;
  installmentCount: number | null;
  dueDate: string;
  originalCents: bigint;
  paidCents: bigint;
  /** Juros do parcelamento contidos no valor original (não é mora). */
  interestCents: bigint;
}

export interface OpenBalanceSplit {
  balanceCents: bigint;
  principalCents: bigint;
  interestCents: bigint;
}

function maxBig(a: bigint, b: bigint): bigint {
  return a > b ? a : b;
}

function minBig(a: bigint, b: bigint): bigint {
  return a < b ? a : b;
}

/** Pagamento parcial abate primeiro os juros; o restante do saldo é principal. */
export function splitOpenBalance(input: {
  originalCents: bigint;
  paidCents: bigint;
  interestCents: bigint;
}): OpenBalanceSplit {
  const balanceCents = maxBig(input.originalCents - input.paidCents, 0n);
  const interestCents = minBig(maxBig(input.interestCents - input.paidCents, 0n), balanceCents);
  return { balanceCents, principalCents: balanceCents - interestCents, interestCents };
}

export function daysLateOn(dueDate: string, today: string): number {
  return Math.max(daysBetween(dueDate, today), 0);
}

export interface AgingBucketSummary extends AgingBucketDefinition {
  installments: number;
  customers: number;
  balanceCents: bigint;
  saleBalanceCents: bigint;
  rentBalanceCents: bigint;
}

export function emptyAging(): AgingBucketSummary[] {
  return AGING_BUCKETS.map((bucket) => ({
    ...bucket,
    installments: 0,
    customers: 0,
    balanceCents: 0n,
    saleBalanceCents: 0n,
    rentBalanceCents: 0n,
  }));
}

export function summarizeAging(
  installments: readonly OpenVehicleInstallment[],
  today: string,
): AgingBucketSummary[] {
  const rows = emptyAging();
  const customersByBucket = new Map<AgingBucketCode, Set<string>>();
  for (const installment of installments) {
    const bucket = agingBucketFor(daysBetween(installment.dueDate, today));
    if (!bucket) continue;
    const { balanceCents } = splitOpenBalance(installment);
    if (balanceCents <= 0n) continue;
    const row = rows.find((item) => item.code === bucket);
    if (!row) continue;
    row.installments += 1;
    row.balanceCents += balanceCents;
    if (installment.scheduleType === "VEHICLE_SALE") row.saleBalanceCents += balanceCents;
    else row.rentBalanceCents += balanceCents;
    const customers = customersByBucket.get(bucket) ?? new Set<string>();
    customers.add(installment.counterpartyId);
    customersByBucket.set(bucket, customers);
    row.customers = customers.size;
  }
  return rows;
}

export interface AgingBar extends AgingBucketSummary {
  /** Largura da barra (0–100) relativa à maior faixa em valor. */
  widthPercent: number;
  /** Participação da faixa no total vencido, em pontos-base. */
  shareBasisPoints: number;
}

export function agingBars(buckets: readonly AgingBucketSummary[]): AgingBar[] {
  const total = buckets.reduce((sum, bucket) => sum + bucket.balanceCents, 0n);
  const largest = buckets.reduce((max, bucket) => maxBig(max, bucket.balanceCents), 0n);
  return buckets.map((bucket) => ({
    ...bucket,
    widthPercent: largest === 0n ? 0 : Number((bucket.balanceCents * 10_000n) / largest) / 100,
    shareBasisPoints: total === 0n ? 0 : ratioBasisPoints(bucket.balanceCents, total),
  }));
}

/** round(part * 10000 / total) com meio para cima, sem passar por float. */
export function ratioBasisPoints(part: bigint, total: bigint): number {
  if (total <= 0n) return 0;
  return Number((part * 20_000n + total) / (2n * total));
}

export interface FleetCounts {
  rented: number;
  available: number;
  reserved: number;
  maintenance: number;
}

export function fleetTotal(counts: FleetCounts): number {
  return counts.rented + counts.available + counts.reserved + counts.maintenance;
}

/** Ocupação = alugados / (alugados + disponíveis + reservados + manutenção). */
export function fleetOccupancyBasisPoints(counts: FleetCounts): number {
  const total = fleetTotal(counts);
  if (total <= 0) return 0;
  return ratioBasisPoints(BigInt(counts.rented), BigInt(total));
}

/** 3333 -> "33,3%"; 10000 -> "100%". */
export function formatBasisPointsPercent(basisPoints: number, fractionDigits = 1): string {
  return `${new Intl.NumberFormat("pt-BR", {
    minimumFractionDigits: 0,
    maximumFractionDigits: fractionDigits,
  }).format(basisPoints / 100)}%`;
}

/** Taxa ao mês: 199 -> "1,99% a.m.". */
export function formatMonthlyRate(basisPoints: number | null): string {
  if (basisPoints == null) return "—";
  return `${new Intl.NumberFormat("pt-BR", {
    minimumFractionDigits: 2,
    maximumFractionDigits: 2,
  }).format(basisPoints / 100)}% a.m.`;
}

export interface PortfolioSummary {
  saleToMatureInstallments: number;
  saleToMatureBalanceCents: bigint;
  saleToMaturePrincipalCents: bigint;
  saleToMatureInterestCents: bigint;
  saleOpenContracts: number;
  rentToMatureBalanceCents: bigint;
  overdueInstallments: number;
  overdueBalanceCents: bigint;
  openBalanceCents: bigint;
  receivedMonthCents: bigint;
  receivedMonthPayments: number;
}

export function summarizePortfolio(
  installments: readonly OpenVehicleInstallment[],
  today: string,
  received: { cents: bigint; payments: number } = { cents: 0n, payments: 0 },
): PortfolioSummary {
  const summary: PortfolioSummary = {
    saleToMatureInstallments: 0,
    saleToMatureBalanceCents: 0n,
    saleToMaturePrincipalCents: 0n,
    saleToMatureInterestCents: 0n,
    saleOpenContracts: 0,
    rentToMatureBalanceCents: 0n,
    overdueInstallments: 0,
    overdueBalanceCents: 0n,
    openBalanceCents: 0n,
    receivedMonthCents: received.cents,
    receivedMonthPayments: received.payments,
  };
  const saleContracts = new Set<string>();
  for (const installment of installments) {
    const split = splitOpenBalance(installment);
    if (split.balanceCents <= 0n) continue;
    const late = daysLateOn(installment.dueDate, today) > 0;
    summary.openBalanceCents += split.balanceCents;
    if (installment.scheduleType === "VEHICLE_SALE") saleContracts.add(installment.agreementId);
    if (late) {
      summary.overdueInstallments += 1;
      summary.overdueBalanceCents += split.balanceCents;
    } else if (installment.scheduleType === "VEHICLE_SALE") {
      summary.saleToMatureInstallments += 1;
      summary.saleToMatureBalanceCents += split.balanceCents;
      summary.saleToMaturePrincipalCents += split.principalCents;
      summary.saleToMatureInterestCents += split.interestCents;
    } else {
      summary.rentToMatureBalanceCents += split.balanceCents;
    }
  }
  summary.saleOpenContracts = saleContracts.size;
  return summary;
}

export interface OverdueRentalsSummary {
  overdueContracts: number;
  overdueDrivers: number;
  overdueInstallments: number;
  overdueBalanceCents: bigint;
  maxDaysLate: number;
}

export function summarizeOverdueWeeklyRentals(
  installments: readonly OpenVehicleInstallment[],
  today: string,
): OverdueRentalsSummary {
  const contracts = new Set<string>();
  const drivers = new Set<string>();
  const summary: OverdueRentalsSummary = {
    overdueContracts: 0,
    overdueDrivers: 0,
    overdueInstallments: 0,
    overdueBalanceCents: 0n,
    maxDaysLate: 0,
  };
  for (const installment of installments) {
    if (installment.scheduleType !== "VEHICLE_RENT" || installment.frequency !== "WEEKLY") continue;
    const late = daysLateOn(installment.dueDate, today);
    const { balanceCents } = splitOpenBalance(installment);
    if (late <= 0 || balanceCents <= 0n) continue;
    contracts.add(installment.agreementId);
    drivers.add(installment.counterpartyId);
    summary.overdueInstallments += 1;
    summary.overdueBalanceCents += balanceCents;
    summary.maxDaysLate = Math.max(summary.maxDaysLate, late);
  }
  summary.overdueContracts = contracts.size;
  summary.overdueDrivers = drivers.size;
  return summary;
}

export interface UpcomingDue {
  id: string;
  scheduleType: VehicleScheduleType;
  agreementNumber: string;
  counterpartyId: string;
  customerAccountId: string | null;
  customer: string;
  asset: string;
  sequence: number;
  installmentCount: number | null;
  dueDate: string;
  daysUntilDue: number;
  balanceCents: bigint;
}

/** Vencimentos de hoje até hoje + (dias - 1), como a view app_vehicle_dashboard_upcoming. */
export function upcomingDue(
  installments: readonly OpenVehicleInstallment[],
  today: string,
  days = 7,
): UpcomingDue[] {
  return installments
    .map((installment) => ({
      installment,
      daysUntilDue: daysBetween(today, installment.dueDate),
      balanceCents: splitOpenBalance(installment).balanceCents,
    }))
    .filter(
      ({ daysUntilDue, balanceCents }) =>
        daysUntilDue >= 0 && daysUntilDue < days && balanceCents > 0n,
    )
    .sort(
      (a, b) =>
        a.daysUntilDue - b.daysUntilDue ||
        a.installment.customer.localeCompare(b.installment.customer, "pt-BR"),
    )
    .map(({ installment, daysUntilDue, balanceCents }) => ({
      id: installment.id,
      scheduleType: installment.scheduleType,
      agreementNumber: installment.agreementNumber,
      counterpartyId: installment.counterpartyId,
      customerAccountId: installment.customerAccountId,
      customer: installment.customer,
      asset: installment.asset,
      sequence: installment.sequence,
      installmentCount: installment.installmentCount,
      dueDate: installment.dueDate,
      daysUntilDue,
      balanceCents,
    }));
}

export interface OverdueCustomer {
  counterpartyId: string;
  customerAccountId: string | null;
  customer: string;
  agreementNumbers: string;
  overdueInstallments: number;
  overdueBalanceCents: bigint;
  updatedAmountCents: bigint;
  maxDaysLate: number;
  agingBucket: AgingBucketCode | null;
  oldestDueDate: string;
}

/** Agrupa por cliente; sem multa/mora no modo demonstração (valor atualizado = saldo). */
export function overdueCustomers(
  installments: readonly OpenVehicleInstallment[],
  today: string,
): OverdueCustomer[] {
  const byCustomer = new Map<string, OverdueCustomer & { agreements: Set<string> }>();
  for (const installment of installments) {
    const late = daysLateOn(installment.dueDate, today);
    const { balanceCents } = splitOpenBalance(installment);
    if (late <= 0 || balanceCents <= 0n) continue;
    const current = byCustomer.get(installment.counterpartyId) ?? {
      counterpartyId: installment.counterpartyId,
      customerAccountId: installment.customerAccountId,
      customer: installment.customer,
      agreementNumbers: "",
      overdueInstallments: 0,
      overdueBalanceCents: 0n,
      updatedAmountCents: 0n,
      maxDaysLate: 0,
      agingBucket: null,
      oldestDueDate: installment.dueDate,
      agreements: new Set<string>(),
    };
    current.customerAccountId ??= installment.customerAccountId;
    current.overdueInstallments += 1;
    current.overdueBalanceCents += balanceCents;
    current.updatedAmountCents += balanceCents;
    current.maxDaysLate = Math.max(current.maxDaysLate, late);
    if (installment.dueDate < current.oldestDueDate) current.oldestDueDate = installment.dueDate;
    current.agreements.add(installment.agreementNumber);
    byCustomer.set(installment.counterpartyId, current);
  }
  return sortOverdueCustomers(
    [...byCustomer.values()].map(({ agreements, ...row }) => ({
      ...row,
      agreementNumbers: [...agreements].sort().join(", "),
      agingBucket: agingBucketFor(row.maxDaysLate),
    })),
  );
}

/** Maiores atrasos primeiro; empate pelo maior saldo. */
export function sortOverdueCustomers(rows: readonly OverdueCustomer[]): OverdueCustomer[] {
  return [...rows].sort((a, b) => {
    if (b.maxDaysLate !== a.maxDaysLate) return b.maxDaysLate - a.maxDaysLate;
    if (b.overdueBalanceCents === a.overdueBalanceCents) return 0;
    return b.overdueBalanceCents > a.overdueBalanceCents ? 1 : -1;
  });
}

export interface VehicleSaleRecord {
  mode: "CASH" | "INSTALLMENT";
  priceCents: bigint;
  downPaymentCents: bigint;
  financedPrincipalCents: bigint;
  monthlyRateBasisPoints: number;
}

export interface SalesMonthSummary {
  salesCount: number;
  salesTotalCents: bigint;
  cashSalesCount: number;
  cashSalesTotalCents: bigint;
  installmentSalesCount: number;
  installmentSalesTotalCents: bigint;
  downPaymentCents: bigint;
  financedPrincipalCents: bigint;
  averageTicketCents: bigint;
  /** Média simples da taxa ao mês das vendas parceladas. Nulo sem parceladas. */
  averageMonthlyRateBasisPoints: number | null;
  /** Média ponderada pelo principal financiado. Nulo sem principal financiado. */
  weightedMonthlyRateBasisPoints: number | null;
}

function roundHalfUpDiv(numerator: bigint, denominator: bigint): bigint {
  if (denominator === 0n) return 0n;
  return (numerator * 2n + denominator) / (2n * denominator);
}

function round2(value: number): number {
  return Math.round(value * 100) / 100;
}

export function summarizeSales(sales: readonly VehicleSaleRecord[]): SalesMonthSummary {
  const cash = sales.filter((sale) => sale.mode === "CASH");
  const installment = sales.filter((sale) => sale.mode === "INSTALLMENT");
  const sum = (rows: readonly VehicleSaleRecord[], pick: (sale: VehicleSaleRecord) => bigint) =>
    rows.reduce((total, sale) => total + pick(sale), 0n);
  const salesTotalCents = sum(sales, (sale) => sale.priceCents);
  const financedPrincipalCents = sum(installment, (sale) => sale.financedPrincipalCents);
  const weightedNumerator = installment.reduce(
    (total, sale) => total + BigInt(sale.monthlyRateBasisPoints) * sale.financedPrincipalCents,
    0n,
  );
  return {
    salesCount: sales.length,
    salesTotalCents,
    cashSalesCount: cash.length,
    cashSalesTotalCents: sum(cash, (sale) => sale.priceCents),
    installmentSalesCount: installment.length,
    installmentSalesTotalCents: sum(installment, (sale) => sale.priceCents),
    downPaymentCents: sum(installment, (sale) => sale.downPaymentCents),
    financedPrincipalCents,
    averageTicketCents:
      sales.length === 0 ? 0n : roundHalfUpDiv(salesTotalCents, BigInt(sales.length)),
    averageMonthlyRateBasisPoints:
      installment.length === 0
        ? null
        : round2(
            installment.reduce((total, sale) => total + sale.monthlyRateBasisPoints, 0) /
              installment.length,
          ),
    weightedMonthlyRateBasisPoints:
      financedPrincipalCents === 0n
        ? null
        : Number(roundHalfUpDiv(weightedNumerator * 100n, financedPrincipalCents)) / 100,
  };
}

export interface FleetSummary extends FleetCounts {
  fleetTotal: number;
  occupancyBasisPoints: number;
  activeRentals: number;
  activeWeeklyRentals: number;
  weeklyContractedCents: bigint;
}

export function summarizeFleet(
  counts: FleetCounts,
  rentals: { active: number; activeWeekly: number; weeklyContractedCents: bigint },
): FleetSummary {
  return {
    ...counts,
    fleetTotal: fleetTotal(counts),
    occupancyBasisPoints: fleetOccupancyBasisPoints(counts),
    activeRentals: rentals.active,
    activeWeeklyRentals: rentals.activeWeekly,
    weeklyContractedCents: rentals.weeklyContractedCents,
  };
}

export interface VehicleDashboardData {
  referenceDate: string;
  portfolio: PortfolioSummary;
  aging: AgingBucketSummary[];
  sales: SalesMonthSummary;
  fleet: FleetSummary;
  overdueRentals: OverdueRentalsSummary;
  upcoming: UpcomingDue[];
  topOverdue: OverdueCustomer[];
}

/** Link do cliente: Customer 360 quando há conta vinculada, senão a lista de clientes. */
export function customerLink(customerAccountId: string | null): string {
  return customerAccountId ? `/clientes/${encodeURIComponent(customerAccountId)}` : "/clientes";
}
