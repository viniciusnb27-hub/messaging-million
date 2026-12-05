import { cleanup, render, screen, within } from "@testing-library/react";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { MemoryRouter } from "react-router-dom";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import {
  MOCK_EMPRESA_ID,
  MOCK_LEAD_CARDS,
  MOCK_LEAD_ID,
  MOCK_POSTSALE,
} from "@/components/eva/vender/mock";
import {
  emptyTodayQueues,
  type UseTodayQueuesResult,
  type MonthHeader,
} from "@/lib/eva/vender/today-queues";
import type { LeadCardModel } from "@/lib/eva/vender/contract";

const state = vi.hoisted(() => ({
  today: null as unknown,
  month: null as unknown,
}));

vi.mock("@/lib/eva/vender/today-queues", async (importOriginal) => {
  const actual = await importOriginal<typeof import("@/lib/eva/vender/today-queues")>();
  return {
    ...actual,
    useTodayQueues: () => state.today,
    useMonthHeader: () => state.month,
  };
});
vi.mock("@/hooks/useEvaV11Runtime", () => ({
  useEvaV11Runtime: () => ({ data: { capabilities: ["*"], flags: [] } }),
}));
vi.mock("@/stores/authStore", () => ({
  useAuthStore: Object.assign(
    (selector: (s: { user: unknown }) => unknown) =>
      selector({ user: { id: "user-1", user_metadata: { full_name: "Juliana Lima" } } }),
    { getState: () => ({ user: { id: "user-1" } }) },
  ),
}));
vi.mock("@/lib/empresa-selection", () => ({
  getSelectedEmpresaId: () => "11111111-1111-4111-8111-111111111111",
}));

vi.mock("@/lib/eva/vender/seller-name", async (importOriginal) => {
  const actual = await importOriginal<typeof import("@/lib/eva/vender/seller-name")>();
  return {
    ...actual,
    useSellerFirstName: () => actual.sellerFirstName("Juliana Lima", "olive.julianajw@x.com"),
  };
});

import VenderHojeV11Page from "@/pages/v11/VenderHojeV11Page";

function renderPage(initialEntry = "/vender") {
  const client = new QueryClient({ defaultOptions: { queries: { retry: false } } });
  return render(
    <QueryClientProvider client={client}>
      <MemoryRouter initialEntries={[initialEntry]}>
        <VenderHojeV11Page />
      </MemoryRouter>
    </QueryClientProvider>,
  );
}

function today(partial: Partial<UseTodayQueuesResult>): UseTodayQueuesResult {
  return {
    queues: emptyTodayQueues(),
    actionItems: [],
    postsaleEnabled: false,
    isLoading: false,
    isError: false,
    refetch: () => undefined,
    ...partial,
  };
}

const monthOk: MonthHeader = {
  goalCents: 1_000_000,
  actualCents: 720_000,
  percent: 72,
  commissionCents: 54_000,
  isLoading: false,
};

afterEach(cleanup);

describe("Hoje", () => {
  beforeEach(() => {
    state.month = monthOk;
  });

  it("mostra as filas com os dados de exemplo e uma ação primária por cartão", () => {
    const queues = emptyTodayQueues();
    for (const card of MOCK_LEAD_CARDS) queues[card.queue].push(card);
    state.today = today({ queues });
    renderPage();

    expect(screen.getByText("Olá, Juliana")).toBeInTheDocument();
    expect(screen.getByText(/Meta do mês/)).toBeInTheDocument();
    expect(screen.getByText(/Comissão prevista/)).toBeInTheDocument();

    const cards = screen.getAllByTestId("lead-card");
    expect(cards).toHaveLength(2);
    const ana = cards[0] as HTMLElement;
    expect(within(ana).getByText("Ana Souza")).toBeInTheDocument();
    expect(within(ana).getByRole("link", { name: "Responder" })).toHaveAttribute(
      "href",
      `/vender/${MOCK_LEAD_ID}?aba=conversa`,
    );
    const restaurante = cards[1] as HTMLElement;
    expect(within(restaurante).getByRole("link", { name: "Enviar proposta" })).toHaveAttribute(
      "href",
      expect.stringContaining("aba=venda"),
    );
    // O botão Nova venda agora é da casca (VenderWorkspaceShell); a página só responde a ?nova=1.
    expect(screen.queryByRole("button", { name: "Nova venda" })).not.toBeInTheDocument();
  });

  it("abre a folha de venda nova com ?nova=1", () => {
    state.today = today({});
    renderPage("/vender?nova=1");
    expect(screen.getByRole("dialog")).toBeInTheDocument();
  });

  it("oculta a fila de pós-venda quando a RPC está desligada ou ausente", () => {
    const queues = emptyTodayQueues();
    queues.transferred.push(MOCK_LEAD_CARDS[0] as LeadCardModel);
    state.today = today({ queues, postsaleEnabled: false });
    renderPage();
    expect(screen.queryByRole("heading", { name: /Pós-venda/ })).not.toBeInTheDocument();
  });

  it("mostra a fila de pós-venda quando habilitada", () => {
    const queues = emptyTodayQueues();
    const item = MOCK_POSTSALE[0];
    queues.postsale.push({
      leadId: item?.leadId ?? MOCK_LEAD_ID,
      contactName: "Ana Souza",
      contactNumber: null,
      productCode: "MOBIMEDICAL",
      stageName: null,
      queue: "postsale",
      primaryAction: "open",
      reason: item?.detail ?? "",
      dueAt: null,
      conversationId: null,
      unread: 0,
    });
    state.today = today({ queues, postsaleEnabled: true });
    renderPage();
    expect(screen.getByRole("heading", { name: /Pós-venda/ })).toBeInTheDocument();
  });

  it("estado de carregamento mostra esqueleto", () => {
    state.today = today({ isLoading: true });
    renderPage();
    expect(screen.getByRole("status", { name: "Carregando o seu dia" })).toBeInTheDocument();
  });

  it("estado vazio diz o próximo passo", () => {
    state.today = today({});
    renderPage();
    expect(screen.getByText("Tudo em dia")).toBeInTheDocument();
    expect(screen.getAllByRole("button", { name: "Nova venda" }).length).toBeGreaterThan(0);
  });

  it("estado de erro oferece tentar novamente", () => {
    state.today = today({ isError: true });
    renderPage();
    expect(screen.getByRole("button", { name: /Tentar novamente/i })).toBeInTheDocument();
  });

  it("sem meta no mês mostra texto claro", () => {
    state.month = { ...monthOk, goalCents: 0, percent: null, commissionCents: null };
    state.today = today({});
    renderPage();
    expect(screen.getByText(/Meta ainda não definida pela supervisão/)).toBeInTheDocument();
  });
});

void MOCK_EMPRESA_ID;
