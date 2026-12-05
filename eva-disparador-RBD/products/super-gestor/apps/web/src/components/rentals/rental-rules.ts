/**
 * Regras da locação semanal de veículos (EVA Flow / Celomar).
 *
 * Espelho em TypeScript das funções SQL da migration
 * `202610170018_vehicle_rental_operations.sql`. O banco é a fonte da verdade;
 * estas funções alimentam a prévia na tela e o modo demonstração, e os testes
 * garantem que as duas implementações falam a mesma língua.
 *
 * Dinheiro sempre em centavos inteiros (`bigint`). Datas no formato ISO
 * `yyyy-mm-dd`, sem fuso.
 */

export const RENTAL_PERIOD_DAYS = 7;
export const MAX_WEEKS_AHEAD = 12;
export const MAX_FUEL_EIGHTHS = 8;

export type ExcessMileageMode = "ON_RETURN" | "PER_PERIOD";
export type DepositAction = "APPLY" | "REFUND_ALL" | "RETAIN_ALL";
export type RentalChargeKind =
  | "RENT"
  | "SECURITY_DEPOSIT"
  | "EXCESS_MILEAGE"
  | "TRAFFIC_FINE"
  | "DAMAGE"
  | "FUEL"
  | "CLEANING"
  | "OTHER";

const ISO_DATE = /^\d{4}-\d{2}-\d{2}$/;

function parseIsoDate(value: string): number {
  if (!ISO_DATE.test(value)) throw new Error(`Data inválida: ${value}`);
  const time = Date.parse(`${value}T00:00:00.000Z`);
  if (Number.isNaN(time) || new Date(time).toISOString().slice(0, 10) !== value) {
    throw new Error(`Data inválida: ${value}`);
  }
  return time;
}

/** Soma dias a uma data ISO (UTC, sem horário de verão). */
export function addDays(date: string, days: number): string {
  return new Date(parseIsoDate(date) + days * 86_400_000).toISOString().slice(0, 10);
}

/** Diferença em dias corridos `to - from`. */
export function daysBetween(from: string, to: string): number {
  return Math.round((parseIsoDate(to) - parseIsoDate(from)) / 86_400_000);
}

// ---------------------------------------------------------------------------
// Calendário semanal
// ---------------------------------------------------------------------------

export interface WeeklyPeriod {
  /** Semana 1, 2, 3... do contrato. */
  index: number;
  periodStart: string;
  periodEnd: string;
  dueDate: string;
}

export interface WeeklyCalendarInput {
  /** Início do contrato (entrega prevista). */
  startsAt: string;
  /** Primeiro vencimento; o dia da semana dele vale para todas as semanas. */
  firstDueDate: string;
  /** Fim do contrato; `null` para contrato sem data de fim. */
  endsAt: string | null;
}

/** `app.vehicle_rental_period_start` e `app.vehicle_rental_period_due_date`. */
export function weeklyPeriod(input: WeeklyCalendarInput, index: number): WeeklyPeriod {
  if (!Number.isInteger(index) || index < 1) throw new Error("Semana inválida.");
  const periodStart = addDays(input.startsAt, RENTAL_PERIOD_DAYS * (index - 1));
  return {
    index,
    periodStart,
    periodEnd: addDays(periodStart, RENTAL_PERIOD_DAYS - 1),
    dueDate: addDays(input.firstDueDate, RENTAL_PERIOD_DAYS * (index - 1)),
  };
}

export interface WeeklyGenerationInput extends WeeklyCalendarInput {
  /** Data de referência do job. */
  asOf: string;
  /** Quantas semanas à frente manter geradas (1 a 12). */
  weeksAhead: number;
  /** Última semana já gerada (0 quando nenhuma). */
  lastGeneratedIndex: number;
  /** Limite de segurança por execução (o SQL usa 104). */
  maxPerRun?: number;
}

/**
 * Semanas que o job deve gerar agora (`app.generate_vehicle_rental_charges`):
 * todas a partir da próxima ainda não gerada cujo vencimento cabe em
 * `asOf + 7 × weeksAhead`. Com data de fim, para na semana que começa depois
 * do fim (semana iniciada é devida). Sem data de fim, segue indefinidamente
 * a cada execução.
 */
