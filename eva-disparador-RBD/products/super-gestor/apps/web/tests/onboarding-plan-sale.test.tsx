// @vitest-environment jsdom
import { act } from "react";
import { createRoot, type Root } from "react-dom/client";
import { MemoryRouter } from "react-router-dom";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import type * as PlanSaleModule from "../src/lib/plan-sale";

// Dados fictícios. A tela de contratação fora da demonstração chama a
// plan-sale (preço no servidor); na demonstração continua com o cálculo local.
interface PageState {
  env: { useMocks: boolean };
  user: { id: string } | null;
  modules: string[];
  commercialProductCode: string | undefined;
}

const state = vi.hoisted((): PageState => ({
  env: { useMocks: false },
  user: { id: "00000000-0000-4000-8000-0000000000c1" },
  modules: ["funeral_assistance", "telemedicine"],
  commercialProductCode: "CRUZEIRO_LIFE",
}));

const api = vi.hoisted(() => ({
  quotePlanSale: vi.fn(),
  sellPlan: vi.fn(),
  registerFamilyForSale: vi.fn(),
  loadHouseholdPeople: vi.fn(),
  loadActiveSellers: vi.fn(),
}));

vi.mock("../src/lib/env", () => ({ env: state.env }));
vi.mock("../src/lib/supabase", () => ({ supabase: {} }));
vi.mock("../src/auth/AuthProvider", () => ({
  useAuth: () => ({ user: state.user, loading: false }),
}));
vi.mock("../src/config/TenantRuntime", () => ({
  useTenantRuntime: () => ({
    tenant: {
      slug: "luto-cruzeiro",
      product: { commercialProductCode: state.commercialProductCode },
      branding: { shortName: "Cruzeiro Life", productName: "Cruzeiro Life — Gestão de Benefícios" },
    },
    modules: state.modules,
    loading: false,
    hasModule: (module: string) => state.modules.includes(module),
  }),
}));
vi.mock("../src/lib/plan-sale", async (importOriginal) => {
  const actual = await importOriginal<typeof PlanSaleModule>();
  return { ...actual, ...api };
});
vi.mock("sonner", () => ({ toast: { success: vi.fn(), error: vi.fn() } }));

const { OnboardingPage, formatSaleDate } = await import("../src/pages/OnboardingPage");

(globalThis as { IS_REACT_ACT_ENVIRONMENT?: boolean }).IS_REACT_ACT_ENVIRONMENT = true;

const ORG = "00000000-0000-4000-8000-0000000000a1";
const HOLDER = "00000000-0000-4000-8000-0000000000b1";
const CHILD = "00000000-0000-4000-8000-0000000000b2";

const quote = {
  organizationId: ORG,
  offer: { id: "offer-1", code: "COMBO", name: "Proteção Funeral + Saúde" },
  pricingPending: true,
  lines: [
    {
      componentCode: "FUNERAL_ADHESION",
      productCode: "FUNERAL" as const,
      label: "Adesão funerária por vida — demo",
      quantity: 2,
      unitAmountCents: 50_000n,
      totalAmountCents: 100_000n,
      cadence: "INSTALLMENT",
      installments: 10,
    },
  ],
  items: [
    {
      productCode: "FUNERAL" as const,
      productName: "Plano Funerário",
      lives: 2,
      waitingPeriodDays: 90,
      firstCycleCents: 11_000n,
      recurringCents: 1_000n,
    },
    {
      productCode: "TELEMEDICINE" as const,
      productName: "Telemedicina",
      lives: 2,
      waitingPeriodDays: 0,
      firstCycleCents: 7_980n,
      recurringCents: 7_980n,
    },
  ],
  recurringTotalCents: 8_980n,
  grandFirstCycleCents: 18_980n,
};

async function waitFor(assertion: () => void, timeout = 3000) {
  const started = Date.now();
  for (;;) {
    try {
      assertion();
      return;
    } catch (error) {
      if (Date.now() - started > timeout) throw error;
      await act(async () => {
        await new Promise((resolve) => setTimeout(resolve, 20));
      });
    }
  }
}

function setValue(element: HTMLInputElement | HTMLSelectElement, value: string) {
  const prototype =
    element instanceof HTMLSelectElement ? HTMLSelectElement.prototype : HTMLInputElement.prototype;
  // eslint-disable-next-line @typescript-eslint/unbound-method
  const setter = Object.getOwnPropertyDescriptor(prototype, "value")?.set;
  setter?.call(element, value);
  element.dispatchEvent(
    new Event(element instanceof HTMLSelectElement ? "change" : "input", { bubbles: true }),
  );
}

function button(container: ParentNode, text: string): HTMLButtonElement {
  const found = Array.from(container.querySelectorAll("button")).find((item) =>
    item.textContent?.includes(text),
  );
  if (!found) throw new Error(`Botão "${text}" não encontrado`);
  return found;
}

