// @vitest-environment jsdom
import { act } from "react";
import { createRoot, type Root } from "react-dom/client";
import { MemoryRouter } from "react-router-dom";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

vi.mock("../src/config/TenantRuntime", () => ({
  useTenantRuntime: () => ({
    tenant: { slug: "celomar-patrimonio", product: { commercialProductCode: "EVA_FLOW" } },
    modules: ["receivable_schedules", "vehicle_sales"],
    loading: false,
    hasModule: () => true,
  }),
}));

const { ReceivableOperationsPage } = await import("../src/pages/ReceivableOperationsPage");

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

function buttonByText(container: HTMLElement, text: string): HTMLButtonElement {
  const button = Array.from(container.querySelectorAll("button")).find((item) =>
    item.textContent?.includes(text),
  );
  if (!button) throw new Error(`Botão "${text}" não encontrado`);
  return button;
}

function selectValue(select: HTMLSelectElement, value: string) {
  // eslint-disable-next-line @typescript-eslint/unbound-method
  const setter = Object.getOwnPropertyDescriptor(HTMLSelectElement.prototype, "value")?.set;
  setter?.call(select, value);
  select.dispatchEvent(new Event("change", { bubbles: true }));
}

describe("ReceivableOperationsPage (modo mock)", () => {
  let container: HTMLDivElement;
  let root: Root;

  beforeEach(() => {
    container = document.createElement("div");
    document.body.appendChild(container);
    root = createRoot(container);
    const client = new QueryClient({ defaultOptions: { queries: { retry: false } } });
    act(() => {
      root.render(
        <QueryClientProvider client={client}>
          <MemoryRouter initialEntries={["/cobrancas/operacoes"]}>
            <ReceivableOperationsPage />
          </MemoryRouter>
        </QueryClientProvider>,
      );
    });
  });

  afterEach(() => {
    act(() => root.unmount());
    container.remove();
  });

  it("abre na cobrança avulsa com multa e mora sugeridas", () => {
    const tab = container.querySelector('[role="tab"][aria-selected="true"]');
    expect(tab?.textContent).toBe("Nova cobrança avulsa");
    const lateFee = container.querySelector<HTMLInputElement>('input[name="lateFee"]');
    const lateInterest = container.querySelector<HTMLInputElement>(
      'input[name="lateInterestMonthly"]',
    );
    expect(lateFee?.value).toBe("2");
    expect(lateInterest?.value).toBe("1");
  });

  it("simula a quitação antes de liberar a confirmação", async () => {
    act(() => buttonByText(container, "Quitação antecipada").click());
    const select = await (async () => {
      let found: HTMLSelectElement | null = null;
      await waitFor(() => {
        found = container.querySelector<HTMLSelectElement>('select[name="receivablePlanId"]');
        expect(found?.options.length).toBeGreaterThan(1);
      });
      return found as unknown as HTMLSelectElement;
    })();

    expect(container.textContent).not.toContain("Confirmar quitação");
    act(() => selectValue(select, "plan-sale-162"));
    act(() => buttonByText(container, "Simular quitação").click());

    await waitFor(() => expect(container.textContent).toContain("Valor para quitar"));
    expect(container.textContent).toContain("Desconto de juros");
    const confirm = buttonByText(container, "Confirmar quitação");
    expect(confirm.disabled).toBe(false);

    // Mudar o modo invalida a simulação.
    const mode = container.querySelector<HTMLSelectElement>('select[name="mode"]');
    act(() => selectValue(mode as HTMLSelectElement, "LAST_N"));
    expect(container.textContent).toContain("Simulação desatualizada");
    expect(container.textContent).not.toContain("Confirmar quitação");
  });

  it("mostra a prévia do novo cronograma na renegociação", async () => {
    act(() => buttonByText(container, "Renegociação").click());
    let select: HTMLSelectElement | null = null;
    await waitFor(() => {
      select = container.querySelector<HTMLSelectElement>('select[name="receivablePlanId"]');
      expect(select?.options.length).toBeGreaterThan(1);
    });
    act(() => selectValue(select as unknown as HTMLSelectElement, "plan-sale-151"));
    await waitFor(() => expect(container.textContent).toContain("Total a pagar"));
    expect(
      container.querySelector('[aria-label="Prévia do novo cronograma"] table'),
    ).not.toBeNull();
    expect(buttonByText(container, "Confirmar renegociação").disabled).toBe(false);
  });
});