export function weeklyPeriodsToGenerate(input: WeeklyGenerationInput): WeeklyPeriod[] {
  if (
    !Number.isInteger(input.weeksAhead) ||
    input.weeksAhead < 1 ||
    input.weeksAhead > MAX_WEEKS_AHEAD
  ) {
    throw new Error("Semanas à frente deve ficar entre 1 e 12.");
  }
  if (!Number.isInteger(input.lastGeneratedIndex) || input.lastGeneratedIndex < 0) {
    throw new Error("Última semana gerada inválida.");
  }
  const horizon = addDays(input.asOf, RENTAL_PERIOD_DAYS * input.weeksAhead);
  const limit = input.maxPerRun ?? 104;
  const periods: WeeklyPeriod[] = [];
  for (let index = input.lastGeneratedIndex + 1; periods.length < limit; index += 1) {
    const period = weeklyPeriod(input, index);
    if (period.dueDate > horizon) break;
    if (input.endsAt && period.periodStart > input.endsAt) break;
    periods.push(period);
  }
  return periods;
}

// ---------------------------------------------------------------------------
// Excedente de quilometragem
// ---------------------------------------------------------------------------

export interface OdometerReading {
  assetId: string;
  mileage: number;
}

/**
 * Km rodados numa janela de leituras em ordem: soma das diferenças entre
 * leituras consecutivas do mesmo veículo. A saída de um carro seguida da
 * entrada de outro (troca) não soma nada.
 */
export function drivenKm(readings: readonly OdometerReading[]): number {
  let total = 0;
  for (let index = 1; index < readings.length; index += 1) {
    const previous = readings[index - 1];
    const current = readings[index];
    if (!previous || !current || previous.assetId !== current.assetId) continue;
    if (current.mileage < previous.mileage) {
      throw new Error("A quilometragem não pode diminuir no mesmo veículo.");
    }
    total += current.mileage - previous.mileage;
  }
  return total;
}

/** `app.vehicle_rental_allowance_periods`: semana iniciada conta inteira. */
export function allowancePeriods(elapsedDays: number, periodDays = RENTAL_PERIOD_DAYS): number {
  return Math.max(1, Math.ceil(Math.max(elapsedDays, 0) / periodDays));
}

export interface ExcessMileageInput {
  /** Km rodados desde a primeira leitura do contrato (ver `drivenKm`). */
  drivenKm: number;
  /** Dias da primeira leitura do contrato até a leitura apurada. */
  daysSinceFirstReading: number;
  /** Km de excedente já cobrados em apurações anteriores. */
  alreadyBilledKm: number;
  /** Franquia por semana; `null` = km livre. */
  limitPerPeriod: number | null;
  /** Valor por km excedente; `null` ou 0 = não cobra. */
  centsPerKm: bigint | null;
  periodDays?: number;
}

export interface ExcessMileageResult {
  /** Semanas de franquia acumuladas. */
  periods: number;
  /** Franquia acumulada; `null` = km livre. */
  allowanceKm: number | null;
  /** Km a cobrar nesta apuração. */
  excessKm: number;
  amountCents: bigint;
}

/**
 * `app.vehicle_rental_bill_excess_mileage`, regra cumulativa: excedente
 * acumulado (km rodados − franquia acumulada) menos o que já foi cobrado.
 * Franquia não usada numa semana compensa a seguinte; leituras repetidas não
 * escondem nem duplicam excedente. Vale para cobrança por período e na
 * devolução.
 */
export function calculateExcessMileage(input: ExcessMileageInput): ExcessMileageResult {
  if (!Number.isInteger(input.drivenKm) || input.drivenKm < 0) {
    throw new Error("Km rodados inválidos.");
  }
  if (!Number.isInteger(input.alreadyBilledKm) || input.alreadyBilledKm < 0) {
    throw new Error("Km já cobrados inválidos.");
  }
  const periods = allowancePeriods(input.daysSinceFirstReading, input.periodDays);
  const centsPerKm = input.centsPerKm ?? 0n;
  if (input.limitPerPeriod === null || centsPerKm === 0n) {
    return { periods, allowanceKm: null, excessKm: 0, amountCents: 0n };
  }
  const allowanceKm = input.limitPerPeriod * periods;
  const excessKm = Math.max(Math.max(input.drivenKm - allowanceKm, 0) - input.alreadyBilledKm, 0);
  return { periods, allowanceKm, excessKm, amountCents: BigInt(excessKm) * centsPerKm };
}

