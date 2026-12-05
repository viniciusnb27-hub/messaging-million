import { readFileSync } from "node:fs";
import { afterEach, describe, expect, it, vi } from "vitest";
import * as mobmedical from "../../supabase/functions/_shared/mobmedical.ts";

// Execute the actual legacy send statements, with a synthetic transport. This
// proves this sink's boundary, not the entire process-message job lifecycle.
const source = readFileSync("supabase/functions/process-message/index.ts", "utf8");
const start = source.indexOf("const validatedMedical = mobmedical.getMedicalConfig(");
const end = source.indexOf("await res.text();", start);
if (start < 0 || end < 0) throw new Error("Legacy clinic sink not found");
const AsyncFunction = Object.getPrototypeOf(async () => {}).constructor;
const sendLegacy = new AsyncFunction(
  "medicalBase",
  "medicalToken",
  "body",
  "mobmedical",
  "conversation_id",
  "logEvent",
  "fetch",
  `${source.slice(start, end + "await res.text();".length)}\nreturn res.status;`,
);

afterEach(() => vi.unstubAllGlobals());

describe("legacy clinic credential destination", () => {
  it.each([
    "http://portal.mobimedical.com.br",
    "https://attacker.invalid",
    "https://portal.mobimedical.com.br@attacker.invalid",
    "https://portal.mobimedical.com.br/unexpected",
    "https://127.0.0.1",
  ])("rejects %s before transport or request logging", async (base) => {
    const transport = vi.fn();
    const log = vi.fn();
    await expect(
      sendLegacy(
        base,
        "synthetic-token",
        { name: "Synthetic" },
        mobmedical,
        "fixture",
        log,
        transport,
      ),
    ).rejects.toBeInstanceOf(mobmedical.MobMedicalError);
    expect(transport).not.toHaveBeenCalled();
    expect(log).not.toHaveBeenCalled();
  });

  it("preserves the legitimate raw-response path with redirects forbidden", async () => {
    const transport = vi.fn().mockResolvedValue(new Response("{}", { status: 201 }));
    const log = vi.fn();
    expect(
      await sendLegacy(
        "https://portal.mobimedical.com.br/api/clinic/",
        "synthetic-token",
        { name: "Synthetic" },
        mobmedical,
        "fixture",
        log,
        transport,
      ),
    ).toBe(201);
    expect(transport).toHaveBeenCalledExactlyOnceWith(
      "https://portal.mobimedical.com.br/api/clinic/create-patient/",
      {
        method: "POST",
        redirect: "error",
        headers: { Authorization: "Bearer synthetic-token", "Content-Type": "application/json" },
        body: JSON.stringify({ name: "Synthetic" }),
        signal: expect.any(AbortSignal),
      },
    );
    expect(log).toHaveBeenCalledWith("clinic_create_patient_request", {
      conversation_id: "fixture",
      field_count: 1,
    });
  });
});
