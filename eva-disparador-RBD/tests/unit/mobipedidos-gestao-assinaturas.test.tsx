import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { MemoryRouter } from "react-router-dom";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import type {
  MobiPedidosSaleRow,
  MobiPedidosSubscriptions,
} from "@/lib/eva/mobipedidos-backoffice";
import SubscriptionsTab from "@/components/eva/mobipedidos-gestao/SubscriptionsTab";

const rpcMock = vi.hoisted(() => vi.fn());
vi.mock("@/integrations/supabase/rpc", () => ({
  rawRpc: rpcMock,
}));
vi.mock("@/hooks/useEvaV11Runtime", () => ({
  useEvaV11Runtime: () => ({ data: { empresaId: "emp-1" } }),
}));
vi.mock("sonner", () => ({ toast: { success: vi.fn(), error: vi.fn() } }));

const row = (key: string, overrides = {}) => ({
  subscription_key: key,
  restaurant_id: "rest-1",
  store_name: "Pizzaria Boa",
  plan_code: "COMPLETO" as const,
  pending_plan_code: null,
  amount_cents: 9900,
  status: "ACTIVE" as const,
  next_due_date: "2026-12-05",
  last_paid_due_date: "2026-11-05",
  overdue_days: null,
  ...overrides,
});

const page = (overrides: Partial<MobiPedidosSubscriptions> = {}): MobiPedidosSubscriptions => ({
  generated_at: "2026-11-06T12:00:00Z",
  mrr: {
    contracted_cents: 19800,
    active_subscriptions: 2,
    by_plan: [{ plan_code: "COMPLETO", subscriptions: 2, mrr_cents: 19800 }],
  },
  month: { expected_cents: 19800, received_cents: 9900, overdue_cents: 9900, refunded_cents: 0 },
  delinquency: { overdue_subscriptions: 1, overdue_cents: 9900, in_grace: 1, rate_bps: 250 },
  items: [row("s1")],
  next_cursor: "cur-1",
  ...overrides,
});

const sales: MobiPedidosSaleRow[] = [
  {
    saleKey: "k1",
    planCode: "IA",
    status: "OPEN",
    source: null,
    sellerUserId: null,
    validUntil: "2026-11-10T12:00:00Z",
    createdAt: "2026-11-06T12:00:00Z",
    restaurantId: null,
    storeName: null,
  },
];

function setup(handlers: Record<string, (args: Record<string, unknown>) => unknown>) {
  rpcMock.mockImplementation(async (name: string, args: Record<string, unknown>) => {
    const handler = handlers[name];
    if (!handler) return { data: null, error: { message: `sem handler ${name}` } };
    const result = handler(args);
    if (result instanceof Error) return { data: null, error: { message: result.message } };
    return { data: result, error: null };
  });
  const client = new QueryClient({ defaultOptions: { queries: { retry: false } } });
  return render(
    <QueryClientProvider client={client}>
      <MemoryRouter initialEntries={["/mobipedidos/assinaturas"]}>
        <SubscriptionsTab />
      </MemoryRouter>
    </QueryClientProvider>,
  );
}

describe("SubscriptionsTab", () => {
  beforeEach(() => rpcMock.mockReset());
  afterEach(() => cleanup());

  it("mostra cartões, texto fixo, quebra por plano e link para a loja", async () => {
    setup({
      eva_mobipedidos_backoffice_subscriptions: () => page(),
      eva_product_sales_list: () => sales,
    });
    expect(await screen.findByText("MRR contratado")).toBeTruthy();
    expect(screen.getByText(/Receita da Yatta\. Não inclui GMV das lojas\./)).toBeTruthy();
    expect(screen.getByText("2,50%")).toBeTruthy();
    expect(screen.getAllByText("Em carência").length).toBeGreaterThan(0);
    expect(screen.getByText("Por plano")).toBeTruthy();
    const link = screen.getAllByRole("link", { name: "Pizzaria Boa" })[0];
    expect(link.getAttribute("href")).toBe("/mobipedidos/lojas/rest-1");
    expect((await screen.findAllByText("Aguardando o cliente")).length).toBeGreaterThan(0);
  });

  it("filtra por status e pagina por next_cursor", async () => {
    const calls: Record<string, unknown>[] = [];
    setup({
      eva_mobipedidos_backoffice_subscriptions: (args) => {
        calls.push(args);
        return args.p_after_id
          ? page({ items: [row("s2", { store_name: "Lanchonete Dois" })], next_cursor: null })
          : page();
      },
      eva_product_sales_list: () => [],
    });
    await screen.findAllByText("Pizzaria Boa");
    fireEvent.click(screen.getByRole("button", { name: "Carregar mais" }));
    expect((await screen.findAllByText("Lanchonete Dois")).length).toBeGreaterThan(0);
    expect(calls.at(-1)).toMatchObject({ p_after_id: "cur-1", p_status: null });
    await waitFor(() => expect(screen.queryByRole("button", { name: "Carregar mais" })).toBeNull());

    fireEvent.change(screen.getByLabelText("Situação"), { target: { value: "OVERDUE" } });
    await waitFor(() => expect(calls.at(-1)).toMatchObject({ p_status: "OVERDUE" }));
  });

  it("estado vazio útil quando não há assinaturas", async () => {
    setup({
      eva_mobipedidos_backoffice_subscriptions: () =>
        page({
          items: [],
          next_cursor: null,
          mrr: { contracted_cents: 0, active_subscriptions: 0, by_plan: [] },
        }),
      eva_product_sales_list: () => [],
    });
    expect(await screen.findByText("Nenhuma assinatura ainda")).toBeTruthy();
    expect(screen.getByText(/Gere um link de venda/)).toBeTruthy();
  });

  it("mostra sem acesso em MP-BACKOFFICE-403", async () => {
    setup({
      eva_mobipedidos_backoffice_subscriptions: () => new Error("MP-BACKOFFICE-403"),
      eva_product_sales_list: () => [],
    });
    expect(await screen.findByText("Sem acesso")).toBeTruthy();
  });

  it("gera link de venda, mostra a URL uma vez e copia", async () => {
    const writeText = vi.fn().mockResolvedValue(undefined);
    Object.defineProperty(navigator, "clipboard", { value: { writeText }, configurable: true });
    const create = vi.fn(() => ({
      saleKey: "k2",
      token: "tok123",
      validUntil: "2026-11-10T12:00:00Z",
      planCode: "IA",
    }));
    setup({
      eva_mobipedidos_backoffice_subscriptions: () => page(),
      eva_product_sales_list: () => [],
      eva_product_sale_link_create: create,
    });
    await screen.findAllByRole("heading", { name: "Link de venda" });
    fireEvent.change(screen.getAllByLabelText("Plano")[0], { target: { value: "IA" } });
    fireEvent.click(screen.getByRole("button", { name: "Gerar link" }));
    const url = "https://pedidos.yattatecnologia.com/contratar?t=tok123";
    expect(await screen.findByText(url)).toBeTruthy();
    expect(create).toHaveBeenCalledWith({ p_input: { planCode: "IA", empresaId: "emp-1" } });
    expect(screen.getByText(/não será mostrado de novo/)).toBeTruthy();
    fireEvent.click(screen.getByRole("button", { name: /Copiar link/ }));
    await waitFor(() => expect(writeText).toHaveBeenCalledWith(url));
  });
});
