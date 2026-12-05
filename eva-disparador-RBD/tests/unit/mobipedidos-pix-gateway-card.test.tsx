import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { fireEvent, render, screen, waitFor } from "@testing-library/react";
import { beforeEach, describe, expect, it, vi } from "vitest";

const m = vi.hoisted(() => ({ rpc: vi.fn(), refused: null as Error | null }));
// Função comum na frente do spy: rejeição dentro de vi.fn derruba o teste mesmo tratada pela query.
vi.mock("@/lib/eva/rpc", () => ({
  createRpcCaller: () => (name: string, args: unknown) =>
    m.refused ? Promise.reject(m.refused) : m.rpc(name, args),
}));

import { StorePixGatewayCard } from "@/components/eva/mobipedidos-gestao/StorePixGatewayCard";

const STORE = "11111111-1111-4111-8111-111111111111";
const account = {
  id: "22222222-2222-4222-8222-222222222222",
  gateway: "asaas",
  environment: "sandbox",
  status: "draft",
  accountRef: "acc-a",
  legalDocument: "11111111000111",
  legalName: "Loja A LTDA",
  apiKeyLast4: "6789",
  apiKeySetAt: "2026-11-08T12:00:00Z",
  webhookTokenSetAt: null,
  webhookPath: "/functions/v1/pedidos-payments/webhook?conta=x",
};
const config = {
  flagEnabled: false,
  ready: false,
  settings: {
    gateway: "asaas",
    environment: "sandbox",
    pixEnabled: false,
    pixTtlMinutes: 15,
    updatedAt: null,
  },
  providers: [{ code: "asaas", name: "Asaas", enabled: true }],
  accounts: [account],
};

const renderCard = () =>
  render(
    <QueryClientProvider client={new QueryClient()}>
      <StorePixGatewayCard restaurantId={STORE} />
    </QueryClientProvider>,
  );

beforeEach(() => {
  m.rpc.mockReset();
  m.refused = null;
});

describe("StorePixGatewayCard", () => {
  it("some para quem não é da Diretoria", async () => {
    m.refused = new Error("eva_billing_account_owner_required");
    const { container } = renderCard();
    await new Promise((resolve) => setTimeout(resolve, 30));
    expect(container.textContent).toBe("");
  });

  it("mostra a escolha e a conta, com só os 4 últimos da chave", async () => {
    m.rpc.mockResolvedValue(config);
    renderCard();
    expect(await screen.findByText("Pix do consumidor")).toBeTruthy();
    expect(screen.getByLabelText(/Chave da API/).closest("div")?.textContent).toContain("6789");
    expect((screen.getByLabelText("Gateway desta loja") as HTMLSelectElement).value).toBe("asaas");
  });

  it("salva a chave pelo comando próprio e limpa o campo", async () => {
    m.rpc.mockResolvedValue(config);
    renderCard();
    fireEvent.change(await screen.findByLabelText(/Motivo/), { target: { value: "chave nova" } });
    const input = screen.getByLabelText(/Chave da API/) as HTMLInputElement;
    expect(input.type).toBe("password");
    fireEvent.change(input, { target: { value: "chave-secreta-0123456789" } });
    fireEvent.click(screen.getByRole("button", { name: "Salvar chave" }));
    await waitFor(() =>
      expect(m.rpc).toHaveBeenCalledWith(
        "eva_mobipedidos_payment_secret_save",
        expect.objectContaining({ p_kind: "api_key", p_secret: "chave-secreta-0123456789" }),
      ),
    );
    expect(input.value).toBe("");
  });
});
