import { cleanup, render, screen, within } from "@testing-library/react";
import { MemoryRouter } from "react-router-dom";
import { afterEach, describe, expect, it, vi } from "vitest";
import {
  SUPERVISOR_WORKSPACE_NAVIGATION,
  SupervisorWorkspaceShell,
} from "@/components/eva/SupervisorWorkspaceShell";
import { getEvaRoleSurface } from "@/lib/eva/role-surface-registry";

const { useEvaV11Runtime } = vi.hoisted(() => ({ useEvaV11Runtime: vi.fn() }));
vi.mock("@/hooks/useEvaV11Runtime", () => ({ useEvaV11Runtime }));

const runtime = {
  userId: "u",
  empresaId: "e",
  roles: ["supervisor"],
  positionKeys: [],
  capabilities: ["*"],
  businessUnitIds: [],
  primaryBusinessUnitId: null,
  featureFlags: {},
  ownerCLevel: false,
  degraded: false,
};

function abrir(path: string) {
  useEvaV11Runtime.mockReturnValue({ data: runtime, isLoading: false });
  return render(
    <MemoryRouter initialEntries={[path]}>
      <SupervisorWorkspaceShell>
        <div>Conteúdo</div>
      </SupervisorWorkspaceShell>
    </MemoryRouter>,
  );
}

describe("SupervisorWorkspaceShell", () => {
  afterEach(() => cleanup());

  it("cada item aponta para a superfície supervisor.* da mesma rota", () => {
    expect(SUPERVISOR_WORKSPACE_NAVIGATION.map((item) => item.label)).toEqual([
      "Visão geral",
      "Trabalho",
      "Equipe",
      "Clientes",
      "Vendas",
      "Resultados",
      "Academy",
    ]);
    for (const item of SUPERVISOR_WORKSPACE_NAVIGATION) {
      expect(item.surfaceKey).toMatch(/^supervisor\./);
      expect(getEvaRoleSurface(item.surfaceKey as string)?.route).toBe(item.href);
    }
  });

  it("rotula o espaço e marca só o item ativo com aria-current", () => {
    abrir("/supervisao/equipe");
    expect(screen.getAllByRole("navigation", { name: "Espaço da supervisão" })).not.toHaveLength(0);
    const nav = screen.getAllByRole("navigation", { name: "Espaço da supervisão" })[0];
    const ativos = within(nav)
      .getAllByRole("link")
      .filter((link) => link.getAttribute("aria-current") === "page");
    expect(ativos).toHaveLength(1);
    expect(ativos[0]).toHaveTextContent("Equipe");
    expect(screen.getByText("Conteúdo")).toBeInTheDocument();
  });

  it("Visão geral não fica ativa dentro de subrotas", () => {
    abrir("/supervisao/vendas");
    const nav = screen.getAllByRole("navigation", { name: "Espaço da supervisão" })[0];
    expect(within(nav).getByRole("link", { name: "Visão geral" })).not.toHaveAttribute(
      "aria-current",
    );
    expect(within(nav).getByRole("link", { name: "Vendas" })).toHaveAttribute(
      "aria-current",
      "page",
    );
  });
});
