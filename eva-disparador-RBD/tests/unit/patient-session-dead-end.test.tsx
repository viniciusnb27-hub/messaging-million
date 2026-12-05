import { cleanup, render, screen } from "@testing-library/react";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { afterEach, describe, expect, it, vi } from "vitest";
import { PatientAuthProvider, usePatientAuth } from "@/hooks/usePatientAuth";

vi.mock("@/hooks/useAuth", () => ({ useAuth: () => ({ user: null }) }));

function AuthProbe() {
  const auth = usePatientAuth();
  return <output data-testid="session-state">{auth.session.state}</output>;
}

function renderWithSessionResponse(status: number, body: unknown) {
  vi.stubGlobal(
    "fetch",
    vi.fn(async () => Response.json(body, { status })),
  );
  render(
    <QueryClientProvider client={new QueryClient()}>
      <PatientAuthProvider legacy={<p>Legacy</p>}>
        <AuthProbe />
      </PatientAuthProvider>
    </QueryClientProvider>,
  );
}

afterEach(() => {
  cleanup();
  vi.unstubAllGlobals();
  vi.restoreAllMocks();
});

describe("patient session probe failures", () => {
  it("falls back to login when the device session is definitively rejected", async () => {
    renderWithSessionResponse(401, { error: "authentication_required" });
    expect(await screen.findByTestId("session-state")).toHaveTextContent("anonymous");
    expect(screen.queryByText("Não foi possível conferir seu acesso.")).not.toBeInTheDocument();
  });

  it("keeps the retry screen for transient failures", async () => {
    renderWithSessionResponse(503, { error: "patient_auth_unavailable" });
    expect(await screen.findByText("Não foi possível conferir seu acesso.")).toBeInTheDocument();
    expect(screen.getByRole("button", { name: "Tentar novamente" })).toBeInTheDocument();
  });
});
