import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { NativeSalePreparationSection } from "@/components/crm/lead-tabs/NativeSalePreparationSection";
import type { Lead } from "@/components/crm/types";

const mocks = vi.hoisted(() => ({
  invoke: vi.fn(),
  noOffers: false,
  readError: false,
  scopes: [] as unknown[][],
}));
vi.mock("@/integrations/supabase/client", () => ({
  supabase: {
    functions: { invoke: mocks.invoke },
    from: (table: string) => {
      const query = {
        select: () => query,
        eq: (column: string, value: unknown) => {
          mocks.scopes.push([table, column, value]);
          return query;
        },
        not: () => query,
        order: () => query,
        limit: async () => ({
          error: mocks.readError ? { message: "denied" } : null,
          data:
            table === "eva_finance_offers"
              ? mocks.noOffers
                ? []
                : [
                    {
                      id: "offer",
                      name: "Oferta aprovada",
                      amount_cents: 3990,
                      billing_interval: "monthly",
                      sale_approval: { version: "approved-v1" },
                    },
                  ]
              : [
                  {
                    id: "offered",
                    role: "assistant",
                    content: "Oferta R$ 39,90 por mês",
                    created_at: "2026-09-07T12:00:00Z",
                  },
                  {
                    id: "accepted",
                    role: "user",
                    content: "Aceito esta oferta",
                    created_at: "2026-09-07T12:01:00Z",
                  },
                  {
                    id: "identity",
                    role: "user",
                    content: "Minha identidade verificada",
                    created_at: "2026-09-07T12:02:00Z",
                  },
                ],
        }),
      };
      return query;
    },
  },
}));

const lead = {
  id: "lead",
  empresa_id: "empresa",
  conversation_id: "conversation",
  contact_name: "Cliente confirmado",
  contact_number: "5511999999999",
  primary_email: "fixture@example.invalid",
} as Lead;

beforeEach(() => {
  mocks.invoke.mockReset();
  mocks.noOffers = false;
  mocks.readError = false;
  mocks.scopes = [];
  mocks.invoke.mockResolvedValue({
    error: null,
    data: {
      data: { status: "DRAFT_PREPARED", contractId: "contract", installmentId: "installment" },
    },
  });
});
afterEach(cleanup);

describe("native sale preparation UI", () => {
  it("sends the selected evidence and current company only after explicit review", async () => {
    const changed = vi.fn();
    render(<NativeSalePreparationSection lead={lead} onChanged={changed} />);
    await screen.findByLabelText("Oferta aprovada");
    expect(mocks.scopes).toContainEqual(["eva_finance_offers", "empresa_id", "empresa"]);
    expect(mocks.scopes).toContainEqual(["messages", "conversation_id", "conversation"]);
    fireEvent.change(screen.getByLabelText("Oferta aprovada"), { target: { value: "offer" } });
    fireEvent.change(screen.getByLabelText("Mensagem da oferta"), { target: { value: "offered" } });
    fireEvent.change(screen.getByLabelText("Mensagem de aceite"), {
      target: { value: "accepted" },
    });
    fireEvent.change(screen.getByLabelText("Mensagem com dados de identidade"), {
      target: { value: "identity" },
    });
    fireEvent.change(screen.getByLabelText("CPF ou CNPJ confirmado"), {
      target: { value: "12345678901" },
    });
    expect(screen.getByRole("button", { name: "Preparar rascunho na EVA" })).toBeDisabled();
    fireEvent.click(screen.getByRole("checkbox"));
    fireEvent.click(screen.getByRole("button", { name: "Preparar rascunho na EVA" }));
    await waitFor(() => expect(changed).toHaveBeenCalledOnce());
    expect(
      mocks.invoke.mock.calls.filter((call) => call[0] === "eva-finance-sale-preparation"),
    ).toHaveLength(1);
    expect(mocks.invoke.mock.calls.some((call) => call[1].body.action === "issue")).toBe(false);
    expect(mocks.invoke).toHaveBeenCalledWith("eva-finance-sale-preparation", {
      body: {
        action: "prepare",
        empresa_id: "empresa",
        input: expect.objectContaining({
          leadId: "lead",
          conversationId: "conversation",
          offerId: "offer",
          expectedApprovalVersion: "approved-v1",
          offerMessageId: "offered",
          acceptanceMessageId: "accepted",
          identityMessageId: "identity",
          acceptanceVerified: true,
          identityVerified: true,
          customer: {
            personKind: "person",
            legalName: "Cliente confirmado",
            document: "12345678901",
            email: "fixture@example.invalid",
            phone: "5511999999999",
          },
        }),
      },
    });
    expect(screen.getByRole("status")).toHaveTextContent("cobrança e benefício ainda não criados");
    expect(screen.getByRole("button", { name: "Preparar rascunho na EVA" })).toBeDisabled();
  });
  it("cannot prepare a draft without an approved offer binding", async () => {
    mocks.noOffers = true;
    render(<NativeSalePreparationSection lead={lead} onChanged={vi.fn()} />);
    await screen.findByText("Nenhuma oferta possui vínculo comercial aprovado para esta empresa.");
    expect(
      screen.queryByRole("button", { name: "Preparar rascunho na EVA" }),
    ).not.toBeInTheDocument();
    expect(mocks.invoke).not.toHaveBeenCalled();
  });
  it("fails closed when authorized evidence cannot be read", async () => {
    mocks.readError = true;
    render(<NativeSalePreparationSection lead={lead} onChanged={vi.fn()} />);
    await screen.findByRole("alert");
    expect(
      screen.queryByRole("button", { name: "Preparar rascunho na EVA" }),
    ).not.toBeInTheDocument();
    expect(mocks.invoke).not.toHaveBeenCalled();
  });
});
