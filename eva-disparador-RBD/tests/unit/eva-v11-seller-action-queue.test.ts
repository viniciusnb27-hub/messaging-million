import { describe, expect, it } from "vitest";
import { getSellerActionUrgency } from "@/lib/eva/v11/read-models";

const nowMs = new Date("2026-08-08T12:00:00.000Z").getTime();

describe("EVA V11 seller action queue urgency", () => {
  it("marks missing or invalid schedules as unscheduled", () => {
    expect(getSellerActionUrgency(null, nowMs)).toBe("unscheduled");
    expect(getSellerActionUrgency("not-a-date", nowMs)).toBe("unscheduled");
  });

  it("marks past schedules as overdue", () => {
    expect(getSellerActionUrgency("2026-08-08T11:59:00.000Z", nowMs)).toBe("overdue");
  });

  it("marks schedules within the next 24 hours as due soon", () => {
    expect(getSellerActionUrgency("2026-08-08T18:00:00.000Z", nowMs)).toBe("due_soon");
    expect(getSellerActionUrgency("2026-08-09T12:00:00.000Z", nowMs)).toBe("due_soon");
  });

  it("marks later schedules as scheduled", () => {
    expect(getSellerActionUrgency("2026-08-10T12:00:00.000Z", nowMs)).toBe("scheduled");
  });
});
