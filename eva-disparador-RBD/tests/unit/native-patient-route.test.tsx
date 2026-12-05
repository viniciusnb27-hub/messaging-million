import { cleanup, render, screen } from "@testing-library/react";
import { MemoryRouter } from "react-router-dom";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { ProtectedRoute } from "@/components/ProtectedRoute";
vi.mock("react-router-dom", async (importOriginal) => ({
  ...(await importOriginal<typeof import("react-router-dom")>()),
  Navigate: ({ to }: { to: string }) => <p>Redirect {to}</p>,
}));
const state = vi.hoisted(() => ({
  active: true,
  user: { id: "patient" } as { id: string } | null,
}));
vi.mock("@/hooks/useAuth", () => ({
  useAuth: () => ({ user: state.user, loading: false, signOut: vi.fn() }),
}));
vi.mock("@/hooks/useUserRole", () => ({
  useUserRole: () => ({ role: "client", roles: ["client"], active: state.active, loading: false }),
}));
vi.mock("@/hooks/useAvailableEmpresas", () => ({
  useAvailableEmpresas: () => ({ empresas: [], loading: false }),
}));
vi.mock("@/stores/authStore", () => ({
  useAuthStore: (selector: (s: { hasBootstrapped: boolean }) => boolean) =>
    selector({ hasBootstrapped: true }),
}));
vi.mock("@/lib/empresa-selection", () => ({ ensureSelectedEmpresaId: () => null }));
vi.mock("@/components/eva", () => ({
  evaBrandAssets: { accessBlocked: "" },
  ErrorState: ({ title }: { title: string }) => <p role="alert">{title}</p>,
}));
beforeEach(() => {
  state.active = true;
  state.user = { id: "patient" };
});
afterEach(cleanup);
describe("native patient route", () => {
  const view = (path: string) =>
    render(
      <MemoryRouter initialEntries={[path]}>
        <ProtectedRoute>
          <p>Patient portal</p>
        </ProtectedRoute>
      </MemoryRouter>,
    );
  it("permits only the exact self portal without employee membership", () => {
    view("/cliente/saude");
    expect(screen.getByText("Patient portal")).toBeInTheDocument();
  });
  it.each(["/crm", "/integracoes", "/cliente/saude/admin"])(
    "does not grant another operation: %s",
    (path) => {
      view(path);
      expect(screen.queryByText("Patient portal")).not.toBeInTheDocument();
    },
  );
  it("keeps inactive accounts blocked", () => {
    state.active = false;
    view("/cliente/saude");
    expect(screen.queryByText("Patient portal")).not.toBeInTheDocument();
  });
  it("keeps signed-out visitors outside the portal", () => {
    state.user = null;
    view("/cliente/saude");
    expect(screen.queryByText("Patient portal")).not.toBeInTheDocument();
  });
});
