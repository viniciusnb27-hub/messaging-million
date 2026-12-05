// @vitest-environment jsdom
import { act } from "react";
import { createRoot, type Root } from "react-dom/client";
import { MemoryRouter, Route, Routes, useLocation } from "react-router-dom";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

vi.mock("../src/config/TenantRuntime", () => ({
  useTenantRuntime: () => ({
    tenant: { slug: "celomar-patrimonio" },
    modules: ["vehicle_sales", "vehicle_rentals"],
    loading: false,
    hasModule: () => true,
  }),
}));

const { VehicleInventoryPage, summarizeInventory } =
  await import("../src/pages/VehicleInventoryPage");
const { MockInventoryRepository, mapInventoryRow, validatePhotoFile } =
  await import("../src/components/vehicles/inventory-data");

(globalThis as { IS_REACT_ACT_ENVIRONMENT?: boolean }).IS_REACT_ACT_ENVIRONMENT = true;

const today = () => "2026-10-17";

async function waitFor(assertion: () => void, timeout = 3000) {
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

function changeSelect(select: HTMLSelectElement, value: string) {
  // eslint-disable-next-line @typescript-eslint/unbound-method
  const setter = Object.getOwnPropertyDescriptor(HTMLSelectElement.prototype, "value")?.set;
  setter?.call(select, value);
  select.dispatchEvent(new Event("change", { bubbles: true }));
}

function typeInto(input: HTMLInputElement, value: string) {
  // eslint-disable-next-line @typescript-eslint/unbound-method
  const setter = Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, "value")?.set;
  setter?.call(input, value);
  input.dispatchEvent(new Event("input", { bubbles: true }));
}

function buttonByText(container: ParentNode, text: string): HTMLButtonElement {
  const button = Array.from(container.querySelectorAll("button")).find((item) =>
    item.textContent?.includes(text),
  );
  if (!button) throw new Error(`Botão "${text}" não encontrado`);
  return button;
}

function LocationProbe() {
  const location = useLocation();
  return <output data-testid="location">{`${location.pathname}${location.search}`}</output>;
}

describe("MockInventoryRepository", () => {
  it("reserva só veículo disponível e libera só reserva manual", async () => {
    const repository = new MockInventoryRepository(today);
    const vehicles = await repository.list();
    const available = vehicles.find((vehicle) => vehicle.inventoryStatus === "DISPONIVEL");
    const rented = vehicles.find((vehicle) => vehicle.inventoryStatus === "ALUGADO");
    if (!available || !rented) throw new Error("dados de demonstração incompletos");

    await expect(
      repository.reserve("t", rented.id, {
        counterpartyId: "counterparty-1",
        reservedUntil: "2026-10-20",
      }),
    ).rejects.toThrow("Só veículo disponível");
    await expect(repository.release("t", available.id)).rejects.toThrow("reserva manual");

    await repository.reserve("t", available.id, {
      counterpartyId: "counterparty-2",
      reservedUntil: "2026-10-20",
    });
    let current = (await repository.list()).find((vehicle) => vehicle.id === available.id);
    expect(current?.inventoryStatus).toBe("RESERVADO");
    expect(current?.assetStatus).toBe("RESERVED");
    expect(current?.reservedCustomer).toBe("Mariana Costa");

    await repository.release("t", available.id);
    current = (await repository.list()).find((vehicle) => vehicle.id === available.id);
    expect(current?.inventoryStatus).toBe("DISPONIVEL");
    expect(current?.reservedCustomer).toBeNull();
  });

  it("atualiza preço e recalcula a margem", async () => {
    const repository = new MockInventoryRepository(today);
    const [first] = await repository.list();
    if (!first) throw new Error("sem veículos");
    await repository.updatePrice("t", first.id, {
      listedPriceCents: 10_000_000n,
      minimumPriceCents: 9_000_000n,
      purchasePriceCents: 8_000_000n,
      stockEntryDate: first.stockEntryDate,
    });
    const updated = (await repository.list()).find((vehicle) => vehicle.id === first.id);
    expect(updated?.estimatedMarginCents).toBe(
      10_000_000n - 8_000_000n - (updated?.preparationCostCents ?? 0n),
    );
    await expect(
      repository.updatePrice("t", first.id, {
        listedPriceCents: 100n,
        minimumPriceCents: 200n,
        purchasePriceCents: null,
        stockEntryDate: first.stockEntryDate,
      }),
    ).rejects.toThrow("preço mínimo");
  });

  it("recusa alterar preço de veículo vendido", async () => {
    const repository = new MockInventoryRepository(today);
    const sold = (await repository.list()).find((vehicle) => vehicle.inventoryStatus === "VENDIDO");
    if (!sold) throw new Error("sem vendido");
    await expect(
      repository.updatePrice("t", sold.id, {
        listedPriceCents: 100n,
        minimumPriceCents: null,
        purchasePriceCents: null,
        stockEntryDate: sold.stockEntryDate,
      }),
    ).rejects.toThrow("vendido");
  });

  it("valida tipo e tamanho da foto", () => {
    expect(validatePhotoFile({ type: "image/jpeg", size: 1000 })).toBeNull();
    expect(validatePhotoFile({ type: "image/gif", size: 1000 })).toMatch("JPG");
    expect(validatePhotoFile({ type: "image/png", size: 11 * 1024 * 1024 })).toMatch("10 MB");
  });
});

