import { cleanup, fireEvent, render, screen, waitFor, within } from "@testing-library/react";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { afterEach, describe, expect, it, vi } from "vitest";

const { rpc } = vi.hoisted(() => ({ rpc: vi.fn() }));
vi.mock("@/integrations/supabase/client", () => ({ supabase: { rpc } }));
vi.mock("sonner", () => ({ toast: { success: vi.fn(), error: vi.fn() } }));

import {
  CampaignLotesPanel,
  segmentoProgress,
} from "@/components/eva/campaigns/CampaignLotesPanel";
import {
  canPause,
  canPlay,
  groupLotes,
  type LoteRow,
  type LotesOverview,
} from "@/lib/eva/campaigns/campanhas-lotes";

const lote = (overrides: Partial<LoteRow>): LoteRow => ({
  id: `l-${Math.random()}`,
  uf: "PR",
  cidade: "Curitiba",
  segmento: "mei",
  numero: 1,
  name: "PR · Curitiba · MEI · Lote 01",
  status: "pending",
  total: 5000,
  pending: 5000,
  sent: 0,
  replied: 0,
  failed: 0,
  optouts: 0,
  ...overrides,
});

const overview = (overrides: Partial<LotesOverview> = {}): LotesOverview => ({
  sequenceEnabled: true,
  canControl: true,
  series: [
    {
      uf: "PR",
      cidade: "Curitiba",
      segmento: "mei",
      status: "running",
      blocked: false,
      lastBlock: null,
    },
    {
      uf: "PR",
      cidade: "Curitiba",
      segmento: "b2b",
      status: "idle",
      blocked: true,
      lastBlock: null,
    },
  ],
  lotes: [
    lote({
      id: "a1",
      numero: 1,
      status: "completed",
      pending: 0,
      sent: 4800,
      replied: 120,
      optouts: 9,
    }),
    lote({
      id: "a2",
      numero: 2,
      status: "running",
      pending: 3000,
      sent: 2000,
      replied: 40,
      optouts: 3,
    }),
    lote({ id: "a3", numero: 3, status: "pending" }),
    lote({ id: "b1", segmento: "b2b", name: "PR · Curitiba · B2B · Lote 01" }),
    lote({ id: "s1", uf: "SC", cidade: "Joinville", name: "SC · Joinville · MEI · Lote 01" }),
  ],
  ...overrides,
});

describe("campanhas por lotes: agrupamento", () => {
  it("agrupa por estado e cidade, com lote atual/total e somas", () => {
    const grouped = groupLotes(overview());
    expect([...grouped.keys()].sort()).toEqual(["PR", "SC"]);
    const mei = grouped.get("PR")![0].segmentos.find((s) => s.segmento === "mei")!;
    expect(mei).toMatchObject({ atual: 2, totalLotes: 3, sent: 6800, replied: 160, optouts: 12 });
    expect(segmentoProgress(mei)).toBe(Math.round((100 * (5000 + 2000)) / 15000));
  });

  it("B2B vem bloqueado mesmo sem linha de série e não libera o play", () => {
    const grouped = groupLotes(overview({ series: [] }));
    const b2b = grouped.get("PR")![0].segmentos.find((s) => s.segmento === "b2b")!;
    expect(b2b.blocked).toBe(true);
    expect(canPlay(b2b, true)).toBe(false);
  });

  it("play só com lote a iniciar; pausa só com série rodando; sem permissão nenhum", () => {
    const [mei] = groupLotes(overview()).get("PR")![0].segmentos;
    expect(canPlay(mei, true)).toBe(false); // já rodando
    expect(canPause(mei, true)).toBe(true);
    expect(canPause(mei, false)).toBe(false);
    const idle = groupLotes(overview({ series: [] })).get("SC")![0].segmentos[0];
    expect(canPlay(idle, true)).toBe(true);
    expect(canPlay(idle, false)).toBe(false);
  });
});

function renderPanel() {
  const client = new QueryClient({ defaultOptions: { queries: { retry: false } } });
  return render(
    <QueryClientProvider client={client}>
      <CampaignLotesPanel empresaId="e1" />
    </QueryClientProvider>,
  );
}

afterEach(() => {
  cleanup();
  rpc.mockReset();
});

describe("tela de campanhas por cidade", () => {
  it("mostra abas por estado e o B2B como não disparar ainda, com play bloqueado", async () => {
    rpc.mockResolvedValue({ data: overview(), error: null });
    renderPanel();
    expect(await screen.findByRole("tab", { name: /PR \(1\)/ })).toBeTruthy();
    expect(screen.getByRole("tab", { name: /SC \(1\)/ })).toBeTruthy();
    expect(screen.getByRole("tab", { name: /RS \(0\)/ })).toBeTruthy();
    const b2b = screen.getByTestId("lote-PR-Curitiba-b2b");
    expect(within(b2b).getByText(/Não disparar ainda/)).toBeTruthy();
    expect(
      (within(b2b).getByRole("button", { name: /Play B2B/ }) as HTMLButtonElement).disabled,
    ).toBe(true);
    const mei = screen.getByTestId("lote-PR-Curitiba-mei");
    expect(within(mei).getByText(/Lote 2\/3/)).toBeTruthy();
    expect(within(mei).getByText(/6\.800 enviados/)).toBeTruthy();
  });

  it("abrir a cidade lista os lotes", async () => {
    rpc.mockResolvedValue({ data: overview(), error: null });
    renderPanel();
    const card = await screen.findByTestId("cidade-PR-Curitiba");
    expect(within(card).queryByText("Lote 03")).toBeNull();
    fireEvent.click(within(card).getByRole("button", { name: /^s*Curitiba/ }));
    expect(within(card).getByText("Lote 03")).toBeTruthy();
  });

  it("pausa chama o controle da série; o play do B2B nunca é enviado", async () => {
    rpc.mockImplementation(async (fn: string) =>
      fn === "eva_campanhas_lotes_overview"
        ? { data: overview(), error: null }
        : { data: { status: "paused" }, error: null },
    );
    renderPanel();
    const mei = await screen.findByTestId("lote-PR-Curitiba-mei");
    fireEvent.click(within(mei).getByRole("button", { name: /Pausar MEI Curitiba/ }));
    await waitFor(() =>
      expect(rpc).toHaveBeenCalledWith("eva_campanhas_lotes_control", {
        p_empresa_id: "e1",
        p_uf: "PR",
        p_cidade: "Curitiba",
        p_segmento: "mei",
        p_action: "pause",
      }),
    );
    const b2b = screen.getByTestId("lote-PR-Curitiba-b2b");
    fireEvent.click(within(b2b).getByRole("button", { name: /Play B2B/ }));
    expect(
      rpc.mock.calls.some(([, args]) => (args as { p_action?: string })?.p_action === "start"),
    ).toBe(false);
  });

  it("sem permissão de dono, play e pausa ficam desligados", async () => {
    rpc.mockResolvedValue({ data: overview({ canControl: false }), error: null });
    renderPanel();
    const mei = await screen.findByTestId("lote-PR-Curitiba-mei");
    expect(
      (within(mei).getByRole("button", { name: /Pausar MEI/ }) as HTMLButtonElement).disabled,
    ).toBe(true);
  });
});
