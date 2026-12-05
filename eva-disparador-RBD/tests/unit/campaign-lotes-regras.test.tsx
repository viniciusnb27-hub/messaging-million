import { cleanup, render, screen, waitFor } from "@testing-library/react";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { afterEach, describe, expect, it, vi } from "vitest";

const { rpc, importAudience, syncOffered } = vi.hoisted(() => ({
  rpc: vi.fn(),
  importAudience: vi.fn(),
  syncOffered: vi.fn(),
}));
vi.mock("@/integrations/supabase/client", () => ({ supabase: { rpc } }));
vi.mock("sonner", () => ({ toast: { success: vi.fn(), error: vi.fn() } }));
vi.mock("@/lib/eva/campaigns/campaign-audience-client", () => ({
  importMeiAudience: importAudience,
  syncOfferedOnSend: syncOffered,
}));

import { CampaignLotesPanel } from "@/components/eva/campaigns/CampaignLotesPanel";
import {
  LOTE_TAMANHO,
  blockLabel,
  cidadeAviso,
  fillLote,
  groupLotes,
  type LoteRow,
  type LotesOverview,
} from "@/lib/eva/campaigns/campanhas-lotes";

const lote = (overrides: Partial<LoteRow>): LoteRow => ({
  id: "l1",
  uf: "PR",
  cidade: "Curitiba",
  segmento: "restaurante",
  numero: 1,
  name: "PR · Curitiba · Restaurante · Lote 01",
  status: "pending",
  total: 5000,
  pending: 5000,
  sent: 0,
  replied: 0,
  failed: 0,
  optouts: 0,
  fillPending: false,
  ...overrides,
});

const overview = (overrides: Partial<LotesOverview> = {}): LotesOverview => ({
  sequenceEnabled: true,
  canControl: true,
  series: [],
  cidades: [{ uf: "PR", cidade: "Curitiba", ddd: "41", chipOk: false }],
  lotes: [lote({})],
  ...overrides,
});

describe("regra 3: DDD local", () => {
  it("avisa 'Falta chip DDD 41' quando nenhum chip conectado tem o DDD da cidade", () => {
    expect(cidadeAviso({ uf: "PR", cidade: "Curitiba", ddd: "41", chipOk: false })).toBe(
      "Falta chip DDD 41",
    );
    expect(cidadeAviso({ uf: "PR", cidade: "Curitiba", ddd: "41", chipOk: true })).toBeNull();
    expect(cidadeAviso({ uf: "PR", cidade: "Cascavel", ddd: null, chipOk: false })).toMatch(/DDD/);
    expect(blockLabel("falta_chip_ddd_47")).toBe("Falta chip DDD 47");
    expect(blockLabel("blocked:falta_chip_ddd_48")).toBe("Falta chip DDD 48");
  });

  it("o aviso vai para a cidade só com a sequência ligada", () => {
    expect(groupLotes(overview()).get("PR")![0].aviso).toBe("Falta chip DDD 41");
    expect(groupLotes(overview({ sequenceEnabled: false })).get("PR")![0].aviso).toBeNull();
  });
});

describe("regra 4 e 2: motivos mostrados na tela", () => {
  it("traduz janela, proporção e espera pelos contatos do próximo lote", () => {
    expect(blockLabel("fora_da_janela")).toMatch(/janela/i);
    expect(blockLabel("proporcao")).toMatch(/60% restaurante, 40% MEI/);
    expect(blockLabel("aguardando_contatos")).toMatch(/próximo lote/);
    expect(blockLabel(null)).toBe("");
  });
});

