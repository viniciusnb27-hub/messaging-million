import { cleanup, render, screen } from "@testing-library/react";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { MemoryRouter } from "react-router-dom";
import { afterEach, describe, expect, it, vi } from "vitest";
import { MOCK_EMPRESA_ID, MOCK_LEAD_ID, MOCK_LEAD_ID_2 } from "@/components/eva/vender/mock";

const mocks = vi.hoisted(() => ({
  ficha: vi.fn(),
  next: vi.fn(),
  statuses: vi.fn(),
  agenda: vi.fn(),
}));
vi.mock("@/integrations/supabase/client", () => ({ supabase: { rpc: vi.fn(), from: vi.fn() } }));
vi.mock("@/lib/eva/operating-core", () => ({ useEvaCustomerFicha360: () => mocks.ficha() }));
vi.mock("@/hooks/useEvaCrmIntelligence", () => ({ useEvaNextBestActions: () => mocks.next() }));
vi.mock("@/lib/eva/lead-ownership", () => ({
  fetchClientStatuses: (...args: unknown[]) => mocks.statuses(...args),
}));
vi.mock("@/lib/eva/seller-tools-client", () => ({
  fetchAgenda: (...args: unknown[]) => mocks.agenda(...args),
}));

import { ClienteTab, statusGuidance } from "@/components/eva/vender/ClienteTab";
import { HealthDot, computeHealth } from "@/components/eva/vender/HealthDot";
import {
  CarteiraView,
  filterCarteira,
  quickActionsFor,
  primaryActionFor,
  sortByHealth,
  type CarteiraRow,
} from "@/pages/v11/VenderClientesV11Page";
import {
  COMMISSION_UNDEFINED_TEXT,
  ProposalList,
  filterProposals,
  productPolicyRpcArgs,
  readProductPolicyText,
  EMPTY_VENDAS_FILTERS,
} from "@/pages/v11/VenderVendasV11Page";
import type { SellerProposal } from "@/lib/eva/seller-proposal-client";

afterEach(cleanup);

const NOW = new Date("2026-11-09T12:00:00.000Z");
const daysAgo = (days: number) => new Date(NOW.getTime() - days * 86_400_000).toISOString();

const ROWS: CarteiraRow[] = [
  {
    leadId: MOCK_LEAD_ID,
    name: "Ana Souza",
    phone: "(41) 99999-0000",
    email: "ana@exemplo.com",
    status: "PAGANTE",
    productCode: "MOBIMEDICAL",
    updatedAt: daysAgo(2),
    nextActionAt: null,
  },
  {
    leadId: MOCK_LEAD_ID_2,
    name: "Restaurante Sabor da Casa",
    phone: null,
    email: null,
    status: "INADIMPLENTE",
    productCode: "MOBIPEDIDOS",
    updatedAt: daysAgo(40),
    nextActionAt: null,
  },
];

function proposal(partial: Partial<SellerProposal>): SellerProposal {
  return {
    proposalId: "p1",
    leadId: MOCK_LEAD_ID,
    customerKind: "PERSON",
    planCode: "INDIVIDUAL",
    lives: 1,
    unitAmountCents: 3990,
    monthlyAmountCents: 3990,
    billingMode: "PREPAID",
    nr1Interest: false,
    holderCpfMasked: null,
    companyCnpjMasked: null,
    companyLegalName: null,
    status: "SENT",
    validUntil: null,
    sentAt: null,
    acceptedAt: null,
    confirmedAt: null,
    cancelledAt: null,
    revision: 1,
    updatedAt: daysAgo(1),
    contactName: "Ana Souza",
    ...partial,
  };
}

function wrap(node: React.ReactNode) {
  const client = new QueryClient({ defaultOptions: { queries: { retry: false } } });
  return render(
    <QueryClientProvider client={client}>
      <MemoryRouter>{node}</MemoryRouter>
    </QueryClientProvider>,
  );
}

