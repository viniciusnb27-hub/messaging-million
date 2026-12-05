import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { cleanup, render, screen, waitFor } from "@testing-library/react";
import type { ReactNode } from "react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import {
  ActionHistoryCard,
  QuickRepliesCard,
  SellerAgendaCard,
  TeamRankingCard,
} from "@/components/eva/SellerToolsPanels";
import {
  describeLeadAction,
  fetchFranchiseCommission,
  fetchQuickReplies,
} from "@/lib/eva/seller-tools-client";

const mocks = vi.hoisted(() => ({ rpc: vi.fn() }));
vi.mock("@/integrations/supabase/client", () => ({
  supabase: { rpc: (name: string, args: unknown) => mocks.rpc(name, args) },
}));

function wrap(node: ReactNode) {
  const client = new QueryClient({ defaultOptions: { queries: { retry: false } } });
  return render(<QueryClientProvider client={client}>{node}</QueryClientProvider>);
}

beforeEach(() => mocks.rpc.mockReset());
afterEach(() => cleanup());

describe("ferramentas do vendedor (F12)", () => {
  it("esconde todos os cartões enquanto a flag está desligada", async () => {
    mocks.rpc.mockResolvedValue({ data: { enabled: false, items: [] }, error: null });
    const { container } = wrap(
      <>
        <QuickRepliesCard empresaId="e1" />
        <SellerAgendaCard empresaId="e1" leads={[]} />
        <TeamRankingCard empresaId="e1" />
        <ActionHistoryCard empresaId="e1" />
      </>,
    );
    await waitFor(() => expect(mocks.rpc).toHaveBeenCalledTimes(4));
    await Promise.resolve();
    expect(container.textContent).toBe("");
  });

  it("mostra o ranking com a meta padrão e marca a própria pessoa", async () => {
    mocks.rpc.mockResolvedValue({
      data: {
        enabled: true,
        defaultGoalCents: 500000,
        items: [
          {
            position: 1,
            userId: "u1",
            name: "Juliana",
            receivedCents: 250000,
            goalCents: 500000,
            goalSource: "padrao_franquia",
            attainmentPercent: 50,
            isMe: true,
          },
        ],
      },
      error: null,
    });
    wrap(<TeamRankingCard empresaId="e1" />);
    expect(await screen.findByText(/Juliana \(você\)/)).toBeTruthy();
    expect(screen.getByText(/50%/)).toBeTruthy();
    expect(mocks.rpc).toHaveBeenCalledWith("eva_team_ranking", { p_empresa_id: "e1" });
  });

  it("mostra o histórico distinguindo a Eva do vendedor", async () => {
    mocks.rpc.mockResolvedValue({
      data: {
        enabled: true,
        items: [
          {
            id: "a1",
            createdAt: "2026-10-29T12:00:00Z",
            source: "eva",
            action: "stage_changed",
            actorUserId: null,
            actorName: null,
            actorKind: "eva",
            leadId: "l1",
            contactName: "Maria",
          },
        ],
      },
      error: null,
    });
    wrap(<ActionHistoryCard empresaId="e1" />);
    expect(await screen.findByText(/mudou a etapa/)).toBeTruthy();
    expect(screen.getByText("Eva")).toBeTruthy();
  });

  it("só permite editar quando o banco diz que pode", async () => {
    mocks.rpc.mockResolvedValue({
      data: {
        enabled: true,
        canEdit: false,
        items: [{ id: "q1", teamId: null, title: "Boas-vindas", body: "Olá!", active: true }],
      },
      error: null,
    });
    wrap(<QuickRepliesCard empresaId="e1" />);
    expect(await screen.findByText("Boas-vindas")).toBeTruthy();
    expect(screen.queryByText("Novo modelo")).toBeNull();
    expect(screen.queryByText("Editar")).toBeNull();
  });

  it("tolera resposta incompleta e função ausente", async () => {
    mocks.rpc.mockResolvedValueOnce({ data: null, error: null });
    expect((await fetchQuickReplies("e1")).items).toEqual([]);
    mocks.rpc.mockResolvedValueOnce({ data: null, error: { message: "não existe" } });
    expect(await fetchFranchiseCommission("e1")).toBeNull();
    mocks.rpc.mockResolvedValueOnce({ data: { enabled: false }, error: null });
    expect(await fetchFranchiseCommission("e1")).toBeNull();
    expect(describeLeadAction("desconhecida")).toBe("registrou uma ação");
  });
});
