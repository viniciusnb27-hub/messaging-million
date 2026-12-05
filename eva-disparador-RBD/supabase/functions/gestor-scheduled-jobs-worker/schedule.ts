// Próxima execução de uma rotina. Mesmos formatos de
// gestor_private.scheduled_job_next_run (202610190040):
//   "*/N * * * *"  a cada N minutos;
//   "0 * * * *"    na virada de cada hora (EXPIRE_VEHICLE_RESERVATIONS, 202610170022);
//   "M H * * *"    todo dia às H:M no fuso da rotina, sem escorregar o horário
//                  a cada execução;
//   qualquer outro: 24 horas depois.
//
// Arquivo sem imports para os testes rodarem sem rede.

const DEFAULT_TIMEZONE = "America/Sao_Paulo";
const MINUTE = 60_000;

export function intervalMinutes(expression: string): number {
  const normalized = expression.trim().replace(/\s+/g, " ");
  const every = /^\*\/(\d{1,4}) \* \* \* \*$/.exec(normalized);
  if (every && Number(every[1]) > 0) return Number(every[1]);
  if (normalized === "0 * * * *") return 60;
  return 60 * 24;
}

function zoneOffsetMs(instant: Date, timeZone: string): number {
  const parts = new Intl.DateTimeFormat("en-US", {
    timeZone,
    hourCycle: "h23",
    year: "numeric",
    month: "2-digit",
    day: "2-digit",
    hour: "2-digit",
    minute: "2-digit",
    second: "2-digit",
  }).formatToParts(instant);
  const value = (type: string) => Number(parts.find((part) => part.type === type)?.value ?? "0");
  const asUtc = Date.UTC(
    value("year"),
    value("month") - 1,
    value("day"),
    value("hour"),
    value("minute"),
    value("second"),
  );
  return asUtc - Math.floor(instant.getTime() / 1000) * 1000;
}

function validTimeZone(timeZone: string | null | undefined): string {
  if (!timeZone) return DEFAULT_TIMEZONE;
  try {
    new Intl.DateTimeFormat("en-US", { timeZone });
    return timeZone;
  } catch {
    return DEFAULT_TIMEZONE;
  }
}

export function nextRunAt(
  expression: string,
  timeZone: string | null | undefined = DEFAULT_TIMEZONE,
  now: Date = new Date(),
): Date {
  const normalized = expression.trim().replace(/\s+/g, " ");
  const every = /^\*\/(\d{1,4}) \* \* \* \*$/.exec(normalized);
  if (every && Number(every[1]) > 0) {
    return new Date(now.getTime() + Number(every[1]) * MINUTE);
  }
  if (normalized === "0 * * * *") {
    const hour = new Date(now.getTime());
    hour.setUTCMinutes(0, 0, 0);
    return new Date(hour.getTime() + 60 * MINUTE);
  }

  const daily = /^(\d{1,2}) (\d{1,2}) \* \* \*$/.exec(normalized);
  if (daily) {
    const minute = Number(daily[1]);
    const hour = Number(daily[2]);
    if (minute <= 59 && hour <= 23) {
      const zone = validTimeZone(timeZone);
      const offset = zoneOffsetMs(now, zone);
      const local = new Date(now.getTime() + offset);
      let candidate =
        Date.UTC(local.getUTCFullYear(), local.getUTCMonth(), local.getUTCDate(), hour, minute) -
        offset;
      if (candidate <= now.getTime()) candidate += 24 * 60 * MINUTE;
      // Ajuste se o fuso mudar de deslocamento até o horário escolhido.
      const candidateOffset = zoneOffsetMs(new Date(candidate), zone);
      if (candidateOffset !== offset) candidate += offset - candidateOffset;
      return new Date(candidate);
    }
  }

  return new Date(now.getTime() + 24 * 60 * MINUTE);
}
