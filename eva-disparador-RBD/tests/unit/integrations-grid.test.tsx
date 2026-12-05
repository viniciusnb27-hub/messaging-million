import { cleanup, fireEvent, render, screen, within } from "@testing-library/react";
import { MemoryRouter } from "react-router-dom";
import { afterEach, describe, expect, it, vi } from "vitest";
import { IntegrationsGrid, VerifyAllBar } from "@/components/integrations/IntegrationsGrid";
import { INTEGRATIONS } from "@/lib/eva/integrations/integration-catalog";

afterEach(cleanup);

describe("grade de integrações", () => {
  it("mostra um cartão clicável por integração, com selo e link para ?i=", () => {
    render(
      <MemoryRouter>
        <IntegrationsGrid badges={{ asaas: "working", salvy: "error", automind: "off" }} />
      </MemoryRouter>,
    );
    const grid = screen.getByTestId("integrations-grid");
    expect(within(grid).getAllByRole("link")).toHaveLength(INTEGRATIONS.length);
    const salvy = screen.getByTestId("integration-card-salvy");
    expect(salvy.getAttribute("href")).toBe("/integracoes?i=salvy");
    expect(within(salvy).getByText("Com erro")).toBeTruthy();
    expect(
      within(screen.getByTestId("integration-card-asaas")).getByText("Funcionando"),
    ).toBeTruthy();
    expect(
      within(screen.getByTestId("integration-card-automind")).getByText("Desligado"),
    ).toBeTruthy();
    expect(
      within(screen.getByTestId("integration-card-site")).getByText("Não verificado"),
    ).toBeTruthy();
    expect(grid.textContent).not.toMatch(/_TOKEN|canário|runbook|Verificar conexão/i);
  });

  it("tem um único botão Verificar tudo e mostra o resumo", () => {
    const onVerify = vi.fn();
    render(<VerifyAllBar running={false} summary="3 de 16 funcionando" onVerify={onVerify} />);
    fireEvent.click(screen.getByRole("button", { name: "Verificar tudo" }));
    expect(onVerify).toHaveBeenCalledOnce();
    expect(screen.getByText("3 de 16 funcionando")).toBeTruthy();
  });
});
