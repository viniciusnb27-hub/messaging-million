import { cleanup, render, screen } from "@testing-library/react";
import { MemoryRouter } from "react-router-dom";
import { afterEach, describe, expect, it, vi } from "vitest";
import { FinanceWorkspaceShell } from "@/components/eva/FinanceWorkspaceShell";

const { useEvaV11Runtime } = vi.hoisted(() => ({ useEvaV11Runtime: vi.fn() }));

vi.mock("@/hooks/useEvaV11Runtime", () => ({ useEvaV11Runtime }));

const financeRuntime = {
  userId: "user",
  empresaId: "empresa",
  roles: ["c_level"],
  positionKeys: [],
  capabilities: ["finance.management.read", "finance.cash.read", "finance.debt.read"],
  businessUnitIds: [],
  primaryBusinessUnitId: null,
  featureFlags: {
    "eva.finance_management": true,
    "eva.finance_cash": true,
    "eva.finance_debt": true,
    "eva.finance_budget": false,
    "eva.finance_dre": false,
    "eva.finance_centers": false,
    "eva.seller_workspace": false,
  },
};

describe("FinanceWorkspaceShell", () => {
  afterEach(() => cleanup());

  it("shows only routes authorized by the existing finance capability and flag pair", () => {
    useEvaV11Runtime.mockReturnValue({ data: financeRuntime, isLoading: false });

    render(
      <MemoryRouter
        initialEntries={["/financeiro/fluxo-caixa?period=2026-08&dias=30&unidade=principal"]}
      >
        <FinanceWorkspaceShell>
          <div>Conteúdo financeiro</div>
        </FinanceWorkspaceShell>
      </MemoryRouter>,
    );

    expect(screen.getAllByRole("link", { name: "Fluxo de caixa" })).not.toHaveLength(0);
    expect(screen.queryByRole("link", { name: "Dívidas" })).not.toBeInTheDocument();
    expect(screen.queryByRole("link", { name: "Planejamento IA" })).not.toBeInTheDocument();
    expect(screen.getAllByRole("link", { name: "Receber" })).not.toHaveLength(0);
    expect(screen.queryByRole("link", { name: "Orçamento" })).not.toBeInTheDocument();
  });

  it("preserves the shared finance filters in contextual navigation", () => {
    useEvaV11Runtime.mockReturnValue({ data: financeRuntime, isLoading: false });

    render(
      <MemoryRouter
        initialEntries={[
          "/financeiro/fluxo-caixa?period=2026-08&dias=30&unidade=principal&other=discard",
        ]}
      >
        <FinanceWorkspaceShell>
          <div>Conteúdo financeiro</div>
        </FinanceWorkspaceShell>
      </MemoryRouter>,
    );

    for (const link of screen.getAllByRole("link", { name: "Fluxo de caixa" })) {
      expect(link).toHaveAttribute(
        "href",
        "/financeiro/fluxo-caixa?period=2026-08&dias=30&unidade=principal",
      );
    }
  });
});
