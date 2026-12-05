import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { afterEach, describe, expect, it, vi } from "vitest";
import ConversationQualityV11Page from "@/pages/v11/ConversationQualityV11Page";

const mocks = vi.hoisted(() => ({
  fetch: vi.fn(),
  decide: vi.fn(async () => true),
}));

vi.mock("@/hooks/useEvaV11Runtime", () => ({
  useEvaV11Runtime: () => ({ isLoading: false, data: { empresaId: "empresa-1" } }),
}));
vi.mock("@/lib/eva/conversation-quality", () => ({
  fetchConversationQuality: (...args: unknown[]) => mocks.fetch(...args),
  decideSuggestion: (...args: unknown[]) => mocks.decide(...args),
}));

function renderPage() {
  const client = new QueryClient({ defaultOptions: { queries: { retry: false } } });
  return render(
    <QueryClientProvider client={client}>
      <ConversationQualityV11Page />
    </QueryClientProvider>,
  );
}

const filled = {
  analyzed: 12,
  avgScore: 3.4,
  topObjection: "Preço alto",
  topObjectionCount: 5,
  lastRunAt: "2026-10-26T10:00:00Z",
  lowScore: [
    {
      id: "i1",
      conversationId: "c1",
      outcome: "lost",
      qualityScore: 1,
      mainObjection: "Preço alto",
      lossReason: "Sem resposta",
      stuckStage: "Proposta",
      summary: "Cliente sumiu depois do preço.",
      createdAt: "2026-10-25T10:00:00Z",
    },
  ],
  suggestions: [
    {
      id: "s1",
      kind: "prompt",
      title: "Citar o plano antes do preço",
      suggestion: "Texto",
      createdAt: "2026-10-26T10:00:00Z",
    },
  ],
};

describe("ConversationQualityV11Page", () => {
  afterEach(() => {
    cleanup();
    vi.clearAllMocks();
  });

  it("mostra métricas, conversas com nota baixa e sugestões", async () => {
    mocks.fetch.mockResolvedValue(filled);
    renderPage();
    expect(await screen.findByText("3,4 de 5")).toBeTruthy();
    expect(screen.getByText("Preço alto", { selector: "p, div, span" })).toBeTruthy();
    expect(screen.getByText("Cliente sumiu depois do preço.")).toBeTruthy();
    expect(screen.getByText("Citar o plano antes do preço")).toBeTruthy();
  });

  it("aprova uma sugestão pendente", async () => {
    mocks.fetch.mockResolvedValue(filled);
    renderPage();
    fireEvent.click(await screen.findByRole("button", { name: /Aprovar/ }));
    await waitFor(() => expect(mocks.decide).toHaveBeenCalledWith("s1", "approved"));
  });

  it("recusa uma sugestão pendente", async () => {
    mocks.fetch.mockResolvedValue(filled);
    renderPage();
    fireEvent.click(await screen.findByRole("button", { name: /Recusar/ }));
    await waitFor(() => expect(mocks.decide).toHaveBeenCalledWith("s1", "rejected"));
  });

  it("mostra estado vazio sem análise", async () => {
    mocks.fetch.mockResolvedValue({
      analyzed: 0,
      avgScore: null,
      topObjection: null,
      topObjectionCount: 0,
      lastRunAt: null,
      lowScore: [],
      suggestions: [],
    });
    renderPage();
    expect(await screen.findByText("Nenhuma conversa com nota baixa")).toBeTruthy();
    expect(screen.getByText("Nenhuma sugestão pendente")).toBeTruthy();
  });

  it("mostra erro com tentar novamente", async () => {
    mocks.fetch.mockRejectedValue(new Error("falhou"));
    renderPage();
    expect(await screen.findByRole("button", { name: /Tentar novamente/ })).toBeTruthy();
  });
});
