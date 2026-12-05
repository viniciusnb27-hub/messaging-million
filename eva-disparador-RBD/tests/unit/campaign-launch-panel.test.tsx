import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { MemoryRouter } from "react-router-dom";
import { afterEach, describe, expect, it, vi } from "vitest";

const { rpc } = vi.hoisted(() => ({ rpc: vi.fn() }));
vi.mock("@/integrations/supabase/client", () => ({ supabase: { rpc } }));
vi.mock("sonner", () => ({ toast: { success: vi.fn(), error: vi.fn() } }));

import { CampaignLaunchPanel } from "@/components/eva/CampaignLaunchPanel";

const chip = (overrides: Record<string, unknown> = {}) => ({
  deviceId: "d1",
  name: "chip01",
  phoneNumber: null,
  status: "connected",
  provider: "uazapi",
  connected: true,
  assigned: true,
  stage: null,
  sends: true,
  dailyLimit: 200,
  sentToday: 0,
  remainingToday: 200,
  replyScope: { kind: "receptive", scopeId: "s1", expiresAt: "2027-01-01T03:00:00.000Z" },
  ...overrides,
});

const preview = (overrides: Record<string, unknown> = {}) => ({
  campaignId: "c1",
  empresaId: "e1",
  name: "Piloto Mobi B2C MEI - Curitiba",
  status: "pending",
  approvalStatus: "draft",
  pauseCode: null,
  agent: { id: "a4", name: "Agente 4", status: "active", personaName: "Eva", companyName: "Mobi" },
  messages: ["Oi {{nome_contato}}!"],
  contacts: { total: 50, pending: 50, processing: 0, sent: 0, unknown: 0 },
  chips: [chip(), chip({ deviceId: "d2", name: "chip02" })],
  sendingChips: 2,
  intervalSeconds: 180,
  paceSeconds: 90,
  dailyCapacity: 400,
  remainingToday: 400,
  window: { start: "09:00", end: "18:00", weekdays: [1, 2, 3, 4, 5], openNow: true },
  scheduledAt: null,
  optOut: { total: 3, last24h: 0, previous24h: 0, limit: 2 },
  effects: { whatsappAllowed: true, replyAllowed: true, whatsappMode: "allowlist" },
  lastLaunch: null,
  checks: [],
  blocked: false,
  ownerCanLaunch: true,
  generatedAt: "2026-10-23T16:00:00.000Z",
  ...overrides,
});

function renderPanel() {
  const client = new QueryClient({ defaultOptions: { queries: { retry: false } } });
  return render(
    <QueryClientProvider client={client}>
      <MemoryRouter>
        <CampaignLaunchPanel campaignId="c1" />
      </MemoryRouter>
    </QueryClientProvider>,
  );
}

afterEach(() => {
  cleanup();
  rpc.mockReset();
});

describe("CampaignLaunchPanel", () => {
  it("shows what goes out, to how many, through which chips and the pace", async () => {
    rpc.mockResolvedValue({ data: preview(), error: null });
    renderPanel();
    expect(await screen.findByText("Pronta para disparar")).toBeTruthy();
    expect(screen.getByText("Oi Maria!")).toBeTruthy();
    expect(screen.getByText("50 contatos")).toBeTruthy();
    expect(screen.getByText("2 de 2")).toBeTruthy();
    expect(screen.getByText(/1 mensagem a cada 1 min 30 s/)).toBeTruthy();
    expect(rpc).toHaveBeenCalledWith("eva_campaign_launch_preview", { p_campaign_id: "c1" });
  });

  it("blocks the button and links the fix when a chip is off the air", async () => {
    rpc.mockResolvedValue({
      data: preview({
        blocked: true,
        sendingChips: 0,
        chips: [chip({ connected: false, sends: false, status: "disconnected", replyScope: null })],
        checks: [
          { code: "no_connected_chip", level: "block", message: "Nenhum chip conectado." },
          { code: "chip_offline", level: "warning", message: "Chip fora", deviceId: "d1" },
        ],
      }),
      error: null,
    });
    renderPanel();
    expect(await screen.findByText("1 bloqueio")).toBeTruthy();
    const button = screen.getByRole("button", { name: /Aprovar e disparar/ });
    expect((button as HTMLButtonElement).disabled).toBe(true);
    const reconnect = screen.getByRole("link", { name: "Reconectar por QR" });
    expect(reconnect.getAttribute("href")).toBe("/devices?reconectar=d1");
  });

  it("sends the opt-out count the owner reviewed when confirming", async () => {
    rpc.mockImplementation(async (fn: string) =>
      fn === "eva_campaign_launch"
        ? {
            data: {
              launchId: "l1",
              campaignId: "c1",
              status: "running",
              paceSeconds: 90,
              sendingChips: 2,
              pendingContacts: 50,
              optoutLimit: 2,
              replayed: false,
            },
            error: null,
          }
        : { data: preview(), error: null },
    );
    renderPanel();
    fireEvent.click(await screen.findByRole("button", { name: /Aprovar e disparar/ }));
    fireEvent.click(await screen.findByRole("button", { name: "Disparar agora" }));
    await waitFor(() =>
      expect(rpc).toHaveBeenCalledWith("eva_campaign_launch", {
        p_campaign_id: "c1",
        p_expected_optouts: 3,
        p_reason: "Aprovado pelo dono na tela da campanha",
      }),
    );
  });

  it("tells a member that only the owner launches", async () => {
    rpc.mockResolvedValue({ data: preview({ ownerCanLaunch: false }), error: null });
    renderPanel();
    expect(
      await screen.findByText("Só o dono (Diretoria no EVA Flow) aprova e dispara."),
    ).toBeTruthy();
  });
});
