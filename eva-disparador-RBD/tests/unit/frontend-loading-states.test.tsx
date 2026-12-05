import { renderToStaticMarkup } from "react-dom/server";
import { MemoryRouter } from "react-router-dom";
import { describe, expect, it, vi } from "vitest";

const runtimeState = { isLoading: true, data: undefined as unknown };
const roleState = { role: "c_level", roles: ["c_level"], loading: true };

vi.mock("@/hooks/useEvaV11Runtime", () => ({ useEvaV11Runtime: () => runtimeState }));
vi.mock("@/hooks/useUserRole", () => ({ useUserRole: () => roleState }));
vi.mock("@/stores/authStore", () => ({
  useAuthStore: (select: (state: { user: { id: string } }) => unknown) =>
    select({ user: { id: "u1" } }),
}));

import { EmptyDataState, ErrorDataState, LoadingState } from "@/components/eva/ds/States";
import { FinanceWorkspaceRouteGuard } from "@/components/eva/FinanceWorkspaceRouteGuard";
import { SellerContextRouteGuard } from "@/components/eva/SellerContextRouteGuard";
import {
  V11ReadModelEmpty,
  V11ReadModelError,
  V11ReadModelLoading,
} from "@/components/eva/V11ReadModelState";

const render = (node: React.ReactNode) => renderToStaticMarkup(<MemoryRouter>{node}</MemoryRouter>);

describe("estados de leitura v11 = design system", () => {
  it("geram o mesmo HTML que os componentes do design system", () => {
    expect(render(<V11ReadModelLoading />)).toBe(render(<LoadingState />));
    expect(render(<V11ReadModelError message="Falha na leitura." />)).toBe(
      render(<ErrorDataState message="Falha na leitura." />),
    );
    expect(render(<V11ReadModelError message="Failed to fetch" />)).toBe(
      render(<ErrorDataState message="Failed to fetch" />),
    );
    expect(render(<V11ReadModelEmpty description="Nada." />)).toBe(
      render(<EmptyDataState title="Sem dados para o período" description="Nada." />),
    );
  });
});

describe("guardas de rota não deixam a tela em branco enquanto carregam", () => {
  it("guarda do financeiro mostra o carregando", () => {
    const html = render(
      <FinanceWorkspaceRouteGuard routeKey="finance.management">
        <p>conteudo</p>
      </FinanceWorkspaceRouteGuard>,
    );
    expect(html).toContain('role="status"');
    expect(html).not.toContain("conteudo");
  });

  it("guarda do vendedor mostra o carregando", () => {
    const html = render(
      <SellerContextRouteGuard>
        <p>conteudo</p>
      </SellerContextRouteGuard>,
    );
    expect(html).toContain('role="status"');
    expect(html).not.toContain("conteudo");
  });
});
