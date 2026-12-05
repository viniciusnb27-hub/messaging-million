// @vitest-environment jsdom
import { act } from "react";
import { createRoot, type Root } from "react-dom/client";
import { MemoryRouter } from "react-router-dom";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

// Frente J3: em Configurações, o administrador da empresa de planos acha as
// Regras do plano e as Etapas da assistência (banco conectado).
const state = vi.hoisted(() => ({
  profile: "cruzeiro",
  admin: true,
}));

const rpc = vi.fn((name: string) =>
  Promise.resolve(
    name === "query_can_manage_staff_access"
      ? { data: state.admin, error: null }
      : { data: null, error: { message: "inesperado" } },
  ),
);

vi.mock("../src/lib/env", () => ({
  env: {
    appName: "Cruzeiro Life",
    useMocks: false,
    apiUrl: "http://localhost:8787",
    supabaseUrl: "https://projeto.supabase.co",
    supabaseAnonKey: "local-anon-key",
  },
}));
vi.mock("../src/lib/supabase", () => ({ supabase: { rpc } }));
vi.mock("../src/components/payments", () => ({ PaymentSettingsShortcut: () => null }));
vi.mock("../src/auth/AuthProvider", () => ({
  useAuth: () => ({ user: { id: "a3000000-0000-4000-8000-000000000099" }, loading: false }),
}));

const baseTenant = {
  organization: { tradeName: "Empresa Exemplo", timezone: "America/Sao_Paulo" },
  businessConfig: {
    pricingApproved: false,
    splitApproved: false,
    commissionApproved: false,
    legalDocumentsApproved: false,
    migrationApproved: false,
  },
};

vi.mock("../src/config/TenantRuntime", () => ({
  useTenantRuntime: () =>
    state.profile === "cruzeiro"
      ? {
          tenant: {
            ...baseTenant,
            slug: "luto-cruzeiro",
            modules: ["funeral_assistance", "telemedicine", "settings"],
            product: { commercialProductCode: "CRUZEIRO_LIFE", planCode: "PRO" },
          },
          loading: false,
          hasModule: (module: string) =>
            ["funeral_assistance", "telemedicine", "settings"].includes(module),
        }
      : {
          tenant: {
            ...baseTenant,
            slug: "celomar-patrimonio",
            modules: ["vehicle_sales", "vehicle_rentals", "settings"],
            product: { commercialProductCode: "YATTA_PATRIMONIO_RECEBIVEIS", planCode: "PRO" },
          },
          loading: false,
          hasModule: (module: string) =>
            ["vehicle_sales", "vehicle_rentals", "settings"].includes(module),
        },
}));

const { SettingsPage } = await import("../src/pages/SettingsPage");

(globalThis as { IS_REACT_ACT_ENVIRONMENT?: boolean }).IS_REACT_ACT_ENVIRONMENT = true;

describe("Configurações: atalhos da empresa de planos", () => {
  let container: HTMLDivElement;
  let root: Root;

  beforeEach(() => {
    vi.clearAllMocks();
    state.profile = "cruzeiro";
    state.admin = true;
    container = document.createElement("div");
    document.body.append(container);
    root = createRoot(container);
  });

  afterEach(async () => {
    await act(async () => root.unmount());
    container.remove();
  });

  async function renderPage() {
    const client = new QueryClient({ defaultOptions: { queries: { retry: false } } });
    await act(async () => {
      root.render(
        <QueryClientProvider client={client}>
          <MemoryRouter>
            <SettingsPage />
          </MemoryRouter>
        </QueryClientProvider>,
      );
    });
    for (let index = 0; index < 5; index += 1) {
      await act(async () => {
        await new Promise((resolve) => setTimeout(resolve, 10));
      });
    }
  }

  function links() {
    return Array.from(container.querySelectorAll("a")).map((link) => link.getAttribute("href"));
  }

  it("administrador da Cruzeiro vê Regras do plano e Etapas da assistência", async () => {
    await renderPage();
    expect(container.textContent).toContain("Operação do plano");
    expect(links()).toEqual(["/configuracoes/regras-do-plano", "/configuracoes/assistencia"]);
  });

  it("quem não é administrador não vê os atalhos", async () => {
    state.admin = false;
    await renderPage();
    expect(container.textContent).not.toContain("Operação do plano");
  });

  it("Celomar não vê os atalhos nem consulta a permissão", async () => {
    state.profile = "celomar";
    await renderPage();
    const text = container.textContent ?? "";
    expect(text).not.toContain("Operação do plano");
    expect(text).not.toMatch(/regras do plano|assist[êe]ncia/i);
    expect(rpc).not.toHaveBeenCalled();
  });
});
