export interface HolidayFact {
  date: string;
  name: string;
  type: "national" | "state" | "municipal" | "unknown";
  source: string;
}

export function isBusinessDay(date: string, holidays: HolidayFact[]): boolean {
  const day = new Date(`${date}T00:00:00Z`).getUTCDay();
  return day !== 0 && day !== 6 && !holidays.some((holiday) => holiday.date === date);
}

export function businessCalendarContext(date: string, holidays: HolidayFact[]) {
  return {
    date,
    is_business_day: isBusinessDay(date, holidays),
    holidays: holidays.filter((holiday) => holiday.date === date),
    source: "BRASILAPI",
    external_fact_only: true,
  };
}
