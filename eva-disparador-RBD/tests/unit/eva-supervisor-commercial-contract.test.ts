import { describe, expect, it } from "vitest";
import {
  normalizeEvaSupervisorCommercialSummary,
  normalizeEvaSupervisorCustomerList,
} from "@/lib/eva/v11/supervisor-commercial";
import { EVA_ROLE_SURFACE_REGISTRY } from "@/lib/eva/role-surface-registry";

describe("supervisor commercial read-only contract", () => {
  it("normalizes the current single-team summary without inventing unavailable metrics", () => {
    const view = normalizeEvaSupervisorCommercialSummary({
      team: { id: "team-1", name: "Equipe Norte" },
      periodMonth: "2026-09-01",
      targetCents: 1_000_000,
      actualCents: 420_000,
      attainmentPercent: 42,
      sellers: [
        {
          userId: "seller-1",
          name: "Ana",
          openLeads: 7,
          productionCents: 420_000,
        },
      ],
    });

    expect(view.teams).toEqual([{ id: "team-1", name: "Equipe Norte" }]);
    expect(view.totals).toMatchObject({
      targetCents: 1_000_000,
      actualCents: 420_000,
      attainmentPercent: 42,
      openLeads: 7,
    });
    expect(view.sellers[0]).toMatchObject({
      userId: "seller-1",
      teamId: "team-1",
      teamName: "Equipe Norte",
      overdueActions: null,
      activeCustomers: null,
    });
  });

  it("flattens the future multi-team contract while keeping each seller in scope", () => {
    const view = normalizeEvaSupervisorCommercialSummary({
      periodMonth: "2026-09-01",
      teams: [
        {
          id: "team-1",
          name: "Equipe Norte",
          sellers: [
            {
              userId: "seller-1",
              name: "Ana",
              openLeads: 3,
              overdueActions: 1,
              productionCents: 200_000,
            },
          ],
        },
        {
          id: "team-2",
          name: "Equipe Sul",
          sellers: [
            {
              userId: "seller-2",
              name: "Bia",
              openLeads: 4,
              overdueActions: 2,
              productionCents: 300_000,
            },
          ],
        },
      ],
      totals: {
        targetCents: 900_000,
        actualCents: 500_000,
        attainmentPercent: 55.56,
        overdueActions: 3,
      },
    });

    expect(view.teams).toHaveLength(2);
    expect(view.sellers.map((seller) => seller.teamName)).toEqual(["Equipe Norte", "Equipe Sul"]);
    expect(view.totals.openLeads).toBe(7);
    expect(view.totals.overdueActions).toBe(3);
  });

  it("normalizes only the fields exposed by the scoped customer list", () => {
    const view = normalizeEvaSupervisorCustomerList({
      items: [
        {
          id: "customer-1",
          name: "Cliente controlado",
          sellerUserId: "seller-1",
          sellerName: "Ana",
          lifecycleStatus: "qualified",
          nextActionAt: "2026-09-02T12:00:00Z",
          opportunityValueCents: 125_000,
        },
      ],
      nextCursor: "2026-09-01T12:00:00Z",
      generatedAt: "2026-09-01T12:01:00Z",
    });

    expect(view.items).toEqual([
      expect.objectContaining({
        id: "customer-1",
        name: "Cliente controlado",
        sellerName: "Ana",
        opportunityValueCents: 125_000,
      }),
    ]);
    expect(view.nextCursor).toBe("2026-09-01T12:00:00Z");
  });

  it("declares no commands or global read models on supervisor surfaces", () => {
    const surfaces = EVA_ROLE_SURFACE_REGISTRY.filter(
      (surface) => surface.experience === "supervisor",
    );
    const allowedReadModels = new Set([
      "eva_supervisor_commercial_summary",
      "eva_supervisor_customer_list",
    ]);

    expect(surfaces.every((surface) => surface.commands.length === 0)).toBe(true);
    expect(
      surfaces.every((surface) =>
        surface.readModels.every((readModel) => allowedReadModels.has(readModel)),
      ),
    ).toBe(true);
    expect(surfaces.find((surface) => surface.key === "supervisor.academy")?.readModels).toEqual(
      [],
    );
  });
});
