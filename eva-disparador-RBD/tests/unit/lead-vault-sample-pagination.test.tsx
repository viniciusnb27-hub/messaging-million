import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import { afterEach, describe, expect, it, vi } from "vitest";
import LeadVaultPage from "@/pages/LeadVaultPage";
import { mockLeadDataClient } from "@/lib/eva/lead-vault/mock-client";
import { DEFAULT_LEAD_VAULT_FILTERS } from "@/lib/eva/lead-vault/types";

afterEach(cleanup);

describe("Lead Vault sample pagination", () => {
  it("pages only the loaded sample without fetching or claiming a full database page", async () => {
    const [seed] = await mockLeadDataClient.getSample(DEFAULT_LEAD_VAULT_FILTERS);
    const getSample = vi.fn().mockResolvedValue(
      Array.from({ length: 12 }, (_, i) => ({
        ...seed,
        id: `row-${i}`,
        displayName: `Empresa exemplo ${i + 1}`,
      })),
    );
    render(
      <LeadVaultPage
        client={{
          getOverview: () => mockLeadDataClient.getOverview(),
          previewSegment: (filters) => mockLeadDataClient.previewSegment(filters),
          exactCount: (filters) => mockLeadDataClient.exactCount(filters),
          getSample,
        }}
      />,
    );
    await screen.findByRole("heading", { name: "Lead Vault" });
    fireEvent.mouseDown(screen.getByRole("tab", { name: /Amostra/ }), {
      button: 0,
      ctrlKey: false,
    });
    expect(await screen.findByText(/Amostra carregada: 12 registros/)).toHaveTextContent(
      "Página 1 de 2",
    );
    expect(screen.getByText("Empresa exemplo 1")).toBeInTheDocument();
    expect(screen.queryByText("Empresa exemplo 11")).not.toBeInTheDocument();
    expect(screen.getByRole("button", { name: "Página anterior" })).toBeDisabled();
    fireEvent.click(screen.getByRole("button", { name: "Próxima página" }));
    expect(screen.getByText("Empresa exemplo 11")).toBeInTheDocument();
    expect(screen.queryByText("Empresa exemplo 1")).not.toBeInTheDocument();
    expect(screen.getByRole("button", { name: "Próxima página" })).toBeDisabled();
    expect(getSample).toHaveBeenCalledTimes(1);
  });
});
