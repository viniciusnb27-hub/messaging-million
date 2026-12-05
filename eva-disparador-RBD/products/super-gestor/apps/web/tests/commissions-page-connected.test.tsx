// @vitest-environment jsdom
import { act } from "react";
import { createRoot, type Root } from "react-dom/client";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

// Tela Comissões com o banco conectado (VITE_USE_MOCKS=false). Dados e
// valores de regra fictícios.
const ORG = "a3000000-0000-4000-8000-00000000000a";
const BATCH_DRAFT = "a3000000-0000-4000-8000-0000000000b1";
const BATCH_APPROVED = "a3000000-0000-4000-8000-0000000000b2";

const state = {
  scope: "ALL",
  canManage: true,
  planTenant: true,
};

const funeralRule = {
  source: "PLAN_RULES",
  version: 2,
  effectiveFrom: "2026-10-01",
  eligibilityDays: 7,
  seller: {
    type: "PERCENTAGE",
    basisPoints: 1000,
    base: "ADHESION",
    monthlyInstallmentsCount: null,
  },
  supervisor: null,
  reversal: { onCancellationWithinDays: 90, onDelinquencyWithinDays: 60 },
};

const entryRows = [
  {
    id: "e1",
    organization_id: ORG,
    seller_id: "s1",
    seller_name: "Vendedor Exemplo",
    beneficiary_role: "SELLER",
    product_code: "FUNERAL",
    order_number: "PED-000010",
    customer_name: "Família Exemplo",
    charge_kind: "ADHESION",
    installment_number: 1,
    amount_cents: "500",
    status: "ELIGIBLE",
    eligible_at: "2026-10-10T12:00:00Z",
    created_at: "2026-10-10T12:00:00Z",
    batch_number: null,
    batch_status: null,
  },
  {
    id: "e2",
    organization_id: ORG,
    seller_id: "s9",
    seller_name: "Supervisora Exemplo",
    beneficiary_role: "SUPERVISOR",
    origin_seller_name: "Vendedor Exemplo",
    product_code: "FUNERAL",
    order_number: "PED-000010",
    customer_name: "Família Exemplo",
    charge_kind: "ADHESION",
    installment_number: 1,
    amount_cents: "200",
    status: "PAID",
    eligible_at: "2026-10-03T12:00:00Z",
    created_at: "2026-10-03T12:00:00Z",
    batch_number: "COM-000001",
    batch_status: "PAID",
  },
];

const batchRows = [
  {
    id: BATCH_APPROVED,
    number: "COM-000002",
    status: "APPROVED",
    period_start: "2026-10-01",
    period_end: "2026-10-15",
    total_cents: "700",
    entry_count: 2,
    created_at: "2026-10-16T12:00:00Z",
  },
  {
    id: BATCH_DRAFT,
    number: "COM-000003",
    status: "DRAFT",
    period_start: "2026-10-16",
    period_end: "2026-10-17",
    total_cents: "500",
    entry_count: 1,
    created_at: "2026-10-17T12:00:00Z",
  },
];

const rpc = vi.fn((name: string, args: { input: Record<string, unknown> }) => {
  if (name === "commission_context") {
    return Promise.resolve({
      data: {
        organizationId: ORG,
        planTenant: state.planTenant,
        scope: state.scope,
        canManage: state.canManage,
        currentSellerId: state.scope === "ALL" ? null : "s1",
        today: "2026-10-18",
        products: state.planTenant
          ? [
              { productCode: "FUNERAL", configured: true, config: funeralRule, missing: [] },
              {
                productCode: "TELEMEDICINE",
                configured: false,
                config: null,
                missing: ["commission.byProduct.TELEMEDICINE.type"],
                legacyFirstPaymentRule: false,
              },
            ]
          : [],
      },
      error: null,
    });
  }
  if (name === "commission_seller_report") {
    return Promise.resolve({
      data: {
        scope: state.scope,
        sellers: [
          {
            sellerId: "s1",
            sellerName: "Vendedor Exemplo",
            teamRole: "SELLER",
            entries: 1,
            grossCents: "500",
            clawbackCents: "0",
            netCents: "500",
            paidCents: "0",
          },
        ],
        totals: { entries: 1, netCents: "500", paidCents: "0" },
      },
      error: null,
    });
  }
  return Promise.resolve({
    data: { batchId: args.input.batchId ?? "new", status: "OK" },
    error: null,
  });
});
const order = vi.fn((view: string) =>
  Promise.resolve({
    data: view === "commission_batch_directory" ? batchRows : entryRows,
    error: null,
  }),
);
const from = vi.fn((view: string) => ({
  select: () => ({ order: () => order(view) }),
}));

