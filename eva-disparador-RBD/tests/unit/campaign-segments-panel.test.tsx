import { cleanup, fireEvent, render, screen, waitFor, within } from "@testing-library/react";
import { afterEach, describe, expect, it, vi } from "vitest";
import { CampaignSegmentsPanel } from "@/components/eva/campaigns/CampaignSegmentsPanel";
import {
  liveSegments,
  type CampaignSegmentLive,
} from "@/components/eva/campaigns/campaign-segments-types";

vi.mock("sonner", () => ({ toast: { success: vi.fn(), error: vi.fn() } }));
vi.mock("@/integrations/supabase/client", () => ({ supabase: { rpc: vi.fn() } }));

afterEach(cleanup);

const seg = (over: Partial<CampaignSegmentLive>): CampaignSegmentLive => ({
  segmento: "mei",
  status: "idle",
  total: 200,
  pending: 200,
  processing: 0,
  sent: 0,
  replied: 0,
  failed: 0,
  cancelled: 0,
  progress: 0,
  ...over,
});

const data = [
  seg({ segmento: "restaurante", status: "completed", total: 50, pending: 0, progress: 100 }),
  seg({ segmento: "b2b", status: "running", total: 100, pending: 60, processing: 0, progress: 40 }),
  seg({ segmento: "mei" }),
];

describe("CampaignSegmentsPanel", () => {
  it("mostra barra, contagens e status por segmento, na ordem MEI, B2B, Restaurante", () => {
    render(<CampaignSegmentsPanel segments={data} onControl={vi.fn()} />);
    const titles = screen.getAllByRole("heading", { level: 3 }).map((h) => h.textContent);
    expect(titles).toEqual(["MEI", "B2B Empresa", "Restaurante"]);

    const b2b = within(screen.getByTestId("segment-b2b"));
    expect(b2b.getByRole("progressbar")).toHaveAttribute("aria-valuenow", "40");
    expect(b2b.getByText(/40 disparados · 60 faltam/)).toBeTruthy();
    expect(b2b.getByText("Disparando")).toBeTruthy();
    expect(within(screen.getByTestId("segment-mei")).getByText("Parado")).toBeTruthy();
    expect(within(screen.getByTestId("segment-restaurante")).getByText("Concluído")).toBeTruthy();
  });

  it("segmento parado inicia só após confirmar; rodando pausa direto", async () => {
    const onControl = vi.fn().mockResolvedValue({});
    render(<CampaignSegmentsPanel segments={data} onControl={onControl} />);

    fireEvent.click(screen.getByRole("button", { name: "Iniciar MEI" }));
    expect(onControl).not.toHaveBeenCalled();
    fireEvent.click(await screen.findByRole("button", { name: "Iniciar" }));
    await waitFor(() => expect(onControl).toHaveBeenCalledWith("mei", "start"));

    fireEvent.click(screen.getByRole("button", { name: "Pausar B2B Empresa" }));
    await waitFor(() => expect(onControl).toHaveBeenCalledWith("b2b", "pause"));
  });

  it("Iniciar todos confirma e Pausar todos pausa direto", async () => {
    const onControl = vi.fn().mockResolvedValue({});
    render(<CampaignSegmentsPanel segments={data} onControl={onControl} />);

    fireEvent.click(screen.getByRole("button", { name: /Iniciar todos/ }));
    fireEvent.click(await screen.findByRole("button", { name: "Iniciar todos", hidden: false }));
    await waitFor(() => expect(onControl).toHaveBeenCalledWith("all", "start"));

    fireEvent.click(screen.getByRole("button", { name: /Pausar todos/ }));
    await waitFor(() => expect(onControl).toHaveBeenCalledWith("all", "pause"));
  });

  it("sem segmentos não renderiza nada", () => {
    const { container } = render(<CampaignSegmentsPanel segments={[]} onControl={vi.fn()} />);
    expect(container).toBeEmptyDOMElement();
    expect(liveSegments({ totals: {} })).toEqual([]);
  });
});

describe("cartão: sem WhatsApp", () => {
  it("mostra 'Z sem WhatsApp' só quando noWhatsapp > 0", () => {
    render(
      <CampaignSegmentsPanel
        segments={[seg({ segmento: "mei", noWhatsapp: 1234 }), seg({ segmento: "b2b" })]}
        onControl={vi.fn()}
      />,
    );
    expect(within(screen.getByTestId("segment-mei")).getByText(/1\.234 sem WhatsApp/)).toBeTruthy();
    expect(within(screen.getByTestId("segment-b2b")).queryByText(/sem WhatsApp/)).toBeNull();
  });
});
