// @vitest-environment jsdom
import { act } from "react";
import { createRoot, type Root } from "react-dom/client";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

// Modo demonstração (VITE_USE_MOCKS padrão): repositório em memória, sem rede.
vi.mock("../src/config/TenantRuntime", () => ({
  useTenantRuntime: () => ({
    tenant: { slug: "escritorio-demo", product: { commercialProductCode: "YATTA_FLOW" } },
    modules: ["juridico.clientes", "juridico.honorarios"],
    loading: false,
    hasModule: (module: string) => module.startsWith("juridico."),
  }),
}));

const { JuridicoClientesPage } = await import("../src/pages/juridico/JuridicoClientesPage");
const { JuridicoHonorariosPage } = await import("../src/pages/juridico/JuridicoHonorariosPage");
const { resetDemoJuridicoStore } = await import("../src/pages/juridico/juridico-data");

(globalThis as { IS_REACT_ACT_ENVIRONMENT?: boolean }).IS_REACT_ACT_ENVIRONMENT = true;

function setValue(element: HTMLInputElement | HTMLSelectElement, value: string) {
  const prototype =
    element instanceof HTMLSelectElement ? HTMLSelectElement.prototype : HTMLInputElement.prototype;
  Object.getOwnPropertyDescriptor(prototype, "value")?.set?.call(element, value);
  element.dispatchEvent(
    new Event(element instanceof HTMLSelectElement ? "change" : "input", { bubbles: true }),
  );
}

async function settle() {
  for (let round = 0; round < 5; round += 1) {
    await act(async () => {
      await new Promise((resolve) => setTimeout(resolve, 0));
    });
  }
}

describe("telas do jurídico", () => {
  let container: HTMLDivElement;
  let root: Root;

  beforeEach(() => {
    resetDemoJuridicoStore();
    container = document.createElement("div");
    document.body.appendChild(container);
    root = createRoot(container);
  });

  afterEach(() => {
    act(() => root.unmount());
    container.remove();
  });

  async function render(page: "clientes" | "honorarios") {
    const client = new QueryClient({ defaultOptions: { queries: { retry: false } } });
    act(() => {
      root.render(
        <QueryClientProvider client={client}>
          {page === "clientes" ? <JuridicoClientesPage /> : <JuridicoHonorariosPage />}
        </QueryClientProvider>,
      );
    });
    await settle();
  }

  function field<T extends HTMLElement>(name: string): T {
    const element = container.querySelector<T>(`[name="${name}"]`);
    if (!element) throw new Error(`campo ${name} não encontrado`);
    return element;
  }

  function button(label: RegExp): HTMLButtonElement {
    const found = Array.from(container.querySelectorAll("button")).find((item) =>
      label.test(item.textContent ?? ""),
    );
    if (!found) throw new Error(`botão ${String(label)} não encontrado`);
    return found;
  }

  it("clientes: lista só o final do documento e abre os casos do cliente", async () => {
    await render("clientes");
    expect(container.textContent).toContain("Comercial Exemplo Ltda");
    expect(container.textContent).toContain("final 0190");
    act(() => button(/Comercial Exemplo Ltda/).click());
    expect(container.textContent).toContain("Casos de Comercial Exemplo Ltda");
    expect(container.textContent).toContain("CASO-000001");
    expect(container.textContent).toContain("Cível");
  });

  it("clientes: recusa CPF inválido e cadastra cliente válido", async () => {
    await render("clientes");
    setValue(field("displayName"), "Maria Exemplo");
    setValue(field("identifier"), "111.111.111-11");
    setValue(field("billingEmail"), "maria@example.test");
    act(() => button(/Cadastrar cliente/).click());
    expect(container.querySelector('[role="alert"]')?.textContent).toBe("CPF inválido.");

    setValue(field("identifier"), "529.982.247-25");
    act(() => button(/Cadastrar cliente/).click());
    await settle();
    expect(container.textContent).toContain("Maria Exemplo");
    expect(container.textContent).toContain("final 4725");
  });

  it("honorários: parcelado gera parcelas uma vez, com situação de pagamento", async () => {
    await render("honorarios");
    expect(container.textContent).toContain("Nenhum contrato de honorários");

    setValue(field("matterId"), "demo-caso-1");
    setValue(field("feeType"), "INSTALLMENTS");
    await settle();
    setValue(field("total"), "1.000,01");
    setValue(field("installmentCount"), "3");
    setValue(field("firstDueDate"), "2026-12-10");
    await settle();
    expect(container.querySelector('[data-testid="fee-preview"]')?.textContent).toMatch(
      /3 parcelas: primeira de R\$\s?333,35, demais de R\$\s?333,33/,
    );
    act(() => button(/Criar contrato/).click());
    await settle();
    expect(container.textContent).toContain("HON-000001");

    act(() => button(/HON-000001/).click());
    act(() => button(/Gerar parcelas/).click());
    await settle();
    const rows = container.querySelectorAll("tbody tr");
    // 1 contrato na lista + 3 parcelas no detalhe.
    expect(rows.length).toBe(4);
    expect(container.textContent).toContain("Em aberto");
    expect(container.textContent).toContain("10/12/2026");
    expect(container.textContent).not.toMatch(/Gerar parcelas/);
  });

  it("honorários: êxito só vira cobrança depois do valor-base", async () => {
    await render("honorarios");
    setValue(field("matterId"), "demo-caso-1");
    setValue(field("feeType"), "SUCCESS");
    await settle();
    setValue(field("successPercent"), "20");
    act(() => button(/Criar contrato/).click());
    await settle();
    expect(container.textContent).toContain("20%");

    act(() => button(/HON-000001/).click());
    expect(container.textContent).toContain("Informar valor-base");
    expect(container.textContent).not.toContain("Em aberto");

    setValue(field("successBase"), "12.345,67");
    setValue(field("successDueDate"), "2027-03-01");
    await settle();
    expect(container.querySelector('[data-testid="success-preview"]')?.textContent).toMatch(
      /R\$\s?2\.469,13/,
    );
    act(() => button(/Informar valor-base/).click());
    await settle();
    expect(container.textContent).toContain("Êxito");
    expect(container.textContent).toContain("Em aberto");
    expect(container.textContent).toContain("01/03/2027");
  });
});
