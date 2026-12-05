import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";

const migration = readFileSync(
  "supabase/migrations/20261015060400_eva_finance_weekly_sales_closures.sql",
  "utf8",
);
const closePage = readFileSync("src/pages/v11/FinanceMonthCloseControlV11Page.tsx", "utf8");

describe("Finance weekly close SQL contract", () => {
  it("normalizes annual upfront receipts and waits for three confirmed recurring receipts", () => {
    expect(migration).toContain("floor(r.net_amount_cents::numeric/12)");
    expect(migration).toContain("'next_month_single_installment'");
    expect(migration).not.toContain("'next_weekly_close'");
    expect(migration).toContain("'first_three_monthly_receipts'");
    expect(migration).toContain("first_payment.status='confirmed'");
  });

  it("schedules Monday through Sunday, submits Monday, validates Wednesday, and blocks after cutoff", () => {
    expect(migration).toContain("v_submit date:=p_week_start+7");
    expect(migration).toContain("v_validate date:=p_week_start+9");
    expect(migration).toContain("p_week_start+16>=v_fifth");
    expect(migration).toContain("FINAL_WEEK_VALIDATION_MUST_PRECEDE_FIFTH_BUSINESS_DAY");
  });

  it("enforces fixed CLT tiers and projection-only floor guarantees", () => {
    expect(migration).toContain(
      "CLT progressive commission tiers are fixed by the approved business rule",
    );
    expect(migration).toContain("greatest(v_plan.guaranteed_floor_cents-v_rate_result,0)");
    expect(migration).toContain("greatest(v_rate_result,v_plan.guaranteed_floor_cents)");
    expect(migration).toContain("if v_record.employment_type='MEI' then");
    expect(migration).toContain(
      "employment_type in ('CLT','PJ') and guaranteed_floor_cents is null",
    );
    expect(migration).toContain("'financePostingReal',false");
    expect(migration).toContain("'salesCommissionEffectReal',false");
  });

  it("requires the configured MEI floor without a general R$5,000 floor trigger", () => {
    expect(closePage).toContain('compType === "MEI"');
    expect(closePage).not.toContain('compType === "PJ" || compType === "MEI"');
    expect(closePage).toContain("Informe o piso garantido aprovado para MEI.");
    expect(closePage).toContain("guaranteedFloorCents: requiresGuaranteedFloor");
    expect(closePage).toContain("guaranteedFloorPeriod: requiresGuaranteedFloor");
    expect(closePage).not.toMatch(/guaranteedFloor.{0,80}500_?000|500_?000.{0,80}guaranteedFloor/i);
  });

  it("marks mixed recurring and upfront receipts with a mixed settlement window", () => {
    expect(migration).toContain(
      "bool_or(billing_interval='annual' or payment_terms='upfront') has_upfront_cycle",
    );
    expect(migration).toContain(
      "bool_or(billing_interval<>'annual' and payment_terms<>'upfront') has_recurring_cycle",
    );
    expect(migration).toContain("'mixed_settlement_windows'");
  });

  it("checks action deadlines using the published calendar timezone and enforces the fifth-business-day cutoff", () => {
    expect(migration).toContain(
      "v_local_date:=(statement_timestamp() at time zone v_action_timezone)::date",
    );
    expect(migration).toContain(
      "extract(year from p_week_start+7)::integer=v_calendar.calendar_year",
    );
    expect(migration).toContain("if v_local_date<>(p_week_start+7)");
    expect(migration).toContain("v_local_date>p_week_start+9");
    expect(migration).toContain("v_local_date>=v_fifth");
    expect(migration).toContain(
      "where c.id=v_close.calendar_version_id and c.empresa_id=v_close.empresa_id",
    );
    expect(migration).not.toContain("if current_date<>(p_week_start+7)");
    expect(migration).not.toContain("if current_date>p_week_start+9");
  });

  it("uses the calendar's local date when UTC and the published timezone disagree", () => {
    const instant = new Date("2026-10-12T01:30:00.000Z");
    const localDate = new Intl.DateTimeFormat("en-US", {
      timeZone: "America/Sao_Paulo",
      year: "numeric",
      month: "2-digit",
      day: "2-digit",
    })
      .formatToParts(instant)
      .reduce<Record<string, string>>((parts, part) => {
        if (part.type !== "literal") parts[part.type] = part.value;
        return parts;
      }, {});
    expect(instant.toISOString().slice(0, 10)).toBe("2026-10-12");
    expect(`${localDate.year}-${localDate.month}-${localDate.day}`).toBe("2026-10-11");
    expect(migration).toContain("statement_timestamp() at time zone v_action_timezone");
    expect(migration).toContain(
      "else coalesce(v_next_calendar.timezone_name,v_calendar.timezone_name) end",
    );
  });

  it("uses the published next-year holiday list for a December-to-January close", () => {
    const holidays = new Set(["2027-01-01"]);
    const businessDay = (date: Date) => {
      const weekday = date.getUTCDay();
      const key = date.toISOString().slice(0, 10);
      return weekday !== 0 && weekday !== 6 && !holidays.has(key);
    };
    const fifthBusinessDay = (monthStart: string) => {
      const date = new Date(`${monthStart}T00:00:00.000Z`);
      let count = 0;
      while (count < 5) {
        if (businessDay(date)) count += 1;
        if (count < 5) date.setUTCDate(date.getUTCDate() + 1);
      }
      return date.toISOString().slice(0, 10);
    };

    expect(fifthBusinessDay("2027-01-01")).toBe("2027-01-08");
    expect(migration).toContain("p_next_month_holidays jsonb");
    expect(migration).toContain("p_next_month_holidays jsonb,p_next_calendar_available boolean");
    expect(migration).toContain(
      "v_fifth:=private.eva_finance_fifth_business_day(v_next_month,p_next_month_holidays)",
    );
    expect(migration).toContain("coalesce(v_next_calendar.holidays,'[]'::jsonb));");
    expect(migration).toContain("NEXT_PERIOD_BUSINESS_CALENDAR_REQUIRED");
    expect(migration).toContain("if v_schedule->>'calendarStatus'<>'ready' then raise exception");
  });

  it("loads a published calendar for the next year and fails closed when it is absent", () => {
    expect(
      migration.match(/calendar_year=extract\(year from v_next_month\)::integer/g),
    ).toHaveLength(6);
    expect(migration).toContain("v_next_calendar.id is not null");
    expect(migration).toContain(
      "where c.id=v_close.calendar_version_id and c.empresa_id=v_close.empresa_id",
    );
    expect(migration).toContain("if not coalesce(p_next_calendar_available,false) then");
    expect(migration).toContain("v_fifth date;");
  });
});
