// @vitest-environment jsdom
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { cleanup, render, screen, waitFor } from "@testing-library/react";
import { MemoryRouter } from "react-router-dom";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

const rpc = vi.fn();
vi.mock("@/integrations/supabase/client", () => ({
  supabase: { rpc: (...a: unknown[]) => rpc(...a) },
}));

const runtime = vi.hoisted(() => ({ flags: {} as Record<string, boolean> }));
vi.mock("@/hooks/useEvaV11Runtime", () => ({
  useEvaV11Runtime: () => ({
    isLoading: false,
    isError: false,
    data: {
      empresaId: "emp-1",
      primaryBusinessUnitId: "bu-1",
      roles: ["franchise_manager"],
      capabilities: [],
      featureFlags: runtime.flags,
    },
  }),
}));
vi.mock("@/lib/eva/revenda-client", () => ({
  describeRevendaError: () => "erro",
  useReassignRevendaLead: () => ({ mutateAsync: vi.fn() }),
  useRevendaWorkspace: () => ({
    isLoading: false,
    isError: false,
    data: {
      unit: { id: "bu-1", name: "Unidade", code: "U1", salesReady: true },
      teams: [],
      sellers: [{ userId: "s1", name: "Vendedora", active: true, salaryCents: null }],
      leads: [
        { id: "l1", name: "Lead Um", status: "active", sellerUserId: "s1" },
        { id: "l2", name: "Lead Dois", status: "converted", sellerUserId: null },
      ],
      customers: [],
      plans: [],
      shareBasisStatus: "ok",
      products: [],
    },
  }),
}));
vi.mock("@/components/eva/LeadOwnershipPortfolio", () => ({ LeadOwnershipPortfolio: () => null }));

import FranquiaRevendaV11Page from "@/pages/v11/FranquiaRevendaV11Page";
import { parseLeadFunilProfiles } from "@/lib/eva/franquia-leads-funil";

function renderPage() {
  const client = new QueryClient({ defaultOptions: { queries: { retry: false } } });
  return render(
    <QueryClientProvider client={client}>
      <MemoryRouter>
        <FranquiaRevendaV11Page tab="leads" />
      </MemoryRouter>
    </QueryClientProvider>,
  );
}

describe("leads da franquia com as etapas novas", () => {
  afterEach(cleanup);
  beforeEach(() => {
    rpc.mockReset();
    runtime.flags = {};
  });

  it("flag desligada: tela de hoje, sem consultar o funil", () => {
    renderPage();
    expect(screen.getByText("Em andamento")).toBeTruthy();
    expect(screen.getByText("Convertido")).toBeTruthy();
    expect(rpc).not.toHaveBeenCalled();
  });

  it("flag ligada: etapa nova e selo de status, sem Convertido nem Em andamento", async () => {
    runtime.flags = { "eva.crm_funnel_phases": true };
    rpc.mockImplementation((name: string) => {
      if (name === "eva_funnel_lead_profiles") {
        return Promise.resolve({
          data: [
            { lead_id: "l1", funnel_key: "DEGUSTACAO", fase: "EXPERIMENTAR", com_vendedor: true },
            { lead_id: "l2", funnel_key: "AGUARDANDO_PAGAMENTO", fase: "CONVERTER" },
          ],
          error: null,
        });
      }
      return Promise.resolve({
        data: [{ lead_id: "l2", chave: "PIX_PENDENTE", rotulo: "PIX pendente", em: null }],
        error: null,
      });
    });
    renderPage();
    await waitFor(() =>
      expect(screen.getByText("Experimentar · Degustação liberada")).toBeTruthy(),
    );
    expect(screen.getByText("Converter · Aguardando pagamento inicial")).toBeTruthy();
    expect(screen.getByText("PIX pendente")).toBeTruthy();
    expect(screen.getByText("Com vendedor")).toBeTruthy();
    expect(screen.queryByText("Convertido")).toBeNull();
    expect(screen.queryByText("Em andamento")).toBeNull();
  });

  it("flag ligada e RPC ainda não publicada: mostra 'Sem etapa', nunca o status antigo", async () => {
    runtime.flags = { "eva.crm_funnel_phases": true };
    rpc.mockResolvedValue({
      data: null,
      error: { code: "PGRST202", message: "could not find the function" },
    });
    renderPage();
    await waitFor(() => expect(screen.getAllByText("Sem etapa").length).toBe(2));
    expect(screen.queryByText("Convertido")).toBeNull();
  });

  it("lê o perfil com defesa contra lixo", () => {
    const mapa = parseLeadFunilProfiles([
      { lead_id: "a", funnel_key: "cliente_ativo", fase: "cliente" },
      { funnel_key: "NOVO_LEAD" },
      null,
    ]);
    expect(mapa.size).toBe(1);
    expect(mapa.get("a")?.etapa).toBe("Cliente ativo");
    expect(parseLeadFunilProfiles("x").size).toBe(0);
  });
});
