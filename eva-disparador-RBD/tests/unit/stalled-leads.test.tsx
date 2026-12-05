import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { cleanup, render, screen } from "@testing-library/react";
import { afterEach, describe, expect, it, vi } from "vitest";
import { StalledLeadsPanel } from "@/components/eva/ads/StalledLeadsPanel";
import { parseStalledLeads, waitingText } from "@/lib/eva/stalled-leads";

const mocks = vi.hoisted(() => ({ fetch: vi.fn() }));
vi.mock("@/lib/eva/stalled-leads", async (importOriginal) => {
  const actual = await importOriginal<typeof import("@/lib/eva/stalled-leads")>();
  return { ...actual, fetchStalledLeads: mocks.fetch };
});

function mount() {
  const client = new QueryClient({ defaultOptions: { queries: { retry: false } } });
  return render(
    <QueryClientProvider client={client}>
      <StalledLeadsPanel empresaId="empresa-1" />
    </QueryClientProvider>,
  );
}

afterEach(() => {
  cleanup();
  mocks.fetch.mockReset();
});

describe("Contatos parados", () => {
  it("traduz o tempo de espera", () => {
    expect(waitingText(7)).toBe("7 min");
    expect(waitingText(180)).toBe("3 h");
    expect(waitingText(2880)).toBe("2 dias");
  });

  it("lê o retorno do banco com defaults defensivos", () => {
    expect(parseStalledLeads(null)).toEqual([]);
    const [row] = parseStalledLeads([{ touch_id: "t1", channel: "SITE", minutes_waiting: "9" }]);
    expect(row.minutesWaiting).toBe(9);
    expect(row.reasonLabel).toBe("Motivo não informado");
  });

  it("mostra o motivo em português", async () => {
    mocks.fetch.mockResolvedValue(
      parseStalledLeads([
        {
          touch_id: "t1",
          channel: "ANUNCIO_META",
          campaign: "black",
          minutes_waiting: 42,
          reason_code: "queued",
          reason_label: "Primeira mensagem na fila, ainda não enviada",
        },
      ]),
    );
    mount();
    expect(await screen.findByTestId("stalled-leads")).toBeTruthy();
    expect(
      screen.getAllByText("Primeira mensagem na fila, ainda não enviada").length,
    ).toBeGreaterThan(0);
    expect(screen.getAllByText("42 min").length).toBeGreaterThan(0);
  });

  it("sem leads parados mostra o estado vazio", async () => {
    mocks.fetch.mockResolvedValue([]);
    mount();
    expect(await screen.findByTestId("stalled-leads-empty")).toBeTruthy();
  });

  it("no erro mostra aviso em português com Tentar novamente", async () => {
    mocks.fetch.mockRejectedValue(new Error("boom"));
    mount();
    expect(await screen.findByRole("button", { name: "Tentar novamente" })).toBeTruthy();
    expect(screen.queryByText(/boom/)).toBeNull();
  });
});