// ---------------------------------------------------------------------------
// Combustível, caução e multa
// ---------------------------------------------------------------------------

/** Oitavos faltantes na devolução × valor por oitavo. */
export function fuelShortfallCents(
  deliveredEighths: number,
  returnedEighths: number,
  centsPerEighth: bigint,
): bigint {
  for (const value of [deliveredEighths, returnedEighths]) {
    if (!Number.isInteger(value) || value < 0 || value > MAX_FUEL_EIGHTHS) {
      throw new Error("Nível de combustível deve ficar entre 0 e 8 oitavos.");
    }
  }
  return BigInt(Math.max(deliveredEighths - returnedEighths, 0)) * centsPerEighth;
}

/** Caução em `parts` parcelas; os centavos que sobram vão na primeira. */
export function splitDeposit(amountCents: bigint, parts: number): bigint[] {
  if (amountCents <= 0n) throw new Error("Valor da caução deve ser positivo.");
  if (!Number.isInteger(parts) || parts < 1 || parts > 12) {
    throw new Error("A caução pode ser dividida em 1 a 12 parcelas.");
  }
  const base = amountCents / BigInt(parts);
  const remainder = amountCents - base * BigInt(parts);
  return Array.from({ length: parts }, (_, index) => (index === 0 ? base + remainder : base));
}

/** Arredondamento half-up de centavos, igual ao `round(numeric)` do Postgres para valores positivos. */
function roundBasisPoints(amountCents: bigint, basisPoints: number): bigint {
  return (amountCents * BigInt(basisPoints) + 5000n) / 10000n;
}

/** `app.vehicle_rental_fine_charge_cents`: parte do motorista + taxa administrativa. */
export function trafficFineChargeCents(
  amountCents: bigint,
  driverShareBasisPoints: number,
  adminFeeCents = 0n,
): bigint {
  if (amountCents <= 0n) throw new Error("Valor da multa deve ser positivo.");
  if (
    !Number.isInteger(driverShareBasisPoints) ||
    driverShareBasisPoints < 0 ||
    driverShareBasisPoints > 10000
  ) {
    throw new Error("Parte do motorista inválida.");
  }
  if (driverShareBasisPoints === 0) return 0n;
  return roundBasisPoints(amountCents, driverShareBasisPoints) + adminFeeCents;
}

export function defaultDriverShareBasisPoints(responsibility: string): number {
  if (responsibility === "DRIVER") return 10000;
  if (responsibility === "SHARED") return 5000;
  return 0;
}

// ---------------------------------------------------------------------------
// Bloqueio por atraso
// ---------------------------------------------------------------------------

export type BlockSource = "AUTOMATIC" | "MANUAL";

export interface BlockDecisionInput {
  /** Vencimento mais antigo ainda em aberto (antes de `asOf`), ou `null`. */
  oldestOpenDueDate: string | null;
  asOf: string;
  blockAfterDaysLate: number;
  isBlocked: boolean;
  blockSource: BlockSource | null;
}

export interface BlockDecision {
  action: "BLOCK" | "UNBLOCK" | "KEEP";
  daysLate: number;
}

/**
 * `app.evaluate_vehicle_rental_blocks`: bloqueia após X dias de atraso; o
 * bloqueio automático sai sozinho quando o atraso cai abaixo de X; o manual
 * nunca sai sozinho. Só marca o contrato: nenhuma ação no veículo.
 */
