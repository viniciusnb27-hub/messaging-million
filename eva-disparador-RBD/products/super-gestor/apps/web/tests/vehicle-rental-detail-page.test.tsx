// @vitest-environment jsdom
import { act } from "react";
import { createRoot, type Root } from "react-dom/client";
import { MemoryRouter, Route, Routes } from "react-router-dom";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

vi.mock("../src/config/TenantRuntime", () => ({
  useTenantRuntime: () => ({
    tenant: { slug: "celomar" },
    modules: ["vehicle_rentals"],
    loading: false,
    hasModule: () => true,
  }),
}));

const { VehicleRentalDetailPage } = await import("../src/pages/VehicleRentalDetailPage");
const { VehicleRentalsPage } = await import("../src/pages/VehicleRentalsPage");

(globalThis as { IS_REACT_ACT_ENVIRONMENT?: boolean }).IS_REACT_ACT_ENVIRONMENT = true;

async function waitFor(assertion: () => void, timeout = 4000) {
  const started = Date.now();
  for (;;) {
    try {
      assertion();
      return;
    } catch (error) {
      if (Date.now() - started > timeout) throw error;
      await act(async () => {
        await new Promise((resolve) => setTimeout(resolve, 25));
      });
    }
  }
}

describe("detalhe da locação semanal (modo demonstração)", () => {
  let container: HTMLDivElement;
  let root: Root;

  beforeEach(() => {
    container = document.createElement("div");
    document.body.appendChild(container);
    root = createRoot(container);
  });

  afterEach(() => {
    act(() => root.unmount());
    container.remove();
  });

  function render(path: string) {
    const client = new QueryClient({ defaultOptions: { queries: { retry: false } } });
    act(() => {
      root.render(
        <QueryClientProvider client={client}>
          <MemoryRouter initialEntries={[path]}>
            <Routes>
              <Route path="/locacoes-veiculos" element={<VehicleRentalsPage />} />
              <Route path="/locacoes-veiculos/:id" element={<VehicleRentalDetailPage />} />
            </Routes>
          </MemoryRouter>
        </QueryClientProvider>,
      );
    });
  }

  it("mostra contrato bloqueado, cobranças, multa e linha do tempo", async () => {
    render("/locacoes-veiculos/rental-vehicle-2");
    await waitFor(() => expect(container.textContent).toContain("Pedro Santos"));
    const text = container.textContent ?? "";
    expect(text).toContain("Bloqueado por atraso");
    expect(text).toContain("Cobranças");
    expect(text).toContain("SP12345678");
    expect(text).toContain("Linha do tempo");
    expect(text).toContain("Vistorias");
    expect(text).toContain("Devolução e acerto");
  });

  it("liga cada linha da listagem ao detalhe", async () => {
    render("/locacoes-veiculos");
    await waitFor(() =>
      expect(
        container.querySelector('a[href="/locacoes-veiculos/rental-vehicle-1"]'),
      ).not.toBeNull(),
    );
  });
});
