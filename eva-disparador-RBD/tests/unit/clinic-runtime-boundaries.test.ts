import { describe, expect, it } from "vitest";
import {
  createDryRunPatientSession,
  DRY_RUN_PATIENT_SESSION_SCOPE,
  DRY_RUN_PATIENT_SESSION_TTL_MS,
  isClinicAppointmentAction,
} from "../../supabase/functions/_shared/clinic-runtime-boundaries.ts";
import { readFile } from "node:fs/promises";
import { resolve } from "node:path";

const readProjectFile = (path: string) => readFile(resolve(process.cwd(), path), "utf8");

describe("clinic runtime boundaries", () => {
  it("[HIGH_RISK:clinic_magic_link_ephemeral_scoped_not_persisted] creates only a scoped, short-lived dry-run session", () => {
    const now = Date.UTC(2026, 7, 20, 12, 0, 0);
    const session = createDryRunPatientSession({ now, tokenFactory: () => "test-token" });

    expect(session).toEqual({
      magic_link: "https://exemplo.dryrun/patient-login/DRYRUN-test-token",
      expires_at: new Date(now + DRY_RUN_PATIENT_SESSION_TTL_MS).toISOString(),
      scope: DRY_RUN_PATIENT_SESSION_SCOPE,
      message: "dry-run",
    });
  });

  it("[HIGH_RISK:clinic_cancel_reschedule_not_invented_without_provider_proof] accepts only availability recheck or explicit commit", () => {
    expect(isClinicAppointmentAction("recheck")).toBe(true);
    expect(isClinicAppointmentAction("commit")).toBe(true);
    expect(isClinicAppointmentAction("cancel")).toBe(false);
    expect(isClinicAppointmentAction("reschedule")).toBe(false);
  });

  it("connects those boundaries to the deployed clinic handlers", async () => {
    const simulator = await readProjectFile("supabase/functions/simulator-mobmedical/index.ts");
    const appointment = await readProjectFile("supabase/functions/eva-clinic-appointment/index.ts");

    expect(simulator).toContain("result: createDryRunPatientSession()");
    expect(appointment).toContain("action: z.enum([...CLINIC_APPOINTMENT_ACTIONS])");
  });
});