export function rentalBlockDecision(input: BlockDecisionInput): BlockDecision {
  const daysLate =
    input.oldestOpenDueDate && input.oldestOpenDueDate < input.asOf
      ? daysBetween(input.oldestOpenDueDate, input.asOf)
      : 0;
  if (!input.isBlocked && daysLate >= input.blockAfterDaysLate) {
    return { action: "BLOCK", daysLate };
  }
  if (input.isBlocked && input.blockSource === "AUTOMATIC" && daysLate < input.blockAfterDaysLate) {
    return { action: "UNBLOCK", daysLate };
  }
  return { action: "KEEP", daysLate };
}

// ---------------------------------------------------------------------------
// Acerto final
// ---------------------------------------------------------------------------

export interface SettlementOpenItem {
  id: string;
  kind: RentalChargeKind;
  dueDate: string;
  sequence: number;
  /** Saldo em aberto (original − pago). */
  balanceCents: bigint;
  /** Já tem cobrança emitida no gateway: não é compensada com a caução. */
  hasInvoice: boolean;
}

export interface FinalSettlementInput {
  /** Parcelas em aberto depois de lançar as cobranças de fechamento. */
  openItems: readonly SettlementOpenItem[];
  /** Soma paga das parcelas de caução. */
  depositPaidCents: bigint;
  depositAction: DepositAction;
}

export interface FinalSettlementResult {
  applications: { id: string; appliedCents: bigint }[];
  openBalanceBeforeOffsetCents: bigint;
  depositAppliedCents: bigint;
  depositRetainedCents: bigint;
  depositRefundCents: bigint;
  remainingDueCents: bigint;
  /** Sobra da caução a devolver fica retida enquanto houver saldo (status ON_HOLD). */
  refundOnHold: boolean;
  closed: boolean;
}

/**
 * `gestor.command_rental_close`, passo 6 e 7. A caução compensa as parcelas
 * em aberto sem cobrança emitida, por vencimento e sequência. APPLY devolve o
 * que sobra; RETAIN_ALL retém o que sobra; REFUND_ALL devolve tudo e não
 * compensa nada. Parcelas de caução não entram no saldo (as não quitadas são
 * canceladas na devolução). Com saldo em aberto, a sobra a devolver fica
 * retida até a quitação.
 */
export function buildFinalSettlement(input: FinalSettlementInput): FinalSettlementResult {
  if (input.depositPaidCents < 0n) throw new Error("Caução paga inválida.");
  const items = input.openItems
    .filter((item) => item.kind !== "SECURITY_DEPOSIT" && item.balanceCents > 0n)
    .slice()
    .sort((left, right) =>
      left.dueDate === right.dueDate
        ? left.sequence - right.sequence
        : left.dueDate < right.dueDate
          ? -1
          : 1,
    );
  const openBalanceBeforeOffsetCents = items.reduce((total, item) => total + item.balanceCents, 0n);

  const available = input.depositAction === "REFUND_ALL" ? 0n : input.depositPaidCents;
  let remainingDeposit = available;
  const applications: { id: string; appliedCents: bigint }[] = [];
  for (const item of items) {
    if (remainingDeposit <= 0n) break;
    if (item.hasInvoice) continue;
    const applied = remainingDeposit < item.balanceCents ? remainingDeposit : item.balanceCents;
    applications.push({ id: item.id, appliedCents: applied });
    remainingDeposit -= applied;
  }

  const depositAppliedCents = available - remainingDeposit;
  const depositRetainedCents =
    input.depositAction === "RETAIN_ALL" ? input.depositPaidCents - depositAppliedCents : 0n;
  const depositRefundCents = input.depositPaidCents - depositAppliedCents - depositRetainedCents;
  const remainingDueCents = openBalanceBeforeOffsetCents - depositAppliedCents;

  return {
    applications,
    openBalanceBeforeOffsetCents,
    depositAppliedCents,
    depositRetainedCents,
    depositRefundCents,
    remainingDueCents,
    refundOnHold: depositRefundCents > 0n && remainingDueCents > 0n,
    closed: remainingDueCents === 0n,
  };
}

/** Semanas canceladas na devolução: começam depois da data de devolução. */
export function isFutureRentPeriod(periodStart: string, returnDate: string): boolean {
  return periodStart > returnDate;
}
