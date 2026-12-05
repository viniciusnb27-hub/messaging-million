import { cleanup, render, screen } from "@testing-library/react";
import { MemoryRouter, Route, Routes, useLocation } from "react-router-dom";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { V11ModuleRouteGuard } from "@/components/eva/V11ModuleRouteGuard";

const mocks = vi.hoisted(() => ({
  useEvaV11Runtime: vi.fn(),
}));

vi.mock("@/hooks/useEvaV11Runtime", () => ({ useEvaV11Runtime: mocks.useEvaV11Runtime }));

function DashboardRoute() {
  const location = useLocation();
  return <div>dashboard:{location.pathname}</div>;
}

function renderRoute() {
  return render(
    <MemoryRouter initialEntries={["/gestao"]}>
      <Routes>
        <Route
          path="/gestao"
          element={
            <V11ModuleRouteGuard moduleKey="management.home">
              <div>gestão protegida</div>
            </V11ModuleRouteGuard>
          }
        />
        <Route path="/dashboard" element={<DashboardRoute />} />
      </Routes>
    </MemoryRouter>,
  );
}

const closed = {
  empresaId: "freemobi",
  roles: ["admin"],
  capabilities: ["executive.read"],
  featureFlags: { "eva.executive_management": false },
};
const open = {
  empresaId: "mobimedical",
  roles: ["admin"],
  capabilities: ["executive.read"],
  featureFlags: { "eva.executive_management": true },
};

describe("V11ModuleRouteGuard", () => {
  afterEach(cleanup);

  beforeEach(() => {
    mocks.useEvaV11Runtime.mockReset();
  });

  it("requires both the module capability and feature flag for a direct link", () => {
    mocks.useEvaV11Runtime.mockReturnValue({ isLoading: false, data: closed });

    renderRoute();

    expect(screen.getByText("dashboard:/dashboard")).toBeInTheDocument();
    expect(screen.queryByText("gestão protegida")).not.toBeInTheDocument();
  });

  it("renders the module only after both gates are present", () => {
    mocks.useEvaV11Runtime.mockReturnValue({ isLoading: false, data: open });

    renderRoute();

    expect(screen.getByText("gestão protegida")).toBeInTheDocument();
  });

  it("never offers to switch company: a closed module redirects", () => {
    mocks.useEvaV11Runtime.mockReturnValue({ isLoading: false, data: closed });

    renderRoute();

    expect(screen.getByText("dashboard:/dashboard")).toBeInTheDocument();
    expect(screen.queryByText(/trocar/i)).not.toBeInTheDocument();
  });
});
