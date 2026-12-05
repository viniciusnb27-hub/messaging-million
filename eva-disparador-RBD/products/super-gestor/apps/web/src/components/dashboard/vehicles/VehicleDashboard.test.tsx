// @vitest-environment jsdom
import { act } from "react";
import { createRoot, type Root } from "react-dom/client";
import { MemoryRouter } from "react-router-dom";
import { afterEach, beforeAll, beforeEach, describe, expect, it } from "vitest";
import { VehicleDashboardView } from "./VehicleDashboard";
import { buildMockVehicleDashboard } from "./vehicle-dashboard-mock";

let container: HTMLDivElement;
let root: Root;

beforeAll(() => {
  (globalThis as { IS_REACT_ACT_ENVIRONMENT?: boolean }).IS_REACT_ACT_ENVIRONMENT = true;
});

beforeEach(() => {
  container = document.createElement("div");
  document.body.appendChild(container);
  root = createRoot(container);
});

afterEach(() => {
  act(() => root.unmount());
  container.remove();
});

function render(showSales: boolean, showRentals: boolean) {
  act(() => {
    root.render(
      <MemoryRouter>
        <VehicleDashboardView
          data={buildMockVehicleDashboard("2026-10-17")}
          showSales={showSales}
          showRentals={showRentals}
          demo
        />
      </MemoryRouter>,
    );
  });
}

describe("VehicleDashboardView", () => {
  it("mostra indicadores, faixas, frota e listas com link para o cliente", () => {
    render(true, true);
    const text = container.textContent ?? "";
    for (const label of [
      "Carteira a vencer",
      "Recebido no mês",
      "Inadimplência",
      "Ticket médio",
      "Ocupação da frota",
      "Inadimplência por faixa",
      "Frota de locação",
      "Próximos 7 dias",
      "Maiores atrasos",
      "Mais de 90 dias",
    ]) {
      expect(text).toContain(label);
    }
    expect(container.querySelectorAll(".vehicle-aging-row")).toHaveLength(5);
    const customerLinks = [...container.querySelectorAll<HTMLAnchorElement>(".vehicle-due-who a")];
    expect(customerLinks.length).toBeGreaterThan(0);
    expect(customerLinks.every((link) => link.getAttribute("href")?.startsWith("/clientes"))).toBe(
      true,
    );
  });

  it("esconde vendas quando o tenant só tem locação", () => {
    render(false, true);
    const text = container.textContent ?? "";
    expect(text).not.toContain("Carteira a vencer");
    expect(text).not.toContain("Ticket médio");
    expect(text).toContain("Ocupação da frota");
  });

  it("esconde a frota quando o tenant só tem venda", () => {
    render(true, false);
    const text = container.textContent ?? "";
    expect(text).toContain("Carteira a vencer");
    expect(text).not.toContain("Frota de locação");
    expect(container.querySelector('a[href="/locacoes-veiculos"]')).toBeNull();
  });
});
