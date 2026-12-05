import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import {
  NativeSaleCheckoutSection,
  NativeSalePreparationSection,
} from "@/components/crm/lead-tabs/NativeSalePreparationSection";
import { SellerProposalSection } from "@/components/crm/lead-tabs/SellerProposalSection";
import type { Lead } from "@/components/crm/types";
import {
  classifySaleRefusal,
  parseCapturedLives,
  readCapturedLeadData,
  readFunctionRefusal,
} from "@/lib/eva/seller-sale";

const mocks = vi.hoisted(() => ({
  lookup: vi.fn(),
  checkout: vi.fn(),
  send: vi.fn(),
  rpc: vi.fn(),
  prepare: vi.fn(),
  offers: [] as unknown[],
}));
vi.mock("@/integrations/supabase/client", () => ({
  supabase: {
    rpc: (name: string, args: unknown) => mocks.rpc(name, args),
    functions: {
      invoke: (name: string, input: { body: { action?: string } }) => {
        if (name === "send-message") return mocks.send(name, input);
        if (name === "eva-finance-sale-preparation") return mocks.prepare(name, input);
        return input.body.action === "status_by_contract"
          ? mocks.lookup(name, input)
          : mocks.checkout(name, input);
      },
    },
    from: (table: string) => {
      const query = {
        select: () => query,
        eq: () => query,
        not: () => query,
        order: () => query,
        limit: async () => ({
          error: null,
          data:
            table === "eva_finance_offers"
              ? mocks.offers
              : [
                  {
                    id: "offered",
                    role: "assistant",
                    content: "Oferta",
                    created_at: "2026-10-16T12:00:00Z",
                  },
                  {
                    id: "accepted",
                    role: "user",
                    content: "Aceito",
                    created_at: "2026-10-16T12:01:00Z",
                  },
                ],
        }),
      };
      return query;
    },
  },
}));

function refusal(status: number, code: string) {
  return {
    data: null,
    error: Object.assign(new Error("Edge Function returned a non-2xx status code"), {
      context: new Response(JSON.stringify({ error: { code, message: "x" } }), { status }),
    }),
  };
}

const props = { empresaId: "empresa", contractId: "contract", installmentId: "installment" };
const created = {
  data: {
    data: {
      intentId: "intent",
      status: "CREATED",
      checkoutUrl: "https://www.asaas.com/i/synthetic",
    },
  },
  error: null,
};

beforeEach(() => {
  mocks.lookup.mockReset().mockResolvedValue({ data: { data: { status: "DRAFT_PREPARED" } } });
  mocks.checkout.mockReset();
  mocks.send.mockReset();
  mocks.prepare.mockReset();
  mocks.rpc.mockReset();
  mocks.offers = [];
});
afterEach(cleanup);

async function issue() {
  fireEvent.click(screen.getByRole("checkbox"));
  await waitFor(() =>
    expect(screen.getByRole("button", { name: "Gerar link de pagamento PIX" })).toBeEnabled(),
  );
  fireEvent.click(screen.getByRole("button", { name: "Gerar link de pagamento PIX" }));
}

describe("seller price source", () => {
  it("keeps no price table in the seller module (the price is the server quote)", async () => {
    const module = (await import("@/lib/eva/seller-sale")) as Record<string, unknown>;
    expect(
      [
        "PERSON_PLAN_QUOTES",
        "COMPANY_LIFE_TIERS",
        "FAMILY_EXTRA_PERSON_CENTS",
        "quoteCompanyLives",
      ].filter((key) => key in module),
    ).toEqual([]);
  });

  it("reads the lives and customer type the AI captured", () => {
    expect(parseCapturedLives("12 vidas")).toBe(12);
    expect(parseCapturedLives("1.200")).toBe(1200);
    expect(parseCapturedLives("muitas")).toBeNull();
    expect(readCapturedLeadData({ vidas: "8", tipo_cliente: "empresa", cpf: "1" })).toEqual({
      lives: 8,
      kind: "company",
      hasDocument: true,
    });
    expect(readCapturedLeadData(null)).toEqual({ lives: null, kind: null, hasDocument: false });
  });
});

