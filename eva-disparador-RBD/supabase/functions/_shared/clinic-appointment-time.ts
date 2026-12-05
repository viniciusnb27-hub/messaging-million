const clinicClock = new Intl.DateTimeFormat("en-GB", {
  timeZone: "America/Sao_Paulo",
  year: "numeric",
  month: "2-digit",
  day: "2-digit",
  hour: "2-digit",
  minute: "2-digit",
  second: "2-digit",
  hourCycle: "h23",
});

/** Resolve a clinic wall clock to a unique instant, including historical DST. */
export function clinicAppointmentStartIso(date: string, time: string): string {
  if (!/^\d{4}-\d{2}-\d{2}$/.test(date) || !/^\d{2}:\d{2}$/.test(time)) {
    throw new RangeError("invalid_appointment_time");
  }
  const wall = `${date}T${time}:00.000Z`;
  const nominal = new Date(wall);
  if (
    !Number.isFinite(nominal.getTime()) ||
    nominal.toISOString() !== wall ||
    date.startsWith("0000")
  ) {
    throw new RangeError("invalid_appointment_time");
  }
  const clockMillis = (instant: number) => {
    const parts = Object.fromEntries(
      clinicClock.formatToParts(instant).map(({ type, value }) => [type, value]),
    );
    return Date.parse(
      `${parts.year.padStart(4, "0")}-${parts.month}-${parts.day}T${parts.hour}:${parts.minute}:${parts.second}.000Z`,
    );
  };
  // Sample both sides of a Sao Paulo transition. Each observed IANA offset is
  // validated by round-trip; missing and repeated wall-clock times fail closed.
  const offsets = new Set<number>();
  for (let hours = -36; hours <= 36; hours += 6) {
    const sample = nominal.getTime() + hours * 60 * 60 * 1000;
    offsets.add(clockMillis(sample) - sample);
  }
  const matches = [...offsets]
    .map((offset) => nominal.getTime() - offset)
    .filter((instant) => clockMillis(instant) === nominal.getTime());
  if (matches.length !== 1) throw new RangeError("invalid_or_ambiguous_appointment_time");
  return new Date(matches[0]).toISOString();
}
