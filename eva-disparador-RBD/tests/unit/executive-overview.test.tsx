import { cleanup, render, screen } from "@testing-library/react";
import { MemoryRouter } from "react-router-dom";
import { afterEach, describe, expect, it, vi } from "vitest";
import ExecutiveOverviewV11Page from "@/pages/v11/ExecutiveOverviewV11Page";
import {
  buildAttentionItems,
  type ExecutiveOverview,
  type OverviewBlock,
} from "@/hooks/useExecutiveOverview";
import { formatMoneyCents } from "@/lib/eva/v11/format";

const state = vi.hoisted(() => ({
  overview: null as unknown as ExecutiveOverview,
}));

vi.mock("@/hooks/useEvaV11Runtime", () => ({
  useEvaV11Runtime: () => ({
    isLoading: false,
    data: { empresaId: "company", userId: "owner", capabilities: ["*"], ownerCLevel: true },
  }),
}));
vi.mock("@/hooks/useAuth", () => ({
  useAuth: () => ({
    user: { email: "ederson@yatta.com", user_metadata: { full_name: "Ederson Costa" } },
  }),
}));
vi.mock("@/hooks/useSelectedEmpresaName", () => ({
  useSelectedEmpresaName: () => "Grupo Yatta",
}));
vi.mock("@/hooks/useExecutiveOverview", async () => {
  const actual = await vi.importActual<typeof import("@/hooks/useExecutiveOverview")>(
    "@/hooks/useExecutiveOverview",
  );
  return { ...actual, useExecutiveOverview: () => state.overview };
});

function block<T>(data: T | null, overrides: Partial<OverviewBlock<T>> = {}): OverviewBlock<T> {
  return { data, isLoading: false, isError: false, enabled: true, ...overrides };
}

function cockpitData() {
  return {
    generatedAt: null,
    sales: { todayCents: 39_900, weekCents: 100_000, monthCents: 478_800, periodCents: 100_000 },
    salesCount: { today: 1, week: 4, month: 12, period: 4 },
    funnel: { days: 7, sent: 400, replied: 100, signups: 30, pixGenerated: 20, pixPaid: 10 },
    recurring: { monthCents: 119_700, activeContracts: 30 },
    delinquency: { overdueCount: 0, overdueCents: 0, billedMonthCents: 0, billedToDateCents: 0 },
    chips: { healthy: 6, down: 0, total: 6 },
    campaigns: [
      {
        id: "c1",
        name: "Reativação de outubro",
        status: "running",
        total_contacts: 500,
        sent_count: 250,
        replied_count: 25,
      },
      {
        id: "c2",
        name: "Aguardando início",
        status: "pending",
        total_contacts: 80,
        sent_count: 0,
        replied_count: 0,
      },
    ],
    pendingApprovals: { campaigns: 0, items: [] },
    aiCostCents: null,
  };
}

function overviewWith(overrides: Partial<ExecutiveOverview> = {}): ExecutiveOverview {
  return {
    period: { start: "2026-10-01", end: "2026-10-31" },
    finance: block({
      dre: {
        grossRevenueCents: 1_500_000,
        deductionsCents: 0,
        netRevenueCents: 1_234_500,
        directCostsCents: 0,
        contributionMarginCents: 800_000,
        operatingExpensesCents: 0,
        managementEbitdaCents: 456_700,
        financialResultCents: 0,
        managementResultCents: 400_000,
      },
      center: {
        receivablesAvailableCents: 250_000,
        payablesPendingCents: 90_000,
        payablesOverdueCents: 0,
      },
      pendingApprovals: 0,
    }),
    commercial: block({
      leads: { active: 42, assigned: 30, due: 0, total: 100 },
      delivery: { sent: 10, delivered: 10, replied: 2, failed: 0 },
      handoffs: { pending: 0, completed: 5 },
      last30Days: null,
    }),
    products: block({ products: [], clinic: null }),
    technology: block({
      chips: { TOTAL: 6, ACTIVE: 6, AVAILABLE: 0, WARMING: 1, READY: 0, BLOCKED: 0 },
      devices: { total: 6, connected: 6, failing: 0 },
      agents: { total: 3, active: 2 },
    }),
    people: block({ activePeople: 14, activeUnits: 3 }),
    cockpit: block(cockpitData()),
    goal: block({ targetCents: 2_469_000 }),
    isFetching: false,
    refetch: vi.fn(),
    ...overrides,
  };
}

function renderPage() {
  return render(
    <MemoryRouter>
      <ExecutiveOverviewV11Page />
    </MemoryRouter>,
  );
}

afterEach(cleanup);

