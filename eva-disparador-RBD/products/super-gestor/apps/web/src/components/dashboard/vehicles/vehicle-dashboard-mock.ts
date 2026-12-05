import {
  addDays,
  overdueCustomers,
  summarizeAging,
  summarizeFleet,
  summarizeOverdueWeeklyRentals,
  summarizePortfolio,
  summarizeSales,
  upcomingDue,
  type OpenVehicleInstallment,
  type VehicleDashboardData,
  type VehicleSaleRecord,
} from "./vehicle-dashboard-metrics";

/**
 * Dados fictícios do painel de veículos no porte da Celomar (cerca de 150
 * vendas parceladas e 30 carros em locação semanal). Determinísticos e
 * relativos à data de referência, calculados pelas mesmas funções que
 * espelham as views SQL.
 */

const FIRST_NAMES = [
  "Ana",
  "Bruno",
  "Carla",
  "Diego",
  "Elaine",
  "Fábio",
  "Gisele",
  "Henrique",
  "Isabela",
  "João",
  "Karina",
  "Leandro",
  "Marina",
  "Nelson",
  "Otávio",
  "Patrícia",
  "Rafael",
  "Sabrina",
  "Tiago",
  "Vanessa",
];
const LAST_NAMES = ["Almeida", "Barbosa", "Costa", "Dias", "Ferreira", "Gomes", "Lima", "Moura"];
const MODELS = [
  "Chevrolet Onix 2022",
  "Fiat Argo 2023",
  "Hyundai HB20 2022",
  "Renault Kwid 2023",
  "VW Polo 2021",
  "Fiat Mobi 2023",
  "Toyota Yaris 2022",
];

/** Gerador pseudoaleatório simples (LCG) para manter a demonstração estável. */
function sequence(seed: number) {
  let state = seed >>> 0;
  return () => {
    state = (Math.imul(state, 1_664_525) + 1_013_904_223) >>> 0;
    return state / 2 ** 32;
  };
}

function pick<T>(items: readonly T[], index: number): T {
  return items[index % items.length];
}

function personName(index: number): string {
  return `${pick(FIRST_NAMES, index)} ${pick(LAST_NAMES, Math.floor(index / FIRST_NAMES.length) + index)}`;
}

function pricePayment(principal: number, rate: number, count: number): number {
  if (rate === 0) return principal / count;
  return (principal * rate) / (1 - (1 + rate) ** -count);
}

export function buildMockVehicleInstallments(today: string): OpenVehicleInstallment[] {
  const random = sequence(150);
  const rows: OpenVehicleInstallment[] = [];

  for (let contract = 0; contract < 150; contract += 1) {
    const count = pick([24, 36, 48], contract);
    const paidCount = Math.floor(random() * (count - 4)) + 1;
    const principal = Math.round(28_000 + random() * 42_000) * 100;
    const rateBasisPoints = pick([179, 199, 219, 249], contract);
    const rate = rateBasisPoints / 10_000;
    const payment = pricePayment(principal, rate, count);
    // 1 em cada 6 contratos está em atraso, com 1 a 4 parcelas vencidas.
    const lateInstallments = contract % 6 === 0 ? 1 + ((contract / 6) % 4) : 0;
    const dueDay = 1 + (contract % 28);
    const nextDue = addDays(today, ((dueDay - 1) % 30) - 2);
    const firstOpen = Math.max(paidCount - lateInstallments, 0) + 1;
    let balance = principal;
    for (let number = 1; number <= count; number += 1) {
      const interest = Math.round(balance * rate);
      const amortization = Math.round(payment) - interest;
      balance -= amortization;
      if (number < firstOpen) continue;
      // As primeiras lateInstallments parcelas em aberto já venceram.
      const monthsFromNext = number - firstOpen - lateInstallments;
      rows.push({
        id: `mock-sale-${contract}-${number}`,
        scheduleType: "VEHICLE_SALE",
        frequency: "MONTHLY",
        agreementId: `mock-sale-${contract}`,
        agreementNumber: `VDA-${String(contract + 1).padStart(6, "0")}`,
        counterpartyId: `mock-buyer-${contract}`,
        customerAccountId: contract % 3 === 0 ? `customer-${(contract % 9) / 3 + 1}` : null,
        customer: personName(contract),
        asset: pick(MODELS, contract),
        sequence: number,
        installmentCount: count,
        dueDate: addDays(nextDue, monthsFromNext * 30),
        originalCents: BigInt(Math.round(payment)),
        paidCents: 0n,
        interestCents: BigInt(interest),
      });
    }
  }

  for (let rental = 0; rental < 26; rental += 1) {
    const weekly = pick([60_000, 65_000, 70_000], rental);
    const lateWeeks = rental % 5 === 0 ? 1 + (rental % 3) : 0;
    const firstOpen = addDays(today, (rental % 7) - 7 * lateWeeks);
    for (let week = 0; week < lateWeeks + 2; week += 1) {
      rows.push({
        id: `mock-rent-${rental}-${week}`,
        scheduleType: "VEHICLE_RENT",
        frequency: "WEEKLY",
        agreementId: `mock-rent-${rental}`,
        agreementNumber: `LOC-V-${String(rental + 1).padStart(6, "0")}`,
        counterpartyId: `mock-driver-${rental}`,
        customerAccountId: null,
        customer: personName(rental + 7),
        asset: pick(MODELS, rental + 3),
        sequence: 40 + week,
        installmentCount: null,
        dueDate: addDays(firstOpen, week * 7),
        originalCents: BigInt(weekly),
        paidCents: week === 0 && rental % 10 === 0 ? 20_000n : 0n,
        interestCents: 0n,
      });
    }
  }

  return rows;
}

