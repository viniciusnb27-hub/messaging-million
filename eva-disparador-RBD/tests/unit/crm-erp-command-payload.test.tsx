import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { ErpIntegrationTab } from "@/components/crm/lead-tabs/ErpIntegrationTab";
import type { Lead } from "@/components/crm/types";

const mocks = vi.hoisted(() => ({ invoke: vi.fn() }));

vi.mock("@/integrations/supabase/client", () => ({
  supabase: {
    functions: { invoke: mocks.invoke },
    from: () => ({
      select: () => ({
        eq: () => ({
          maybeSingle: async () => ({ data: null }),
          order: () => ({ limit: async () => ({ data: [] }) }),
        }),
      }),
    }),
  },
}));
vi.mock("sonner", () => ({ toast: { error: vi.fn(), success: vi.fn() } }));

const lead: Lead = {
  id: "11111111-1111-4111-8111-111111111111",
  empresa_id: "22222222-2222-4222-8222-222222222222",
  pipeline_id: "pipeline",
  stage_id: "stage",
  conversation_id: null,
  contact_name: "Contato de teste",
  contact_number: null,
  primary_email: null,
  lifecycle_status: "qualified",
  assigned_seller_id: null,
  lead_queue_id: null,
  claimed_from_queue_id: null,
  claimed_at: null,
  value: 39.9,
  notes: "",
  position: 0,
  created_at: "2026-09-07T12:00:00Z",
  updated_at: "2026-09-07T12:00:00Z",
  erp_sync_status: "not_sent",
  erp_last_error: null,
};

beforeEach(() => {
  mocks.invoke.mockReset();
  mocks.invoke.mockResolvedValue({ data: { queued: true }, error: null });
});
afterEach(cleanup);

describe("CRM ERP command payload", () => {
  it.each([
    ["Enviar oportunidade", "opportunity"],
    ["Gerar cobrança", "close_sale"],
    ["Iniciar trial", "start_trial"],
    ["Converter trial", "convert_trial"],
  ])("binds %s to the current lead's company", async (button, action) => {
    const onChanged = vi.fn();
    const { rerender } = render(<ErpIntegrationTab lead={lead} onChanged={onChanged} />);
    const fields = screen.getAllByRole("textbox");
    fireEvent.change(fields[0], { target: { value: "approved-product" } });
    fireEvent.change(fields[1], { target: { value: "Produto aprovado" } });
    fireEvent.change(fields[2], { target: { value: "12345678901" } });
    fireEvent.change(fields[4], { target: { value: "fixture@example.test" } });
    fireEvent.click(screen.getByRole("button", { name: button }));

    const expectedBody = {
      empresa_id: lead.empresa_id,
      lead_id: lead.id,
      action,
      product_code: "approved-product",
      product_name: "Produto aprovado",
      amount: 39.9,
      quantity: 1,
      contact_email: "fixture@example.test",
      document: "12345678901",
      company_name: undefined,
      force_retry: false,
    };
    await waitFor(() => expect(onChanged).toHaveBeenCalledOnce());
    expect(mocks.invoke).toHaveBeenNthCalledWith(1, "erp-crm-command", { body: expectedBody });

    const nextLead = {
      ...lead,
      id: "33333333-3333-4333-8333-333333333333",
      empresa_id: "44444444-4444-4444-8444-444444444444",
    };
    rerender(<ErpIntegrationTab lead={nextLead} onChanged={onChanged} />);
    fireEvent.click(screen.getByRole("button", { name: button }));
    await waitFor(() => expect(onChanged).toHaveBeenCalledTimes(2));
    expect(mocks.invoke).toHaveBeenNthCalledWith(2, "erp-crm-command", {
      body: { ...expectedBody, empresa_id: nextLead.empresa_id, lead_id: nextLead.id },
    });
  });
});