describe("checkout refusals", () => {
  it.each([
    [423, "external_effect_disabled", "not_released"],
    [409, "asaas_account_not_configured", "not_released"],
    [409, "asaas_credential_unavailable", "not_released"],
    [403, "sale_checkout_lookup_denied", "no_permission"],
    [403, "sale_preparation_actor_required", "no_permission"],
    [409, "sale_checkout_not_reconcilable", "failed"],
    [500, "internal_error", "failed"],
  ])("classifies %i %s as %s", (status, code, kind) => {
    expect(classifySaleRefusal(status, code)).toBe(kind);
  });

  it("reads status and code from a Functions error", async () => {
    expect(await readFunctionRefusal(refusal(423, "external_effect_disabled").error)).toEqual({
      status: 423,
      code: "external_effect_disabled",
    });
    expect(await readFunctionRefusal(new Error("network"))).toEqual({ status: null, code: null });
  });

  it("shows 'pagamento ainda não liberado' instead of an error and keeps the same operation", async () => {
    mocks.checkout
      .mockResolvedValueOnce(refusal(423, "external_effect_disabled"))
      .mockResolvedValueOnce(created);
    render(<NativeSaleCheckoutSection {...props} onChanged={vi.fn()} />);
    await issue();
    expect(await screen.findByText("Pagamento ainda não liberado")).toBeInTheDocument();
    expect(screen.queryByRole("alert")).not.toBeInTheDocument();
    expect(screen.queryByRole("link", { name: "Abrir link de pagamento" })).not.toBeInTheDocument();
    fireEvent.click(screen.getByRole("button", { name: "Tentar de novo" }));
    fireEvent.click(await screen.findByRole("button", { name: "Gerar link de pagamento PIX" }));
    await screen.findByRole("link", { name: "Abrir link de pagamento" });
    expect(mocks.checkout.mock.calls[0][1].body.idempotency_key).toBe(
      mocks.checkout.mock.calls[1][1].body.idempotency_key,
    );
  });

  it("explains a missing permission without offering to issue", async () => {
    mocks.lookup.mockResolvedValue(refusal(403, "sale_checkout_lookup_denied"));
    render(<NativeSaleCheckoutSection {...props} onChanged={vi.fn()} />);
    expect(await screen.findByText("Sua conta ainda não pode gerar cobrança")).toBeInTheDocument();
    expect(
      screen.queryByRole("button", { name: "Gerar link de pagamento PIX" }),
    ).not.toBeInTheDocument();
    expect(mocks.checkout).not.toHaveBeenCalled();
  });
});

describe("sale draft for sellers", () => {
  const lead = {
    id: "lead",
    empresa_id: "empresa",
    conversation_id: "conversation",
    contact_name: "Cliente",
    contact_number: "5511999999999",
    primary_email: "fixture@example.invalid",
  } as Lead;

  it("never lists an NR-1 offer, even if approved", async () => {
    mocks.offers = [
      {
        id: "pa",
        name: "P.A. Individual",
        amount_cents: 3990,
        billing_interval: "monthly",
        sale_approval: { version: "v1" },
      },
      {
        id: "nr1",
        name: "NR-1 Saude Mental",
        amount_cents: 2990,
        billing_interval: "monthly",
        sale_approval: { version: "v1" },
      },
    ];
    render(<NativeSalePreparationSection lead={lead} onChanged={vi.fn()} />);
    const select = await screen.findByLabelText("Oferta aprovada");
    expect(select).toHaveTextContent("P.A. Individual");
    expect(select).not.toHaveTextContent("NR-1");
  });

  it("tells the seller plainly when the account cannot register sales", async () => {
    mocks.offers = [
      {
        id: "pa",
        name: "P.A. Individual",
        amount_cents: 3990,
        billing_interval: "monthly",
        sale_approval: { version: "v1" },
      },
    ];
    mocks.prepare.mockResolvedValue(refusal(403, "sale_preparation_actor_required"));
    render(<NativeSalePreparationSection lead={lead} onChanged={vi.fn()} />);
    fireEvent.change(await screen.findByLabelText("Oferta aprovada"), { target: { value: "pa" } });
    fireEvent.change(screen.getByLabelText("Mensagem da oferta"), { target: { value: "offered" } });
    fireEvent.change(screen.getByLabelText("Mensagem de aceite"), {
      target: { value: "accepted" },
    });
    fireEvent.change(screen.getByLabelText("Mensagem com dados de identidade"), {
      target: { value: "accepted" },
    });
    fireEvent.change(screen.getByLabelText("CPF ou CNPJ confirmado"), {
      target: { value: "12345678901" },
    });
    fireEvent.click(screen.getByRole("checkbox"));
    fireEvent.click(screen.getByRole("button", { name: "Preparar rascunho na EVA" }));
    expect(await screen.findByRole("alert")).toHaveTextContent(
      "Sua conta ainda não pode registrar vendas",
    );
  });
});

