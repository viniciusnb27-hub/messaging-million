import { readFileSync } from "node:fs";
import { resolve } from "node:path";
import { cleanup, render, screen } from "@testing-library/react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import {
  SupervisorAcademyBlockedV11Page,
  SupervisorCustomersV11Page,
  SupervisorOverviewV11Page,
  SupervisorResultsV11Page,
  SupervisorSalesV11Page,
  SupervisorTeamV11Page,
  SupervisorWorkV11Page,
} from "@/pages/v11/SupervisorWorkspaceV11Pages";

const { useEvaSupervisorCommercialSummary, useEvaSupervisorCustomerList } = vi.hoisted(() => ({
  useEvaSupervisorCommercialSummary: vi.fn(),
  useEvaSupervisorCustomerList: vi.fn(),
}));

// The F12 tool cards (ranking, quick replies, history) have their own tests and need a QueryClient.
vi.mock("@/components/eva/SellerToolsPanels", () => ({
  ActionHistoryCard: () => null,
  QuickRepliesCard: () => null,
  TeamRankingCard: () => null,
}));
vi.mock("@/hooks/useEvaV11Runtime", () => ({
  useEvaV11Runtime: () => ({ data: { empresaId: "empresa-1" } }),
}));

vi.mock("@/hooks/useEvaSupervisorCommercial", () => ({
  useEvaSupervisorCommercialSummary,
  useEvaSupervisorCustomerList,
}));

const summary = {
  periodMonth: "2026-09-01",
  generatedAt: "2026-09-01T12:00:00Z",
  teams: [{ id: "team-1", name: "Equipe Norte" }],
  sellers: [
    {
      userId: "seller-1",
      name: "Ana",
      teamId: "team-1",
      teamName: "Equipe Norte",
      openLeads: 7,
      productionCents: 420_000,
      targetCents: 500_000,
      attainmentPercent: 84,
      overdueActions: 2,
      dueSoonActions: 1,
      activeCustomers: 9,
      salesCount: 3,
    },
  ],
  totals: {
    targetCents: 1_000_000,
    actualCents: 420_000,
    attainmentPercent: 42,
    openLeads: 7,
    overdueActions: 2,
    dueSoonActions: 1,
    activeCustomers: 9,
    salesCount: 3,
  },
};

const customerList = {
  items: [
    {
      id: "customer-1",
      name: "Cliente controlado",
      sellerUserId: "seller-1",
      sellerName: "Ana",
      lifecycleStatus: "qualified",
      nextActionAt: "2026-09-02T12:00:00Z",
      opportunityValueCents: 125_000,
      updatedAt: "2026-09-01T12:00:00Z",
    },
  ],
  nextCursor: null,
  generatedAt: "2026-09-01T12:01:00Z",
};

function ready<T>(data: T) {
  return {
    data,
    isLoading: false,
    isError: false,
    error: null,
    refetch: vi.fn(),
  };
}

describe("supervisor read-only surfaces", () => {
  afterEach(cleanup);

  beforeEach(() => {
    useEvaSupervisorCommercialSummary.mockReset();
    useEvaSupervisorCustomerList.mockReset();
    useEvaSupervisorCommercialSummary.mockReturnValue(ready(summary));
    useEvaSupervisorCustomerList.mockReturnValue(ready(customerList));
  });

  it.each([
    [SupervisorOverviewV11Page, "Central de Supervisão"],
    [SupervisorWorkV11Page, "Trabalho da equipe"],
    [SupervisorTeamV11Page, "Equipe"],
    [SupervisorCustomersV11Page, "Clientes da equipe"],
    [SupervisorSalesV11Page, "Vendas da equipe"],
    [SupervisorResultsV11Page, "Resultados"],
  ])("renders %s from the scoped commercial contract", (Page, title) => {
    render(<Page />);

    expect(screen.getByRole("heading", { name: title })).toBeInTheDocument();
    expect(screen.getAllByText("Somente leitura").length).toBeGreaterThan(0);
  });

  it("keeps Supervisor Academy visibly blocked without loading any read model", () => {
    render(<SupervisorAcademyBlockedV11Page />);

    expect(screen.getByText("Academy da equipe ainda indisponível")).toBeInTheDocument();
    expect(useEvaSupervisorCommercialSummary).not.toHaveBeenCalled();
    expect(useEvaSupervisorCustomerList).not.toHaveBeenCalled();
  });

  it("fails closed when the scoped customer contract is unavailable", () => {
    useEvaSupervisorCustomerList.mockReturnValue({
      ...ready(undefined),
      isError: true,
      error: new Error("rpc unavailable"),
    });

    render(<SupervisorCustomersV11Page />);

    expect(screen.getByText("Lista de clientes protegida")).toBeInTheDocument();
    expect(screen.queryByText("Cliente controlado")).not.toBeInTheDocument();
  });

  it("removes every global, legacy-finance and command surface from supervisor routing", () => {
    const root = process.cwd();
    const routes = readFileSync(resolve(root, "src/lib/eva/supervisor-routes.tsx"), "utf8");
    const pages = readFileSync(
      resolve(root, "src/pages/v11/SupervisorWorkspaceV11Pages.tsx"),
      "utf8",
    );

    expect(routes).not.toMatch(
      /OperationsControlTowerV11Page|WorkActionCenterV11Page|TeamManagementV11Page|CustomersCockpitV11Page|CommercialManagementPage|AcademyInternalWorkspaceV11Page/,
    );
    expect(pages).not.toMatch(
      /OperatingWorkspacePage|CommercialManagementPage|commission-financial|eva_team_management_summary|eva_crm_control_tower_snapshot|\.from\(|useMutation|callEvaV11Command/,
    );
  });
});
