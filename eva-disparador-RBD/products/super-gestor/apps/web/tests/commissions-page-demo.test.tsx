// @vitest-environment jsdom
import { act } from "react";
import { createRoot, type Root } from "react-dom/client";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

// A demonstração (VITE_USE_MOCKS=true, padrão) continua igual: lista fictícia,
// nenhuma chamada ao banco.
const rpc = vi.fn();
const from = vi.fn();

vi.mock("../src/lib/supabase", () => ({ supabase: { from, rpc } }));
vi.mock("../src/config/TenantRuntime", () => ({
  useTenantRuntime: () => ({
    tenant: { slug: "luto-cruzeiro" },
    modules: ["commissions"],
    loading: false,
    hasModule: () => true,
  }),
}));

const { env } = await import("../src/lib/env");
const { CommissionsPage } = await import("../src/pages/CommissionsPage");

(globalThis as { IS_REACT_ACT_ENVIRONMENT?: boolean }).IS_REACT_ACT_ENVIRONMENT = true;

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

describe("CommissionsPage demo mode", () => {
  let container: HTMLDivElement;
  let root: Root;

  beforeEach(() => {
    vi.clearAllMocks();
    container = document.createElement("div");
    document.body.append(container);
    root = createRoot(container);
  });

  afterEach(async () => {
    await act(async () => root.unmount());
    container.remove();
  });

  it("keeps the same demo list without touching the database", async () => {
    expect(env.useMocks).toBe(true);
    const client = new QueryClient({ defaultOptions: { queries: { retry: false } } });
    await act(async () => {
      root.render(
        <QueryClientProvider client={client}>
          <CommissionsPage />
        </QueryClientProvider>,
      );
    });
    await waitFor(() => expect(container.textContent).toContain("Vendedor Demo 01"));
    expect(container.textContent).toContain(
      "Comissão é independente do split institucional e possui reversão.",
    );
    expect(container.textContent).toContain("Criar lote");
    expect(container.textContent).toContain("PED-000301");
    expect(container.textContent).not.toContain("Regra de comissão");
    expect(container.textContent).not.toContain("Fechamento");
    expect(rpc).not.toHaveBeenCalled();
    expect(from).not.toHaveBeenCalled();
  });
});