describe("seller proposal pre-assembly", () => {
  const sent = {
    proposalId: "p1",
    leadId: "lead",
    customerKind: "COMPANY",
    planCode: "COMPANY_LIVES",
    lives: 10,
    unitAmountCents: 2490,
    monthlyAmountCents: 24900,
    billingMode: "POSTPAID",
    nr1Interest: false,
    holderCpfMasked: "***.982.***-25",
    companyCnpjMasked: "**.222.***/0001-**",
    companyLegalName: "Empresa Teste",
    status: "SENT",
    validUntil: "2026-10-23",
    sentAt: "2026-10-16T12:00:00Z",
    acceptedAt: null,
    confirmedAt: null,
    cancelledAt: null,
    revision: 1,
    updatedAt: "2026-10-16T12:00:00Z",
  };

  it("sends only the plan choice, never a price, and shows where the customer pays", async () => {
    mocks.rpc.mockImplementation(async (name: string) =>
      name === "eva_seller_proposals_for_lead"
        ? {
            data: mocks.rpc.mock.calls.some((call) => call[0] === "eva_seller_proposal_save")
              ? [sent]
              : [],
            error: null,
          }
        : name === "eva_seller_proposal_quote"
          ? {
              data: {
                lives: 10,
                unitAmountCents: 3990,
                monthlyAmountCents: 22740,
                maxLives: 50,
                prepaidAvailable: false,
                tier: {
                  minLives: 5,
                  maxLives: 50,
                  unitAmountCents: 3990,
                  bandAmountCents: 12790,
                  extraLifeAmountCents: 1990,
                },
              },
              error: null,
            }
          : name === "eva_sales_proposal_company_price_table"
            ? { data: { effectiveFrom: "2026-10-29", maxLives: 50, bands: [] }, error: null }
            : { data: sent, error: null },
    );
    render(
      <SellerProposalSection
        empresaId="empresa"
        leadId="lead"
        capturedLives={10}
        capturedKind="company"
      />,
    );
    await screen.findByLabelText("Número de vidas");
    // Prévia = cotação do servidor (tabela da Empresa de 29/10), nada calculado na tela.
    await waitFor(() => expect(screen.getByRole("status")).toHaveTextContent("R$ 227,40/mês"));
    expect(screen.getByRole("status")).toHaveTextContent(
      "Preço de 5 vidas + R$ 19,90 por vida acima de 5",
    );
    // NR-1 está fora do MVP: o bloco "Em breve" não existe mais.
    expect(screen.queryByText("Em breve")).not.toBeInTheDocument();
    fireEvent.click(screen.getByRole("radio", { name: "Fatura mensal (pós-pago)" }));
    fireEvent.change(screen.getByLabelText("Razão social"), { target: { value: "Empresa Teste" } });
    fireEvent.change(screen.getByLabelText("CNPJ"), { target: { value: "11.222.333/0001-81" } });
    fireEvent.change(screen.getByLabelText("CPF do responsável (quem entra no portal)"), {
      target: { value: "529.982.247-25" },
    });
    fireEvent.click(screen.getByRole("button", { name: "Enviar proposta ao cliente" }));
    expect(
      await screen.findByText(/Proposta pronta — o cliente aceita e paga no portal/),
    ).toBeInTheDocument();
    const save = mocks.rpc.mock.calls.find((call) => call[0] === "eva_seller_proposal_save");
    expect(save?.[1]).toEqual({
      p_empresa_id: "empresa",
      p_input: {
        leadId: "lead",
        customerKind: "COMPANY",
        planCode: "COMPANY_LIVES",
        lives: 10,
        billingMode: "POSTPAID",
        holderCpf: "52998224725",
        companyCnpj: "11222333000181",
        companyLegalName: "Empresa Teste",
        send: true,
      },
    });
    expect(JSON.stringify(save?.[1])).not.toMatch(/amount|price/i);
    expect(mocks.checkout).not.toHaveBeenCalled();
    expect(mocks.send).not.toHaveBeenCalled();
  });

  it("offers PF plans without post-paid, priced by the server quote", async () => {
    // Valores diferentes dos antigos de propósito: o que aparece é o que o servidor cotou.
    const prices: Record<string, number> = { INDIVIDUAL: 4490, DUAL: 6490, FAMILY: 9490 };
    mocks.rpc.mockImplementation(async (name: string, args: { p_plan_code?: string }) =>
      name === "eva_seller_proposal_quote"
        ? {
            data: {
              lives: 1,
              unitAmountCents: prices[args.p_plan_code ?? ""],
              monthlyAmountCents: prices[args.p_plan_code ?? ""],
              extraPersonAmountCents: null,
              extraPersonMaxLives: null,
            },
            error: null,
          }
        : { data: [], error: null },
    );
    render(<SellerProposalSection empresaId="empresa" leadId="lead" />);
    await screen.findByLabelText("CPF do titular");
    expect((await screen.findAllByText("R$ 44,90/mês")).length).toBeGreaterThan(0);
    expect(screen.getByText("R$ 64,90/mês")).toBeInTheDocument();
    expect(screen.getByText("R$ 94,90/mês")).toBeInTheDocument();
    expect(screen.queryByText("R$ 39,90/mês")).not.toBeInTheDocument();
    expect(
      mocks.rpc.mock.calls
        .filter((call) => call[0] === "eva_seller_proposal_quote")
        .map((call) => (call[1] as { p_plan_code: string }).p_plan_code)
        .sort(),
    ).toEqual(expect.arrayContaining(["DUAL", "FAMILY", "INDIVIDUAL"]));
    expect(
      screen.queryByRole("radio", { name: "Fatura mensal (pós-pago)" }),
    ).not.toBeInTheDocument();
  });

  it("shows no price (and blocks sending) when the server quote fails", async () => {
    mocks.rpc.mockImplementation(async (name: string) =>
      name === "eva_seller_proposal_quote"
        ? { data: null, error: { message: "boom" } }
        : { data: [], error: null },
    );
    render(<SellerProposalSection empresaId="empresa" leadId="lead" />);
    await screen.findByLabelText("CPF do titular");
    expect((await screen.findAllByText("Preço indisponível")).length).toBe(3);
    expect(screen.queryByText("R$ 39,90/mês")).not.toBeInTheDocument();
    expect(screen.getByRole("button", { name: "Enviar proposta ao cliente" })).toBeDisabled();
  });

  it("keeps the company legal name inside the portal checkout limits", async () => {
    mocks.rpc.mockImplementation(async (name: string) =>
      name === "eva_seller_proposal_quote"
        ? { data: { lives: 10, unitAmountCents: 3990, monthlyAmountCents: 22740 }, error: null }
        : { data: [], error: null },
    );
    render(
      <SellerProposalSection
        empresaId="empresa"
        leadId="lead"
        capturedLives={10}
        capturedKind="company"
      />,
    );
    const name = await screen.findByLabelText("Razão social");
    expect(name).toHaveAttribute("maxLength", "180");
    fireEvent.change(screen.getByLabelText("CNPJ"), { target: { value: "11.222.333/0001-81" } });
    fireEvent.change(screen.getByLabelText("CPF do responsável (quem entra no portal)"), {
      target: { value: "529.982.247-25" },
    });
    const send = screen.getByRole("button", { name: "Enviar proposta ao cliente" });
    fireEvent.change(name, { target: { value: "AB" } });
    expect(send).toBeDisabled();
    fireEvent.change(name, { target: { value: "ABC" } });
    await waitFor(() => expect(send).toBeEnabled());
    expect(screen.getByRole("status")).toHaveTextContent("Sem taxa de adesão");
    expect(screen.getByRole("status")).toHaveTextContent("primeira consulta é grátis");
  });

  it("lets the seller copy the customer message of a sent proposal", async () => {
    const writeText = vi.fn().mockResolvedValue(undefined);
    Object.defineProperty(navigator, "clipboard", { value: { writeText }, configurable: true });
    mocks.rpc.mockImplementation(async (name: string) =>
      name === "eva_seller_proposals_for_lead"
        ? { data: [sent], error: null }
        : { data: null, error: null },
    );
    render(<SellerProposalSection empresaId="empresa" leadId="lead" contactName="Maria Souza" />);
    fireEvent.click(await screen.findByRole("button", { name: "Copiar mensagem para o cliente" }));
    await waitFor(() => expect(writeText).toHaveBeenCalledTimes(1));
    expect(writeText.mock.calls[0][0]).toContain("Oi, Maria!");
    expect(writeText.mock.calls[0][0]).toContain("app.mobimedical.com.br");
  });

  it("explains server refusals in plain words", async () => {
    mocks.rpc.mockImplementation(async (name: string) =>
      name === "eva_seller_proposals_for_lead"
        ? { data: [], error: null }
        : name === "eva_seller_proposal_quote"
          ? { data: { lives: 1, unitAmountCents: 3990, monthlyAmountCents: 3990 }, error: null }
          : { data: null, error: { message: "sales_proposal_holder_cpf_invalid" } },
    );
    render(<SellerProposalSection empresaId="empresa" leadId="lead" />);
    await screen.findAllByText("R$ 39,90/mês");
    fireEvent.change(await screen.findByLabelText("CPF do titular"), {
      target: { value: "11111111111" },
    });
    fireEvent.click(screen.getByRole("button", { name: "Enviar proposta ao cliente" }));
    expect(await screen.findByRole("alert")).toHaveTextContent("CPF do titular inválido");
  });

  it("opens 'Alterar proposta' with what was offered, asking only to retype CPF/CNPJ", async () => {
    mocks.rpc.mockResolvedValue({ data: [sent], error: null });
    render(<SellerProposalSection empresaId="empresa" leadId="lead" />);
    fireEvent.click(await screen.findByRole("button", { name: "Alterar proposta" }));
    expect(screen.getByDisplayValue("Empresa Teste")).toBeInTheDocument();
    expect(screen.getByDisplayValue("10")).toBeInTheDocument();
    expect(screen.getByText(/digite o CPF e o CNPJ de novo/i)).toBeInTheDocument();
  });

  it("lets the seller cancel an expired proposal", async () => {
    mocks.rpc.mockResolvedValue({ data: [{ ...sent, status: "EXPIRED" }], error: null });
    render(<SellerProposalSection empresaId="empresa" leadId="lead" />);
    expect(await screen.findByRole("button", { name: "Cancelar proposta" })).toBeInTheDocument();
  });

  it("says what failed: loading is not saving", async () => {
    const { proposalErrorMessage } = await import("@/lib/eva/seller-proposal-client");
    expect(proposalErrorMessage({ message: "sales_proposal_unknown_fields" })).toContain(
      "Recarregue",
    );
    mocks.rpc.mockResolvedValue({ data: null, error: { message: "boom" } });
    render(<SellerProposalSection empresaId="empresa" leadId="lead" />);
    expect(await screen.findByRole("alert")).toHaveTextContent(
      "Não foi possível carregar a proposta",
    );
  });

  it("shows the accepted post-paid status and blocks changes", async () => {
    mocks.rpc.mockResolvedValue({ data: [{ ...sent, status: "ACCEPTED" }], error: null });
    render(<SellerProposalSection empresaId="empresa" leadId="lead" />);
    expect(
      await screen.findByText("Aceita — aguardando o aceite da fatura mensal"),
    ).toBeInTheDocument();
    expect(screen.queryByRole("button", { name: "Alterar proposta" })).not.toBeInTheDocument();
    expect(screen.queryByRole("button", { name: "Cancelar proposta" })).not.toBeInTheDocument();
    expect(
      screen.queryByRole("button", { name: "Enviar proposta ao cliente" }),
    ).not.toBeInTheDocument();
  });
});

