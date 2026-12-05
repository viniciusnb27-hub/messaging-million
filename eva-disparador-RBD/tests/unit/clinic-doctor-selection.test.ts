import { describe, expect, it } from "vitest";
import {
  ClinicDoctorSelectionError,
  resolveClinicDoctorSelection,
} from "../../supabase/functions/_shared/clinic-doctor-selection.ts";

describe("clinic doctor selection", () => {
  it("derives the real-doctor flag from the current provider slot", () => {
    expect(resolveClinicDoctorSelection("11", [{ id: 11, is_real: true }])).toEqual({
      doctor_id: 11,
      is_real_doctor: true,
    });
  });

  it("retains the provider-declared generic doctor flag", () => {
    expect(resolveClinicDoctorSelection("generic", [{ id: "generic", is_real: false }])).toEqual({
      doctor_id: "generic",
      is_real_doctor: false,
    });
  });

  it("keeps auto-assignment when no doctor was requested", () => {
    expect(resolveClinicDoctorSelection(null, [{ id: 11, is_real: true }])).toBeUndefined();
  });

  it.each([
    { candidates: [] },
    { candidates: [{ id: "other", is_real: true }] },
    { candidates: [{ id: "chosen" }] },
    {
      candidates: [
        { id: "chosen", is_real: true },
        { id: "chosen", is_real: false },
      ],
    },
  ])("rejects a missing, ambiguous, or incompletely declared selection", ({ candidates }) => {
    expect(() => resolveClinicDoctorSelection("chosen", candidates)).toThrow(
      ClinicDoctorSelectionError,
    );
  });
});
