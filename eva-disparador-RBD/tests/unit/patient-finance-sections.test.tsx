import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import type { ReactNode } from "react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

const m = vi.hoisted(() => ({
  proposals: vi.fn(),
  terms: vi.fn(),
  quote: vi.fn(),
  cancel: vi.fn(),
  acceptProposal: vi.fn(),
  acceptBilling: vi.fn(),
  resume: vi.fn(),
}));

vi.mock("@/hooks/usePatientAuth", () => ({
  usePatientCompatibleAuth: () => ({ user: { id: "patient" } }),
}));
vi.mock("@/lib/patient-sales-proposals-client", () => ({
  fetchPatientSalesProposals: m.proposals,
}));
vi.mock("@/lib/patient-contract-client", () => {
  class PatientContractError extends Error {
    constructor(public readonly code: string) {
      super(code);
    }
  }
  return {
    PatientContractError,
    fetchPatientContractTerms: m.terms,
    fetchPatientCancellationQuote: m.quote,
    confirmPatientCancellation: m.cancel,
    acceptPatientSalesProposal: m.acceptProposal,
    acceptPatientPostpaidBilling: m.acceptBilling,
  };
});
vi.mock("@/lib/patient-plan-client", () => ({
  isSafePatientPaymentUrl: (value: unknown) =>
    typeof value === "string" && value.startsWith("https://www.asaas.com/"),
  usePatientPlanResume: () => ({ mutateAsync: m.resume, isPending: false }),
}));

import {
  PATIENT_PLAN_CANCEL_ENABLED,
  PatientContractsSection,
  PatientInvoicesSection,
  PatientProposalsSection,
} from "@/components/patient/PatientFinanceSections";
import { PatientContractError } from "@/lib/patient-contract-client";

function wrap(node: ReactNode) {
  const client = new QueryClient({ defaultOptions: { queries: { retry: false } } });
  return render(<QueryClientProvider client={client}>{node}</QueryClientProvider>);
}

const proposal = {
  proposalId: "proposal-1",
  customerKind: "PERSON",
  planCode: "DUAL",
  lives: 2,
  unitAmountCents: 5990,
  monthlyAmountCents: 5990,
  billingMode: "PREPAID",
  nr1Interest: false,
  companyLegalName: null,
  companyCnpjMasked: null,
  status: "SENT",
  validUntil: "2026-10-23",
  createdAt: "2026-10-16T15:00:00Z",
  sellerFirstName: "Ana",
};
const contract = {
  contractId: "contract-1",
  planCode: "FAMILY",
  status: "active",
  billingMode: "PREPAID",
  livesCount: 3,
  monthlyAmountCents: 8990,
  fidelityMonths: 12,
  fidelityStartsOn: "2026-10-16",
  fidelityEndsOn: "2027-10-16",
  termsVersionId: "portal-paciente-termos-v1",
  cancellation: null,
  billingAcceptanceRequired: false,
  billingAcceptedAt: null,
  invoices: [],
};
const quote = {
  contractId: "contract-1",
  asOf: "2026-11-20",
  fidelityMonths: 12,
  fidelityStartsOn: "2026-10-16",
  fidelityEndsOn: "2027-10-16",
  monthsUsed: 2,
  remainingMonths: 10,
  monthlyAmountCents: 8990,
  fineBps: 3000,
  fineCents: 26970,
  fineReason: "EARLY_CANCELLATION",
  quoteSha256: "a".repeat(64),
};

beforeEach(() => {
  m.proposals.mockResolvedValue([proposal]);
  m.terms.mockResolvedValue([contract]);
  m.quote.mockResolvedValue(quote);
});
afterEach(() => {
  cleanup();
  vi.clearAllMocks();
});

