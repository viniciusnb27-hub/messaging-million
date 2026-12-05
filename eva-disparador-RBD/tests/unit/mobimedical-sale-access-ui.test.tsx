import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import {
  NativePreparedSalesRecovery,
  NativeSaleCheckoutSection,
} from "@/components/crm/lead-tabs/NativeSalePreparationSection";

const mocks = vi.hoisted(() => ({ effect: vi.fn(), lookup: vi.fn(), from: vi.fn() }));
vi.mock("@/integrations/supabase/client", () => ({
  supabase: {
    functions: {
      invoke: (name: string, input: { body: { action: string } }) =>
        input.body.action === "status_by_contract"
          ? mocks.lookup(name, input)
          : mocks.effect(name, input),
    },
    from: mocks.from,
  },
}));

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
  mocks.effect.mockReset();
  mocks.from.mockReset();
  mocks.lookup.mockReset().mockResolvedValue({ data: { data: { status: "DRAFT_PREPARED" } } });
});
afterEach(cleanup);

async function approve() {
  fireEvent.click(screen.getByRole("checkbox"));
  await waitFor(() =>
    expect(screen.getByRole("button", { name: "Gerar link de pagamento PIX" })).toBeEnabled(),
  );
  fireEvent.click(screen.getByRole("button", { name: "Gerar link de pagamento PIX" }));
}

