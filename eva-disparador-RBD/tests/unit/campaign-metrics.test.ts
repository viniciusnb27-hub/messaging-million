import { describe, expect, it } from "vitest";
import {
  summarizeCampaignMetrics,
  summarizeCampaignMetricCounts,
} from "@/lib/blasts/campaign-metrics";

describe("summarizeCampaignMetrics", () => {
  it("counts replies as dispatched and closes only CRM-proven won leads", () => {
    expect(
      summarizeCampaignMetrics(
        4,
        [
          { campaign_id: "c", status: "sent", lead_id: "l1" },
          { campaign_id: "c", status: "replied", lead_id: "l2" },
          { campaign_id: "c", status: "pending", lead_id: "l3" },
        ],
        [
          { id: "l1", lifecycle_status: "won" },
          { id: "l2", lifecycle_status: "trial_active" },
          { id: "l3", lifecycle_status: "won" },
        ],
      ),
    ).toEqual({ total: 4, sent: 2, remaining: 2, replies: 1, closedCustomers: 1, progress: 50 });
  });
});

describe("summarizeCampaignMetricCounts", () => {
  it("dá o mesmo resultado que a conta linha a linha", () => {
    expect(
      summarizeCampaignMetricCounts(4, {
        campaign_id: "c",
        sent: "2",
        replies: 1,
        closed_customers: 1,
      }),
    ).toEqual({ total: 4, sent: 2, remaining: 2, replies: 1, closedCustomers: 1, progress: 50 });
  });
  it("campanha sem contagem fica zerada", () => {
    expect(summarizeCampaignMetricCounts(10, undefined).sent).toBe(0);
  });
});