describe("Propostas para você", () => {
  it("shows the seller's proposal with fidelity and requires consent to accept and pay", async () => {
    m.acceptProposal.mockResolvedValue({
      proposalId: "proposal-1",
      contractId: "contract-9",
      installmentId: "installment-9",
      billingMode: "PREPAID",
      next: "PAY",
      replayed: false,
    });
    m.resume.mockResolvedValue({
      status: "CREATED",
      paymentUrl: "https://www.asaas.com/i/pay",
      benefitActivated: false,
    });
    wrap(<PatientProposalsSection />);
    expect(await screen.findByRole("heading", { name: "Propostas para você" })).toBeTruthy();
    expect(screen.getByText("Proposta de Ana · 16/10/2026")).toBeTruthy();
    expect(screen.getByRole("heading", { name: "Duplo" })).toBeTruthy();
    expect(screen.getByText(/^Plano mensal com fidelidade de 12 meses/)).toBeTruthy();
    const button = screen.getByRole("button", { name: "Aceitar e pagar" });
    expect(button).toBeDisabled();
    fireEvent.click(screen.getByRole("checkbox"));
    fireEvent.click(button);
    expect(await screen.findByRole("link", { name: "Pagar com PIX" })).toHaveAttribute(
      "href",
      "https://www.asaas.com/i/pay",
    );
    expect(m.acceptProposal).toHaveBeenCalledWith("proposal-1");
    expect(m.resume).toHaveBeenCalledWith("contract-9");
  });

  it("sends a post-paid company proposal to the billing acceptance", async () => {
    m.proposals.mockResolvedValue([
      {
        ...proposal,
        customerKind: "COMPANY",
        planCode: "COMPANY_LIVES",
        lives: 8,
        unitAmountCents: 2490,
        monthlyAmountCents: 19920,
        billingMode: "POSTPAID",
        companyLegalName: "Empresa Teste LTDA",
        companyCnpjMasked: "11.***.***/0001-81",
      },
    ]);
    m.acceptProposal.mockResolvedValue({
      proposalId: "proposal-1",
      contractId: "contract-9",
      installmentId: null,
      billingMode: "POSTPAID",
      next: "ACCEPT_BILLING",
      replayed: false,
    });
    wrap(<PatientProposalsSection />);
    expect(await screen.findByRole("heading", { name: "Empresa 8 vidas" })).toBeTruthy();
    expect(screen.getByText(/5º dia útil do mês seguinte/)).toBeTruthy();
    fireEvent.click(screen.getByRole("checkbox"));
    fireEvent.click(screen.getByRole("button", { name: "Aceitar proposta" }));
    expect(await screen.findByText(/autorize o faturamento mensal em Faturas/)).toBeTruthy();
    expect(m.resume).not.toHaveBeenCalled();
  });

  it("points a refused proposal to the seller", async () => {
    m.acceptProposal.mockRejectedValue(new PatientContractError("operation_denied"));
    wrap(<PatientProposalsSection />);
    fireEvent.click(await screen.findByRole("checkbox"));
    fireEvent.click(screen.getByRole("button", { name: "Aceitar e pagar" }));
    expect(await screen.findByText(/Fale com o consultor que a enviou/)).toBeTruthy();
  });

  it("explains a PIX that is not released yet and offers the WhatsApp channel", async () => {
    m.acceptProposal.mockResolvedValue({
      proposalId: "proposal-1",
      contractId: "contract-9",
      installmentId: "installment-9",
      billingMode: "PREPAID",
      next: "PAY",
      replayed: false,
    });
    m.resume.mockResolvedValue({ status: "DRAFT_PREPARED", paymentUrl: null });
    wrap(<PatientProposalsSection />);
    fireEvent.click(await screen.findByRole("checkbox"));
    fireEvent.click(screen.getByRole("button", { name: "Aceitar e pagar" }));
    expect(await screen.findByText(/ainda está sendo liberado/)).toBeTruthy();
    expect(screen.getByRole("link", { name: "Falar com a equipe no WhatsApp" })).toHaveAttribute(
      "href",
      expect.stringMatching(/^https:\/\/wa\.me\//),
    );
  });

  it("lets the patient retry after a failed accept", async () => {
    m.acceptProposal.mockRejectedValueOnce(new PatientContractError("patient_operation_failed"));
    wrap(<PatientProposalsSection />);
    fireEvent.click(await screen.findByRole("checkbox"));
    fireEvent.click(screen.getByRole("button", { name: "Aceitar e pagar" }));
    expect(await screen.findByText(/Tente novamente em instantes/)).toBeTruthy();
    expect(screen.getByRole("button", { name: "Aceitar e pagar" })).toBeEnabled();
  });

  it("asks for a new proposal when the seller's proposal changed or expired", async () => {
    m.acceptProposal.mockRejectedValue(new PatientContractError("sales_proposal_unavailable"));
    wrap(<PatientProposalsSection />);
    fireEvent.click(await screen.findByRole("checkbox"));
    fireEvent.click(screen.getByRole("button", { name: "Aceitar e pagar" }));
    expect(await screen.findByText(/Peça ao consultor uma nova proposta/)).toBeTruthy();
  });

  it("is hidden without proposals or before the release is deployed", async () => {
    m.proposals.mockResolvedValue(null);
    const { container } = wrap(<PatientProposalsSection />);
    await waitFor(() => expect(m.proposals).toHaveBeenCalled());
    expect(container.firstChild).toBeNull();
  });
});

describe("Meu plano: fidelidade e cancelamento", () => {
  it("lets the patient cancel unless the build turns it off", () => {
    expect(PATIENT_PLAN_CANCEL_ENABLED).toBe(true);
  });

  it("shows the fidelity period and the fine preview without a cancel button when turned off", async () => {
    wrap(<PatientContractsSection cancelEnabled={false} />);
    expect(await screen.findByText(/de 16\/10\/2026 até 16\/10\/2027/)).toBeTruthy();
    fireEvent.click(screen.getByRole("button", { name: "Ver condições de cancelamento" }));
    expect(await screen.findByText(/R\$\s?269,70/)).toBeTruthy();
    expect(screen.getByText(/meses restantes: 10/)).toBeTruthy();
    expect(
      screen.getByText(/O acesso, inclusive dos dependentes, termina na hora do cancelamento/),
    ).toBeTruthy();
    expect(screen.queryByRole("button", { name: "Confirmar cancelamento" })).toBeNull();
    expect(screen.getByText(/fale com a equipe MobiMedical/)).toBeTruthy();
  });

  it("re-quotes when the quote changed and confirms with the shown quote", async () => {
    m.cancel
      .mockRejectedValueOnce(new PatientContractError("quote_changed"))
      .mockResolvedValueOnce({
        status: "CANCELLED",
        contractId: "contract-1",
        cancelledAt: "2026-11-20T12:00:00Z",
        fineCents: 26970,
        remainingMonths: 10,
        fineReason: "EARLY_CANCELLATION",
        accessUntil: "2026-12-16",
        fineInstallmentId: null,
        providerCancellationPending: true,
        replayed: false,
      });
    wrap(<PatientContractsSection cancelEnabled />);
    fireEvent.click(await screen.findByRole("button", { name: "Ver condições de cancelamento" }));
    fireEvent.click(await screen.findByRole("checkbox"));
    fireEvent.click(screen.getByRole("button", { name: "Confirmar cancelamento" }));
    expect(await screen.findByText(/Os valores mudaram/)).toBeTruthy();
    expect(m.quote).toHaveBeenCalledTimes(2);
    expect(screen.getByRole("button", { name: "Confirmar cancelamento" })).toBeDisabled();
    fireEvent.click(screen.getByRole("checkbox"));
    fireEvent.click(screen.getByRole("button", { name: "Confirmar cancelamento" }));
    expect(
      await screen.findByText(/O acesso, inclusive dos dependentes, terminou agora/),
    ).toBeTruthy();
    expect(screen.queryByText(/continua até 16\/12\/2026/)).toBeNull();
    expect(m.cancel).toHaveBeenLastCalledWith(quote);
  });

  it.each([
    ["patient_plan_not_cancellable", /já foi cancelado ou é pago pela empresa/],
    ["patient_contract_access_denied", /Só o titular do plano pode cancelar/],
    ["patient_plan_cancel_invalid_request", /Não foi possível cancelar agora/],
  ])("explains a cancellation refused with %s without re-quoting", async (code, text) => {
    m.cancel.mockRejectedValueOnce(new PatientContractError(code));
    wrap(<PatientContractsSection cancelEnabled />);
    fireEvent.click(await screen.findByRole("button", { name: "Ver condições de cancelamento" }));
    fireEvent.click(await screen.findByRole("checkbox"));
    fireEvent.click(screen.getByRole("button", { name: "Confirmar cancelamento" }));
    expect(await screen.findByText(text)).toBeTruthy();
    expect(m.quote).toHaveBeenCalledTimes(1);
  });

  // Decisão do dono de 26/10: CANCELADO perde o acesso na hora (o banco já marca
  // CANCELADO e a LSX inativa); o pós-pago de empresa segue até o fim do mês faturado.
  it("shows a cancelled contract whose access ended on the cancellation day", async () => {
    m.terms.mockResolvedValue([
      {
        ...contract,
        status: "cancelled",
        cancellation: {
          cancelledAt: "2026-11-20T12:00:00Z",
          accessUntil: "2026-12-16",
          fineCents: 26970,
          remainingMonths: 10,
          fineReason: "EARLY_CANCELLATION",
          fineInstallment: null,
        },
      },
    ]);
    wrap(<PatientContractsSection cancelEnabled />);
    expect(await screen.findByText(/O acesso terminou nesse dia/)).toBeTruthy();
    expect(screen.queryByText(/Acesso até 16\/12\/2026/)).toBeNull();
    expect(screen.queryByRole("button", { name: "Ver condições de cancelamento" })).toBeNull();
  });

  it("keeps the company lives until the end of the billed month (postpaid)", async () => {
    m.terms.mockResolvedValue([
      {
        ...contract,
        billingMode: "POSTPAID",
        status: "cancelled",
        cancellation: {
          cancelledAt: "2026-11-20T12:00:00Z",
          accessUntil: "2026-12-01",
          fineCents: 0,
          remainingMonths: 0,
          fineReason: "EARLY_CANCELLATION",
          fineInstallment: null,
        },
      },
    ]);
    wrap(<PatientContractsSection cancelEnabled />);
    expect(await screen.findByText(/Acesso das vidas até 01\/12\/2026/)).toBeTruthy();
  });
});

describe("Faturas", () => {
  it("asks a post-paid company for the billing acceptance and lists invoices", async () => {
    m.terms.mockResolvedValue([
      {
        ...contract,
        planCode: "COMPANY_LIVES",
        billingMode: "POSTPAID",
        livesCount: 8,
        monthlyAmountCents: 19920,
        fidelityStartsOn: null,
        fidelityEndsOn: null,
        billingAcceptanceRequired: true,
        invoices: [
          {
            installmentId: "inv-1",
            amountCents: 19920,
            dueDate: "2026-12-07",
            status: "pending",
            usageMonth: "2026-11",
          },
        ],
      },
    ]);
    m.acceptBilling.mockResolvedValue({
      accepted: true,
      acceptedAt: "2026-10-17T12:00:00Z",
      contractId: "contract-1",
      firstInvoice: { installmentId: "inv-0", dueDate: "2026-11-07", amountCents: 9960 },
      contractActivated: true,
      contractStatus: "active",
      fidelityStartsOn: "2026-10-17",
      fidelityEndsOn: "2027-10-17",
    });
    wrap(<PatientInvoicesSection />);
    expect(await screen.findByRole("heading", { name: "Faturas" })).toBeTruthy();
    expect(screen.getByText(/Uso de novembro de 2026/)).toBeTruthy();
    expect(screen.getByText(/Em aberto/)).toBeTruthy();
    const accept = screen.getByRole("button", { name: "Aceitar faturamento" });
    expect(accept).toBeDisabled();
    fireEvent.click(screen.getByRole("checkbox"));
    fireEvent.click(accept);
    expect(await screen.findByText(/vence em 07\/11\/2026/)).toBeTruthy();
    expect(m.acceptBilling).toHaveBeenCalledWith("contract-1");
  });

  it.each([
    ["patient_terms_acceptance_required", /aceite os Termos de Uso/],
    ["patient_postpaid_billing_not_acceptable", /não está mais aguardando aceite/],
    ["patient_contract_access_denied", /Quem aceitou a proposta deve entrar/],
  ])("explains a billing acceptance refused with %s", async (code, text) => {
    m.terms.mockResolvedValue([
      {
        ...contract,
        planCode: "COMPANY_LIVES",
        billingMode: "POSTPAID",
        livesCount: 8,
        monthlyAmountCents: 19920,
        fidelityStartsOn: null,
        fidelityEndsOn: null,
        billingAcceptanceRequired: true,
        invoices: [],
      },
    ]);
    m.acceptBilling.mockRejectedValueOnce(new PatientContractError(code));
    wrap(<PatientInvoicesSection />);
    fireEvent.click(await screen.findByRole("checkbox"));
    fireEvent.click(screen.getByRole("button", { name: "Aceitar faturamento" }));
    expect(await screen.findByText(text)).toBeTruthy();
  });

  it("shows the Asaas PIX of an open invoice and of the fine, never of a paid one", async () => {
    m.terms.mockResolvedValue([
      {
        ...contract,
        status: "cancelled",
        billingMode: "POSTPAID",
        billingAcceptanceRequired: false,
        cancellation: {
          cancelledAt: "2026-11-20T12:00:00Z",
          accessUntil: "2026-12-01",
          fineCents: 26970,
          remainingMonths: 10,
          fineReason: "EARLY_CANCELLATION",
          providerCancellationStatus: null,
          fineInstallment: {
            installmentId: "fine-1",
            amountCents: 26970,
            dueDate: "2026-11-27",
            status: "pending",
            paymentUrl: "https://www.asaas.com/i/pay_fine",
          },
        },
        invoices: [
          {
            installmentId: "inv-1",
            amountCents: 19920,
            dueDate: "2026-11-07",
            status: "paid",
            usageMonth: "2026-10",
            paymentUrl: "https://www.asaas.com/i/pay_paid",
          },
          {
            installmentId: "inv-2",
            amountCents: 19920,
            dueDate: "2026-12-07",
            status: "overdue",
            usageMonth: "2026-11",
            paymentUrl: "https://evil.example/pay",
          },
        ],
      },
    ]);
    wrap(<PatientInvoicesSection />);
    const fine = await screen.findByRole("link", { name: "Pagar PIX: Multa de cancelamento" });
    expect(fine.getAttribute("href")).toBe("https://www.asaas.com/i/pay_fine");
    expect(screen.getAllByRole("link", { name: /Pagar PIX/ })).toHaveLength(1);
    expect(screen.getByText(/O PIX de cada fatura aparece aqui/)).toBeTruthy();
  });

  it("is hidden for a prepaid plan without invoices", async () => {
    const { container } = wrap(<PatientInvoicesSection />);
    await waitFor(() => expect(m.terms).toHaveBeenCalled());
    expect(container.firstChild).toBeNull();
  });
});

describe("Meu plano: desistência em 7 dias (CDC art. 49)", () => {
  const withdrawalQuote = {
    ...quote,
    asOf: "2026-10-20",
    monthsUsed: 1,
    remainingMonths: 11,
    fineCents: 0,
    fineReason: "WITHDRAWAL_PERIOD",
  };

  it("says access ends at once and the amount paid is refunded, as the server does", async () => {
    m.quote.mockResolvedValue(withdrawalQuote);
    m.cancel.mockResolvedValueOnce({
      status: "CANCELLED",
      contractId: "contract-1",
      cancelledAt: "2026-10-20T12:00:00Z",
      fineCents: 0,
      remainingMonths: 11,
      fineReason: "WITHDRAWAL_PERIOD",
      accessUntil: "2026-10-20T12:00:00Z",
      fineInstallmentId: null,
      providerCancellationPending: true,
      replayed: false,
    });
    wrap(<PatientContractsSection cancelEnabled />);
    fireEvent.click(await screen.findByRole("button", { name: "Ver condições de cancelamento" }));
    expect(await screen.findByText(/termina na hora e o valor pago é devolvido/)).toBeTruthy();
    expect(screen.getByText(/com devolução do valor pago/)).toBeTruthy();
    expect(screen.queryByText(/continua até o fim do mês já pago/)).toBeNull();
    expect(screen.queryByText(/meses restantes/)).toBeNull();
    fireEvent.click(screen.getByRole("checkbox"));
    fireEvent.click(screen.getByRole("button", { name: "Confirmar cancelamento" }));
    expect(await screen.findByText(/Desistência registrada, sem multa/)).toBeTruthy();
    expect(screen.queryByText(/continua até/)).toBeNull();
  });

  it("shows a withdrawal already made in the past tense, with the refund", async () => {
    m.terms.mockResolvedValue([
      {
        ...contract,
        status: "cancelled",
        cancellation: {
          cancelledAt: "2026-10-20T12:00:00Z",
          accessUntil: "2026-10-20T12:00:00Z",
          fineCents: 0,
          remainingMonths: 11,
          fineReason: "WITHDRAWAL_PERIOD",
          fineInstallment: null,
        },
      },
    ]);
    wrap(<PatientContractsSection />);
    expect(await screen.findByText(/Desistência registrada em 20\/10\/2026/)).toBeTruthy();
    expect(screen.getByText(/valor pago será devolvido/)).toBeTruthy();
    expect(screen.queryByText(/você está no prazo/)).toBeNull();
  });

  it("explains a never-paid order without months or fidelity", async () => {
    m.terms.mockResolvedValue([
      { ...contract, status: "draft", fidelityStartsOn: null, fidelityEndsOn: null },
    ]);
    m.quote.mockResolvedValue({
      ...quote,
      fineCents: 0,
      monthsUsed: 0,
      remainingMonths: 0,
      fineReason: "NO_FIDELITY",
    });
    wrap(<PatientContractsSection cancelEnabled />);
    fireEvent.click(await screen.findByRole("button", { name: "Ver condições de cancelamento" }));
    expect(await screen.findByText(/o primeiro pagamento ainda não foi confirmado/)).toBeTruthy();
    expect(screen.queryByText(/meses restantes/)).toBeNull();
    expect(screen.queryByText(/não tem fidelidade/)).toBeNull();
  });

  it("offers the team on WhatsApp when the conditions cannot be calculated", async () => {
    m.quote.mockRejectedValue(new Error("network"));
    wrap(<PatientContractsSection cancelEnabled />);
    fireEvent.click(await screen.findByRole("button", { name: "Ver condições de cancelamento" }));
    expect(await screen.findByText(/Não foi possível calcular/)).toBeTruthy();
    expect(screen.getByRole("link", { name: "Falar com a equipe no WhatsApp" })).toBeTruthy();
  });
});

describe("Financeiro: falha ao carregar", () => {
  it("keeps the contracts section with a retry instead of hiding it", async () => {
    m.terms.mockRejectedValueOnce(new Error("network")).mockResolvedValue([contract]);
    wrap(<PatientContractsSection cancelEnabled />);
    expect(await screen.findByRole("alert")).toHaveTextContent(
      /Não foi possível carregar seus contratos e faturas/,
    );
    fireEvent.click(screen.getByRole("button", { name: "Tentar novamente" }));
    expect(
      await screen.findByRole("button", { name: "Ver condições de cancelamento" }),
    ).toBeTruthy();
  });

  it("keeps the proposals section with a retry instead of hiding it", async () => {
    m.proposals.mockRejectedValueOnce(new Error("network"));
    wrap(<PatientProposalsSection />);
    expect(await screen.findByRole("alert")).toHaveTextContent(
      /Não foi possível carregar suas propostas/,
    );
  });
});