function input(container: ParentNode, name: string): HTMLInputElement {
  const found = container.querySelector<HTMLInputElement>(`input[name="${name}"]`);
  if (!found) throw new Error(`Campo ${name} não encontrado`);
  return found;
}

describe("OnboardingPage fora da demonstração", () => {
  let container: HTMLDivElement;
  let root: Root;

  beforeEach(() => {
    state.env.useMocks = false;
    state.user = { id: "00000000-0000-4000-8000-0000000000c1" };
    state.modules = ["funeral_assistance", "telemedicine"];
    state.commercialProductCode = "CRUZEIRO_LIFE";
    for (const fn of Object.values(api)) fn.mockReset();
    api.quotePlanSale.mockResolvedValue(quote);
    api.loadActiveSellers.mockResolvedValue([{ id: "seller-1", name: "Vendedora Teste" }]);
    container = document.createElement("div");
    document.body.append(container);
    root = createRoot(container);
  });

  afterEach(async () => {
    await act(async () => root.unmount());
    container.remove();
  });

  async function render() {
    const client = new QueryClient({ defaultOptions: { queries: { retry: false } } });
    await act(async () => {
      root.render(
        <QueryClientProvider client={client}>
          <MemoryRouter initialEntries={["/onboarding"]}>
            <OnboardingPage />
          </MemoryRouter>
        </QueryClientProvider>,
      );
    });
  }

  async function click(text: string) {
    await act(async () => {
      button(container, text).click();
    });
  }

  async function fillUntilReview() {
    await click("Continuar");
    await waitFor(() => expect(container.textContent).toContain("Dados do titular"));
    await act(async () => {
      setValue(input(container, "fullName"), "Ana Teste");
      setValue(input(container, "cpf"), "123.456.789-09");
      setValue(input(container, "birthDate"), "1980-01-01");
      setValue(input(container, "phone"), "41999990000");
      setValue(input(container, "email"), "ana@example.test");
    });
    await click("Continuar");
    await waitFor(() => expect(container.textContent).toContain("Família e beneficiários"));
    await click("Adicionar pessoa");
    await act(async () => {
      setValue(input(container, "dependents.0.fullName"), "Bruno Teste");
      setValue(input(container, "dependents.0.relationship"), "FILHO");
    });
    await click("Continuar");
    await waitFor(() => expect(container.textContent).toContain("Revise a venda"));
  }

  async function chooseSellerAndConsent() {
    await waitFor(() =>
      expect(
        container.querySelector('select[name="sellerId"] option[value="seller-1"]'),
      ).not.toBeNull(),
    );
    await act(async () => {
      const seller = container.querySelector<HTMLSelectElement>('select[name="sellerId"]');
      const day = container.querySelector<HTMLSelectElement>('select[name="billingDay"]');
      if (!seller || !day) throw new Error("selects ausentes");
      setValue(seller, "seller-1");
      setValue(day, "15");
      input(container, "privacyAccepted").click();
    });
  }

  it("pede login antes de vender", async () => {
    state.user = null;
    await render();
    expect(container.textContent).toContain("Entre para registrar a venda");
    expect(api.quotePlanSale).not.toHaveBeenCalled();
  });

  it("não oferece venda de plano para empresa sem funeral ou telemedicina", async () => {
    state.modules = ["vehicle_sales", "vehicle_rentals"];
    state.commercialProductCode = "EVA_FLOW";
    await render();
    expect(container.textContent).toContain("Contratação indisponível");
    expect(container.textContent).not.toContain("Telemedicina");
  });

  it("mostra o preço do servidor e registra a venda com a família cadastrada", async () => {
    api.registerFamilyForSale.mockResolvedValue("household-1");
    api.loadHouseholdPeople.mockResolvedValue([
      { personId: HOLDER, fullName: "Ana Teste", relationship: "TITULAR", isPrimary: true },
      { personId: CHILD, fullName: "Bruno Teste", relationship: "FILHO", isPrimary: false },
    ]);
    api.sellPlan.mockResolvedValue({
      quote,
      order: {
        id: "order-1",
        number: "ORD-000001",
        status: "AWAITING_SIGNATURE",
        duplicate: false,
        subscriptions: [
          {
            id: "sub-1",
            contractNumber: "CON-000001",
            productCode: "FUNERAL",
            waitingPeriodDays: 90,
            waitingPeriodEndsAt: "2027-01-15",
            members: 2,
          },
        ],
      },
    });

    await render();
    expect(container.textContent).toContain("Venda real");
    expect(container.textContent).not.toContain("Demonstração segura");
    await fillUntilReview();

    await waitFor(() => expect(container.textContent).toContain("189,80"));
    expect(container.textContent).toContain("Valores de exemplo");
    expect(container.textContent).toContain("Carência de 90 dias");
    const quoteCall = api.quotePlanSale.mock.calls[0]?.[0] as Record<string, unknown>;
    expect(quoteCall).toEqual({
      tenantSlug: "luto-cruzeiro",
      offerCode: "COMBO",
      beneficiaries: [
        { role: "PRIMARY_HOLDER", funeral: true, telemedicine: true },
        { role: "DEPENDENT", funeral: true, telemedicine: true },
      ],
    });
    expect(JSON.stringify(quoteCall)).not.toContain("Ana");
    expect(api.loadActiveSellers).toHaveBeenCalledWith(ORG);

    await chooseSellerAndConsent();
    await click("Registrar venda");

    await waitFor(() => expect(container.textContent).toContain("Venda registrada"));
    expect(container.textContent).toContain("ORD-000001");
    expect(container.textContent).toContain("Carência até 15/01/2027");
    expect(api.registerFamilyForSale).toHaveBeenCalledWith(
      expect.objectContaining({
        organizationId: ORG,
        sellerId: "seller-1",
        holder: expect.objectContaining({
          fullName: "Ana Teste",
          cpf: "123.456.789-09",
        }) as unknown,
      }),
    );
    const sale = api.sellPlan.mock.calls[0]?.[0] as Record<string, unknown>;
    expect(sale).toMatchObject({
      tenantSlug: "luto-cruzeiro",
      offerCode: "COMBO",
      householdId: "household-1",
      billingDay: 15,
      sellerId: "seller-1",
      members: [
        { personId: HOLDER, funeral: true, telemedicine: true },
        { personId: CHILD, funeral: true, telemedicine: true },
      ],
    });
    expect(String(sale.idempotencyKey)).toMatch(/^venda-/);
    expect(Object.keys(sale).some((key) => /cents|price|quote/i.test(key))).toBe(false);
  });

  it("se a venda falha depois do cadastro, avisa e tenta de novo sem cadastrar outra vez", async () => {
    api.registerFamilyForSale.mockResolvedValue("household-1");
    api.loadHouseholdPeople.mockResolvedValue([
      { personId: HOLDER, fullName: "Ana Teste", relationship: "TITULAR", isPrimary: true },
      { personId: CHILD, fullName: "Bruno Teste", relationship: "FILHO", isPrimary: false },
    ]);
    api.sellPlan.mockRejectedValueOnce(
      new Error("Você não tem permissão para registrar vendas nesta empresa."),
    );

    await render();
    await fillUntilReview();
    await chooseSellerAndConsent();
    await click("Registrar venda");

    await waitFor(() =>
      expect(container.textContent).toContain(
        "A família já foi cadastrada, mas a venda não foi concluída: Você não tem permissão para registrar vendas nesta empresa.",
      ),
    );
    expect(button(container, "Voltar").disabled).toBe(true);

    api.sellPlan.mockResolvedValueOnce({
      quote,
      order: {
        id: "order-1",
        number: "ORD-000002",
        status: "AWAITING_SIGNATURE",
        duplicate: false,
        subscriptions: [],
      },
    });
    await click("Registrar venda");
    await waitFor(() => expect(container.textContent).toContain("ORD-000002"));
    expect(api.registerFamilyForSale).toHaveBeenCalledTimes(1);
    const first = api.sellPlan.mock.calls[0]?.[0] as { idempotencyKey: string };
    const second = api.sellPlan.mock.calls[1]?.[0] as { idempotencyKey: string };
    expect(second.idempotencyKey).toBe(first.idempotencyKey);
  });

  it("mostra o erro da cotação em português", async () => {
    api.quotePlanSale.mockRejectedValue(
      new Error("Oferta não encontrada ou inativa nesta empresa."),
    );
    await render();
    await fillUntilReview();
    await waitFor(() =>
      expect(container.textContent).toContain("Oferta não encontrada ou inativa nesta empresa."),
    );
    expect(button(container, "Registrar venda").disabled).toBe(true);
  });

  it("na demonstração continua com o cálculo local, sem chamar a plan-sale", async () => {
    state.env.useMocks = true;
    state.user = null;
    await render();
    expect(container.textContent).toContain("Demonstração segura");
    await click("Continuar");
    await waitFor(() => expect(container.textContent).toContain("Dados do titular"));
    expect(api.quotePlanSale).not.toHaveBeenCalled();
    expect(container.textContent).toContain("Estimativa do primeiro ciclo");
  });
});

describe("formatSaleDate", () => {
  it("mostra a data sem fuso", () => {
    expect(formatSaleDate("2027-01-15")).toBe("15/01/2027");
    expect(formatSaleDate("")).toBe("");
  });
});