describe("seller commission preview (franchise RPC)", () => {
  it("reads the franchise preview for the current company", async () => {
    const { fetchSellerCommissionPreview } = await import("@/lib/eva/seller-commission-client");
    const preview = {
      mode: "preview",
      externalEffects: false,
      status: "ok",
      commissionDueCents: 5000,
      upcomingCents: 10000,
      installments: [],
    };
    mocks.rpc.mockResolvedValue({ data: preview, error: null });
    await expect(fetchSellerCommissionPreview("empresa")).resolves.toMatchObject({
      commissionDueCents: 5000,
    });
    expect(mocks.rpc).toHaveBeenCalledWith("eva_seller_commission_preview", {
      p_empresa_id: "empresa",
    });
  });

  it("treats a not-yet-deployed RPC as em breve, not as an error", async () => {
    const { fetchSellerCommissionPreview } = await import("@/lib/eva/seller-commission-client");
    mocks.rpc.mockResolvedValue({
      data: null,
      error: { code: "PGRST202", message: "Could not find the function" },
    });
    await expect(fetchSellerCommissionPreview("empresa")).resolves.toBeNull();
  });

  it("treats a refused session (C-Level, not a seller) as not applicable, not as an error", async () => {
    const { fetchSellerCommissionPreview, COMMISSION_NOT_A_SELLER } =
      await import("@/lib/eva/seller-commission-client");
    mocks.rpc.mockResolvedValue({
      data: null,
      error: { code: "42501", message: "seller_session_required" },
    });
    await expect(fetchSellerCommissionPreview("empresa")).resolves.toBe(COMMISSION_NOT_A_SELLER);
  });

  it("still reports an unexpected server error", async () => {
    const { fetchSellerCommissionPreview } = await import("@/lib/eva/seller-commission-client");
    mocks.rpc.mockResolvedValue({ data: null, error: { code: "XX000", message: "boom" } });
    await expect(fetchSellerCommissionPreview("empresa")).rejects.toThrow(
      "commission_preview_unavailable",
    );
  });

  it("refuses a response that is not a side-effect-free preview", async () => {
    const { fetchSellerCommissionPreview } = await import("@/lib/eva/seller-commission-client");
    mocks.rpc.mockResolvedValue({ data: { mode: "close", externalEffects: true }, error: null });
    await expect(fetchSellerCommissionPreview("empresa")).rejects.toThrow();
  });
});

describe("company payment mode", () => {
  it("offers PIX only when the server quote says the portal catalog takes the price", async () => {
    mocks.rpc.mockImplementation(async (name: string, args: { p_lives?: number }) =>
      name === "eva_seller_proposal_quote"
        ? {
            data: {
              lives: args.p_lives,
              unitAmountCents: 3990,
              monthlyAmountCents: args.p_lives === 1 ? 3990 : 22740,
              prepaidAvailable: args.p_lives === 1,
            },
            error: null,
          }
        : { data: [], error: null },
    );
    render(
      <SellerProposalSection
        empresaId="empresa"
        leadId="lead"
        capturedLives={10}
        capturedKind="company"
      />,
    );
    expect(await screen.findByRole("radio", { name: "PIX pré-pago" })).toBeDisabled();
    expect(screen.getByRole("radio", { name: "Fatura mensal (pós-pago)" })).toHaveAttribute(
      "aria-checked",
      "true",
    );
    fireEvent.change(screen.getByLabelText("Número de vidas"), { target: { value: "1" } });
    await waitFor(() => expect(screen.getByRole("radio", { name: "PIX pré-pago" })).toBeEnabled());
  });
});
