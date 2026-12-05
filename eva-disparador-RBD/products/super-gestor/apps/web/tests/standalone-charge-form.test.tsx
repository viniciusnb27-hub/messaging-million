// @vitest-environment jsdom
import { act } from "react";
import { createRoot, type Root } from "react-dom/client";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

const runtime = vi.hoisted(() => ({ vehicles: false }));

vi.mock("../src/config/TenantRuntime", () => ({
  useTenantRuntime: () => ({
    tenant: { slug: "luto-cruzeiro", product: { commercialProductCode: "CRUZEIRO_LIFE" } },
    modules: ["receivable_schedules", "property_leases"],
    loading: false,
    hasModule: (module: string) =>
      runtime.vehicles || (module !== "vehicle_sales" && module !== "vehicle_rentals"),
  }),
}));

const { StandaloneChargeForm } =
  await import("../src/components/receivable-ops/StandaloneChargeForm");

(globalThis as { IS_REACT_ACT_ENVIRONMENT?: boolean }).IS_REACT_ACT_ENVIRONMENT = true;

describe("StandaloneChargeForm conforme os módulos", () => {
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

  function render() {
    const client = new QueryClient({ defaultOptions: { queries: { retry: false } } });
    act(() => {
      root.render(
        <QueryClientProvider client={client}>
          <StandaloneChargeForm />
        </QueryClientProvider>,
      );
    });
  }

  function categories() {
    return Array.from(
      container.querySelectorAll<HTMLOptionElement>('select[name="category"] option'),
    ).map((option) => option.textContent);
  }

  it("sem veículos não mostra campo de veículo nem tipos de veículo", () => {
    runtime.vehicles = false;
    render();
    expect(container.querySelector('select[name="assetId"]')).toBeNull();
    expect(container.textContent).not.toMatch(/ve[ií]culo|tr[âa]nsito|IPVA|auto de infra/i);
    expect(categories()).not.toContain("Multa de trânsito");
    expect(categories()).not.toContain("Taxa de transferência");
    expect(categories()).toContain("Documentação");
    expect(container.querySelector<HTMLSelectElement>('select[name="category"]')?.value).toBe(
      "OTHER",
    );
  });

  it("com veículos mostra o campo de veículo e a multa de trânsito", () => {
    runtime.vehicles = true;
    render();
    expect(container.querySelector('select[name="assetId"]')).not.toBeNull();
    expect(container.textContent).toContain("Veículo (opcional)");
    expect(categories()).toContain("Multa de trânsito");
    expect(categories()).toContain("Documentação (IPVA, licenciamento)");
  });
});
