import { cleanup, fireEvent, render, screen, waitFor, within } from "@testing-library/react";
import { afterEach, describe, expect, it, vi } from "vitest";
import { PatientPublicPlansPage } from "@/components/patient/PatientPublicPlansPage";

const catalog = {
  noindex: false,
  plans: [
    { planCode: "INDIVIDUAL", amountCents: 3990, totalLives: 1, dependentSlots: 0 },
    { planCode: "DUAL", amountCents: 5990, totalLives: 2, dependentSlots: 1 },
    { planCode: "FAMILY", amountCents: 8990, totalLives: 3, dependentSlots: 2 },
    { planCode: "COMPANY_1", amountCents: 3990, totalLives: 1, dependentSlots: 0 },
    { planCode: "COMPANY_4", amountCents: 15960, totalLives: 4, dependentSlots: 3 },
  ],
};

afterEach(() => {
  cleanup();
  vi.unstubAllGlobals();
  document.head.querySelector('meta[name="robots"]')?.remove();
});

describe("PatientPublicPlansPage", () => {
  it("shows a loading state, then the catalogue prices and the plan rules", async () => {
    const fetchMock = vi.fn(async () => Response.json(catalog));
    vi.stubGlobal("fetch", fetchMock);
    render(<PatientPublicPlansPage />);
    expect(screen.getByRole("status")).toHaveTextContent("Carregando os planos");
    const list = await screen.findByRole("list", { name: "Planos disponíveis" });
    expect(fetchMock).toHaveBeenCalledWith(
      "/api/patient-public/plans",
      expect.objectContaining({ credentials: "omit" }),
    );
    const items = within(list).getAllByRole("listitem");
    expect(items.map((item) => within(item).getByRole("heading").textContent)).toEqual([
      "Individual",
      "Duplo",
      "Familiar",
      "Empresa",
    ]);
    expect(within(items[0]).getByText("R$ 39,90 por mês")).toBeInTheDocument();
    expect(within(items[1]).getByText("R$ 59,90 por mês")).toBeInTheDocument();
    expect(within(items[2]).getByText("R$ 89,90 por mês")).toBeInTheDocument();
    expect(within(items[2]).getByText("3 pessoas.")).toBeInTheDocument();
    expect(within(items[3]).getByText("R$ 39,90 por vida, por mês")).toBeInTheDocument();
    expect(within(items[3]).getByText("1 a 4 vidas.")).toBeInTheDocument();
    expect(
      screen.getByRole("link", { name: "Começar com a consulta grátis no plano Duplo" }),
    ).toHaveAttribute("href", "/login?cadastro=1&plano=DUAL");
    expect(
      screen.getByRole("heading", { name: "A primeira consulta é grátis" }),
    ).toBeInTheDocument();
    expect(screen.getAllByText(/sem taxa de adesão/i).length).toBeGreaterThan(0);
    expect(screen.getByText("Fidelidade de 12 meses.")).toBeInTheDocument();
    expect(screen.getByText(/multa de 30%/)).toBeInTheDocument();
    // CDC art. 49 / PUB-04: the page names the 7-day withdrawal next to the fine,
    // as the database does (no fine, access ends at once, amount paid refunded).
    expect(
      screen.getByText(
        /Pessoa física pode desistir em até 7 dias depois da ativação, sem multa: o acesso termina na hora e o valor pago é devolvido/,
      ),
    ).toBeInTheDocument();
    expect(document.title).toMatch(/Planos MobiMedical/);
    expect(document.head.querySelector('meta[name="robots"]')).toBeNull();
  });

  it("asks search engines not to list the page when the flag is on", async () => {
    vi.stubGlobal(
      "fetch",
      vi.fn(async () => Response.json({ ...catalog, noindex: true })),
    );
    render(<PatientPublicPlansPage />);
    await screen.findByRole("list", { name: "Planos disponíveis" });
    // The meta tag is set in a passive effect after the list commits.
    await waitFor(() =>
      expect(document.head.querySelector('meta[name="robots"]')).toHaveAttribute(
        "content",
        "noindex",
      ),
    );
  });

  it("offers a retry and the team when prices cannot load", async () => {
    const fetchMock = vi
      .fn()
      .mockResolvedValueOnce(new Response("{}", { status: 503 }))
      .mockResolvedValueOnce(Response.json(catalog));
    vi.stubGlobal("fetch", fetchMock);
    render(<PatientPublicPlansPage />);
    expect(await screen.findByRole("alert")).toHaveTextContent(
      "Não foi possível carregar os preços agora.",
    );
    expect(
      within(screen.getByRole("alert")).getByRole("link", { name: /WhatsApp/ }),
    ).toHaveAttribute("href", expect.stringMatching(/^https:\/\/wa\.me\//));
    fireEvent.click(screen.getByRole("button", { name: "Tentar de novo" }));
    expect(await screen.findByRole("list", { name: "Planos disponíveis" })).toBeInTheDocument();
  });

  it("never invents prices when the catalogue is empty", async () => {
    vi.stubGlobal(
      "fetch",
      vi.fn(async () => Response.json({ plans: [], noindex: false })),
    );
    render(<PatientPublicPlansPage />);
    expect(await screen.findByRole("alert")).toHaveTextContent("sendo atualizados");
    expect(screen.queryByText(/R\$/)).not.toBeInTheDocument();
  });
});
