import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { cleanup, render, waitFor } from "@testing-library/react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { ConsolidatedBiPanel } from "@/components/eva/ConsolidatedBiPanel";

const state = vi.hoisted(() => ({
  calculatedAt: null as string | null,
  command: vi.fn(),
}));

vi.mock("@/lib/eva/v11/api", () => ({
  useEvaV11ReadModel: ({ name }: { name: string }) => ({
    isLoading: false,
    isError: false,
    data:
      name === "eva_clevel_bi_by_product"
        ? {
            periodStart: "2026-10-01",
            periodEnd: "2026-10-01",
            calculatedAt: state.calculatedAt,
            products: [],
          }
        : { customers: [] },
  }),
  callEvaV11Command: (...args: unknown[]) => {
    state.command(...args);
    return Promise.resolve({});
  },
}));

function renderPanel() {
  const client = new QueryClient({ defaultOptions: { queries: { retry: false } } });
  return render(
    <QueryClientProvider client={client}>
      <ConsolidatedBiPanel monthStart="2026-10-01" />
    </QueryClientProvider>,
  );
}

describe("BI consolidado recalcula sozinho ao abrir", () => {
  beforeEach(() => state.command.mockClear());
  afterEach(() => cleanup());

  it("recalcula o mês quando nunca foi calculado (caso de produção: painel vazio com venda no Cockpit)", async () => {
    state.calculatedAt = null;
    renderPanel();
    await waitFor(() => expect(state.command).toHaveBeenCalledTimes(1));
    expect(state.command).toHaveBeenCalledWith("eva_bi_product_monthly_refresh", {
      p_month: "2026-10-01",
    });
  });

  it("recalcula quando o cálculo tem mais de 5 minutos", async () => {
    state.calculatedAt = new Date(Date.now() - 10 * 60_000).toISOString();
    renderPanel();
    await waitFor(() => expect(state.command).toHaveBeenCalledTimes(1));
  });

  it("não recalcula de novo quando o cálculo é recente", async () => {
    state.calculatedAt = new Date(Date.now() - 60_000).toISOString();
    renderPanel();
    await new Promise((resolve) => setTimeout(resolve, 50));
    expect(state.command).not.toHaveBeenCalled();
  });
});