export const mockMonthSales: readonly VehicleSaleRecord[] = [
  {
    mode: "CASH",
    priceCents: 4_590_000n,
    downPaymentCents: 0n,
    financedPrincipalCents: 0n,
    monthlyRateBasisPoints: 0,
  },
  {
    mode: "CASH",
    priceCents: 6_250_000n,
    downPaymentCents: 0n,
    financedPrincipalCents: 0n,
    monthlyRateBasisPoints: 0,
  },
  {
    mode: "CASH",
    priceCents: 3_890_000n,
    downPaymentCents: 0n,
    financedPrincipalCents: 0n,
    monthlyRateBasisPoints: 0,
  },
  {
    mode: "INSTALLMENT",
    priceCents: 5_490_000n,
    downPaymentCents: 1_000_000n,
    financedPrincipalCents: 4_490_000n,
    monthlyRateBasisPoints: 199,
  },
  {
    mode: "INSTALLMENT",
    priceCents: 4_790_000n,
    downPaymentCents: 800_000n,
    financedPrincipalCents: 3_990_000n,
    monthlyRateBasisPoints: 219,
  },
  {
    mode: "INSTALLMENT",
    priceCents: 6_990_000n,
    downPaymentCents: 1_500_000n,
    financedPrincipalCents: 5_490_000n,
    monthlyRateBasisPoints: 179,
  },
  {
    mode: "INSTALLMENT",
    priceCents: 3_990_000n,
    downPaymentCents: 500_000n,
    financedPrincipalCents: 3_490_000n,
    monthlyRateBasisPoints: 249,
  },
  {
    mode: "INSTALLMENT",
    priceCents: 5_890_000n,
    downPaymentCents: 1_200_000n,
    financedPrincipalCents: 4_690_000n,
    monthlyRateBasisPoints: 199,
  },
  {
    mode: "INSTALLMENT",
    priceCents: 4_490_000n,
    downPaymentCents: 900_000n,
    financedPrincipalCents: 3_590_000n,
    monthlyRateBasisPoints: 219,
  },
];

export function buildMockVehicleDashboard(today: string): VehicleDashboardData {
  const installments = buildMockVehicleInstallments(today);
  return {
    referenceDate: today,
    portfolio: summarizePortfolio(installments, today, { cents: 41_238_000n, payments: 118 }),
    aging: summarizeAging(installments, today),
    sales: summarizeSales(mockMonthSales),
    fleet: summarizeFleet(
      { rented: 26, available: 2, reserved: 0, maintenance: 2 },
      { active: 26, activeWeekly: 26, weeklyContractedCents: 1_690_000n },
    ),
    overdueRentals: summarizeOverdueWeeklyRentals(installments, today),
    upcoming: upcomingDue(installments, today).slice(0, 10),
    topOverdue: overdueCustomers(installments, today).slice(0, 8),
  };
}
