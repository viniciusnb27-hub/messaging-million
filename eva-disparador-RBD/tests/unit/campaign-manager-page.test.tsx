import { cleanup, fireEvent, render, screen, waitFor, within } from "@testing-library/react";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { MemoryRouter } from "react-router-dom";
import { afterEach, describe, expect, it, vi } from "vitest";

const { rpc, from } = vi.hoisted(() => ({ rpc: vi.fn(), from: vi.fn() }));
vi.mock("@/integrations/supabase/client", () => ({ supabase: { rpc, from } }));
vi.mock("sonner", () => ({ toast: { success: vi.fn(), error: vi.fn() } }));
vi.mock("@/stores/authStore", () => ({
  useAuthStore: (select: (state: unknown) => unknown) => select({ user: { id: "u1" } }),
}));
vi.mock("@/lib/empresa-selection", () => ({ getSelectedEmpresaId: () => "e1" }));

import CampaignManagerPage from "@/pages/CampaignManagerPage";

const blasts = [
  {
    id: "b1",
    name: "Teste controlado v2",
    status: "paused",
    scheduled_at: null,
    created_at: "2026-10-01",
    total_contacts: 50,
    error_message: null,
    agents: { name: "Agente 4" },
  },
  {
    id: "b2",
    name: "MobiMedical Curitiba",
    status: "running",
    scheduled_at: null,
    created_at: "2026-10-02",
    total_contacts: 100,
    error_message: null,
    agents: { name: "Agente 4" },
  },
  {
    id: "b3",
    name: "Piloto julho",
    status: "completed",
    scheduled_at: null,
    created_at: "2026-07-02",
    total_contacts: 10,
    error_message: null,
    agents: null,
  },
];

/** Encadeamento mínimo do cliente do Supabase: select/eq/is/order/limit → promessa. */
function chain(result: { data: unknown; error: unknown }) {
  const builder: Record<string, unknown> = {};
  for (const method of ["select", "eq", "is", "order", "limit"]) builder[method] = () => builder;
  builder.then = (resolve: (value: unknown) => unknown) => Promise.resolve(result).then(resolve);
  return builder;
}

function setup(lotesEnabled = false) {
  from.mockImplementation((table: string) =>
    chain(table === "blast_campaigns" ? { data: blasts, error: null } : { data: [], error: null }),
  );
  rpc.mockImplementation((fn: string) => {
    if (fn === "eva_blast_campaign_metrics")
      return Promise.resolve({
        data: [{ campaign_id: "b2", sent: 40, replies: 6, closed_customers: 2 }],
        error: null,
      });
    if (fn === "eva_campanhas_lotes_overview")
      return Promise.resolve({
        data: { sequenceEnabled: lotesEnabled, canControl: true, series: [], lotes: [] },
        error: null,
      });
    if (fn === "eva_campaign_archive")
      return Promise.resolve({ data: { replayed: false }, error: null });
    return Promise.resolve({ data: null, error: null });
  });
  const client = new QueryClient({ defaultOptions: { queries: { retry: false } } });
  render(
    <QueryClientProvider client={client}>
      <MemoryRouter initialEntries={["/campaigns"]}>
        <CampaignManagerPage />
      </MemoryRouter>
    </QueryClientProvider>,
  );
}

afterEach(() => {
  cleanup();
  vi.clearAllMocks();
});

describe("Campanhas (/campaigns)", () => {
  it("lista as ativas com status em PT-BR e números, e separa as concluídas", async () => {
    setup();
    expect(await screen.findByText("Teste controlado v2")).toBeTruthy();
    expect(screen.getByRole("tab", { name: "Ativas (2)" })).toBeTruthy();
    expect(screen.getByRole("tab", { name: "Concluídas (1)" })).toBeTruthy();
    const cards = screen.getAllByTestId("campaign-card");
    // Rodando vem antes da pausada.
    expect(within(cards[0]).getByText("MobiMedical Curitiba")).toBeTruthy();
    expect(within(cards[0]).getByText("Rodando")).toBeTruthy();
    expect(within(cards[0]).getByText("40")).toBeTruthy();
    expect(within(cards[1]).getByText("Pausada")).toBeTruthy();
    expect(screen.queryByText("PAUSED")).toBeNull();
    expect(screen.getAllByRole("button", { name: /Nova campanha/ }).length).toBeGreaterThan(0);
  });

  it("com a flag das campanhas por cidade desligada, a aba Por cidade não aparece", async () => {
    setup(false);
    await screen.findByText("Teste controlado v2");
    expect(screen.queryByRole("tab", { name: "Por cidade" })).toBeNull();
  });

  it("com a flag ligada, a aba Por cidade aparece", async () => {
    setup(true);
    expect(await screen.findByRole("tab", { name: "Por cidade" })).toBeTruthy();
  });

  it("arquiva só depois da confirmação e só o que não está rodando", async () => {
    setup();
    await screen.findByText("Teste controlado v2");
    expect(screen.queryByRole("button", { name: "Arquivar MobiMedical Curitiba" })).toBeNull();
    fireEvent.click(screen.getByRole("button", { name: "Arquivar Teste controlado v2" }));
    expect(rpc).not.toHaveBeenCalledWith("eva_campaign_archive", expect.anything());
    fireEvent.click(await screen.findByRole("button", { name: "Arquivar campanha" }));
    await waitFor(() =>
      expect(rpc).toHaveBeenCalledWith("eva_campaign_archive", {
        p_campaign_id: "b1",
        p_kind: "whatsapp",
        p_reason: "Campanha arquivada pela Diretoria na tela Campanhas",
      }),
    );
  });
});
