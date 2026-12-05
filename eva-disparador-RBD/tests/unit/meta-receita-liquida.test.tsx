import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { MemoryRouter } from "react-router-dom";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import GoalsV11Page from "@/pages/v11/GoalsV11Page";
import {
  formatGoalKey,
  NET_REVENUE_GOAL_METRIC,
  netRevenueGoalTarget,
  type EvaGoalsSummary,
} from "@/lib/eva/v11/goals";

const state = vi.hoisted(() => ({
  capabilities: ["*"] as string[],
  summary: null as unknown,
  command: vi.fn(),
}));

vi.mock("@/hooks/useEvaV11Runtime", () => ({
  useEvaV11Runtime: () => ({
    isLoading: false,
    data: { empresaId: "company", userId: "owner", capabilities: state.capabilities, roles: [] },
  }),
}));
vi.mock("@/lib/eva/v11/api", () => ({
  useEvaV11ReadModel: () => ({
    isLoading: false,
    isError: false,
    data: state.summary,
    refetch: vi.fn(),
  }),
  callEvaV11Command: (...args: unknown[]) => state.command(...args),
}));

const MONTH = "2026-10-01";

function summary(assignments: EvaGoalsSummary["assignments"]): EvaGoalsSummary {
  return { periodMonth: MONTH, assignments };
}

const net = (cents: number, ramp = 100) => ({
  ownerType: "company",
  ownerId: "company",
  metricKey: NET_REVENUE_GOAL_METRIC,
  targetCents: cents,
  rampPercent: ramp,
  effectiveTargetCents: Math.round((cents * ramp) / 100),
});
const mrr = (cents: number) => ({
  ownerType: "seller",
  ownerId: "s1",
  metricKey: "new_paid_mrr",
  targetCents: cents,
  rampPercent: 100,
  effectiveTargetCents: cents,
});

function renderPage() {
  const client = new QueryClient({ defaultOptions: { queries: { retry: false } } });
  return render(
    <QueryClientProvider client={client}>
      <MemoryRouter>
        <GoalsV11Page />
      </MemoryRouter>
    </QueryClientProvider>,
  );
}

beforeEach(() => {
  state.capabilities = ["*"];
  state.command.mockReset();
  state.command.mockResolvedValue({ ok: true });
});
afterEach(cleanup);

describe("meta de receita líquida", () => {
  it("só conta a meta de receita líquida, nunca a de receita recorrente nova", () => {
    expect(netRevenueGoalTarget(summary([mrr(900_000)]))).toBeNull();
    expect(netRevenueGoalTarget(summary([mrr(900_000), net(2_469_000)]))).toBe(2_469_000);
    expect(netRevenueGoalTarget(summary([net(1_000_000, 50)]))).toBe(500_000);
    expect(netRevenueGoalTarget(null)).toBeNull();
    expect(netRevenueGoalTarget(summary([]))).toBeNull();
  });

  it("nomeia o indicador em português", () => {
    expect(formatGoalKey(NET_REVENUE_GOAL_METRIC)).toBe("Receita líquida do mês");
  });
});

describe("Metas: cartão Receita líquida do mês × meta", () => {
  it("mostra a meta atual e não soma a receita líquida nos totais comerciais", () => {
    state.summary = summary([mrr(500_000), net(2_469_000)]);
    renderPage();

    expect(screen.getByText("Receita líquida do mês × meta")).toBeInTheDocument();
    expect(screen.getByText(/Meta atual: R\$ 24\.690,00/)).toBeInTheDocument();
    // Meta ajustada (total comercial) só tem a cota do vendedor.
    expect(screen.getAllByText("R$ 5.000,00").length).toBeGreaterThan(0);
    expect(screen.queryByText("R$ 29.690,00")).not.toBeInTheDocument();
  });

  it("o dono salva a meta em reais e o comando recebe os centavos do mês", async () => {
    state.summary = summary([]);
    renderPage();

    expect(screen.getByText(/Ainda não há meta definida neste mês/)).toBeInTheDocument();
    fireEvent.change(screen.getByLabelText("Meta de receita líquida do mês, em reais"), {
      target: { value: "50.000,00" },
    });
    fireEvent.click(screen.getByRole("button", { name: "Salvar meta" }));

    await waitFor(() => expect(state.command).toHaveBeenCalledTimes(1));
    expect(state.command).toHaveBeenCalledWith(
      "eva_company_goal_set",
      expect.objectContaining({
        p_empresa_id: "company",
        p_period_month: MONTH,
        p_target_cents: 5_000_000,
      }),
    );
  });

  it("recusa valor inválido sem chamar o banco", () => {
    state.summary = summary([]);
    renderPage();

    fireEvent.change(screen.getByLabelText("Meta de receita líquida do mês, em reais"), {
      target: { value: "abc" },
    });
    fireEvent.click(screen.getByRole("button", { name: "Salvar meta" }));

    expect(screen.getByRole("alert")).toHaveTextContent("Informe um valor em reais");
    expect(state.command).not.toHaveBeenCalled();
  });

  it("quem não pode gerir metas só vê a meta, sem formulário", () => {
    state.capabilities = ["goals.read"];
    state.summary = summary([net(2_469_000)]);
    renderPage();

    expect(screen.getByText(/Meta atual: R\$ 24\.690,00/)).toBeInTheDocument();
    expect(screen.queryByRole("button", { name: "Salvar meta" })).not.toBeInTheDocument();
  });
});