describe("mapInventoryRow", () => {
  it("converte a linha da view sem perder centavos", () => {
    const vehicle = mapInventoryRow({
      asset_id: "a1",
      code: "VEI-1",
      name: "Onix",
      asset_status: "RESERVED",
      inventory_status: "RESERVADO",
      make: "Chevrolet",
      model: "Onix",
      model_year: 2022,
      manufacture_year: 2021,
      mileage: 1000,
      purchase_price_cents: 6150000,
      listed_price_cents: "7490000",
      minimum_price_cents: null,
      preparation_cost_cents: 185000,
      total_cost_cents: 6335000,
      estimated_margin_cents: 1155000,
      estimated_margin_basis_points: 1542,
      stock_entry_date: "2026-10-05",
      days_in_stock: 12,
      reservation_source: "MANUAL",
      reserved_until: "2026-10-20",
      reservation_expired: false,
      photo_count: 2,
    });
    expect(vehicle.inventoryStatus).toBe("RESERVADO");
    expect(vehicle.listedPriceCents).toBe(7_490_000n);
    expect(vehicle.minimumPriceCents).toBeNull();
    expect(vehicle.estimatedMarginBasisPoints).toBe(1542);
    expect(vehicle.reservationSource).toBe("MANUAL");
  });
});

describe("VehicleInventoryPage", () => {
  let container: HTMLDivElement;
  let root: Root;

  beforeEach(() => {
    container = document.createElement("div");
    document.body.append(container);
    root = createRoot(container);
  });

  afterEach(async () => {
    await act(async () => root.unmount());
    container.remove();
  });

  async function renderPage(path = "/estoque") {
    const client = new QueryClient({ defaultOptions: { queries: { retry: false } } });
    await act(async () => {
      root.render(
        <QueryClientProvider client={client}>
          <MemoryRouter initialEntries={[path]}>
            <Routes>
              <Route path="/estoque" element={<VehicleInventoryPage />} />
              <Route path="/operacoes/nova" element={<LocationProbe />} />
            </Routes>
          </MemoryRouter>
        </QueryClientProvider>,
      );
    });
    await waitFor(() =>
      expect(container.querySelectorAll(".vehicle-card").length).toBeGreaterThan(0),
    );
  }

  it("mostra a grade com fotos, resumo e filtros", async () => {
    await renderPage();
    expect(container.querySelectorAll(".vehicle-card")).toHaveLength(8);
    expect(container.querySelector(".vehicle-card img")).not.toBeNull();
    expect(container.textContent).toContain("Modo demonstração");
    expect(container.querySelector('[aria-label="Resumo do estoque"]')?.textContent).toContain(
      "Disponíveis",
    );

    const [statusSelect] = Array.from(
      container.querySelectorAll<HTMLSelectElement>(".inventory-filter select"),
    );
    if (!statusSelect) throw new Error("sem filtro de status");
    await act(async () => changeSelect(statusSelect, "RESERVADO"));
    expect(container.querySelectorAll(".vehicle-card")).toHaveLength(1);

    await act(async () => buttonByText(container, "Limpar").click());
    const search = container.querySelector<HTMLInputElement>('input[type="search"]');
    if (!search) throw new Error("sem busca");
    await act(async () => typeInto(search, "corolla"));
    expect(container.querySelectorAll(".vehicle-card")).toHaveLength(1);
    expect(container.textContent).toContain("Toyota Corolla");
  });

  it("abre o detalhe e leva para a venda com o veículo pré-selecionado", async () => {
    await renderPage("/estoque?veiculo=demo-vehicle-01");
    await waitFor(() => expect(container.querySelector('[role="dialog"]')).not.toBeNull());
    const dialog = container.querySelector('[role="dialog"]') as HTMLElement;
    expect(dialog.textContent).toContain("Chevrolet Onix 2022");
    expect(dialog.textContent).toContain("Margem estimada");
    await waitFor(() =>
      expect(dialog.querySelectorAll(".vehicle-gallery-thumbs button").length).toBe(3),
    );

    const sell = Array.from(dialog.querySelectorAll("a")).find((link) =>
      link.textContent?.includes("Vender"),
    );
    expect(sell?.getAttribute("href")).toBe(
      "/operacoes/nova?tipo=vehicle-sale&assetId=demo-vehicle-01",
    );
    await act(async () => sell?.click());
    expect(container.querySelector('[data-testid="location"]')?.textContent).toBe(
      "/operacoes/nova?tipo=vehicle-sale&assetId=demo-vehicle-01",
    );
  });

  it("reservado não pode ser vendido nem reservado de novo, e mostra o cliente", async () => {
    await renderPage("/estoque?veiculo=demo-vehicle-03");
    await waitFor(() => expect(container.querySelector('[role="dialog"]')).not.toBeNull());
    const dialog = container.querySelector('[role="dialog"]') as HTMLElement;
    expect(dialog.textContent).toContain("Reservado para Carlos Almeida");
    expect(buttonByText(dialog, "Vender").disabled).toBe(true);
    expect(buttonByText(dialog, "Liberar reserva").disabled).toBe(false);

    await act(async () => buttonByText(dialog, "Liberar reserva").click());
    expect(dialog.querySelector('[role="alertdialog"]')).not.toBeNull();
  });

  it("vendido não aceita editar preço nem reservar", async () => {
    await renderPage("/estoque?veiculo=demo-vehicle-08");
    await waitFor(() => expect(container.querySelector('[role="dialog"]')).not.toBeNull());
    const dialog = container.querySelector('[role="dialog"]') as HTMLElement;
    expect(buttonByText(dialog, "Editar preço").disabled).toBe(true);
    expect(buttonByText(dialog, "Reservar").disabled).toBe(true);
    expect(buttonByText(dialog, "Vender").disabled).toBe(true);
  });
});

describe("summarizeInventory", () => {
  it("considera só disponíveis e reservados", async () => {
    const vehicles = await new MockInventoryRepository(today).list();
    const summary = summarizeInventory(vehicles);
    expect(summary.available).toBe(
      vehicles.filter((v) => v.inventoryStatus === "DISPONIVEL").length,
    );
    expect(summary.reserved).toBe(1);
    expect(summary.listedValueCents > 0n).toBe(true);
  });
});