describe("semáforo", () => {
  it("fica verde com pagamento em dia, contato recente e ação marcada", () => {
    const result = computeHealth({
      status: "PAGANTE",
      lastInteractionAt: daysAgo(3),
      nextActionAt: "2026-11-12T12:00:00.000Z",
      now: NOW,
    });
    expect(result.level).toBe("green");
  });

  it("fica amarelo sem próxima ação", () => {
    const result = computeHealth({
      status: "PAGANTE",
      lastInteractionAt: daysAgo(3),
      nextActionAt: null,
      now: NOW,
    });
    expect(result.level).toBe("yellow");
  });

  it("fica vermelho com inadimplência ou mais de 30 dias sem contato", () => {
    expect(
      computeHealth({
        status: "INADIMPLENTE",
        lastInteractionAt: daysAgo(1),
        nextActionAt: null,
        now: NOW,
      }).level,
    ).toBe("red");
    expect(
      computeHealth({
        status: "PAGANTE",
        lastInteractionAt: daysAgo(31),
        nextActionAt: null,
        now: NOW,
      }).level,
    ).toBe("red");
  });

  it("descreve o motivo no rótulo acessível", () => {
    const { level, signals } = computeHealth({
      status: "SUSPENSO",
      lastInteractionAt: daysAgo(1),
      nextActionAt: null,
      now: NOW,
    });
    render(<HealthDot level={level} signals={signals} />);
    expect(screen.getByRole("img").getAttribute("aria-label")).toContain("Pagamento em atraso");
  });
});

describe("carteira", () => {
  it("filtra por status, produto e busca", () => {
    expect(filterCarteira(ROWS, { query: "", status: "INADIMPLENTE", product: "" })).toHaveLength(
      1,
    );
    expect(filterCarteira(ROWS, { query: "", status: "", product: "MOBIMEDICAL" })[0].name).toBe(
      "Ana Souza",
    );
    expect(filterCarteira(ROWS, { query: "99999", status: "", product: "" })).toHaveLength(1);
    expect(filterCarteira(ROWS, { query: "sabor", status: "", product: "" })).toHaveLength(1);
    expect(filterCarteira(ROWS, { query: "zzz", status: "", product: "" })).toHaveLength(0);
  });

  it("escolhe ações rápidas pelo status", () => {
    expect(quickActionsFor(ROWS[1])).toEqual(["cobrar"]);
    expect(quickActionsFor(ROWS[0])).toEqual(["renovar", "upgrade", "ligar"]);
  });

  it("botão principal por status e vermelho primeiro", () => {
    expect(primaryActionFor(ROWS[1])).toBe("cobrar");
    expect(primaryActionFor(ROWS[0])).toBe("renovar");
    expect(sortByHealth(ROWS)[0].leadId).toBe(ROWS[1].leadId);
  });

  it("mostra os clientes com link para o cockpit na aba cliente e telefone", () => {
    wrap(<CarteiraView rows={ROWS} />);
    expect(screen.getAllByText("Ana Souza").length).toBeGreaterThan(0);
    const link = screen.getAllByRole("link", { name: "Ana Souza" })[0];
    expect(link.getAttribute("href")).toBe(`/vender/${MOCK_LEAD_ID}?aba=cliente`);
    expect(
      screen.getAllByRole("link", { name: /Ligar para Ana Souza/ })[0].getAttribute("href"),
    ).toBe("tel:+5541999990000");
    expect(screen.getAllByText("Ver cobrança").length).toBeGreaterThan(0);
  });
});

