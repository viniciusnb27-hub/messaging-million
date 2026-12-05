import { act, cleanup, fireEvent, render, screen, within } from "@testing-library/react";
import { MemoryRouter, Route, Routes, useLocation } from "react-router-dom";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import EvaManualV11Page from "@/pages/v11/EvaManualV11Page";
import { MANUAL_CHAPTERS, collectPendingDecisions } from "@/lib/eva/manual";

function Where() {
  const location = useLocation();
  return (
    <output data-testid="where">{`${location.pathname}${location.search}${location.hash}`}</output>
  );
}

function renderManual(path = "/sistema/manual") {
  return render(
    <MemoryRouter initialEntries={[path]}>
      <Routes>
        <Route path="/sistema/manual" element={<EvaManualV11Page />} />
        <Route path="/sistema/manual/:capitulo" element={<EvaManualV11Page />} />
      </Routes>
      <Where />
    </MemoryRouter>,
  );
}

beforeEach(() => {
  // jsdom does not lay out pages.
  Element.prototype.scrollIntoView = vi.fn();
  window.scrollTo = vi.fn() as unknown as typeof window.scrollTo;
});

afterEach(() => {
  cleanup();
  vi.useRealTimers();
  vi.restoreAllMocks();
  document.documentElement.removeAttribute("data-manual-print");
});