describe("accepted-sale checkout UI", () => {
  it("re-reads durable status after a lost issuance response without another issue", async () => {
    mocks.lookup
      .mockResolvedValueOnce({ data: { data: { status: "DRAFT_PREPARED" } } })
      .mockResolvedValueOnce({ data: { data: { status: "UNKNOWN", intentId: "intent" } } });
    mocks.effect.mockRejectedValue(new Error("response lost"));
    render(<NativeSaleCheckoutSection {...props} onChanged={vi.fn()} />);
    await approve();
    await screen.findByRole("button", { name: "Conferir emissão anterior" });
    expect(mocks.effect).toHaveBeenCalledOnce();
    expect(mocks.lookup).toHaveBeenCalledTimes(2);
    expect(
      screen.queryByRole("button", { name: "Gerar link de pagamento PIX" }),
    ).not.toBeInTheDocument();
  });
  it("recovers scoped saved sale and receipt only after explicit selection", async () => {
    const filters: Array<[string, string, unknown]> = [];
    mocks.from.mockImplementation((table: string) => {
      const query = {
        select: () => query,
        eq: (column: string, value: unknown) => {
          filters.push([table, column, value]);
          return query;
        },
        order: () => query,
        limit: () =>
          Promise.resolve({
            error: null,
            data:
              table === "eva_finance_contracts"
                ? [{ id: "contract", contract_number: "SALE-SYNTHETIC", status: "active" }]
                : [{ id: "installment", installment_number: 1 }],
          }),
      };
      return query;
    });
    mocks.lookup.mockResolvedValue(created);
    render(<NativePreparedSalesRecovery empresaId="empresa" leadId="lead" onChanged={vi.fn()} />);
    expect(mocks.from).not.toHaveBeenCalled();
    fireEvent.click(screen.getByRole("button", { name: "Consultar vendas anteriores" }));
    fireEvent.change(await screen.findByLabelText("Venda anterior"), {
      target: { value: "installment" },
    });
    await screen.findByRole("link", { name: "Abrir link de pagamento" });
    expect(filters).toEqual(
      expect.arrayContaining([
        ["eva_finance_contracts", "empresa_id", "empresa"],
        ["eva_finance_contracts", "source_lead_id", "lead"],
        ["eva_finance_contracts", "legacy_source", "eva_accepted_sale"],
        ["eva_finance_installments", "empresa_id", "empresa"],
        ["eva_finance_installments", "contract_id", "contract"],
      ]),
    );
    expect(mocks.effect).not.toHaveBeenCalled();
  });

  it("does not mount checkout or issue when saved sale lookup fails", async () => {
    mocks.from.mockImplementation(() => {
      throw new Error("denied");
    });
    render(<NativePreparedSalesRecovery empresaId="empresa" leadId="lead" onChanged={vi.fn()} />);
    fireEvent.click(screen.getByRole("button", { name: "Consultar vendas anteriores" }));
    expect(await screen.findByRole("status")).toHaveTextContent("Não foi possível consultar");
    expect(mocks.lookup).not.toHaveBeenCalled();
    expect(mocks.effect).not.toHaveBeenCalled();
  });
  it("recovers an existing receipt on mount without issuing again", async () => {
    mocks.lookup.mockResolvedValue(created);
    render(<NativeSaleCheckoutSection {...props} onChanged={vi.fn()} />);
    await screen.findByRole("link", { name: "Abrir link de pagamento" });
    expect(mocks.effect).not.toHaveBeenCalled();
    expect(
      screen.queryByRole("button", { name: "Gerar link de pagamento PIX" }),
    ).not.toBeInTheDocument();
  });

  it("fails closed if persisted checkout status cannot be read", async () => {
    mocks.lookup.mockRejectedValue(new Error("network"));
    render(<NativeSaleCheckoutSection {...props} onChanged={vi.fn()} />);
    await screen.findByRole("alert");
    fireEvent.click(screen.getByRole("checkbox"));
    expect(screen.getByRole("button", { name: "Gerar link de pagamento PIX" })).toBeDisabled();
    expect(mocks.effect).not.toHaveBeenCalled();
  });
  it("requires explicit acknowledgement and never supplies price or identity", async () => {
    mocks.effect.mockResolvedValue(created);
    const changed = vi.fn();
    render(<NativeSaleCheckoutSection {...props} onChanged={changed} />);
    expect(screen.getByRole("button", { name: "Gerar link de pagamento PIX" })).toBeDisabled();
    expect(mocks.effect).not.toHaveBeenCalled();
    await approve();
    const link = await screen.findByRole("link", { name: "Abrir link de pagamento" });
    expect(link).toHaveAttribute("href", "https://www.asaas.com/i/synthetic");
    expect(mocks.effect).toHaveBeenCalledWith("eva-finance-sale-checkout", {
      body: {
        action: "issue",
        empresa_id: "empresa",
        contract_id: "contract",
        installment_id: "installment",
        acknowledge_external_effect: true,
        idempotency_key: expect.any(String),
        reason: expect.any(String),
      },
    });
    expect(changed).toHaveBeenCalledOnce();
    expect(
      screen.queryByRole("button", { name: "Gerar link de pagamento PIX" }),
    ).not.toBeInTheDocument();
  });

  it("reconciles UNKNOWN by intent, without another issue", async () => {
    mocks.effect
      .mockResolvedValueOnce({ data: { data: { intentId: "intent", status: "UNKNOWN" } } })
      .mockResolvedValueOnce(created);
    render(<NativeSaleCheckoutSection {...props} onChanged={vi.fn()} />);
    await approve();
    fireEvent.click(await screen.findByRole("button", { name: "Conferir emissão anterior" }));
    await screen.findByRole("link", { name: "Abrir link de pagamento" });
    expect(mocks.effect.mock.calls[1][1].body).toEqual({
      action: "reconcile",
      empresa_id: "empresa",
      intent_id: "intent",
      reason: expect.any(String),
    });
  });

  it("reuses the same idempotency key after an uncertain network response", async () => {
    mocks.effect.mockRejectedValueOnce(new Error("network")).mockResolvedValueOnce(created);
    render(<NativeSaleCheckoutSection {...props} onChanged={vi.fn()} />);
    await approve();
    await screen.findByRole("alert");
    await waitFor(() =>
      expect(screen.getByRole("button", { name: "Gerar link de pagamento PIX" })).toBeEnabled(),
    );
    fireEvent.click(screen.getByRole("button", { name: "Gerar link de pagamento PIX" }));
    await screen.findByRole("link", { name: "Abrir link de pagamento" });
    expect(mocks.effect.mock.calls[0][1].body.idempotency_key).toBe(
      mocks.effect.mock.calls[1][1].body.idempotency_key,
    );
  });

  it.each([
    "https://evil.invalid/pay",
    "https://www.asaas.com.evil.invalid/pay",
    "javascript:alert(1)",
    "https://user@www.asaas.com/pay",
  ])("rejects an unapproved checkout URL: %s", async (checkoutUrl) => {
    mocks.effect.mockResolvedValue({ data: { data: { ...created.data.data, checkoutUrl } } });
    render(<NativeSaleCheckoutSection {...props} onChanged={vi.fn()} />);
    await approve();
    await screen.findByRole("alert");
    expect(screen.queryByRole("link", { name: "Abrir link de pagamento" })).not.toBeInTheDocument();
    expect(screen.getByRole("button", { name: "Conferir emissão anterior" })).toBeInTheDocument();
  });

  it("discards a late receipt after changing client scope", async () => {
    let resolve: (value: typeof created) => void = () => {};
    mocks.effect.mockReturnValue(
      new Promise((done) => {
        resolve = done;
      }),
    );
    const changed = vi.fn();
    const view = render(<NativeSaleCheckoutSection key="one" {...props} onChanged={changed} />);
    await approve();
    view.rerender(
      <NativeSaleCheckoutSection key="two" {...props} contractId="other" onChanged={changed} />,
    );
    resolve(created);
    await waitFor(() =>
      expect(screen.getByRole("button", { name: "Gerar link de pagamento PIX" })).toBeDisabled(),
    );
    expect(changed).not.toHaveBeenCalled();
    expect(screen.queryByRole("link", { name: "Abrir link de pagamento" })).not.toBeInTheDocument();
  });
});
