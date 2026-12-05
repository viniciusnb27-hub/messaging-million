import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { afterEach, describe, expect, it, vi } from "vitest";
import { toast } from "sonner";
import LeadVaultPage from "@/pages/LeadVaultPage";
import { mockLeadDataClient, LEAD_VAULT_PRESETS } from "@/lib/eva/lead-vault/mock-client";
import { DEFAULT_LEAD_VAULT_FILTERS } from "@/lib/eva/lead-vault/types";

vi.mock("sonner", () => ({ toast: { success: vi.fn(), info: vi.fn() } }));

const createClient = () => ({
  getOverview: () => mockLeadDataClient.getOverview(),
  getSample: mockLeadDataClient.getSample.bind(mockLeadDataClient),
  exactCount: mockLeadDataClient.exactCount.bind(mockLeadDataClient),
  previewSegment: vi.fn(mockLeadDataClient.previewSegment.bind(mockLeadDataClient)),
});

describe("Lead Vault local actions", () => {
  afterEach(() => {
    cleanup();
    vi.clearAllMocks();
    vi.unstubAllGlobals();
  });

  it("saves and restores only filters in component memory without network calls", async () => {
    const fetchSpy = vi.fn();
    vi.stubGlobal("fetch", fetchSpy);
    const client = createClient();
    const preview = client.previewSegment;
    const { unmount } = render(<LeadVaultPage client={client} />);
    await screen.findByRole("heading", { name: "Lead Vault" });
    fireEvent.click(screen.getByRole("button", { name: "Restaurantes iFood" }));
    await waitFor(() =>
      expect(toast.success).toHaveBeenCalledWith('Preset "Restaurantes iFood" aplicado.'),
    );
    fireEvent.click(screen.getByRole("button", { name: "Salvar segmento" }));
    fireEvent.click(screen.getByRole("button", { name: "Motoboys MEI" }));
    await waitFor(() =>
      expect(toast.success).toHaveBeenCalledWith('Preset "Motoboys MEI" aplicado.'),
    );
    fireEvent.mouseDown(screen.getByRole("tab", { name: "Segmentos salvos" }), {
      button: 0,
      ctrlKey: false,
    });
    fireEvent.keyDown(screen.getByRole("tab", { name: "Segmentos salvos" }), { key: "Enter" });
    const restore = await screen.findByRole("button", { name: "Restaurar segmento 1" });
    fireEvent.click(restore);
    await waitFor(() =>
      expect(preview).toHaveBeenLastCalledWith({
        ...DEFAULT_LEAD_VAULT_FILTERS,
        ...LEAD_VAULT_PRESETS[0].filters,
      }),
    );
    expect(fetchSpy).not.toHaveBeenCalled();
    unmount();
    render(<LeadVaultPage client={client} />);
    await screen.findByRole("heading", { name: "Lead Vault" });
    fireEvent.keyDown(screen.getByRole("tab", { name: "Segmentos salvos" }), { key: "Enter" });
    expect(await screen.findByText("Nenhum segmento salvo nesta tela")).toBeInTheDocument();
  });

  it("does not announce preset success when the client fails", async () => {
    const client = createClient();
    const preview = client.previewSegment;
    render(<LeadVaultPage client={client} />);
    await screen.findByRole("heading", { name: "Lead Vault" });
    preview.mockRejectedValueOnce(new Error("PREVIEW_FAILED"));
    fireEvent.click(screen.getByRole("button", { name: "Restaurantes iFood" }));
    await waitFor(() => expect(preview).toHaveBeenCalledTimes(2));
    await screen.findByText(/PREVIEW_FAILED/);
    expect(toast.success).not.toHaveBeenCalled();
  });
});
