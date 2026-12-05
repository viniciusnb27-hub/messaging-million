import { cleanup, render, screen } from "@testing-library/react";
import { afterEach, describe, expect, it, vi } from "vitest";
import type { LeadDataClient } from "@/lib/eva/lead-vault/types";
import LeadVaultPage from "@/pages/LeadVaultPage";

describe("LeadVaultPage runtime boundary", () => {
  afterEach(() => {
    cleanup();
    vi.restoreAllMocks();
    vi.unstubAllGlobals();
  });

  it("renders DEMO_DATA without issuing a network request", async () => {
    const fetchSpy = vi.fn();
    vi.stubGlobal("fetch", fetchSpy);
    render(<LeadVaultPage />);
    expect(await screen.findByRole("heading", { name: "Lead Vault" })).toBeInTheDocument();
    expect(screen.getByText(/DEMO_DATA/)).toBeInTheDocument();
    expect(fetchSpy).not.toHaveBeenCalled();
  });

  it("fails closed when an injected client is unavailable", async () => {
    const unavailable: LeadDataClient = {
      getOverview: () => Promise.reject(new Error("NODE_NOT_CONFIGURED")),
      previewSegment: () => Promise.reject(new Error("NODE_NOT_CONFIGURED")),
      exactCount: () => Promise.reject(new Error("NODE_NOT_CONFIGURED")),
      getSample: () => Promise.reject(new Error("NODE_NOT_CONFIGURED")),
    };
    render(<LeadVaultPage client={unavailable} />);
    expect(await screen.findByRole("alert")).toHaveTextContent("Lead Data indisponível");
    expect(screen.getByRole("alert")).toHaveTextContent("Nenhuma consulta externa");
  });
});