vi.mock("../src/lib/env", () => ({
  env: {
    appName: "Cruzeiro Life",
    useMocks: false,
    apiUrl: "http://localhost:8787",
    supabaseUrl: "https://projeto.supabase.co",
    supabaseAnonKey: "local-anon-key",
  },
}));
vi.mock("../src/lib/supabase", () => ({ supabase: { from, rpc } }));
vi.mock("../src/config/TenantRuntime", () => ({
  useTenantRuntime: () => ({
    tenant: { slug: "luto-cruzeiro" },
    modules: ["commissions"],
    loading: false,
    hasModule: () => true,
  }),
}));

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

function typeInto(input: HTMLInputElement, value: string) {
  // eslint-disable-next-line @typescript-eslint/unbound-method
  const setter = Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, "value")?.set;
  setter?.call(input, value);
  input.dispatchEvent(new Event("input", { bubbles: true }));
}

function chooseOption(select: HTMLSelectElement, value: string) {
  // eslint-disable-next-line @typescript-eslint/unbound-method
  const setter = Object.getOwnPropertyDescriptor(HTMLSelectElement.prototype, "value")?.set;
  setter?.call(select, value);
  select.dispatchEvent(new Event("change", { bubbles: true }));
}

function buttonByText(container: HTMLElement, text: string): HTMLButtonElement {
  const button = Array.from(container.querySelectorAll("button")).find((item) =>
    item.textContent?.includes(text),
  );
  if (!button) throw new Error(`Botão "${text}" não encontrado`);
  return button;
}

function fieldByLabel<T extends HTMLElement>(container: HTMLElement, label: string): T {
  const field = Array.from(container.querySelectorAll("label.field")).find((item) =>
    item.querySelector(".field-label")?.textContent?.startsWith(label),
  );
  const control = field?.querySelector("input, select");
  if (!control) throw new Error(`Campo "${label}" não encontrado`);
  return control as T;
}

function rpcCalls(name: string) {
  return rpc.mock.calls.filter(([called]) => called === name).map(([, args]) => args.input);
}

