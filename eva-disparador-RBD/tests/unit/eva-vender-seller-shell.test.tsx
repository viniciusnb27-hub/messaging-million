import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import { MemoryRouter } from "react-router-dom";
import { afterEach, describe, expect, it, vi } from "vitest";
import {
  VENDER_FULL_HEIGHT_CLASSES,
  VENDER_SHELL_LABELS,
  VenderWorkspaceShell,
  type VenderWorkspaceShellProps,
} from "@/components/eva/vender/VenderWorkspaceShell";

function setWidth(width: number) {
  Object.defineProperty(window, "innerWidth", { configurable: true, value: width });
  window.matchMedia = vi.fn().mockImplementation((query: string) => ({
    matches: width >= 768 && query.includes("min-width"),
    media: query,
    addEventListener: vi.fn(),
    removeEventListener: vi.fn(),
    addListener: vi.fn(),
    removeListener: vi.fn(),
    onchange: null,
    dispatchEvent: vi.fn(),
  }));
}

function renderShell(props: Partial<VenderWorkspaceShellProps> = {}) {
  return render(
    <MemoryRouter initialEntries={["/vender"]}>
      <VenderWorkspaceShell title="Hoje" {...props}>
        <p>Conteúdo</p>
      </VenderWorkspaceShell>
    </MemoryRouter>,
  );
}

const region = () => screen.getByRole("region", { name: VENDER_SHELL_LABELS.region });

afterEach(cleanup);

describe("VenderWorkspaceShell", () => {
  it("375 px: título, Nova venda flutuante acima da barra da Eva e nenhuma navegação própria", () => {
    setWidth(375);
    const onNewSale = vi.fn();
    renderShell({ onNewSale });
    expect(screen.getByRole("heading", { level: 1, name: "Hoje" })).toBeInTheDocument();
    expect(screen.getByText("Conteúdo")).toBeInTheDocument();

    const fab = screen.getByRole("button", { name: VENDER_SHELL_LABELS.newSaleFloating });
    for (const cls of [
      "fixed",
      "size-14",
      "rounded-full",
      "bg-primary",
      "right-4",
      "bottom-[calc(5.5rem+env(safe-area-inset-bottom))]",
      "lg:hidden",
    ]) {
      expect(fab).toHaveClass(cls);
    }
    fireEvent.click(fab);
    expect(onNewSale).toHaveBeenCalledTimes(1);

    // A navegação é a da Eva (sidebar e barra inferior): a casca não tem nav nem main próprios.
    expect(screen.queryAllByRole("navigation")).toHaveLength(0);
    expect(region().querySelector("main")).toBeNull();
    expect(region().className).not.toContain("fixed");
    expect(region().className).not.toContain("inset-0");
  });

  it("1440 px: Nova venda e Buscar (Ctrl+K) na faixa; Buscar abre a paleta", () => {
    setWidth(1440);
    const onNewSale = vi.fn();
    renderShell({ onNewSale, description: "Sua fila do dia." });
    expect(screen.getByText("Eva Vende")).toBeInTheDocument();
    const newSale = screen.getByRole("button", { name: VENDER_SHELL_LABELS.newSale });
    const search = screen.getByRole("button", { name: VENDER_SHELL_LABELS.search });
    expect(newSale.parentElement).toHaveClass("hidden", "lg:flex");
    // Buscar fica sempre visível (44 px, também no celular); Nova venda só no desktop.
    expect(search.parentElement).not.toHaveClass("hidden");
    expect(search.parentElement).toBe(newSale.parentElement?.parentElement);
    expect(search).toHaveClass("size-11");
    fireEvent.click(newSale);
    expect(onNewSale).toHaveBeenCalledTimes(1);
    fireEvent.click(search);
    expect(screen.getByRole("dialog")).toBeInTheDocument();
  });

  it("fullHeight cancela o respiro do main, ocupa a altura útil e tira o botão flutuante", () => {
    setWidth(375);
    renderShell({ title: "Atendimento", fullHeight: true });
    const shell = region();
    expect(shell).toHaveAttribute("data-full-height", "true");
    for (const cls of VENDER_FULL_HEIGHT_CLASSES.split(" ")) {
      expect(shell).toHaveClass(cls);
    }
    expect(shell).toHaveClass("-mx-4", "-my-7", "lg:-my-8", "overflow-hidden");
    expect(shell).toHaveClass("h-[calc(100svh-4rem-5.5rem-env(safe-area-inset-bottom))]");
    expect(shell).toHaveClass("lg:h-[calc(100svh-78px)]");
    expect(screen.queryByRole("button", { name: VENDER_SHELL_LABELS.newSaleFloating })).toBeNull();
  });
});
