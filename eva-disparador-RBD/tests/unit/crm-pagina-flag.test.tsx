import { cleanup, render, screen, waitFor } from "@testing-library/react";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { MemoryRouter } from "react-router-dom";
import { afterEach, describe, expect, it, vi } from "vitest";
import CrmPage from "@/pages/CrmPage";

// Página inteira do CRM com a flag eva.crm_funnel_phases LIGADA e DESLIGADA (Trem 47 / F5a).
const state = vi.hoisted(() => ({
  flagOn: false,
  clevel: false,
  rpcCalls: [] as string[],
}));

const PIPELINES = [
  { id: "p-old", name: "Mobimedical antigo", owner_id: "u", position: 0, created_at: "2026-01-01" },
  {
    id: "p-com",
    name: "Comercial MobiMedical",
    owner_id: "u",
    position: 1,
    created_at: "2026-01-01",
  },
];
const stageRow = (id: string, pipeline: string, key: string, name: string, position: number) => ({
  id,
  pipeline_id: pipeline,
  name,
  position,
  color: "blue",
  empresa_id: "e1",
  funnel_key: key,
  funnel_block: "VENDA",
  funnel_mode: "LIVRE",
  archived_at: null as string | null,
});
const STAGE_ROWS = [
  {
    ...stageRow("o1", "p-old", "NOVO_LEAD", "Etapa antiga", 0),
    funnel_key: null,
    funnel_block: null,
  },
  stageRow("s1", "p-com", "NOVO_LEAD", "Novo lead", 0),
  stageRow("s2", "p-com", "PERDIDO", "Perdido", 1),
  { ...stageRow("s3", "p-com", "COM_VENDEDOR", "Com vendedor", 2), archived_at: "2026-10-29" },
];
const LEAD = {
  id: "l1",
  empresa_id: "e1",
  pipeline_id: "p-com",
  stage_id: "s1",
  conversation_id: null,
  contact_name: "Maria Souza",
  contact_number: "5511999990000",
  primary_email: null,
  lifecycle_status: "active",
  assigned_seller_id: null,
  lead_queue_id: null,
  claimed_from_queue_id: null,
  claimed_at: null,
  value: null,
  notes: "",
  position: 0,
  created_at: "2026-10-28T10:00:00Z",
  updated_at: "2026-10-28T10:00:00Z",
  erp_sync_status: "pending",
  erp_last_error: null,
};

vi.mock("@/integrations/supabase/client", () => {
  const table = (name: string) => {
    const result = {
      data:
        name === "pipelines"
          ? PIPELINES
          : name === "pipeline_stages"
            ? STAGE_ROWS
            : name === "profiles"
              ? { id: "u", name: "Ana", email: "a@x", active: true }
              : [],
      error: null,
    };
    const chain: Record<string, unknown> = {};
    for (const method of ["select", "is", "order", "in", "eq", "limit", "gte", "lte"]) {
      chain[method] = () => chain;
    }
    chain.maybeSingle = () => Promise.resolve(result);
    chain.then = (resolve: (value: unknown) => unknown) => Promise.resolve(result).then(resolve);
    return chain;
  };
  const channel = { on: () => channel, subscribe: () => channel };
  return {
    supabase: {
      from: table,
      rpc: (name: string) => {
        state.rpcCalls.push(name);
        return Promise.resolve({
          data:
            name === "crm_search_leads_filtered"
              ? [LEAD]
              : name === "eva_funnel_lead_profiles"
                ? [{ lead_id: "l1", valor_cents: 14990, valor_origem: "plano_padrao" }]
                : name === "eva_funnel13_status"
                  ? { applied: false, appliedAt: null, flagOn: true }
                  : [],
          error: null,
        });
      },
      functions: { invoke: () => Promise.resolve({ data: { sellers: [] }, error: null }) },
      auth: { getUser: () => Promise.resolve({ data: { user: { id: "u" } } }) },
      channel: () => channel,
      removeChannel: () => {},
    },
  };
});
vi.mock("@/hooks/useUserRole", () => ({
  useUserRole: () => ({
    isAdmin: false,
    isCLevel: state.clevel,
    role: "seller",
    roles: ["seller"],
  }),
}));
vi.mock("@/hooks/useEvaV11Runtime", () => ({
  useEvaV11Runtime: () => ({
    data: { featureFlags: { "eva.crm_funnel_phases": state.flagOn } },
    isLoading: false,
  }),
}));
vi.mock("sonner", () => ({ toast: { success: vi.fn(), error: vi.fn() } }));

afterEach(() => {
  cleanup();
  state.rpcCalls = [];
  state.clevel = false;
});

function renderPage() {
  const client = new QueryClient({ defaultOptions: { queries: { retry: false } } });
  return render(
    <QueryClientProvider client={client}>
      <MemoryRouter>
        <CrmPage />
      </MemoryRouter>
    </QueryClientProvider>,
  );
}

describe("CrmPage com a flag do funil inteligente", () => {
  it("flag DESLIGADA: tela como hoje, sem RPC eva_funnel_* e com todos os funis", async () => {
    state.flagOn = false;
    renderPage();
    expect(await screen.findByText("Etapa antiga")).toBeTruthy();
    expect(screen.queryByTestId("crm-funil-inteligente")).toBeNull();
    expect(screen.queryByTestId("crm-card-enxuto")).toBeNull();
    expect(screen.queryByTestId("crm-fase-atrair")).toBeNull();
    expect(screen.queryByText("Precisa de você")).toBeNull();
    expect(state.rpcCalls.filter((name) => name.startsWith("eva_funnel_"))).toEqual([]);
    // O seletor não foi forçado para o Comercial MobiMedical: o funil antigo segue aberto.
    expect(screen.getByLabelText("Funil").textContent).toContain("Mobimedical antigo");
  });

  it("flag LIGADA: abas, filtros rápidos e as fases; COM_VENDEDOR arquivada não é coluna", async () => {
    state.flagOn = true;
    renderPage();
    expect(await screen.findByTestId("crm-funil-inteligente")).toBeTruthy();
    await waitFor(() =>
      expect(screen.getByRole("combobox", { name: "Funil" }).textContent).toContain(
        "Comercial MobiMedical",
      ),
    );
    expect(screen.getByTestId("aba-precisa-de-voce")).toBeTruthy();
    expect(screen.getByTestId("filtro-quentes")).toBeTruthy();
    await waitFor(() => expect(screen.getByTestId("crm-fase-atrair")).toBeTruthy());
    expect(screen.getByTestId("crm-fase-saida")).toBeTruthy();
    expect(screen.queryByText("Com vendedor")).toBeNull();
    await waitFor(() => expect(state.rpcCalls).toContain("eva_funnel_lead_profiles"));
    // O lead não tem valor; o card mostra o que o banco calculou (plano padrão).
    expect(await screen.findByText(/149,90/)).toBeTruthy();
    expect(screen.queryByText("Sem valor")).toBeNull();
    expect(screen.queryByTestId("crm-funil13")).toBeNull();
  });

  it("Diretoria vê o botão do funil de 13 etapas; os outros não", async () => {
    state.flagOn = false;
    state.clevel = true;
    renderPage();
    expect(await screen.findByTestId("crm-funil13")).toBeTruthy();
    expect(screen.getByTestId("crm-funil13-botao").textContent).toBe("Aplicar");
  });
});
