import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { MemoryRouter } from "react-router-dom";
import { afterEach, describe, expect, it, vi } from "vitest";
import { FailedSalesCard } from "@/components/eva/mobipedidos-gestao/FailedSalesCard";
import { StoreChannelsCard } from "@/components/eva/mobipedidos-gestao/StoreChannelsCard";

class ResizeObserverStub {
  observe() {}
  unobserve() {}
  disconnect() {}
}
vi.stubGlobal("ResizeObserver", ResizeObserverStub);

const mocks = vi.hoisted(() => {
  const calls: Record<string, ReturnType<typeof vi.fn>> = {
    eva_mobipedidos_backoffice_failed_sales: vi.fn(),
    eva_mobipedidos_sale_reprocess: vi.fn(),
    eva_mobipedidos_backoffice_store_channels: vi.fn(),
    eva_mobipedidos_backoffice_store_channel_connections: vi.fn(),
    eva_mobipedidos_backoffice_channel_approve: vi.fn(),
  };
  return { calls, rpc: (name: string, args?: unknown) => calls[name](args) };
});

vi.mock("@/lib/eva/rpc", () => ({ createRpcCaller: () => mocks.rpc }));

function renderWithClient(node: React.ReactNode) {
  const client = new QueryClient({ defaultOptions: { queries: { retry: false } } });
  return render(
    <QueryClientProvider client={client}>
      <MemoryRouter>{node}</MemoryRouter>
    </QueryClientProvider>,
  );
}

afterEach(() => {
  cleanup();
  Object.values(mocks.calls).forEach((fn) => fn.mockReset());
});

const failedSale = {
  sale_id: "s1",
  store_name: "Loja Boa",
  plan_code: "COMPLETO",
  email_hint: "c***@example.test",
  error_code: "email_in_use",
  attempts: 1,
  failed_at: "2026-11-06T12:00:00Z",
  can_reprocess: true,
};

const channels = {
  generated_at: "2026-11-06T12:00:00Z",
  payment: {
    flag_enabled: false,
    ready: false,
    configured: false,
    gateway: null,
    environment: null,
    pix_enabled: false,
    account_status: null,
    api_key_set: false,
    webhook_token_set: false,
    charges_30d: {},
    refunds_failed: 0,
  },
  freemobi: {
    flag_enabled: false,
    configured: false,
    enabled: false,
    dispatch_mode: null,
    fallback_mode: null,
    pickup_address_set: false,
    credentials_set: false,
    quotes_30d: 0,
    dispatches_30d: {},
    needs_merchant_action: 0,
    last_dispatch_at: null,
    last_error_code: null,
  },
};

const pending = {
  id: "c1",
  channel_code: "ifood",
  status: "pending_approval",
  external_merchant_id: "merchant-1",
  updated_at: "2026-11-06T12:00:00Z",
};

function type(label: string, value: string) {
  fireEvent.change(screen.getByLabelText(label), { target: { value } });
}

async function openReprocess() {
  mocks.calls.eva_mobipedidos_backoffice_failed_sales.mockResolvedValue({
    generated_at: "2026-11-06T12:00:00Z",
    items: [failedSale],
  });
  renderWithClient(<FailedSalesCard />);
  const [button] = await screen.findAllByRole("button", {
    name: "Reprocessar a venda de Loja Boa",
  });
  fireEvent.click(button);
  return screen.findByRole("button", { name: "Confirmar reprocessamento" });
}

async function openApprove() {
  mocks.calls.eva_mobipedidos_backoffice_store_channels.mockResolvedValue(channels);
  mocks.calls.eva_mobipedidos_backoffice_store_channel_connections.mockResolvedValue({
    generated_at: "2026-11-06T12:00:00Z",
    items: [pending],
  });
  renderWithClient(<StoreChannelsCard restaurantId="r1" />);
  fireEvent.click(await screen.findByRole("button", { name: "Aprovar conexão com iFood" }));
  return screen.findByRole("button", { name: "Confirmar aprovação" });
}