describe("minhas vendas", () => {
  const items = [
    proposal({ proposalId: "a", status: "SENT" }),
    proposal({ proposalId: "b", status: "CONFIRMED", contactName: "Bruno Lima" }),
  ];

  it("filtra por status e busca", () => {
    expect(filterProposals(items, { ...EMPTY_VENDAS_FILTERS, status: "CONFIRMED" })).toHaveLength(
      1,
    );
    expect(filterProposals(items, { ...EMPTY_VENDAS_FILTERS, query: "bruno" })).toHaveLength(1);
    expect(
      filterProposals(items, { ...EMPTY_VENDAS_FILTERS, product: "MOBIPEDIDOS" }),
    ).toHaveLength(0);
  });

  it("lista as propostas com link para a aba Venda", () => {
    wrap(<ProposalList items={items} />);
    expect(screen.getByText("Bruno Lima")).toBeTruthy();
    expect(screen.getAllByRole("link", { name: /Abrir venda/ })[0].getAttribute("href")).toBe(
      `/vender/${MOCK_LEAD_ID}?aba=venda`,
    );
  });

  it("política de comissão ausente cai no aviso padrão", () => {
    expect(readProductPolicyText(null)).toBeNull();
    expect(readProductPolicyText({ enabled: false })).toBeNull();
    expect(readProductPolicyText({ published: true, policy: { percent: 10 } })).toBe(
      "10% sobre a mensalidade",
    );
    expect(COMMISSION_UNDEFINED_TEXT).toContain("ainda não definida pela Diretoria");
  });

  it("lê o jsonb real da RPC e trava os argumentos dela", () => {
    expect(productPolicyRpcArgs("MOBIPEDIDOS")).toEqual({ p_product_code: "MOBIPEDIDOS" });
    expect(readProductPolicyText({ productCode: "X", policy: null })).toBeNull();
    expect(
      readProductPolicyText({
        productCode: "X",
        policy: { sellerRateBps: 1050, sellerInstallments: 3 },
      }),
    ).toBe("10,5% de comissão em 3 parcelas");
  });
});

describe("aba Cliente", () => {
  const props = {
    empresaId: MOCK_EMPRESA_ID,
    leadId: MOCK_LEAD_ID,
    contactName: "Ana Souza",
    contactNumber: "(41) 99999-0000",
  };

  it("mostra carregando", () => {
    mocks.ficha.mockReturnValue({ isLoading: true });
    mocks.next.mockReturnValue({ isLoading: true });
    mocks.statuses.mockReturnValue(new Promise(() => {}));
    mocks.agenda.mockReturnValue(new Promise(() => {}));
    wrap(<ClienteTab {...props} />);
    expect(screen.getByRole("status")).toBeTruthy();
  });

  it("mostra erro com tentar de novo", () => {
    mocks.ficha.mockReturnValue({ isLoading: false, isError: true, error: null, refetch: vi.fn() });
    mocks.next.mockReturnValue({ isLoading: false, data: undefined });
    mocks.statuses.mockResolvedValue({ available: true, byClient: new Map() });
    mocks.agenda.mockResolvedValue({ enabled: true, items: [], reminderDueCount: 0 });
    wrap(<ClienteTab {...props} />);
    return screen
      .findByRole("button", { name: /Tentar novamente/ })
      .then((button) => expect(button).toBeTruthy());
  });

  it("mostra cobrança em aberto, contrato e frase do que fazer", async () => {
    mocks.ficha.mockReturnValue({
      isLoading: false,
      isError: false,
      data: {
        timeline: [
          {
            at: daysAgo(10),
            kind: "contract",
            title: "MobiMedical Individual",
            status: "active",
            amountCents: 3990,
          },
          {
            at: daysAgo(2),
            kind: "installment",
            title: "Parcela 2 (vencimento)",
            status: "overdue",
            amountCents: 3990,
            refId: "i2",
          },
        ],
      },
    });
    mocks.next.mockReturnValue({
      isLoading: false,
      isError: false,
      data: {
        proposals: [{ proposalId: "n1", reason: "Cobrar a parcela vencida", priority: "HIGH" }],
      },
    });
    mocks.statuses.mockResolvedValue({
      available: true,
      byClient: new Map([[MOCK_LEAD_ID, "INADIMPLENTE"]]),
    });
    mocks.agenda.mockResolvedValue({ enabled: true, items: [], reminderDueCount: 0 });
    wrap(<ClienteTab {...props} />);
    expect(await screen.findByText("Cobrar a parcela vencida")).toBeTruthy();
    expect(screen.getByText("Vencida")).toBeTruthy();
    expect(screen.getAllByText(/MobiMedical Individual/).length).toBeGreaterThan(0);
    expect(await screen.findByText(statusGuidance("INADIMPLENTE"))).toBeTruthy();
  });
});