describe("CommissionsPage connected to the database", () => {
  let container: HTMLDivElement;
  let root: Root;

  beforeEach(() => {
    vi.clearAllMocks();
    state.scope = "ALL";
    state.canManage = true;
    state.planTenant = true;
    container = document.createElement("div");
    document.body.append(container);
    root = createRoot(container);
  });

  afterEach(async () => {
    await act(async () => root.unmount());
    container.remove();
  });

  async function renderPage(waitText = "Vendedor Exemplo") {
    const client = new QueryClient({ defaultOptions: { queries: { retry: false } } });
    await act(async () => {
      root.render(
        <QueryClientProvider client={client}>
          <CommissionsPage />
        </QueryClientProvider>,
      );
    });
    await waitFor(() => expect(container.textContent).toContain(waitText));
  }

  it("shows the rule, the entries and the batches for the finance team", async () => {
    await renderPage();
    expect(rpcCalls("commission_context")).toEqual([{ tenantSlug: "luto-cruzeiro" }]);
    expect(from).toHaveBeenCalledWith("commission_entry_directory");
    await waitFor(() => expect(container.textContent).toContain("COM-000003"));
    expect(container.textContent).toContain("Você vê as comissões de todos os vendedores.");
    expect(container.textContent).toContain("Vendedor: 10% do valor de cada parcela da adesão.");
    expect(container.textContent).toContain("Fica a pagar 7 dias depois que o cliente paga.");
    expect(container.textContent).toContain(
      "Estorna se o cliente cancelar em até 90 dias ou atrasar em até 60 dias depois da ativação.",
    );
    expect(container.textContent).toContain(
      "Pendente com o cliente: tipo (percentual ou valor fixo).",
    );
    expect(container.textContent).toContain("Supervisor (venda de Vendedor Exemplo)");
    expect(container.textContent).toContain("COM-000001 · Pago");
    expect(container.textContent).toContain("R$ 5,00");
    expect(container.textContent).not.toContain("Vendedor Demo 01");
  });

  it("creates, approves and pays a batch through the database commands", async () => {
    await renderPage();
    await waitFor(() => expect(container.textContent).toContain("COM-000003"));

    await act(async () => typeInto(fieldByLabel(container, "Início do período"), "2026-10-01"));
    await act(async () => typeInto(fieldByLabel(container, "Fim do período"), "2026-10-18"));
    await act(async () => buttonByText(container, "Criar lote").click());
    await waitFor(() => expect(rpcCalls("command_create_commission_batch")).toHaveLength(1));
    const [created] = rpcCalls("command_create_commission_batch");
    expect(created).toMatchObject({
      tenantSlug: "luto-cruzeiro",
      periodStart: "2026-10-01",
      periodEnd: "2026-10-18",
    });
    expect(typeof created?.idempotencyKey).toBe("string");

    await act(async () => buttonByText(container, "Aprovar").click());
    await waitFor(() =>
      expect(rpcCalls("command_approve_commission_batch")).toEqual([{ batchId: BATCH_DRAFT }]),
    );

    await act(async () => buttonByText(container, "Marcar como pago").click());
    await act(async () => typeInto(fieldByLabel(container, "Referência"), "PIX-0001"));
    await act(async () => buttonByText(container, "Confirmar pagamento").click());
    await waitFor(() =>
      expect(rpcCalls("command_mark_commission_batch_paid")).toEqual([
        { batchId: BATCH_APPROVED, paymentReference: "PIX-0001" },
      ]),
    );
  });

  it("cancels a batch only with a reason", async () => {
    await renderPage();
    await waitFor(() => expect(container.textContent).toContain("COM-000003"));
    const row = Array.from(container.querySelectorAll("tbody tr")).find((item) =>
      item.textContent?.includes("COM-000003"),
    ) as HTMLElement;
    await act(async () => buttonByText(row, "Cancelar lote").click());
    await act(async () => buttonByText(container, "Confirmar cancelamento").click());
    expect(container.textContent).toContain("Informe o motivo do cancelamento.");
    expect(rpcCalls("command_cancel_commission_batch")).toHaveLength(0);
    await act(async () => typeInto(fieldByLabel(container, "Motivo"), "Conferência do período"));
    await act(async () => buttonByText(container, "Confirmar cancelamento").click());
    await waitFor(() =>
      expect(rpcCalls("command_cancel_commission_batch")).toEqual([
        { batchId: BATCH_DRAFT, reason: "Conferência do período" },
      ]),
    );
  });

  it("saves a new rule version with the values typed by the finance team", async () => {
    await renderPage();
    const telemedicine = container.querySelector(
      'section[aria-label="Regra de Telemedicina"]',
    ) as HTMLElement;
    await act(async () => buttonByText(telemedicine, "Cadastrar regra").click());
    await act(async () =>
      chooseOption(fieldByLabel<HTMLSelectElement>(container, "Tipo (vendedor)"), "FIXED"),
    );
    await act(async () => typeInto(fieldByLabel(container, "Valor fixo (vendedor)"), "20,00"));
    await act(async () =>
      chooseOption(fieldByLabel<HTMLSelectElement>(container, "Base (vendedor)"), "MONTHLY"),
    );
    await act(async () => buttonByText(container, "Salvar regra").click());
    expect(container.textContent).toContain("Informe quantas mensalidades pagam comissão");
    expect(rpcCalls("command_save_commission_plan_rule")).toHaveLength(0);

    await act(async () =>
      typeInto(fieldByLabel(container, "Quantas mensalidades pagam comissão (vendedor)"), "12"),
    );
    await act(async () => buttonByText(container, "Salvar regra").click());
    await waitFor(() => expect(rpcCalls("command_save_commission_plan_rule")).toHaveLength(1));
    expect(rpcCalls("command_save_commission_plan_rule")[0]).toMatchObject({
      tenantSlug: "luto-cruzeiro",
      productCode: "TELEMEDICINE",
      type: "FIXED",
      fixedCents: 2000,
      base: "MONTHLY",
      monthlyInstallmentsCount: 12,
      eligibilityDays: 0,
      supervisor: null,
      effectiveFrom: "2026-10-18",
    });
  });

  it("shows only the seller's own view, without closing or rule editing", async () => {
    state.scope = "OWN";
    state.canManage = false;
    await renderPage();
    expect(container.textContent).toContain("Você vê só as suas comissões.");
    expect(container.textContent).not.toContain("Fechamento");
    expect(container.textContent).not.toContain("Cadastrar regra");
    expect(from).not.toHaveBeenCalledWith("commission_batch_directory");

    await act(async () => buttonByText(container, "Ver relatório").click());
    await waitFor(() => expect(rpcCalls("commission_seller_report")).toHaveLength(1));
    expect(rpcCalls("commission_seller_report")[0]).toEqual({
      tenantSlug: "luto-cruzeiro",
      periodStart: "2026-10-01",
      periodEnd: "2026-10-18",
    });
    await waitFor(() => expect(container.textContent).toContain("Total: R$ 5,00 líquido"));
  });

  it("does not open for a company without plans", async () => {
    state.planTenant = false;
    await renderPage("Comissão de planos não disponível");
    expect(from).not.toHaveBeenCalled();
    expect(container.textContent).not.toContain("Plano funerário");
  });
});
