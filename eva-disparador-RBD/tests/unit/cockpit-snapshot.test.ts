import { describe, expect, it } from "vitest";
import { parseCockpitSnapshot, ratePercent } from "@/lib/eva/cockpit";

describe("cockpit snapshot", () => {
  it("falls back to zeros and a null AI cost when the snapshot is empty", () => {
    const snapshot = parseCockpitSnapshot(null);
    expect(snapshot.sales.todayCents).toBe(0);
    expect(snapshot.campaigns).toEqual([]);
    expect(snapshot.aiCostCents).toBeNull();
  });

  it("maps the RPC payload", () => {
    const snapshot = parseCockpitSnapshot({
      sales: { today_cents: 1990, week_cents: "5970", month_cents: 9950, today_count: 1 },
      funnel: { sent: 100, replied: 20, signups: 5, pix_generated: 4, pix_paid: 2 },
      chips: { healthy: 3, down: 1, warming: 2, total: 6 },
      campaigns: [
        { id: "c1", name: "Piloto", status: "running", sent_count: 10, replied_count: 2 },
      ],
      pending_approvals: { campaigns: 1, items: [{ campaign_id: "c2", name: "Nova" }] },
    });
    expect(snapshot.sales.weekCents).toBe(5970);
    expect(snapshot.funnel.pixPaid).toBe(2);
    expect(snapshot.chips.down).toBe(1);
    expect(snapshot.campaigns[0].replied_count).toBe(2);
    expect(snapshot.pendingApprovals.items[0].name).toBe("Nova");
  });

  it("does not divide by zero", () => {
    expect(ratePercent(1, 0)).toBeNull();
    expect(ratePercent(1, 4)).toBe(25);
  });
});
