import { cleanup, render, screen } from "@testing-library/react";
import { MemoryRouter, Route, Routes, useLocation } from "react-router-dom";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { ProtectedRoute } from "@/components/ProtectedRoute";

const useAuthMock = vi.fn();
const useUserRoleMock = vi.fn();
const useAvailableEmpresasMock = vi.fn();
const authStoreState = { hasBootstrapped: true };

vi.mock("@/hooks/useAuth", () => ({
  useAuth: () => useAuthMock(),
}));

vi.mock("@/hooks/useUserRole", () => ({
  useUserRole: () => useUserRoleMock(),
}));

vi.mock("@/hooks/useAvailableEmpresas", () => ({
  useAvailableEmpresas: () => useAvailableEmpresasMock(),
}));

vi.mock("@/stores/authStore", () => ({
  useAuthStore: (selector: (state: typeof authStoreState) => unknown) => selector(authStoreState),
}));

vi.mock("@/components/eva", () => ({
  ErrorState: ({ title }: { title: string }) => <div>{title}</div>,
  evaBrandAssets: { accessBlocked: "access-blocked" },
}));

describe("ProtectedRoute", () => {
  afterEach(cleanup);

  beforeEach(() => {
    useAuthMock.mockReset();
    useUserRoleMock.mockReset();
    useAvailableEmpresasMock.mockReset();
    useAvailableEmpresasMock.mockReturnValue({
      empresas: [{ id: "empresa-1", name: "Operação 1", slug: "operacao-1", role: "member" }],
      loading: false,
    });
    authStoreState.hasBootstrapped = true;
  });

  function LoginRoute() {
    const location = useLocation();
    return <div>login:{location.search}</div>;
  }

  function renderRoute(path = "/inbox") {
    return render(
      <MemoryRouter initialEntries={[path]}>
        <Routes>
          <Route
            path="*"
            element={
              <ProtectedRoute>
                <div>conteudo-protegido</div>
              </ProtectedRoute>
            }
          />
          <Route path="/crm/meu-dia" element={<div>inicio-vendedora</div>} />
          <Route path="/supervisao" element={<div>inicio-supervisao</div>} />
          <Route path="/login" element={<LoginRoute />} />
        </Routes>
      </MemoryRouter>,
    );
  }

  it("redirects anonymous users to login with the requested route preserved", () => {
    useAuthMock.mockReturnValue({
      user: null,
      loading: false,
      signOut: vi.fn(),
    });
    useUserRoleMock.mockReturnValue({
      role: null,
      roles: [],
      active: false,
      loading: false,
    });

    renderRoute("/crm?tab=leads#pipeline");

    expect(screen.getByText("login:?next=%2Fcrm%3Ftab%3Dleads%23pipeline")).toBeInTheDocument();
    expect(screen.queryByText("conteudo-protegido")).not.toBeInTheDocument();
  });

  describe("bootstrap da sessão (reload pós-deploy)", () => {
    const anonymous = { user: null, loading: false, signOut: vi.fn() };
    const noRole = { role: null, roles: [], active: false, loading: false };

    it("token vencido com refresh lento: segue no loading, sem redirecionar ao login", () => {
      authStoreState.hasBootstrapped = false;
      useAuthMock.mockReturnValue({ ...anonymous, loading: true });
      useUserRoleMock.mockReturnValue(noRole);

      const { container } = renderRoute("/crm");

      expect(container.querySelector(".animate-spin")).not.toBeNull();
      expect(screen.queryByText(/^login:/)).not.toBeInTheDocument();
      expect(screen.queryByText("conteudo-protegido")).not.toBeInTheDocument();
    });

    it("bootstrap não concluído, sem usuário e sem loading do hook: não vai ao login", () => {
      authStoreState.hasBootstrapped = false;
      useAuthMock.mockReturnValue(anonymous);
      useUserRoleMock.mockReturnValue(noRole);

      renderRoute("/crm");

      expect(screen.queryByText(/^login:/)).not.toBeInTheDocument();
    });

    it("refresh falho (bootstrap concluído sem sessão): redireciona ao login", () => {
      useAuthMock.mockReturnValue(anonymous);
      useUserRoleMock.mockReturnValue(noRole);

      renderRoute("/crm");

      expect(screen.getByText("login:?next=%2Fcrm")).toBeInTheDocument();
    });

    it("sem token (bootstrap concluído, sem usuário): redireciona na hora", () => {
      useAuthMock.mockReturnValue(anonymous);
      useUserRoleMock.mockReturnValue(noRole);

      renderRoute("/crm");

      expect(screen.getByText("login:?next=%2Fcrm")).toBeInTheDocument();
    });

    it("token válido: renderiza o conteúdo", () => {
      useAuthMock.mockReturnValue({ user: { id: "user-1" }, loading: false, signOut: vi.fn() });
      useUserRoleMock.mockReturnValue({
        role: "admin",
        roles: ["admin"],
        active: true,
        loading: false,
      });

      renderRoute("/inbox");

      expect(screen.getByText("conteudo-protegido")).toBeInTheDocument();
    });
  });

  it("waits for role/profile resolution before rendering protected content", () => {
    useAuthMock.mockReturnValue({
      user: { id: "user-1" },
      loading: false,
      signOut: vi.fn(),
    });
    useUserRoleMock.mockReturnValue({
      role: null,
      active: false,
      loading: true,
    });

    const { container } = renderRoute("/admin/users");

    expect(screen.queryByText("conteudo-protegido")).not.toBeInTheDocument();
    expect(container.querySelector(".animate-spin")).not.toBeNull();
  });

  it("keeps the route blocked when authorization resolves inactive", () => {
    useAuthMock.mockReturnValue({
      user: { id: "user-1" },
      loading: false,
      signOut: vi.fn(),
    });
    useUserRoleMock.mockReturnValue({
      role: null,
      active: false,
      loading: false,
    });

    renderRoute();

    expect(screen.getByText("Acesso desativado")).toBeInTheDocument();
    expect(screen.queryByText("conteudo-protegido")).not.toBeInTheDocument();
  });

  it.each([
    "/crm/aquisicao",
    "/crm/lead-vault",
    "/crm/parceiros",
    "/crm/configuracoes",
    "/campaigns",
  ])("keeps growth and administration routes unavailable to a seller (%s)", (path) => {
    useAuthMock.mockReturnValue({ user: { id: "user-1" }, loading: false, signOut: vi.fn() });
    useUserRoleMock.mockReturnValue({
      role: "seller",
      roles: ["seller"],
      active: true,
      loading: false,
    });

    renderRoute(path);

    expect(screen.getByText("inicio-vendedora")).toBeInTheDocument();
  });

  function asSupervisor(roles: string[] = ["supervisor"]) {
    useAuthMock.mockReturnValue({ user: { id: "user-1" }, loading: false, signOut: vi.fn() });
    useUserRoleMock.mockReturnValue({ role: "supervisor", roles, active: true, loading: false });
  }

  it.each([
    "/crm",
    "/campaigns",
    "/reports",
    "/financeiro",
    "/financeiro/gestao",
    "/gestao/equipe",
    "/gestao/academy",
  ])("GES-07: devolve o supervisor para a superfície dele em tela da empresa (%s)", (path) => {
    asSupervisor();

    renderRoute(path);

    expect(screen.getByText("inicio-supervisao")).toBeInTheDocument();
    expect(screen.queryByText("conteudo-protegido")).not.toBeInTheDocument();
  });

  it.each(["/supervisao/equipe", "/supervisao/clientes", "/selecionar-operacao", "/academy"])(
    "GES-07: mantém as rotas do supervisor (%s)",
    (path) => {
      asSupervisor();

      renderRoute(path);

      expect(screen.getByText("conteudo-protegido")).toBeInTheDocument();
    },
  );

  it("GES-07: supervisor que também é vendedor abre as superfícies de vendedora", () => {
    asSupervisor(["supervisor", "seller"]);

    renderRoute("/crm/clientes");

    expect(screen.getByText("conteudo-protegido")).toBeInTheDocument();
  });
});