describe("regra 1: lotes gerados com os melhores ainda não ofertados", () => {
  afterEach(() => {
    importAudience.mockReset();
    syncOffered.mockReset();
    rpc.mockReset();
    cleanup();
  });

  it("busca em pedidos de até 1.000 até 5.000 e avisa o banco no fim", async () => {
    rpc.mockResolvedValue({ data: { contacts: 5000, archived: false }, error: null });
    const importFn = vi.fn().mockResolvedValue({ inserted: 1000, exhausted: false });
    const result = await fillLote(
      { id: "l2", uf: "PR", cidade: "Curitiba", segmento: "restaurante" },
      { importAudience: importFn },
    );
    expect(result.inserted).toBe(LOTE_TAMANHO);
    expect(importFn).toHaveBeenCalledTimes(5);
    expect(importFn.mock.calls[0][0]).toMatchObject({
      campaignId: "l2",
      quantity: 1000,
      segmento: "restaurante",
      filters: { uf: "PR", city: "Curitiba" },
    });
    expect(rpc).toHaveBeenCalledWith("eva_campanhas_lotes_fill_done", { p_campaign_id: "l2" });
  });

  it("para quando o Cofre esgota (sem contato novo) e ainda avisa o banco", async () => {
    rpc.mockResolvedValue({ data: { contacts: 0, archived: true }, error: null });
    const importFn = vi.fn().mockResolvedValue({ inserted: 0, exhausted: true });
    const result = await fillLote(
      { id: "l3", uf: "SC", cidade: "Joinville", segmento: "mei" },
      { importAudience: importFn },
    );
    expect(result.inserted).toBe(0);
    expect(importFn).toHaveBeenCalledTimes(1);
    expect(rpc).toHaveBeenCalledWith("eva_campanhas_lotes_fill_done", { p_campaign_id: "l3" });
  });

  function renderPanel() {
    const client = new QueryClient({ defaultOptions: { queries: { retry: false } } });
    return render(
      <QueryClientProvider client={client}>
        <CampaignLotesPanel empresaId="e1" />
      </QueryClientProvider>,
    );
  }

  it("a tela da Diretoria busca os contatos do lote gerado, só com a sequência ligada", async () => {
    importAudience.mockResolvedValue({ inserted: 10, exhausted: true });
    rpc.mockImplementation(async (fn: string) =>
      fn === "eva_campanhas_lotes_overview"
        ? {
            data: overview({
              lotes: [lote({ id: "g2", numero: 2, total: 0, pending: 0, fillPending: true })],
            }),
            error: null,
          }
        : { data: { contacts: 10, archived: false }, error: null },
    );
    renderPanel();
    await screen.findByText(/Falta chip DDD 41/);
    await waitFor(() => expect(importAudience).toHaveBeenCalledTimes(1));
    expect(importAudience.mock.calls[0][0]).toMatchObject({ campaignId: "g2" });
  });

  it("marca os enviados dos lotes anteriores como ofertados ANTES de buscar o lote novo", async () => {
    const order: string[] = [];
    syncOffered.mockImplementation(async (id: string) => {
      order.push(`sync:${id}`);
      return { marked: order.filter((x) => x.startsWith("sync")).length === 1 ? 40 : 0 };
    });
    importAudience.mockImplementation(async () => {
      order.push("import");
      return { inserted: 10, exhausted: true };
    });
    rpc.mockImplementation(async (fn: string) =>
      fn === "eva_campanhas_lotes_overview"
        ? {
            data: overview({
              lotes: [
                lote({ id: "g1", numero: 1, status: "completed", pending: 0, unmarked: 40 }),
                lote({ id: "g2", numero: 2, total: 0, pending: 0, fillPending: true }),
              ],
            }),
            error: null,
          }
        : { data: { contacts: 10, archived: false }, error: null },
    );
    renderPanel();
    await waitFor(() => expect(importAudience).toHaveBeenCalledTimes(1));
    expect(order.indexOf("sync:g1")).toBeGreaterThanOrEqual(0);
    expect(order.indexOf("sync:g1")).toBeLessThan(order.indexOf("import"));
    expect(syncOffered.mock.calls.every(([id]) => id === "g1")).toBe(true);
  });

  it("com a flag desligada, a tela não busca nada", async () => {
    rpc.mockResolvedValue({
      data: overview({
        sequenceEnabled: false,
        lotes: [lote({ id: "g3", numero: 2, total: 0, pending: 0, fillPending: true })],
      }),
      error: null,
    });
    renderPanel();
    await screen.findByTestId("cidade-PR-Curitiba");
    expect(importAudience).not.toHaveBeenCalled();
    expect(syncOffered).not.toHaveBeenCalled();
    expect(
      (screen.getByRole("button", { name: /Play Restaurante Curitiba/ }) as HTMLButtonElement)
        .disabled,
    ).toBe(true);
  });
});
