import { cleanup, render, screen } from "@testing-library/react";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { afterEach, describe, expect, it, vi } from "vitest";
import { YattaAcademyPanel } from "@/components/eva/YattaAcademyPanel";
import type { YattaAcademyProgressRow } from "@/lib/eva/yatta-academy";

const mocks = vi.hoisted(() => ({ rpc: vi.fn(), invoke: vi.fn() }));
vi.mock("@/integrations/supabase/client", () => ({
  supabase: { rpc: mocks.rpc, functions: { invoke: mocks.invoke } },
}));

function row(overrides: Partial<YattaAcademyProgressRow>): YattaAcademyProgressRow {
  return {
    seller_user_id: "seller-a",
    seller_name: "Ana",
    trilha: "MOBIMEDICAL",
    enrolled: true,
    modules_total: 2,
    modules_completed: 1,
    lessons_completed: 2,
    last_activity_at: "2026-10-23T12:00:00Z",
    score_total: 72,
    current_level: 2,
    approved: false,
    certified_at: null,
    ...overrides,
  };
}

function renderWith(props: {
  viewerUserId?: string;
  viewerIsSeller?: boolean;
  viewerName?: string;
}) {
  const client = new QueryClient({ defaultOptions: { queries: { retry: false } } });
  return render(
    <QueryClientProvider client={client}>
      <YattaAcademyPanel empresaId="empresa-1" mode="self" {...props} />
    </QueryClientProvider>,
  );
}

afterEach(() => {
  cleanup();
  mocks.rpc.mockReset();
  mocks.invoke.mockReset();
});

describe("Academy: linhas e erro por papel (F50-J)", () => {
  it("mostra o nome de cada vendedor e Você só na linha do próprio usuário", async () => {
    mocks.rpc.mockResolvedValue({
      data: [row({}), row({ seller_user_id: "seller-b", seller_name: "Bia" })],
      error: null,
    });
    renderWith({ viewerUserId: "seller-b" });
    expect(await screen.findByText("Ana")).toBeTruthy();
    expect(screen.getByText("Você")).toBeTruthy();
    expect(screen.queryByText("Bia")).toBeNull();
  });

  it("usa o nome do perfil quando a RPC não devolve o nome", async () => {
    mocks.rpc.mockResolvedValue({
      data: [row({ seller_user_id: "seller-c", seller_name: null })],
      error: null,
    });
    renderWith({ viewerUserId: "outro", viewerName: "Nome do Perfil" });
    expect(await screen.findByText("Nome do Perfil")).toBeTruthy();
  });

  it("vendedor ativo vê só a própria linha, sem a equipe", async () => {
    mocks.rpc.mockResolvedValue({
      data: [row({}), row({ seller_user_id: "seller-b", seller_name: "Bia" })],
      error: null,
    });
    renderWith({ viewerUserId: "seller-b", viewerIsSeller: true });
    expect(await screen.findByText("Você")).toBeTruthy();
    expect(screen.queryByText("Ana")).toBeNull();
  });

  it("não mostra o botão Abrir Academy para nenhum papel", async () => {
    mocks.rpc.mockResolvedValue({ data: [], error: null });
    const seller = renderWith({ viewerIsSeller: true });
    await screen.findByText(/Ninguém da equipe/);
    expect(screen.queryByRole("button", { name: /Abrir Academy/ })).toBeNull();
    seller.unmount();
    renderWith({ viewerIsSeller: false });
    await screen.findByText(/Ninguém da equipe/);
    expect(screen.queryByRole("button", { name: /Abrir Academy/ })).toBeNull();
  });
});
