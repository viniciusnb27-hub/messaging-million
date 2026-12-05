import { NEXT_ACTION_PRESETS, type NextActionPresetKey } from "@/lib/eva/vender/contract";

/**
 * Próxima ação em 1 toque. Todos os horários "de relógio" (9h) valem em America/Sao_Paulo,
 * não no fuso do aparelho. Funções puras: recebem `now` para serem testáveis.
 */
export const SELLER_TIME_ZONE = "America/Sao_Paulo";
export const NEXT_ACTION_MORNING_HOUR = 9;

export { NEXT_ACTION_PRESETS };
export type { NextActionPresetKey };

type WallClock = { year: number; month: number; day: number; hour: number; minute: number };

const wallFormatter = new Intl.DateTimeFormat("en-CA", {
  timeZone: SELLER_TIME_ZONE,
  hourCycle: "h23",
  year: "numeric",
  month: "2-digit",
  day: "2-digit",
  hour: "2-digit",
  minute: "2-digit",
});

/** Data e hora de parede em São Paulo para um instante. */
export function saoPauloWallClock(instant: Date): WallClock {
  const parts: Record<string, number> = {};
  for (const part of wallFormatter.formatToParts(instant)) {
    if (part.type !== "literal") parts[part.type] = Number(part.value);
  }
  return {
    year: parts.year ?? 1970,
    month: parts.month ?? 1,
    day: parts.day ?? 1,
    hour: parts.hour ?? 0,
    minute: parts.minute ?? 0,
  };
}

/** Instante UTC de uma hora de parede em São Paulo (resolve o deslocamento do fuso pelo Intl). */
export function saoPauloWallToDate(
  year: number,
  month: number,
  day: number,
  hour: number,
  minute = 0,
): Date {
  const asUtc = Date.UTC(year, month - 1, day, hour, minute);
  let guess = asUtc;
  for (let i = 0; i < 2; i += 1) {
    const wall = saoPauloWallClock(new Date(guess));
    const wallAsUtc = Date.UTC(wall.year, wall.month - 1, wall.day, wall.hour, wall.minute);
    guess += asUtc - wallAsUtc;
  }
  return new Date(guess);
}

/** `days` dias depois do dia de parede de `now`, às 9h em São Paulo. */
function morningAfterDays(now: Date, days: number): Date {
  const wall = saoPauloWallClock(now);
  // Date.UTC normaliza a virada de mês e de ano ao somar dias.
  const target = new Date(Date.UTC(wall.year, wall.month - 1, wall.day + days));
  return saoPauloWallToDate(
    target.getUTCFullYear(),
    target.getUTCMonth() + 1,
    target.getUTCDate(),
    NEXT_ACTION_MORNING_HOUR,
  );
}

/** ISO UTC do preset escolhido. */
export function nextActionAtFor(key: NextActionPresetKey, now: Date = new Date()): string {
  switch (key) {
    case "in_1h":
      return new Date(now.getTime() + 60 * 60 * 1000).toISOString();
    case "tomorrow_9":
      return morningAfterDays(now, 1).toISOString();
    case "in_3d":
      return morningAfterDays(now, 3).toISOString();
    case "in_1w":
      return morningAfterDays(now, 7).toISOString();
  }
}

/** Todos os presets já resolvidos, na ordem do contrato. */
export function resolveNextActionPresets(now: Date = new Date()) {
  return NEXT_ACTION_PRESETS.map((preset) => ({
    key: preset.key,
    label: preset.label,
    at: nextActionAtFor(preset.key, now),
  }));
}

/**
 * Valor de `<input type="datetime-local">` ("2026-11-10T14:30") lido como hora de São Paulo.
 * Devolve null se vazio, inválido ou já passado (menos de 1 minuto à frente).
 */
export function nextActionFromLocalInput(value: string, now: Date = new Date()): string | null {
  const match = /^(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2})/.exec(value.trim());
  if (!match) return null;
  const [y, mo, d, h, mi] = match.slice(1).map(Number);
  if (
    y === undefined ||
    mo === undefined ||
    d === undefined ||
    h === undefined ||
    mi === undefined ||
    mo < 1 ||
    mo > 12 ||
    d < 1 ||
    d > 31 ||
    h > 23 ||
    mi > 59
  ) {
    return null;
  }
  const date = saoPauloWallToDate(y, mo, d, h, mi);
  if (!Number.isFinite(date.getTime()) || date.getTime() <= now.getTime() + 60_000) return null;
  return date.toISOString();
}

/** Valor padrão do campo de data livre: daqui 1 hora, em hora de São Paulo. */
export function defaultLocalInputValue(now: Date = new Date()): string {
  const wall = saoPauloWallClock(new Date(now.getTime() + 60 * 60 * 1000));
  const pad = (n: number) => String(n).padStart(2, "0");
  return `${wall.year}-${pad(wall.month)}-${pad(wall.day)}T${pad(wall.hour)}:${pad(wall.minute)}`;
}

/** Último instante de hoje em São Paulo, usado para separar "hoje" de "depois". */
export function endOfSaoPauloDay(now: Date = new Date()): Date {
  const wall = saoPauloWallClock(now);
  return new Date(saoPauloWallToDate(wall.year, wall.month, wall.day + 1, 0).getTime() - 1);
}
