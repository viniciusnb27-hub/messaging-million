import { cleanup, render, screen, within } from "@testing-library/react";
import { MemoryRouter } from "react-router-dom";
import { afterEach, describe, expect, it, vi } from "vitest";
import ExecutiveBiV11Page from "@/pages/v11/ExecutiveBiV11Page";
import type { EvaExecutiveBiSummary } from "@/lib/eva/v11/read-models";

const state = vi.hoisted(() => ({
  summary: null as EvaExecutiveBiSummary | null,
}));

vi.mock("@/hooks/useEvaV11Runtime", () => ({
  useEvaV11Runtime: () => ({
    isLoading: false,
    data: {
      empresaId: "company",
      userId: "owner",
      roles: ["c_level"],
      capabilities: ["bi.executive.read"],
      featureFlags: {},
      ownerCLevel: false,
    },
  }),
}));
vi.mock("@/components/eva/ChannelReturnPanel", () => ({ ChannelReturnPanel: () => null }));
vi.mock("@/lib/eva/v11/api", () => ({
  useEvaV11ReadModel: () => ({
    data: state.summary,
    isLoading: false,
    isError: false,
    isFetching: false,
    refetch: vi.fn(),
  }),
}));

const dre: EvaExecutiveBiSummary["dre"] = {
  grossRevenueCents: 150_000,
  deductionsCents: 10_000,
  netRevenueCents: 140_000,
  directCostsCents: 80_000,
  contributionMarginCents: 60_000,
  operatingExpensesCents: 30_000,
  managementEbitdaCents: 30_000,
  financialResultCents: 5_000,
  managementResultCents: 35_000,
  periodStart: "2026-10-01",
  periodEnd: "2026-10-31",
  businessUnitId: null,
};

afterEach(() => {
  cleanup();
  state.summary = null;
});

describe("ExecutiveBiV11Page unit ranking", () => {
  it("ranks units by managementResultCents when the read model returns it", () => {
    state.summary = {
      dre,
      units: [
        {
          id: "a",
          code: "a",
          name: "Alfa",
          unitType: "corporate_owned",
          consolidationMode: "full",
          managementResultCents: 45_000,
          contributionMarginCents: 70_000,
        },
        {
          id: "b",
          code: "b",
          name: "Beta",
          unitType: "franchise_external",
          consolidationMode: "management_only",
          managementResultCents: -10_000,
          contributionMarginCents: -10_000,
        },
        {
          id: "c",
          code: "c",
          name: "Gama",
          unitType: "franchise_like",
          consolidationMode: "management_only",
          managementResultCents: 90_000,
          contributionMarginCents: 95_000,
        },
      ],
      calculatedAt: "2026-10-16T12:00:00.000Z",
    };
    render(
      <MemoryRouter>
        <ExecutiveBiV11Page />
      </MemoryRouter>,
    );

    expect(
      screen.getByText("Ordenadas pelo resultado gerencial parcial do mês."),
    ).toBeInTheDocument();
    const names = screen.getAllByText(/^(Alfa|Beta|Gama)$/).map((element) => element.textContent);
    expect(names).toEqual(["Gama", "Alfa", "Beta"]);

    const gama = screen.getByText("Gama").closest("div[class*='flex-col']") as HTMLElement;
    expect(within(gama).getByText("R$ 900,00")).toBeInTheDocument();
    expect(within(gama).getByText("Margem de contribuição R$ 950,00")).toBeInTheDocument();
    expect(screen.getByText("-R$ 100,00")).toBeInTheDocument();
    expect(screen.getAllByText(/Revenda · só resultado gerencial/)).toHaveLength(2);
    expect(screen.getByText(/EVA \(sede\) · consolida tudo/)).toBeInTheDocument();
  });

  it("does not invent per-unit money when the read model omits it", () => {
    state.summary = {
      dre,
      units: [
        { id: "a", name: "Alfa", unitType: "corporate_owned", consolidationMode: "full" },
        { id: "b", name: "Beta", unitType: "franchise_external", consolidationMode: "none" },
      ],
    };
    render(
      <MemoryRouter>
        <ExecutiveBiV11Page />
      </MemoryRouter>,
    );

    expect(
      screen.getByText(/O resultado por revenda ainda não é calculado pelo BI/),
    ).toBeInTheDocument();
    expect(screen.queryByText(/Margem de contribuição R\$/)).toBeNull();
    // Only the four consolidated metric cards carry money.
    expect(screen.getAllByText(/^R\$/)).toHaveLength(3);
    expect(screen.getByText(/Revenda · fora da consolidação/)).toBeInTheDocument();
  });
});
