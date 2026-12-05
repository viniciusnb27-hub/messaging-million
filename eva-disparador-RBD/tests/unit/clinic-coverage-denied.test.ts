import { describe, expect, it } from "vitest";
import { isClinicCoverageDenied } from "@/lib/eva/clinic-client";

describe("isClinicCoverageDenied", () => {
  it("reconhece a recusa do BFF e a do banco", () => {
    expect(isClinicCoverageDenied(new Error("operation_denied"))).toBe(true);
    expect(isClinicCoverageDenied(new Error("Clinical access denied"))).toBe(true);
  });
  it("não confunde com falhas de rede ou de sistema", () => {
    expect(isClinicCoverageDenied(new Error("patient_auth_unavailable"))).toBe(false);
    expect(isClinicCoverageDenied(null)).toBe(false);
  });
});
