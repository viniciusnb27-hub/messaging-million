import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { MemoryRouter } from "react-router-dom";
import { afterEach, describe, expect, it, vi } from "vitest";
import AcademyNativeV11Page from "@/pages/v11/AcademyNativeV11Page";
import { YattaAcademyEntryCard } from "@/components/eva/YattaAcademyPanel";
import { ACADEMY_MODULO_FLAG, YATTA_ACADEMY_SSO_ACTION } from "@/lib/eva/yatta-academy";

const mocks = vi.hoisted(() => ({
  rpc: vi.fn(),
  invoke: vi.fn(),
  flags: {} as Record<string, boolean>,
}));
vi.mock("@/integrations/supabase/client", () => ({
  supabase: { rpc: mocks.rpc, functions: { invoke: mocks.invoke } },
}));
vi.mock("@/hooks/useEvaV11Runtime", () => ({
  useEvaV11Runtime: () => ({
    data: {
      userId: "u1",
      empresaId: "e1",
      roles: ["seller"],
      positionKeys: [],
      capabilities: [],
      businessUnitIds: [],
      primaryBusinessUnitId: null,
      featureFlags: mocks.flags,
    },
  }),
}));
vi.mock("@/lib/eva/academy", () => ({
  useEvaAcademy: () => ({
    query: {
      data: {
        courses: [{ id: "c1", title: "Curso nativo X", description: "" }],
        modules: [],
        enrollments: [],
        certifications: [],
        progress: [],
      },
      isLoading: false,
      error: null,
    },
    enroll: {},
    completeLesson: {},
    certify: {},
  }),
}));

function renderPage() {
  const client = new QueryClient({ defaultOptions: { queries: { retry: false } } });
  return render(
    <QueryClientProvider client={client}>
      <MemoryRouter>
        <AcademyNativeV11Page />
      </MemoryRouter>
    </QueryClientProvider>,
  );
}

afterEach(() => {
  cleanup();
  mocks.rpc.mockReset();
  mocks.invoke.mockReset();
  mocks.flags = {};
  document.body.innerHTML = "";
});

describe("Academy módulo (flag eva.academy_modulo)", () => {
  it("flag desligada: mantém os cursos nativos e sem cartão de entrada", () => {
    mocks.rpc.mockResolvedValue({ data: [], error: null });
    renderPage();
    expect(screen.getByText("Curso nativo X")).toBeTruthy();
    expect(screen.queryByRole("button", { name: /Entrar no Academy/ })).toBeNull();
  });

  it("flag ligada: mostra o cartão e esconde os cursos nativos", () => {
    mocks.flags = { [ACADEMY_MODULO_FLAG]: true };
    mocks.rpc.mockResolvedValue({ data: [], error: null });
    renderPage();
    expect(screen.getByRole("button", { name: /Entrar no Academy/ })).toBeTruthy();
    expect(screen.queryByText("Curso nativo X")).toBeNull();
  });

  it("cartão: erro da Edge mostra mensagem em pt-BR", async () => {
    mocks.invoke.mockResolvedValue({ data: null, error: new Error("academy_sso_disabled") });
    render(<YattaAcademyEntryCard empresaId="e1" viewerIsSeller />);
    fireEvent.click(screen.getByRole("button", { name: /Entrar no Academy/ }));
    await waitFor(() =>
      expect(screen.getByRole("alert").textContent).toContain("ainda não está liberado"),
    );
  });

  it("cartão: envia o assertion por POST no corpo, sem empresa", async () => {
    mocks.invoke.mockResolvedValue({
      data: { action: YATTA_ACADEMY_SSO_ACTION, assertion: "tok" },
      error: null,
    });
    const submit = vi.spyOn(HTMLFormElement.prototype, "submit").mockImplementation(() => {});
    render(<YattaAcademyEntryCard />);
    fireEvent.click(screen.getByRole("button", { name: /Entrar no Academy/ }));
    await waitFor(() => expect(submit).toHaveBeenCalled());
    expect(mocks.invoke).toHaveBeenCalledWith("academy-sso-handoff", { body: {} });
    expect((document.querySelector("input[name=assertion]") as HTMLInputElement).value).toBe("tok");
    submit.mockRestore();
  });
});
