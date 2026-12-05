import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { SellerProposalSection } from "@/components/crm/lead-tabs/SellerProposalSection";
import {
  COMPANY_FALLBACK_MAX_LIVES,
  companyMaxLives,
  companyPriceRows,
} from "@/lib/eva/lives-counter";

const mocks = vi.hoisted(() => ({ rpc: vi.fn() }));
vi.mock("@/integrations/supabase/client", () => ({
  supabase: {
    rpc: (name: string, args: unknown) => mocks.rpc(name, args),
    functions: { invoke: vi.fn() },
  },
}));
vi.mock("sonner", () => ({ toast: { info: vi.fn(), success: vi.fn(), error: vi.fn() } }));

// Tabela do dono de 29/10 como o servidor devolve (eva_sales_proposal_company_price_table).
const TABLE = {
  enabled: true,
  effectiveFrom: "2026-10-29",
  maxLives: 50,
  bands: [
    {
      minLives: 1,
      maxLives: 1,
      amountCents: 3990,
      unitAmountCents: null,
      extraLifeAmountCents: null,
    },
    {
      minLives: 2,
      maxLives: 2,
      amountCents: 5990,
      unitAmountCents: null,
      extraLifeAmountCents: null,
    },
    {
      minLives: 3,
      maxLives: 3,
      amountCents: 8990,
      unitAmountCents: null,
      extraLifeAmountCents: null,
    },
    {
      minLives: 4,
      maxLives: 4,
      amountCents: 10890,
      unitAmountCents: null,
      extraLifeAmountCents: null,
    },
    {
      minLives: 5,
      maxLives: 50,
      amountCents: 12790,
      unitAmountCents: null,
      extraLifeAmountCents: 1990,
    },
  ],
};

// Cotação do servidor por número de vidas (o teste só ecoa o que o banco calcularia).
const SERVER_MONTHLY: Record<number, number> = { 1: 3990, 4: 10890, 5: 12790, 6: 14780, 10: 22740 };

function quoteFor(lives: number) {
  return {
    lives,
    unitAmountCents: 3990,
    monthlyAmountCents: SERVER_MONTHLY[lives] ?? 99999,
    maxLives: 50,
    prepaidAvailable: lives === 1,
    priceBands: true,
    tier: {
      minLives: Math.min(lives, 5),
      maxLives: lives >= 5 ? 50 : lives,
      unitAmountCents: 3990,
      bandAmountCents: lives >= 5 ? 12790 : (SERVER_MONTHLY[lives] ?? null),
      extraLifeAmountCents: lives >= 5 ? 1990 : null,
    },
  };
}

beforeEach(() => {
  mocks.rpc.mockReset();
  mocks.rpc.mockImplementation(async (name: string, args: { p_lives?: number }) => {
    if (name === "eva_seller_proposals_for_lead") return { data: [], error: null };
    if (name === "eva_sales_proposal_company_price_table") return { data: TABLE, error: null };
    if (name === "eva_seller_proposal_quote")
      return { data: quoteFor(args.p_lives ?? 1), error: null };
    return { data: null, error: null };
  });
});
afterEach(cleanup);

describe("tabela de preços da Empresa (vinda do servidor)", () => {
  it("monta as linhas a partir das faixas, sem preço fixo na tela", () => {
    const rows = companyPriceRows(TABLE.bands, TABLE.maxLives);
    expect(rows.map((row) => [row.label, row.amountCents])).toEqual([
      ["1 vida", 3990],
      ["2 vidas", 5990],
      ["3 vidas", 8990],
      ["4 vidas", 10890],
      ["5 vidas", 12790],
    ]);
    expect(rows[4].detail.replace(/\s/g, " ")).toBe("+ R$ 19,90 por vida acima de 5, até 50 vidas");
    expect(rows[0].detail).toBe("mensal");
  });

  it("o máximo de vidas vem da tabela; sem máximo, 50", () => {
    expect(companyMaxLives(50)).toBe(50);
    expect(companyMaxLives(null)).toBe(COMPANY_FALLBACK_MAX_LIVES);
    expect(COMPANY_FALLBACK_MAX_LIVES).toBe(50);
  });
});

