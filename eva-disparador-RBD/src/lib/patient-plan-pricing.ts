/**
 * Upgrade com valor proporcional (MobiMedical, pedido do dono 24/10/2026).
 *
 * Mesmo cálculo do banco (private.eva_patient_plan_prorata_cents e
 * private.eva_patient_plan_upgrade_quote, migration 20261024270500): o banco
 * decide o valor cobrado; esta cópia serve ao simulador do portal e aos testes.
 *
 * Regra: para cada ciclo já pago e ainda não terminado, cobra-se
 *   (mensal novo - mensal atual) x dias restantes / dias do ciclo,
 * arredondado ao centavo (metade para cima). Dias em calendário de São Paulo;
 * o dia de hoje conta como restante. O ciclo é [início, fim): o fim é o
 * vencimento seguinte, primeiro dia sem cobertura paga.
 */

export const SAO_PAULO_TIME_ZONE = "America/Sao_Paulo";

/** Planos pessoais por número de vidas (Individual … Familiar + 2). */
export const PERSONAL_PLAN_BY_LIVES = {
  1: { planCode: "INDIVIDUAL", amountCents: 3990 },
  2: { planCode: "DUAL", amountCents: 5990 },
  3: { planCode: "FAMILY", amountCents: 8990 },
  4: { planCode: "FAMILY_PLUS_1", amountCents: 10890 },
  5: { planCode: "FAMILY_PLUS_2", amountCents: 12790 },
} as const;

export type PersonalPlanCode =
  (typeof PERSONAL_PLAN_BY_LIVES)[keyof typeof PERSONAL_PLAN_BY_LIVES]["planCode"];

export type PaidCycle = {
  /** "YYYY-MM-DD", dia em que o ciclo começa (vencimento pago). */
  start: string;
  /** "YYYY-MM-DD", vencimento seguinte (exclusivo). */
  end: string;
};

export type ProrataLine = PaidCycle & {
  cycleDays: number;
  remainingDays: number;
  amountCents: number;
};

export type ProrataQuote = {
  differenceCents: number;
  lines: ProrataLine[];
  /** PIX avulso a pagar agora. */
  prorataCents: number;
};

const DAY = /^(\d{4})-(\d{2})-(\d{2})$/;

/** Dias desde 1970-01-01 de uma data de calendário (sem fuso: é um dia, não um instante). */
export function calendarDayNumber(value: string): number {
  const match = DAY.exec(value);
  if (!match) throw new Error("invalid_calendar_day");
  const time = Date.UTC(Number(match[1]), Number(match[2]) - 1, Number(match[3]));
  const date = new Date(time);
  if (date.toISOString().slice(0, 10) !== value) throw new Error("invalid_calendar_day");
  return Math.round(time / 86_400_000);
}

/** A data de hoje em São Paulo ("YYYY-MM-DD"), qualquer que seja o fuso do aparelho. */
export function saoPauloToday(now: Date = new Date()): string {
  const parts = new Intl.DateTimeFormat("en-CA", {
    timeZone: SAO_PAULO_TIME_ZONE,
    year: "numeric",
    month: "2-digit",
    day: "2-digit",
  }).formatToParts(now);
  const get = (type: string) => parts.find((part) => part.type === type)?.value ?? "";
  return `${get("year")}-${get("month")}-${get("day")}`;
}

/** round(diferença x restantes / dias), metade para cima, só com inteiros. */
export function prorataCents(differenceCents: number, remainingDays: number, cycleDays: number) {
  if (
    !Number.isSafeInteger(differenceCents) ||
    !Number.isSafeInteger(remainingDays) ||
    !Number.isSafeInteger(cycleDays) ||
    differenceCents < 0 ||
    cycleDays <= 0 ||
    remainingDays < 0 ||
    remainingDays > cycleDays
  )
    throw new Error("invalid_prorata_input");
  return Math.floor((2 * differenceCents * remainingDays + cycleDays) / (2 * cycleDays));
}

/**
 * Valor proporcional de um upgrade em `today` (São Paulo). Ciclos já
 * terminados não entram; um ciclo pago adiantado (começa depois de hoje)
 * entra inteiro.
 */
export function quoteUpgradeProrata(input: {
  today: string;
  currentMonthlyCents: number;
  targetMonthlyCents: number;
  paidCycles: readonly PaidCycle[];
}): ProrataQuote {
  const differenceCents = input.targetMonthlyCents - input.currentMonthlyCents;
  if (!Number.isSafeInteger(differenceCents) || differenceCents <= 0)
    throw new Error("upgrade_requires_higher_plan");
  const today = calendarDayNumber(input.today);
  const lines: ProrataLine[] = [];
  for (const cycle of input.paidCycles) {
    const start = calendarDayNumber(cycle.start);
    const end = calendarDayNumber(cycle.end);
    if (end <= start) throw new Error("invalid_cycle");
    if (end <= today) continue;
    const cycleDays = end - start;
    const remainingDays = end - Math.max(today, start);
    lines.push({
      ...cycle,
      cycleDays,
      remainingDays,
      amountCents: prorataCents(differenceCents, remainingDays, cycleDays),
    });
  }
  return {
    differenceCents,
    lines,
    prorataCents: lines.reduce((sum, line) => sum + line.amountCents, 0),
  };
}

/** Anual: 12 meses à vista com 20% de desconto (12 x mensal x 0,8). */
export function annualPriceCents(monthlyCents: number) {
  if (!Number.isSafeInteger(monthlyCents) || monthlyCents <= 0) throw new Error("invalid_amount");
  // 12 x 0,8 = 9,6: inteiro x 96 / 10, metade para cima.
  return Math.floor((monthlyCents * 96 * 2 + 10) / 20);
}

export function annualSavingsCents(monthlyCents: number) {
  return monthlyCents * 12 - annualPriceCents(monthlyCents);
}

/** Simulador "quantas vidas a mais?": o plano pessoal que cabe nas vidas totais. */
export function personalPlanForLives(totalLives: number) {
  return PERSONAL_PLAN_BY_LIVES[totalLives as keyof typeof PERSONAL_PLAN_BY_LIVES] ?? null;
}
