import { ifoodReviewsStatus } from "@/components/integrations/mobipedidos/mobipedidos-ifood-reviews";
import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { afterEach, describe, expect, it, vi } from "vitest";
import IfoodReviewsPanel, {
  maskComment,
} from "@/components/integrations/mobipedidos/mobipedidos-ifood-reviews";

const h = vi.hoisted(() => ({
  stores: {} as Record<string, unknown>,
  fetch: vi.fn(),
}));

vi.mock("@/lib/eva/mobipedidos-backoffice", () => ({
  useMobiPedidosStores: () => h.stores,
}));
vi.mock("@/components/integrations/mobipedidos/mobipedidos-ifood-reviews/data", () => ({
  fetchIfoodReviews: (...a: unknown[]) => h.fetch(...a),
}));

const okStores = {
  isLoading: false,
  error: null,
  refetch: vi.fn(),
  data: { items: [{ restaurant_id: "r1", name: "Loja Centro" }], next_cursor: null },
};

function renderPanel() {
  const client = new QueryClient({ defaultOptions: { queries: { retry: false } } });
  return render(
    <QueryClientProvider client={client}>
      <IfoodReviewsPanel />
    </QueryClientProvider>,
  );
}

afterEach(() => {
  cleanup();
  h.fetch.mockReset();
});

describe("Painel Avaliações iFood", () => {
  it("mostra carregando", () => {
    h.stores = { isLoading: true, error: null, refetch: vi.fn() };
    renderPanel();
    expect(screen.getByRole("status")).toBeTruthy();
  });

  it("mostra erro e tenta de novo", async () => {
    const refetch = vi.fn();
    h.stores = { isLoading: false, error: new Error("falhou"), refetch };
    renderPanel();
    fireEvent.click(screen.getByRole("button", { name: "Tentar novamente" }));
    expect(refetch).toHaveBeenCalled();
  });

  it("mostra Sem leitura quando a leitura das avaliações falha", async () => {
    h.stores = okStores;
    h.fetch.mockRejectedValue(new Error("x"));
    renderPanel();
    expect(await screen.findByText(/Não consegui ler esta loja/)).toBeTruthy();
  });

  it("mostra vazio", async () => {
    h.stores = okStores;
    h.fetch.mockResolvedValue({ enabled: false, connected: false, reviews: [] });
    renderPanel();
    expect(await screen.findByText("Sem avaliações")).toBeTruthy();
    expect(screen.getByText("Ligada, falta configurar")).toBeTruthy();
    expect(screen.getByText(/Falta conectar esta loja ao iFood/)).toBeTruthy();
  });

  it("lista avaliação com nota e comentário mascarado, só leitura", async () => {
    h.stores = okStores;
    h.fetch.mockResolvedValue({
      enabled: true,
      connected: true,
      reviews: [
        {
          id: "a",
          channel_code: "ifood",
          rating: 4,
          comment: "Ótimo, falar com joao@x.com",
          reviewed_at: "2026-11-01T12:00:00Z",
          reply_state: "none",
          low_rating: false,
        },
      ],
    });
    renderPanel();
    expect((await screen.findAllByText("4 de 5")).length).toBeGreaterThan(0);
    expect(screen.getAllByText(/\[e-mail oculto\]/).length).toBeGreaterThan(0);
    expect(screen.getByText("Funcionando")).toBeTruthy();
    expect(screen.getByText(/Última atividade/)).toBeTruthy();
    expect(screen.getByRole("heading", { level: 2 })).toBeTruthy();
    expect(screen.queryByRole("switch")).toBeNull();
  });

  it("mascara dados pessoais", () => {
    expect(maskComment("tel 11 91234-5678 cpf 123.456.789-09")).toBe(
      "tel [telefone oculto] cpf [documento oculto]",
    );
    expect(maskComment(null)).toBe("Sem comentário");
  });

  it("junta empresa, conexão e busca em um estado só", () => {
    const base = { readFailed: false, connected: true, storeEnabled: true, lastReviewAt: null };
    expect(ifoodReviewsStatus({ ...base, flagOn: false }).state).toBe("off");
    expect(ifoodReviewsStatus({ ...base, flagOn: true, connected: false }).state).toBe(
      "needs_setup",
    );
    expect(ifoodReviewsStatus({ ...base, flagOn: true, storeEnabled: false }).state).toBe(
      "needs_setup",
    );
    expect(ifoodReviewsStatus({ ...base, flagOn: true }).state).toBe("working");
  });
});