describe("Gestão MobiPedidos: reprocessar venda", () => {
  it("only sends the sale after a valid e-mail and reason are confirmed", async () => {
    mocks.calls.eva_mobipedidos_sale_reprocess.mockResolvedValue({ saleKey: "s1", status: "PAID" });
    const confirm = await openReprocess();
    expect(confirm).toHaveProperty("disabled", true);

    type("E-mail corrigido", "sem-arroba");
    type("Motivo (fica registrado)", "e-mail digitado errado");
    expect(confirm).toHaveProperty("disabled", true);
    type("E-mail corrigido", " novo@example.test ");
    type("Motivo (fica registrado)", "abc");
    expect(confirm).toHaveProperty("disabled", true);
    type("Motivo (fica registrado)", "e-mail digitado errado");
    expect(confirm).toHaveProperty("disabled", false);
    expect(mocks.calls.eva_mobipedidos_sale_reprocess).not.toHaveBeenCalled();

    fireEvent.click(confirm);
    await waitFor(() =>
      expect(mocks.calls.eva_mobipedidos_sale_reprocess).toHaveBeenCalledWith({
        p_sale_id: "s1",
        p_email: "novo@example.test",
        p_reason: "e-mail digitado errado",
      }),
    );
    await waitFor(() =>
      expect(mocks.calls.eva_mobipedidos_backoffice_failed_sales).toHaveBeenCalledTimes(2),
    );
    expect(screen.queryByRole("button", { name: "Confirmar reprocessamento" })).toBeNull();
  });

  it.each([
    ["product_sale_reprocess_closed", /estorno humano e venda nova/],
    ["product_sale_invalid_input", /Confira o e-mail e o motivo/],
    ["MP-BACKOFFICE-403", /não tem acesso/],
    ["erro inesperado do banco", /Não foi possível concluir/],
  ])("shows %s in Portuguese and keeps the dialog open", async (code, message) => {
    mocks.calls.eva_mobipedidos_sale_reprocess.mockRejectedValue(new Error(code));
    const confirm = await openReprocess();
    type("E-mail corrigido", "novo@example.test");
    type("Motivo (fica registrado)", "e-mail digitado errado");
    fireEvent.click(confirm);
    const alert = await screen.findByRole("alert");
    expect(alert.textContent).toMatch(message);
    expect(alert.textContent).not.toContain(code);
    expect(screen.getByRole("button", { name: "Confirmar reprocessamento" })).toBeTruthy();
  });

  it("offers no action when the cancellation already left", async () => {
    mocks.calls.eva_mobipedidos_backoffice_failed_sales.mockResolvedValue({
      generated_at: "2026-11-06T12:00:00Z",
      items: [{ ...failedSale, can_reprocess: false }],
    });
    renderWithClient(<FailedSalesCard />);
    expect((await screen.findAllByText("Estorno humano e venda nova")).length).toBeGreaterThan(0);
    expect(screen.queryByRole("button", { name: /Reprocessar/ })).toBeNull();
  });

  it("shows the masked e-mail and the failure in plain words", async () => {
    mocks.calls.eva_mobipedidos_backoffice_failed_sales.mockResolvedValue({
      generated_at: "2026-11-06T12:00:00Z",
      items: [failedSale],
    });
    renderWithClient(<FailedSalesCard />);
    expect((await screen.findAllByText("c***@example.test")).length).toBeGreaterThan(0);
    expect(screen.getAllByText("E-mail já tem conta na EVA").length).toBeGreaterThan(0);
  });

  it("stays out of the way of a user without access", async () => {
    mocks.calls.eva_mobipedidos_backoffice_failed_sales.mockRejectedValue(
      new Error("MP-BACKOFFICE-403"),
    );
    const { container } = renderWithClient(<FailedSalesCard />);
    await waitFor(() =>
      expect(mocks.calls.eva_mobipedidos_backoffice_failed_sales).toHaveBeenCalled(),
    );
    await waitFor(() => expect(container.textContent).toBe(""));
  });
});

describe("Gestão MobiPedidos: aprovar canal", () => {
  it("approves a pending connection with the merchant the screen showed", async () => {
    mocks.calls.eva_mobipedidos_backoffice_channel_approve.mockResolvedValue({
      id: "c1",
      status: "sandbox",
    });
    const confirm = await openApprove();
    expect(screen.getByText(/merchant-1 passa a receber pedidos de teste/)).toBeTruthy();
    expect(confirm).toHaveProperty("disabled", true);

    type("Evidência de posse do merchant (fica registrada)", "  print do portal  ");
    expect(confirm).toHaveProperty("disabled", false);
    fireEvent.click(confirm);
    await waitFor(() =>
      expect(mocks.calls.eva_mobipedidos_backoffice_channel_approve).toHaveBeenCalledWith({
        p_connection_id: "c1",
        p_evidence: "print do portal",
        p_external_merchant_id: "merchant-1",
      }),
    );
    await waitFor(() =>
      expect(
        mocks.calls.eva_mobipedidos_backoffice_store_channel_connections,
      ).toHaveBeenCalledTimes(2),
    );
  });

  it.each([
    ["MP-CHANNEL-404-CONNECTION", /não está mais aguardando aprovação/],
    ["MP-CHANNEL-409-MERCHANT_CHANGED", /trocou o merchant/],
    ["MP-BACKOFFICE-403", /não tem acesso/],
  ])("shows %s in Portuguese", async (code, message) => {
    mocks.calls.eva_mobipedidos_backoffice_channel_approve.mockRejectedValue(new Error(code));
    const confirm = await openApprove();
    type("Evidência de posse do merchant (fica registrada)", "print do portal");
    fireEvent.click(confirm);
    const alert = await screen.findByRole("alert");
    expect(alert.textContent).toMatch(message);
    expect(alert.textContent).not.toContain(code);
  });

  it("shows Aprovar only for pending_approval", async () => {
    mocks.calls.eva_mobipedidos_backoffice_store_channels.mockResolvedValue(channels);
    mocks.calls.eva_mobipedidos_backoffice_store_channel_connections.mockResolvedValue({
      generated_at: "2026-11-06T12:00:00Z",
      items: [
        { ...pending, status: "sandbox" },
        { ...pending, id: "c2", channel_code: "99food", status: "active" },
      ],
    });
    renderWithClient(<StoreChannelsCard restaurantId="r1" />);
    expect(await screen.findByText("Aprovada para teste")).toBeTruthy();
    expect(screen.getByText("Ativa")).toBeTruthy();
    expect(screen.queryByRole("button", { name: /Aprovar/ })).toBeNull();
  });

  it("keeps the store card when the connections cannot be read", async () => {
    mocks.calls.eva_mobipedidos_backoffice_store_channels.mockResolvedValue(channels);
    mocks.calls.eva_mobipedidos_backoffice_store_channel_connections.mockRejectedValue(
      new Error("falha"),
    );
    renderWithClient(<StoreChannelsCard restaurantId="r1" />);
    expect(await screen.findByText("Não foi possível ler as conexões desta loja.")).toBeTruthy();
    expect(screen.getByText("Pix do consumidor")).toBeTruthy();
  });
});