describe("prévia da proposta Empresa", () => {
  it.each([
    [1, "R$ 39,90/mês"],
    [4, "R$ 108,90/mês"],
    [5, "R$ 127,90/mês"],
    [6, "R$ 147,80/mês"],
    [10, "R$ 227,40/mês"],
  ])("%i vidas mostra a cotação do servidor (%s)", async (lives, text) => {
    render(
      <SellerProposalSection
        empresaId="empresa"
        leadId="lead"
        capturedLives={lives}
        capturedKind="company"
      />,
    );
    await screen.findByLabelText("Número de vidas");
    await waitFor(() => expect(screen.getByRole("status")).toHaveTextContent(text));
    expect(mocks.rpc).toHaveBeenCalledWith("eva_seller_proposal_quote", {
      p_empresa_id: "empresa",
      p_customer_kind: "COMPANY",
      p_plan_code: "COMPANY_LIVES",
      p_lives: lives,
    });
  });

  it("PIX só quando o servidor diz que o catálogo do portal aceita o preço", async () => {
    render(
      <SellerProposalSection
        empresaId="empresa"
        leadId="lead"
        capturedLives={4}
        capturedKind="company"
      />,
    );
    await screen.findByLabelText("Número de vidas");
    await waitFor(() => expect(screen.getByRole("status")).toHaveTextContent("R$ 108,90/mês"));
    expect(screen.getByRole("radio", { name: "PIX pré-pago" })).toBeDisabled();
    expect(screen.getByRole("radio", { name: "Fatura mensal (pós-pago)" })).toHaveAttribute(
      "aria-checked",
      "true",
    );
    fireEvent.click(screen.getByRole("button", { name: "Tirar uma vida" }));
    fireEvent.click(screen.getByRole("button", { name: "Tirar uma vida" }));
    fireEvent.click(screen.getByRole("button", { name: "Tirar uma vida" }));
    await waitFor(() => expect(screen.getByRole("status")).toHaveTextContent("R$ 39,90/mês"));
    expect(screen.getByRole("radio", { name: "PIX pré-pago" })).not.toBeDisabled();
  });

  it("o contador para no máximo da tabela (50)", async () => {
    render(
      <SellerProposalSection
        empresaId="empresa"
        leadId="lead"
        capturedLives={50}
        capturedKind="company"
      />,
    );
    await screen.findByText("De 1 a 50 vidas.");
    expect(screen.getByRole("button", { name: "Somar uma vida" })).toBeDisabled();
  });
});

describe("flag eva.proposta_empresa_preco_faixa desligada", () => {
  it("2 vidas fica como hoje: 39,90 por vida e PIX liberado", async () => {
    mocks.rpc.mockImplementation(async (name: string, args: { p_lives?: number }) => {
      if (name === "eva_seller_proposals_for_lead") return { data: [], error: null };
      if (name === "eva_sales_proposal_company_price_table") {
        return {
          data: { enabled: false, effectiveFrom: null, maxLives: null, bands: [] },
          error: null,
        };
      }
      if (name === "eva_seller_proposal_quote") {
        const lives = args.p_lives ?? 1;
        return {
          data: {
            lives,
            unitAmountCents: 3990,
            monthlyAmountCents: 3990 * lives,
            prepaidAvailable: lives <= 4,
            priceBands: false,
            tier: { minLives: 1, maxLives: 4, unitAmountCents: 3990, bandAmountCents: null },
          },
          error: null,
        };
      }
      return { data: null, error: null };
    });
    render(
      <SellerProposalSection
        empresaId="empresa"
        leadId="lead"
        capturedLives={2}
        capturedKind="company"
      />,
    );
    await screen.findByLabelText("Número de vidas");
    await waitFor(() => expect(screen.getByRole("status")).toHaveTextContent("R$ 79,80/mês"));
    expect(screen.getByRole("status")).toHaveTextContent("1 a 4 vidas: R$ 39,90 por vida");
    expect(screen.getByRole("radio", { name: "PIX pré-pago" })).not.toBeDisabled();
    expect(screen.queryByText(/De 1 a 50 vidas/)).not.toBeInTheDocument();
  });
});