describe("Manual e documentação page", () => {
  it("opens on the first chapter with the chapter navigation and owner decisions count", () => {
    renderManual();
    expect(
      screen.getByRole("heading", { level: 1, name: "Manual e documentação" }),
    ).toBeInTheDocument();
    expect(
      screen.getByRole("heading", { level: 2, name: MANUAL_CHAPTERS[0].title }),
    ).toBeInTheDocument();
    const nav = screen.getByRole("navigation", { name: "Capítulos do manual" });
    for (const chapter of MANUAL_CHAPTERS) {
      expect(within(nav).getAllByText(chapter.title).length).toBeGreaterThan(0);
    }
    expect(screen.getByText(String(collectPendingDecisions().length))).toBeInTheDocument();
  });

  it("draws the customer journey with timeline steps and SVG diagrams", () => {
    renderManual("/sistema/manual/jornada-do-cliente");
    expect(
      screen.getByRole("heading", { level: 2, name: "Jornada do cliente" }),
    ).toBeInTheDocument();
    expect(screen.getAllByTestId("manual-diagram").length).toBeGreaterThanOrEqual(3);
    expect(
      document.querySelectorAll("svg[role='img'] rect, svg[role='img'] polygon").length,
    ).toBeGreaterThan(10);
    expect(
      screen.getByRole("heading", { level: 3, name: "Aceite de faturamento" }),
    ).toBeInTheDocument();
  });

  it("renders product cards with links into the EVA", () => {
    renderManual("/sistema/manual/produtos");
    expect(screen.getByRole("heading", { level: 3, name: "MobiPedidos" })).toBeInTheDocument();
    const links = screen.getAllByRole("link", { name: /Abrir na EVA/ });
    expect(links.map((link) => link.getAttribute("href"))).toContain("/produtos/mobimedical");
  });

  it("marks owner decisions and lists them all on the pending chapter", () => {
    renderManual("/sistema/manual/decisoes-pendentes");
    const notes = screen.getAllByText(/Fidelidade|LSX|Daniel|PITR|repasse/i);
    expect(notes.length).toBeGreaterThan(3);
    const pending = collectPendingDecisions().filter(
      (item) => item.chapterSlug !== "decisoes-pendentes",
    );
    for (const slug of new Set(pending.map((item) => item.chapterSlug))) {
      const chapter = MANUAL_CHAPTERS.find((item) => item.slug === slug)!;
      expect(screen.getByRole("heading", { level: 3, name: chapter.title })).toBeInTheDocument();
    }
  });

  it("renders FAQ chapters as accordions", () => {
    renderManual("/sistema/manual/perguntas-frequentes");
    const question = screen.getByText("Tem taxa de adesão?").closest("details");
    expect(question).not.toBeNull();
    expect(question).not.toHaveAttribute("open");
  });

  it("searches without accents and opens the section", () => {
    renderManual();
    fireEvent.change(screen.getByRole("searchbox", { name: "Buscar no manual" }), {
      target: { value: "comissao clt" },
    });
    expect(screen.getByRole("heading", { name: /resultado/ })).toBeInTheDocument();
    const first = screen.getAllByRole("button", { name: /CLT/ })[0];
    fireEvent.click(first);
    expect(screen.getByTestId("where").textContent).toMatch(
      /^\/sistema\/manual\/dinheiro-e-comissoes#/,
    );
    expect(screen.getByRole("searchbox", { name: "Buscar no manual" })).toHaveValue("");
  });

  it("says so when the search finds nothing", () => {
    renderManual();
    fireEvent.change(screen.getByRole("searchbox", { name: "Buscar no manual" }), {
      target: { value: "zzzzinexistente" },
    });
    expect(screen.getByRole("heading", { name: /Nada encontrado/ })).toBeInTheDocument();
  });

  it("prints the whole manual from a portal and cleans up after printing", () => {
    vi.useFakeTimers();
    const print = vi.spyOn(window, "print").mockImplementation(() => undefined);
    renderManual("/sistema/manual/glossario");
    fireEvent.click(screen.getByRole("button", { name: /Imprimir/ }));
    const view = screen.getByTestId("manual-print");
    expect(view.parentElement).toBe(document.body);
    expect(document.documentElement).toHaveAttribute("data-manual-print");
    for (const chapter of MANUAL_CHAPTERS) {
      expect(within(view).getAllByText(chapter.title).length).toBeGreaterThan(0);
    }
    // Questions print expanded.
    expect(within(view).getByText("Tem taxa de adesão?").closest("details")).toHaveAttribute(
      "open",
    );
    act(() => {
      vi.advanceTimersByTime(60);
    });
    expect(print).toHaveBeenCalledTimes(1);
    act(() => {
      window.dispatchEvent(new Event("afterprint"));
    });
    expect(screen.queryByTestId("manual-print")).not.toBeInTheDocument();
    expect(document.documentElement).not.toHaveAttribute("data-manual-print");
    // Rendering all chapters at once is the slowest thing jsdom does here.
  }, 30_000);

  it("sends an unknown chapter back to the start", () => {
    renderManual("/sistema/manual/nao-existe");
    expect(screen.getByTestId("where").textContent).toBe("/sistema/manual");
  });

  it("opens the documentation tab from ?aba=documentacao and hides the manual navigation", () => {
    renderManual("/sistema/manual?aba=documentacao");
    expect(
      screen.getByRole("heading", { level: 1, name: "Manual e documentação" }),
    ).toBeInTheDocument();
    expect(screen.getByRole("tab", { name: "Documentação de operação" })).toHaveAttribute(
      "aria-selected",
      "true",
    );
    expect(screen.getByRole("navigation", { name: "Documentos" })).toBeInTheDocument();
    expect(
      screen.queryByRole("navigation", { name: "Capítulos do manual" }),
    ).not.toBeInTheDocument();
  });

  it("switches between the two tabs in the address bar", () => {
    renderManual();
    expect(screen.getByRole("tab", { name: "Manual da Diretoria" })).toHaveAttribute(
      "aria-selected",
      "true",
    );
    fireEvent.click(screen.getByRole("tab", { name: "Documentação de operação" }));
    expect(screen.getByTestId("where").textContent).toBe("/sistema/manual?aba=documentacao");
    expect(screen.getByRole("navigation", { name: "Documentos" })).toBeInTheDocument();
    fireEvent.click(screen.getByRole("tab", { name: "Manual da Diretoria" }));
    expect(screen.getByTestId("where").textContent).toBe("/sistema/manual");
    expect(screen.getByRole("navigation", { name: "Capítulos do manual" })).toBeInTheDocument();
  });
});
