import { cleanup, fireEvent, render, screen, within } from "@testing-library/react";
import { afterEach, describe, expect, it, vi } from "vitest";
import { PatientPaymentsPanel } from "@/components/patient/PatientAccountPanels";
import type { ClientPaymentSnapshot, useClientPaymentPortal } from "@/lib/eva/clinic-client";

vi.mock("@/integrations/supabase/client", () => ({ supabase: { auth: {} } }));
afterEach(cleanup);

function renderPayments(
  data: ClientPaymentSnapshot | undefined,
  options: { error?: Error; isLoading?: boolean; isFetching?: boolean } = {},
) {
  const refetch = vi.fn().mockResolvedValue({ data });
  render(
    <PatientPaymentsPanel
      payments={
        {
          data,
          error: null,
          isLoading: false,
          isFetching: false,
          refetch,
          ...options,
        } as unknown as ReturnType<typeof useClientPaymentPortal>
      }
    />,
  );
  return refetch;
}

const snapshot: ClientPaymentSnapshot = {
  snapshotClass: "EVA_CLIENT_PAYMENTS",
  empresaId: "company",
  productId: "product",
  open: [
    {
      installmentNumber: 3,
      dueDate: "2026-11-03",
      amountCents: 3990,
      status: "pending",
      paymentUrl: "https://www.asaas.com/i/synthetic-approved",
      reusedExistingCharge: true,
    },
    {
      installmentNumber: 2,
      dueDate: "2026-10-03",
      amountCents: 3990,
      status: "overdue",
      paymentUrl: null,
      reusedExistingCharge: false,
    },
  ],
  paid: [
    { installmentNumber: 0, amountCents: 3990, paidAt: "2026-08-15", status: "confirmed" },
    { installmentNumber: 1, amountCents: 3990, paidAt: "2026-09-01", status: "confirmed" },
    {
      installmentNumber: 1,
      amountCents: 3990,
      paidAt: "2026-09-20T12:00:00.000Z",
      status: "confirmed",
    },
  ],
  externalEffects: false,
  generatedAt: "2026-10-09T12:00:00.000Z",
};

describe("patient Financeiro read-only payments", () => {
  it("shows the earliest recorded due date and preserves every open status and safe Pix link", () => {
    renderPayments(snapshot);
    expect(
      within(screen.getByLabelText("Próximo pagamento")).getByText(/Vencido em 03\/10\/2026/),
    ).toBeInTheDocument();
    expect(screen.getByText(/parcela 2/)).toBeInTheDocument();
    expect(screen.getByText("Parcela 2").closest("li")).toHaveTextContent(/Em atraso/);
    expect(screen.getByText("Parcela 3").closest("li")).toHaveTextContent(/Aguardando pagamento/);
    expect(screen.getByRole("link", { name: /Pagar parcela [0-9]+ com PIX/ })).toHaveAttribute(
      "href",
      "https://www.asaas.com/i/synthetic-approved",
    );
    expect(snapshot.open[0].installmentNumber).toBe(3);
  });

  it("groups confirmed receipts by real payment month and displays every paid day", () => {
    renderPayments(snapshot);
    const september = screen.getByRole("region", { name: "Pagamentos de setembro de 2026" });
    expect(within(september).getByText(/pago em 01\/09\/2026/)).toBeInTheDocument();
    expect(within(september).getByText(/pago em 20\/09\/2026/)).toBeInTheDocument();
    expect(
      screen.getByRole("region", { name: "Pagamentos de agosto de 2026" }),
    ).toBeInTheDocument();
    expect(screen.getByText(/não pelo mês de cobertura/)).toBeInTheDocument();
    expect(snapshot.paid[0].paidAt).toBe("2026-08-15");
  });

  it("does not invent a new billing date or paid balance from an empty snapshot", () => {
    renderPayments({ ...snapshot, open: [], paid: [] });
    expect(
      screen.getByText(/próximo vencimento aparece aqui assim que for registrado/),
    ).toBeInTheDocument();
    expect(screen.getByText("Nenhum pagamento confirmado no extrato.")).toBeInTheDocument();
    expect(
      screen.queryByRole("link", { name: /Pagar parcela [0-9]+ com PIX/ }),
    ).not.toBeInTheDocument();
  });

  it("uses Brazil's payment day and month at a UTC midnight boundary", () => {
    renderPayments({
      ...snapshot,
      paid: [
        {
          installmentNumber: 1,
          amountCents: 3990,
          paidAt: "2026-10-01T00:30:00.000Z",
          status: "confirmed",
        },
      ],
    });
    const september = screen.getByRole("region", { name: "Pagamentos de setembro de 2026" });
    expect(within(september).getByText(/pago em 30\/09\/2026/)).toBeInTheDocument();
    expect(
      screen.queryByRole("region", { name: "Pagamentos de outubro de 2026" }),
    ).not.toBeInTheDocument();
  });

  it("does not invent a calendar month for an invalid persisted receipt date", () => {
    renderPayments({
      ...snapshot,
      paid: [{ ...snapshot.paid[0], paidAt: "invalid-date" }],
    });
    expect(
      screen.getByRole("region", { name: "Pagamentos de Data não informada" }),
    ).toBeInTheDocument();
  });

  it("hides stale financial data and links when refresh fails and supports retry", () => {
    const refetch = renderPayments(snapshot, { error: new Error("request failed") });
    expect(screen.getByRole("alert")).toHaveTextContent("Não foi possível carregar");
    expect(screen.queryByLabelText("Próximo pagamento")).not.toBeInTheDocument();
    expect(screen.queryByText(/pago em/)).not.toBeInTheDocument();
    expect(screen.queryByRole("link")).not.toBeInTheDocument();
    fireEvent.click(screen.getByRole("button", { name: "Tentar novamente" }));
    expect(refetch).toHaveBeenCalledOnce();
  });

  it("refreshes only through the existing query and explains that opening Pix is not proof of payment", () => {
    const refetch = renderPayments(snapshot);
    fireEvent.click(screen.getByRole("button", { name: "Atualizar pagamentos" }));
    expect(refetch).toHaveBeenCalledOnce();
    expect(screen.getByText(/Abrir o Pix não confirma o pagamento/)).toBeInTheDocument();
  });

  it("disables repeated refresh while a request is pending", () => {
    renderPayments(undefined, { isFetching: true, isLoading: true });
    expect(screen.getByRole("button", { name: "Atualizando pagamentos…" })).toBeDisabled();
    expect(screen.getByRole("status")).toHaveTextContent("Carregando seus pagamentos");
  });

  it("never exposes an unsafe persisted payment URL", () => {
    renderPayments({
      ...snapshot,
      open: [{ ...snapshot.open[0], paymentUrl: "https://www.asaas.com.evil.invalid/pix" }],
    });
    expect(screen.queryByRole("link", { name: /pagar com pix/i })).not.toBeInTheDocument();
    expect(screen.getByRole("link", { name: /pedir o pix/i })).toHaveAttribute(
      "href",
      expect.stringMatching(/^https:\/\/wa\.me\//),
    );
    expect(screen.getByText(/PIX desta parcela ainda não gerado/)).toBeInTheDocument();
  });
});