describe("ExecutiveOverviewV11Page", () => {
  it("opens the day with a short greeting and the six numbers that matter", () => {
    state.overview = overviewWith();
    renderPage();

    expect(screen.getByRole("heading", { level: 1 }).textContent).toMatch(/, Ederson$/);
    expect(screen.getByText(/Grupo Yatta · Outubro de 2026/)).toBeInTheDocument();
    // Receita do mês (DRE do Financeiro) e quanto da meta já foi.
    expect(screen.getByText("R$ 12.345,00")).toBeInTheDocument();
    expect(screen.getByText("50% da meta de R$ 24.690,00")).toBeInTheDocument();
    // Vendas de hoje, a receber, leads, campanhas e chips.
    expect(screen.getByText("R$ 399,00")).toBeInTheDocument();
    expect(screen.getByText("1 venda · mês R$ 4.788,00")).toBeInTheDocument();
    expect(screen.getByText("R$ 2.500,00")).toBeInTheDocument();
    expect(screen.getByText("42")).toBeInTheDocument();
    expect(screen.getByText("Todos com o próximo passo em dia")).toBeInTheDocument();
    expect(screen.getByText("6 de 6")).toBeInTheDocument();
    expect(screen.getByText("Tudo no ar")).toBeInTheDocument();
    expect(screen.getByText("Nada pendente agora")).toBeInTheDocument();
  });

  it("summarises the funnel and the campaigns that are running", () => {
    state.overview = overviewWith();
    renderPage();

    expect(screen.getByText("Funil dos últimos 7 dias")).toBeInTheDocument();
    expect(screen.getByText("PIX pagos")).toBeInTheDocument();
    expect(screen.getByText("Reativação de outubro")).toBeInTheDocument();
    expect(screen.getByText(/250 de 500 enviados · 10,0% respostas/)).toBeInTheDocument();
    // Só a campanha em execução entra; a pendente não.
    expect(screen.queryByText("Aguardando início")).toBeNull();
  });

  it("links every indicator to the screen where it is resolved", () => {
    state.overview = overviewWith();
    renderPage();

    const hrefs = screen.getAllByRole("link").map((link) => link.getAttribute("href"));
    for (const expected of [
      "/financeiro/dre",
      "/reports",
      "/financeiro/operacao/receber",
      "/crm",
      "/campaigns",
      "/devices",
    ]) {
      expect(hrefs).toContain(expected);
    }
    // O menu já leva a Empresa, Produtos e Sistema: a abertura do dia não repete os atalhos.
    for (const gone of ["/empresa", "/produtos", "/sistema", "/reports/ai"]) {
      expect(hrefs).not.toContain(gone);
    }
  });

  it("shows no goal bar when there is no goal this month", () => {
    state.overview = overviewWith({ goal: block({ targetCents: null }) });
    renderPage();

    expect(screen.getByText("Sem meta de receita líquida neste mês")).toBeInTheDocument();
  });

  it("never prints engineering placeholders when a block has no data", () => {
    state.overview = overviewWith({
      finance: block(null, { isError: true }),
      commercial: block(null, { enabled: false }),
      technology: block(null, { enabled: false }),
      cockpit: block(null, { isError: true }),
      goal: block(null),
    });
    const { container } = renderPage();

    const text = container.textContent ?? "";
    for (const forbidden of ["partial", "unknown", "N/D", "DRY_RUN", "Command Bus"]) {
      expect(text).not.toContain(forbidden);
    }
    expect(screen.getAllByText("Sem dados neste período").length).toBeGreaterThan(0);
    expect(screen.getByText("Sem dados do funil agora.")).toBeInTheDocument();
  });

  it("lists what needs attention with a one-click action to where it is resolved", () => {
    state.overview = overviewWith({
      finance: block({
        dre: null,
        center: {
          receivablesAvailableCents: 0,
          payablesPendingCents: 0,
          payablesOverdueCents: 12_000,
        },
        pendingApprovals: 2,
      }),
      technology: block({
        chips: { TOTAL: 3, ACTIVE: 1, AVAILABLE: 0, WARMING: 0, READY: 0, BLOCKED: 2 },
        devices: { total: 3, connected: 1, failing: 2 },
        agents: { total: 1, active: 1 },
      }),
    });
    renderPage();

    const approvals = screen.getByText("2 aprovações financeiras aguardando").closest("a");
    expect(approvals).toHaveAttribute("href", "/financeiro/operacao/aprovacoes");
    expect(approvals).toHaveTextContent("Aprovar");
    expect(screen.getByText("R$ 120,00 em contas a pagar atrasadas").closest("a")).toHaveAttribute(
      "href",
      "/financeiro/operacao/pagar",
    );
    // Chip fora do ar e dispositivo com falha são a mesma conta: um aviso só, que leva a Dispositivos.
    const chips = screen.getByText("2 chips fora do ar").closest("a");
    expect(chips).toHaveAttribute("href", "/devices");
    expect(chips).toHaveTextContent("Ver chips");
    expect(screen.getByText("3 pontos")).toBeInTheDocument();
    // O selo de saúde dos chips é um só.
    expect(screen.getAllByText("2 fora do ar")).toHaveLength(1);
  });

  it("asks for a campaign approval from the same snapshot the Cockpit used", () => {
    state.overview = overviewWith({
      cockpit: block({ ...cockpitData(), pendingApprovals: { campaigns: 1, items: [] } }),
    });
    renderPage();

    const row = screen.getByText("1 campanha aguardando aprovação", { selector: "p" }).closest("a");
    expect(row).toHaveAttribute("href", "/campaigns");
    expect(row).toHaveTextContent("Revisar");
  });
});

describe("buildAttentionItems", () => {
  it("returns nothing when every exception counter is zero", () => {
    expect(buildAttentionItems(overviewWith(), formatMoneyCents)).toEqual([]);
  });

  it("orders financial decisions before operational ones", () => {
    const items = buildAttentionItems(
      overviewWith({
        finance: block({ dre: null, center: null, pendingApprovals: 1 }),
        commercial: block({
          leads: { active: 1, assigned: 1, due: 3, total: 1 },
          delivery: null,
          handoffs: { pending: 1, completed: 0 },
          last30Days: null,
        }),
      }),
      formatMoneyCents,
    );
    expect(items.map((item) => item.id)).toEqual(["approvals", "leads-due", "handoffs"]);
    expect(items[1]?.title).toBe("3 leads com próximo passo vencido");
    expect(items.every((item) => item.action.length > 0)).toBe(true);
  });
});
