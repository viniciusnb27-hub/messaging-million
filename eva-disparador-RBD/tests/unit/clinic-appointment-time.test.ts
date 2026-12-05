import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";
import { clinicAppointmentStartIso } from "../../supabase/functions/_shared/clinic-appointment-time";

describe("clinic appointment wall clock", () => {
  it("converts Sao Paulo time to UTC independently of the server timezone", () => {
    expect(clinicAppointmentStartIso("2026-09-04", "09:30")).toBe("2026-09-04T12:30:00.000Z");
    expect(clinicAppointmentStartIso("2026-09-04", "23:30")).toBe("2026-09-05T02:30:00.000Z");
  });

  it("uses historical daylight saving rather than a fixed offset", () => {
    expect(clinicAppointmentStartIso("2018-12-01", "09:30")).toBe("2018-12-01T11:30:00.000Z");
  });

  it("accepts actual leap days", () => {
    expect(clinicAppointmentStartIso("2024-02-29", "09:00")).toBe("2024-02-29T12:00:00.000Z");
    expect(clinicAppointmentStartIso("2000-02-29", "09:00")).toBe("2000-02-29T12:00:00.000Z");
  });

  it.each([
    ["2026-02-29", "09:00"],
    ["1900-02-29", "09:00"],
    ["2026-04-31", "09:00"],
    ["2026-13-01", "09:00"],
    ["2026-00-01", "09:00"],
    ["0000-01-01", "09:00"],
    ["2026-09-04", "24:00"],
    ["2026-09-04", "09:60"],
    ["2026-09-04", "9:30"],
    ["2026-09-04", "09:30:00"],
    ["2026-9-04", "09:30"],
    ["2026-09-04Z", "09:30"],
    ["2018-11-04", "00:30"],
    ["2019-02-16", "23:30"],
  ])("rejects invalid, nonexistent or repeated time %s %s", (date, time) => {
    expect(() => clinicAppointmentStartIso(date, time)).toThrow(RangeError);
  });

  it("validates before provider calls and persists the validated instant", () => {
    const handler = readFileSync("supabase/functions/eva-clinic-appointment/index.ts", "utf8");
    const validation = handler.indexOf("startIso = clinicAppointmentStartIso(");
    expect(validation).toBeGreaterThan(0);
    expect(validation).toBeLessThan(handler.indexOf("await mobmedical.listAvailableTimes("));
    expect(validation).toBeLessThan(handler.indexOf("await mobmedical.createConsultation("));
    expect(handler).toContain("start_time: startIso");
    expect(handler).not.toContain("const start = new Date(");
  });
});
